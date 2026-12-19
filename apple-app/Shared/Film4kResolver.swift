import Foundation

/// Direct client-side resolver for Rap Phim 7 (film4k) running from the user's iOS IP.
/// Faithful Swift port of Android Film4kDirect.java / Windows Film4kResolver.cs.
/// Keeps HEVC 4K renditions enabled because iOS 15+ devices decode HEVC in hardware via VideoToolbox.
public actor Film4kResolver {
    public static let shared = Film4kResolver()

    public static let browserUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

    private let pagesPerGroup = 4
    private let maxItemsPerGroup = 100
    private let maxCustomItemsPerGroup = 300
    private let maxPagesPerGroup = 13
    private let playlistTtlSec: TimeInterval = 900
    private let watchTtlSec: TimeInterval = 1800

    private let groups: [(key: String, defaultLabel: String, apiPath: String)] = [
        ("film4k-hot", "PHIM HOT", "/api/home?browse=1&sort=views"),
        ("film4k-single", "PHIM LẺ", "/api/home?type=movie"),
        ("film4k-series", "PHIM BỘ", "/api/home?type=tv"),
        ("film4k-4k", "PHIM 4K", "/api/home?browse=1&res=4K"),
        ("film4k-single-tm", "PHIM LẺ THUYẾT MINH", "/api/home?type=movie&track=tm"),
        ("film4k-series-tm", "PHIM BỘ THUYẾT MINH", "/api/home?type=tv&track=tm")
    ]

    private struct WatchCacheEntry {
        let detail: WatchFilmDetail
        let links: [String: String]
        let firstUrl: String
        let fetchedAt: Date
    }

    private var cachedM3u: String?
    private var cachedOrigin: String = ""
    private var cachedGroupSig: String = ""
    private var cachedM3uAt: Date = .distantPast
    private var watchCache: [String: WatchCacheEntry] = [:]

    private let session: URLSession
    private let probeSession: URLSession

    // Precompiled static regexes (avoid per-line NSRegularExpression allocations)
    private static let resAttrRe = try! NSRegularExpression(pattern: #"RESOLUTION=(\d+)x(\d+)"#, options: .caseInsensitive)
    private static let bwAttrRe = try! NSRegularExpression(pattern: #"(?:^|,)BANDWIDTH=(\d+)"#, options: .caseInsensitive)
    private static let nameAttrRe = try! NSRegularExpression(pattern: #"NAME="([^"]*)""#)
    private static let brandFilm4kRe = try! NSRegularExpression(
        pattern: #"(?:\s*[\-–—|·/:•]\s*|\s*[\[\(]\s*)?(?:https?://)?(?:www\.)?film4k\.[a-z0-9.-]+(?:\s*[\]\)])?"#,
        options: .caseInsensitive
    )
    private static let uriAttrRe = try! NSRegularExpression(pattern: #"URI="([^"]+)""#)
    private static let groupIdAttrRe = try! NSRegularExpression(pattern: #"GROUP-ID="([^"]+)""#, options: .caseInsensitive)
    private static let defaultAttrRe = try! NSRegularExpression(pattern: #"\bDEFAULT=(?:YES|NO)\b"#, options: .caseInsensitive)
    private static let autoselectAttrRe = try! NSRegularExpression(pattern: #"\bAUTOSELECT=(?:YES|NO)\b"#, options: .caseInsensitive)
    private static let extinfDurRe = try! NSRegularExpression(pattern: #"^#EXTINF:\s*([0-9]+(?:\.[0-9]+)?)"#, options: .caseInsensitive)

    private static let seg0HealthyMinBytes: Int64 = 256
    private static let maxVideoGapSkipMs: Int64 = 90_000
    private static let brokenStubRatioThreshold: Double = 0.15
    private static let brokenStubsInWindowThreshold: Int = 2
    private static let brokenSourceWindowMs: Int64 = 5 * 60 * 1000

    private final class VideoSegmentTimeline {
        let playlistUrl: String
        let startMs: [Int64]
        let endMs: [Int64]
        let urlToIndex: [String: Int]
        var dead: [Bool]
        var deadCount: Int = 0
        var stubEventTimesMs: [Int64] = []

        init(playlistUrl: String, startMs: [Int64], endMs: [Int64], urlToIndex: [String: Int]) {
            self.playlistUrl = playlistUrl
            self.startMs = startMs
            self.endMs = endMs
            self.urlToIndex = urlToIndex
            self.dead = Array(repeating: false, count: startMs.count)
        }
    }

    private static let timelineLock = NSLock()
    private static var activeVideoTimeline: VideoSegmentTimeline? = nil
    private static var recentStubUrls: [String: Int64] = [:]

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 28
        cfg.httpMaximumConnectionsPerHost = 6
        self.session = URLSession(configuration: cfg)

        let pCfg = URLSessionConfiguration.ephemeral
        pCfg.timeoutIntervalForRequest = 0.9
        pCfg.timeoutIntervalForResource = 1.6
        pCfg.httpMaximumConnectionsPerHost = 8
        pCfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.probeSession = URLSession(configuration: pCfg)
    }

    public func invalidatePlaylistCache() {
        cachedM3u = nil
        cachedOrigin = ""
        cachedGroupSig = ""
        cachedM3uAt = .distantPast
        watchCache.removeAll(keepingCapacity: false)
    }

    // MARK: - VideoSegmentTimeline & 67B Stub Tracking (Android v1.0.15 Parity)

    public static func extractFallbackSearchQuery(_ rawTitle: String) -> String {
        SubtitleSanitizer.extractFallbackSearchQuery(rawTitle)
    }

    public static func clearVideoTimeline() {
        timelineLock.lock()
        activeVideoTimeline = nil
        timelineLock.unlock()
    }

    private static func normalizeSegmentKey(_ raw: String) -> String {
        guard let u = URL(string: raw), let host = u.host?.lowercased() else { return "" }
        let path = u.path
        guard !path.isEmpty else { return "" }
        return "\(host)\(path)"
    }

    private static func lookupSegmentIndexLocked(_ tl: VideoSegmentTimeline, url: String) -> Int? {
        if let idx = tl.urlToIndex[url] { return idx }
        let norm = normalizeSegmentKey(url)
        if !norm.isEmpty, let idx = tl.urlToIndex[norm] { return idx }
        return nil
    }

    /// Registers an active Film4k video segment playlist so confirmed 67B PNG stubs map to exact timestamps.
    public static func registerVideoTimeline(playlistUrl: String, manifestText: String) {
        let lowerUrl = playlistUrl.lowercased()
        // Skip audio-only playlists (e.g. a0.m3u8, /audio/)
        if lowerUrl.contains("/audio") || lowerUrl.contains("/a0.") || lowerUrl.contains("/a1.") || lowerUrl.contains("type=audio") {
            return
        }
        guard manifestText.contains("#EXTINF:"), !manifestText.contains("#EXT-X-STREAM-INF:"),
              let base = URL(string: playlistUrl) else { return }

        let lines = manifestText.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        var starts: [Int64] = []
        var ends: [Int64] = []
        var urlMap: [String: Int] = [:]
        var cumSec: Double = 0
        var pendingDur: Double = -1

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                if line.uppercased().hasPrefix("#EXTINF:") {
                    let ns = line as NSString
                    if let m = extinfDurRe.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                       m.numberOfRanges >= 2,
                       let d = Double(ns.substring(with: m.range(at: 1))), d > 0 {
                        pendingDur = d
                    }
                }
                continue
            }
            if pendingDur > 0 {
                let abs = URL(string: line, relativeTo: base)?.absoluteString ?? line
                let idx = starts.count
                let sMs = Int64((cumSec * 1000.0).rounded())
                cumSec += pendingDur
                let eMs = Int64((cumSec * 1000.0).rounded())
                starts.append(sMs)
                ends.append(eMs)
                urlMap[abs] = idx
                let norm = normalizeSegmentKey(abs)
                if !norm.isEmpty && urlMap[norm] == nil {
                    urlMap[norm] = idx
                }
                pendingDur = -1
            }
        }
        guard !starts.isEmpty else { return }

        let tl = VideoSegmentTimeline(playlistUrl: playlistUrl, startMs: starts, endMs: ends, urlToIndex: urlMap)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        let cutoff = nowMs - 60_000
        timelineLock.lock()
        for (u, ts) in recentStubUrls where ts >= cutoff {
            if let idx = lookupSegmentIndexLocked(tl, url: u), idx >= 0 && idx < tl.dead.count {
                if !tl.dead[idx] {
                    tl.dead[idx] = true
                    tl.deadCount += 1
                    tl.stubEventTimesMs.append(ts)
                }
            }
        }
        tl.stubEventTimesMs.sort()
        activeVideoTimeline = tl
        timelineLock.unlock()
    }

    public static func recordPngStubSegment(url: String, stubBytes: Int) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        timelineLock.lock()
        defer { timelineLock.unlock() }
        if recentStubUrls.count > 256 {
            let cutoff = nowMs - 120_000
            recentStubUrls = recentStubUrls.filter { $0.value >= cutoff }
        }
        recentStubUrls[trimmed] = nowMs
        let norm = normalizeSegmentKey(trimmed)
        if !norm.isEmpty { recentStubUrls[norm] = nowMs }
        if let tl = activeVideoTimeline,
           let idx = lookupSegmentIndexLocked(tl, url: trimmed),
           idx >= 0 && idx < tl.dead.count,
           !tl.dead[idx] {
            tl.dead[idx] = true
            tl.deadCount += 1
            tl.stubEventTimesMs.append(nowMs)
        }
    }

    public static func findSkipTargetForVideoGap(posMs: Int64, durationMs: Int64) -> (targetMs: Int64, gapMs: Int64, segCount: Int)? {
        guard posMs >= 0 else { return nil }
        timelineLock.lock()
        defer { timelineLock.unlock() }
        guard let tl = activeVideoTimeline, !tl.startMs.isEmpty else { return nil }
        let n = tl.startMs.count
        var hit = -1
        for i in 0..<n {
            guard tl.dead[i] else { continue }
            let s = tl.startMs[i]
            let e = tl.endMs[i]
            let lead = (i == 0) ? 0 : max(0, s - 400)
            if posMs >= lead && posMs < e - 1_200 {
                hit = i
                break
            }
        }
        guard hit >= 0 else { return nil }
        var endIdx = hit
        let baseStart = tl.startMs[hit]
        while endIdx + 1 < n && tl.dead[endIdx + 1] && (tl.endMs[endIdx + 1] - baseStart) <= maxVideoGapSkipMs {
            endIdx += 1
        }
        let targetMs = tl.endMs[endIdx] + 180
        if durationMs > 0 && targetMs >= durationMs - 1_000 { return nil }
        let totalGapMs = max(1_000, tl.endMs[endIdx] - baseStart)
        return (targetMs, totalGapMs, endIdx - hit + 1)
    }

    public static func findNextSegmentBoundaryMs(posMs: Int64, durationMs: Int64) -> Int64 {
        guard posMs >= 0 else { return -1 }
        timelineLock.lock()
        defer { timelineLock.unlock() }
        guard let tl = activeVideoTimeline, !tl.startMs.isEmpty else { return -1 }
        for i in 0..<tl.startMs.count {
            if posMs >= tl.startMs[i] && posMs < tl.endMs[i] {
                let nextMs = tl.endMs[i] + 180
                if nextMs - posMs > 25_000 { return -1 }
                if durationMs > 0 && nextMs >= durationMs - 1_500 { return -1 }
                return nextMs
            }
        }
        return -1
    }

    public static func isActiveFilm4kStream() -> Bool {
        timelineLock.lock()
        defer { timelineLock.unlock() }
        return activeVideoTimeline != nil
    }

    /// True when confirmed 67B stub ratio > 15% of total segments OR > 2 stubs occurred within 5 minutes.
    public static func isActiveSourceSeverelyBroken() -> Bool {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        timelineLock.lock()
        defer { timelineLock.unlock() }
        guard let tl = activeVideoTimeline, !tl.dead.isEmpty else { return false }
        let cutoff = nowMs - brokenSourceWindowMs
        var recent = 0
        for ts in tl.stubEventTimesMs.reversed() {
            if ts >= cutoff { recent += 1 } else { break }
        }
        if recent > brokenStubsInWindowThreshold { return true }
        let ratio = Double(tl.deadCount) / Double(tl.dead.count)
        return ratio > brokenStubRatioThreshold
    }

    public static func normalizeOrigin(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if s.hasPrefix("https://") || s.hasPrefix("http://") { return s }
        return "https://film4k.pl"
    }

    public func buildFullPlaylistM3u(
        origin: String,
        customGroupNames: [String: String],
        customDisplayLimits: [String: Int] = [:],
        backendHost: String,
        forceFresh: Bool
    ) async throws -> String {
        let baseOrigin = Self.normalizeOrigin(origin)
        let labels = groups.map { g -> String in
            if let custom = customGroupNames[g.key], !custom.trimmingCharacters(in: .whitespaces).isEmpty {
                return Self.cleanAttr(custom)
            }
            return g.defaultLabel
        }
        let caps = groups.map { g -> Int in
            if let lim = customDisplayLimits[g.key], lim >= 1 {
                return min(lim, maxCustomItemsPerGroup)
            }
            return maxItemsPerGroup
        }
        let sig = zip(labels, caps).map { "\($0)=\($1)" }.joined(separator: "|")

        if !forceFresh,
           let cached = cachedM3u,
           cachedOrigin == baseOrigin,
           cachedGroupSig == sig,
           Date().timeIntervalSince(cachedM3uAt) < playlistTtlSec {
            return cached
        }

        let host = backendHost.isEmpty ? BackendClient.primaryHost : backendHost
        var chunks = Array(repeating: "", count: groups.count)

        await withTaskGroup(of: (Int, String).self) { group in
            for idx in 0..<groups.count {
                let apiPath = groups[idx].apiPath
                let label = labels[idx]
                let cap = caps[idx]
                group.addTask {
                    let chunk = (try? await self.fetchGroupM3u(baseOrigin: baseOrigin, label: label, apiPath: apiPath, backendHost: host, maxItems: cap)) ?? ""
                    return (idx, chunk)
                }
            }
            for await (idx, chunk) in group {
                chunks[idx] = chunk
            }
        }

        var m3u = "#EXTM3U\n"
        m3u += "#EXTINF:-1 tvg-id=\"info-telegram\" tvg-logo=\"https://\(host)/info/card.png?kind=telegram\" group-title=\"🌈 LUXUBU TV\",Telegram @chiaseungdung\n"
        m3u += "https://\(host)/info/logo.jpg\n"
        m3u += "#EXTINF:-1 tvg-id=\"info-randomqr\" tvg-logo=\"https://\(host)/info/card.png?kind=randomqr\" group-title=\"🌈 LUXUBU TV\",QUÉT QR ỦNG HỘ\n"
        m3u += "https://\(host)/info/logo.jpg\n"

        var okGroups = 0
        for c in chunks where !c.isEmpty {
            m3u += c
            okGroups += 1
        }
        if okGroups == 0 {
            throw URLError(.cannotLoadFromNetwork)
        }

        cachedM3u = m3u
        cachedOrigin = baseOrigin
        cachedGroupSig = sig
        cachedM3uAt = Date()
        return m3u
    }

    private func fetchGroupM3u(baseOrigin: String, label: String, apiPath: String, backendHost: String, maxItems: Int) async throws -> String {
        let cap = maxItems >= 1 ? min(maxItems, maxCustomItemsPerGroup) : maxItemsPerGroup
        let pagesNeeded = max(1, min(maxPagesPerGroup, (cap + 23) / 24))
        let sep = apiPath.contains("?") ? "&page=" : "?page="
        var bodies = Array<String?>(repeating: nil, count: pagesNeeded)

        await withTaskGroup(of: (Int, String?).self) { group in
            for p in 0..<pagesNeeded {
                let urlStr = "\(baseOrigin)\(apiPath)\(sep)\(p + 1)"
                group.addTask {
                    let text = try? await self.fetchText(urlString: urlStr, baseOrigin: baseOrigin)
                    return (p, text)
                }
            }
            for await (p, text) in group {
                bodies[p] = text
            }
        }

        var out = ""
        var seen = Set<String>()
        for p in 0..<pagesNeeded where seen.count < cap {
            guard let body = bodies[p],
                  let data = body.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = obj["list"] as? [[String: Any]], !list.isEmpty else {
                break
            }
            var added = 0
            for item in list where seen.count < cap {
                let slug = ((item["slug"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !slug.isEmpty, Self.isValidSlug(slug), seen.insert(slug).inserted else { continue }
                let title = Self.cleanAttr(Self.extractTitle(item, fallback: slug))
                let poster = Self.cleanAttr(Self.extractPoster(item, baseOrigin: baseOrigin))
                let mediaType = ((item["mediaType"] as? String) ?? "").lowercased()
                let epCount = Self.extractInt(item["epCount"])
                let epTotal = Self.extractInt(item["epTotal"])
                let isSeries = (mediaType == "tv") || epCount > 1 || epTotal > 1

                out += "#EXTINF:-1 tvg-id=\"film4k-\(slug)\" tvg-logo=\"\(poster)\" group-title=\"\(Self.cleanAttr(label))\""
                if isSeries {
                    out += " episodes-url=\"https://\(backendHost)/getlink/extra-episodes.php?provider=film4k&slug=\(slug)\""
                }
                out += ",\(title)\n"
                out += "https://\(backendHost)/getlink/extra-play.m3u8?provider=film4k&slug=\(slug)&ep=first\n"
                added += 1
            }
            let hasMore = (obj["more"] as? Bool) ?? false
            if added == 0 || !hasMore || seen.count >= cap { break }
        }
        return out
    }

    public func search(origin: String, query: String, page: Int = 1) async throws -> [MovieSearchItem] {
        let baseOrigin = Self.normalizeOrigin(origin)
        let qEnc = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        let body = try await fetchText(urlString: "\(baseOrigin)/api/home?q=\(qEnc)&page=\(max(1, page))", baseOrigin: baseOrigin)
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["list"] as? [[String: Any]] else {
            return []
        }
        let host = await BackendClient.shared.currentActiveHost()
        var out: [MovieSearchItem] = []
        var seen = Set<String>()
        for item in list where out.count < 80 {
            let slug = ((item["slug"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !slug.isEmpty, Self.isValidSlug(slug), seen.insert(slug).inserted else { continue }
            let name = Self.cleanAttr(Self.extractTitle(item, fallback: slug))
            let poster = Self.extractPoster(item, baseOrigin: baseOrigin)
            let yr = Self.extractInt(item["year"])
            let yearStr = yr > 0 ? String(yr) : ""
            out.append(
                MovieSearchItem(
                    id: "film4k-\(slug)",
                    slug: slug,
                    name: name,
                    poster: poster,
                    lang: (item["lang"] as? String) ?? "",
                    year: yearStr,
                    episodesUrl: "https://\(host)/getlink/extra-episodes.php?provider=film4k&slug=\(slug)",
                    playUrl: "https://\(host)/getlink/extra-play.m3u8?provider=film4k&slug=\(slug)&ep=first"
                )
            )
        }
        return out
    }

    public func getWatchDetail(origin: String, slug: String, forceFresh: Bool = false) async throws -> WatchFilmDetail {
        let entry = try await getOrFetchWatch(origin: origin, slug: slug, forceFresh: forceFresh)
        return entry.detail
    }

    public func resolveFilteredMasterM3u8(origin: String, slug: String, ep: String) async throws -> (manifest: String, finalUrl: String) {
        let baseOrigin = Self.normalizeOrigin(origin)
        let epKey = ep.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "first" : ep.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = try await getOrFetchWatch(origin: baseOrigin, slug: slug, forceFresh: false)
        let hlsUrl = (epKey == "first") ? entry.firstUrl : (entry.links[epKey] ?? entry.firstUrl)
        do {
            return try await downloadAndFilterMaster(baseOrigin: baseOrigin, rawUrl: hlsUrl)
        } catch {
            if epKey == "first" && entry.links.count > 1 {
                for (_, candidate) in entry.links where candidate != hlsUrl {
                    if let res = try? await downloadAndFilterMaster(baseOrigin: baseOrigin, rawUrl: candidate) {
                        return res
                    }
                }
            }
            let fresh = try await getOrFetchWatch(origin: baseOrigin, slug: slug, forceFresh: true)
            let freshUrl = (epKey == "first") ? fresh.firstUrl : (fresh.links[epKey] ?? fresh.firstUrl)
            return try await downloadAndFilterMaster(baseOrigin: baseOrigin, rawUrl: freshUrl)
        }
    }

    private func getOrFetchWatch(origin: String, slug: String, forceFresh: Bool) async throws -> WatchCacheEntry {
        guard Self.isValidSlug(slug) else { throw URLError(.badURL) }
        let baseOrigin = Self.normalizeOrigin(origin)
        let cacheKey = "\(baseOrigin)|\(slug)"
        if !forceFresh, let cached = watchCache[cacheKey], Date().timeIntervalSince(cached.fetchedAt) < watchTtlSec {
            return cached
        }

        let body = try await fetchText(urlString: "\(baseOrigin)/api/watch/\(slug)", baseOrigin: baseOrigin)
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let movie = obj["movie"] as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }

        let host = await BackendClient.shared.currentActiveHost()
        let title = Self.cleanAttr(Self.extractTitle(movie, fallback: slug))
        let poster = Self.extractPoster(movie, baseOrigin: baseOrigin)
        var links: [String: String] = [:]
        var episodes: [EpisodeItem] = []
        var firstUrl = ""

        if let epArr = obj["episodes"] as? [[String: Any]], !epArr.isEmpty {
            let sorted = epArr.sorted { a, b in
                let sa = Self.extractInt(a["season"], default: 1)
                let sb = Self.extractInt(b["season"], default: 1)
                if sa != sb { return sa < sb }
                return Self.extractInt(a["episode"]) < Self.extractInt(b["episode"])
            }
            for (idx, e) in sorted.enumerated() {
                let s = max(1, Self.extractInt(e["season"], default: 1))
                let n = Self.extractInt(e["episode"], default: idx + 1)
                guard let srcs = e["sources"] as? [[String: Any]] else { continue }
                var added = 0
                var seenUrls = Set<String>()
                for src in srcs {
                    guard let hls = Self.resolveHlsUrl(src["url"] as? String, baseOrigin: baseOrigin),
                          seenUrls.insert(hls).inserted else { continue }
                    added += 1
                    let epId = "\(s)-\(n)-\(added)"
                    links[epId] = hls
                    if firstUrl.isEmpty { firstUrl = hls }
                    let label = Self.cleanAttr(Self.pickLocalizedString(src["label"]))
                    let epName = (s > 1 ? "Phần \(s) · " : "") + "Tập \(n)" + (added > 1 && !label.isEmpty ? " (\(label))" : "")
                    let serverLabel = label.isEmpty ? "Server \(added)" : label
                    let playUrl = "https://\(host)/getlink/extra-play.m3u8?provider=film4k&slug=\(slug)&ep=\(epId)"
                    episodes.append(EpisodeItem(id: epId, name: epName, server: serverLabel, url: playUrl))
                }
            }
        } else {
            var playable: [(url: String, label: String)] = []
            var seenUrls = Set<String>()
            if let srcs = obj["sources"] as? [[String: Any]] {
                for src in srcs {
                    if let hls = Self.resolveHlsUrl(src["url"] as? String, baseOrigin: baseOrigin),
                       seenUrls.insert(hls).inserted {
                        playable.append((hls, Self.cleanAttr(Self.pickLocalizedString(src["label"]))))
                    }
                }
            }
            if let fallback = Self.resolveHlsUrl(movie["hlsUrl"] as? String, baseOrigin: baseOrigin),
               seenUrls.insert(fallback).inserted {
                playable.append((fallback, "Server 1"))
            }
            for (i, item) in playable.enumerated() {
                let epId = "\(i + 1)"
                links[epId] = item.url
                if firstUrl.isEmpty { firstUrl = item.url }
                let name = playable.count > 1 ? (item.label.isEmpty ? "Server \(epId)" : item.label) : "Full"
                let playUrl = "https://\(host)/getlink/extra-play.m3u8?provider=film4k&slug=\(slug)&ep=\(epId)"
                episodes.append(EpisodeItem(id: epId, name: name, server: item.label.isEmpty ? "Server \(epId)" : item.label, url: playUrl))
            }
        }

        guard !firstUrl.isEmpty, !episodes.isEmpty else {
            throw URLError(.resourceUnavailable)
        }
        let detail = WatchFilmDetail(title: title, poster: poster, episodes: episodes, firstUrl: episodes[0].url)
        let entry = WatchCacheEntry(detail: detail, links: links, firstUrl: firstUrl, fetchedAt: Date())
        if watchCache.count >= 64 { watchCache.removeAll(keepingCapacity: true) }
        watchCache[cacheKey] = entry
        return entry
    }

    private func downloadAndFilterMaster(baseOrigin: String, rawUrl: String) async throws -> (manifest: String, finalUrl: String) {
        guard let url = URL(string: rawUrl) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.setValue(Self.browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("\(baseOrigin)/", forHTTPHeaderField: "Referer")
        req.setValue(baseOrigin, forHTTPHeaderField: "Origin")
        req.timeoutInterval = 18

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let body = String(data: data, encoding: .utf8),
              body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
            throw URLError(.badServerResponse)
        }
        let finalUrl = resp.url?.absoluteString ?? rawUrl
        let filtered = Self.filterMasterM3u8(body, baseUrl: finalUrl)
        let audioSafe = await sanitizeMasterAudioByMapHealth(filtered, refererOrigin: baseOrigin)
        let healthy = await reorderMasterBySeg0Health(audioSafe, refererOrigin: baseOrigin)
        return (healthy, finalUrl)
    }

    // MARK: - Master Audio Map & Variant Seg#0 Health Pre-Probes (Android v1.0.15 Parity)

    private func probePlaylistMapOrSeg0Size(playlistUrl: String, refererOrigin: String) async -> Int64 {
        guard let url = URL(string: playlistUrl) else { return -1 }
        var req = URLRequest(url: url)
        req.setValue(Self.browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("\(refererOrigin)/", forHTTPHeaderField: "Referer")
        req.setValue(refererOrigin, forHTTPHeaderField: "Origin")
        req.timeoutInterval = 0.85

        guard let (data, resp) = try? await probeSession.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8),
              let base = resp.url ?? URL(string: playlistUrl) else {
            return -1
        }
        if let mapUrl = Self.extractMapUrl(from: text, base: base) {
            let mapLen = await headContentLength(urlString: mapUrl, refererOrigin: refererOrigin)
            if mapLen >= 0 && mapLen <= Self.seg0HealthyMinBytes {
                return mapLen
            }
        }
        guard let seg0Url = Self.extractFirstSegmentUrl(from: text, base: base) else { return -1 }
        return await headContentLength(urlString: seg0Url, refererOrigin: refererOrigin)
    }

    private func headContentLength(urlString: String, refererOrigin: String) async -> Int64 {
        guard let url = URL(string: urlString) else { return -1 }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.setValue(Self.browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("\(refererOrigin)/", forHTTPHeaderField: "Referer")
        req.setValue(refererOrigin, forHTTPHeaderField: "Origin")
        req.timeoutInterval = 0.45

        guard let (_, resp) = try? await probeSession.data(for: req),
              let http = resp as? HTTPURLResponse else {
            return -1
        }
        if !(200..<300).contains(http.statusCode) { return -1 }
        if let cl = http.value(forHTTPHeaderField: "Content-Length"),
           let parsed = Int64(cl.trimmingCharacters(in: .whitespaces)) {
            return parsed
        }
        return http.expectedContentLength >= 0 ? http.expectedContentLength : -1
    }

    private static func extractMapUrl(from playlist: String, base: URL) -> String? {
        for raw in playlist.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.uppercased().hasPrefix("#EXT-X-MAP:") {
                let ns = line as NSString
                if let m = uriAttrRe.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                   m.numberOfRanges >= 2 {
                    let uri = ns.substring(with: m.range(at: 1))
                    return URL(string: uri, relativeTo: base)?.absoluteString ?? uri
                }
            }
        }
        return nil
    }

    private static func extractFirstSegmentUrl(from playlist: String, base: URL) -> String? {
        var sawExtinf = false
        for raw in playlist.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                if line.uppercased().hasPrefix("#EXTINF:") { sawExtinf = true }
                continue
            }
            if sawExtinf {
                return URL(string: line, relativeTo: base)?.absoluteString ?? line
            }
        }
        return nil
    }

    /// Drops dead `#EXT-X-MAP` (67B PNG stub) audio tracks when a healthy sibling track exists in the same GROUP-ID.
    private func sanitizeMasterAudioByMapHealth(_ filteredMaster: String, refererOrigin: String) async -> String {
        guard filteredMaster.contains("TYPE=AUDIO") else { return filteredMaster }
        let lines = filteredMaster.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0) }

        var groupOrder: [String] = []
        var groupIndices: [String: [Int]] = [:]
        for (i, line) in lines.enumerated() {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard Self.isAudioMedia(t) else { continue }
            let ns = t as NSString
            let fullRange = NSRange(location: 0, length: ns.length)
            guard let gm = Self.groupIdAttrRe.firstMatch(in: t, range: fullRange), gm.numberOfRanges >= 2,
                  Self.uriAttrRe.firstMatch(in: t, range: fullRange) != nil else { continue }
            let gid = ns.substring(with: gm.range(at: 1))
            if groupIndices[gid] == nil { groupOrder.append(gid) }
            groupIndices[gid, default: []].append(i)
        }

        var dropLines = Set<Int>()
        var promoteLines = Set<Int>()

        for gid in groupOrder {
            guard let idxs = groupIndices[gid], idxs.count >= 2 else { continue }
            var defPos = 0
            for (k, lineIdx) in idxs.enumerated() {
                if lines[lineIdx].uppercased().contains("DEFAULT=YES") {
                    defPos = k
                    break
                }
            }
            let defLineIdx = idxs[defPos]
            let defLine = lines[defLineIdx]
            let defNs = defLine as NSString
            guard let um0 = Self.uriAttrRe.firstMatch(in: defLine, range: NSRange(location: 0, length: defNs.length)),
                  um0.numberOfRanges >= 2 else { continue }
            let defUri = defNs.substring(with: um0.range(at: 1))
            let defSize = await probePlaylistMapOrSeg0Size(playlistUrl: defUri, refererOrigin: refererOrigin)
            if defSize < 0 || defSize > Self.seg0HealthyMinBytes {
                continue
            }

            var healthyLineIdx: Int? = nil
            var deadInGroup: [Int] = [defLineIdx]
            for (k, lineIdx) in idxs.enumerated() where k != defPos {
                let ln = lines[lineIdx]
                let ns = ln as NSString
                guard let um = Self.uriAttrRe.firstMatch(in: ln, range: NSRange(location: 0, length: ns.length)),
                      um.numberOfRanges >= 2 else { continue }
                let uri = ns.substring(with: um.range(at: 1))
                let sz = await probePlaylistMapOrSeg0Size(playlistUrl: uri, refererOrigin: refererOrigin)
                if sz > Self.seg0HealthyMinBytes {
                    if healthyLineIdx == nil { healthyLineIdx = lineIdx }
                } else if sz >= 0 {
                    deadInGroup.append(lineIdx)
                }
            }
            if let healthy = healthyLineIdx {
                for d in deadInGroup { dropLines.insert(d) }
                promoteLines.insert(healthy)
            }
        }

        guard !dropLines.isEmpty || !promoteLines.isEmpty else { return filteredMaster }
        var out: [String] = []
        out.reserveCapacity(lines.count)
        for (i, origLine) in lines.enumerated() {
            if dropLines.contains(i) { continue }
            var ln = origLine
            if promoteLines.contains(i) {
                ln = Self.setHlsBoolAttr(ln, key: "DEFAULT", value: "YES")
                ln = Self.setHlsBoolAttr(ln, key: "AUTOSELECT", value: "YES")
            }
            out.append(ln)
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// Parallel fast HEAD pre-probe (~350-450ms) on #EXT-X-MAP + seg#0 of each resolution variant,
    /// placing verified healthy variants (>256B) ahead of dead 67B stub variants.
    private func reorderMasterBySeg0Health(_ filteredMaster: String, refererOrigin: String) async -> String {
        guard filteredMaster.contains("#EXT-X-STREAM-INF:") else { return filteredMaster }
        let lines = filteredMaster.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0) }

        var headerLines: [String] = []
        var trailingLines: [String] = []
        var variants: [(origIndex: Int, block: [String], uri: String, seg0Bytes: Int64)] = []
        var seenVariant = false
        var i = 0
        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.uppercased().hasPrefix("#EXT-X-STREAM-INF:") {
                seenVariant = true
                var block: [String] = [lines[i]]
                i += 1
                var uri = ""
                while i < lines.count {
                    let t2 = lines[i].trimmingCharacters(in: .whitespaces)
                    block.append(lines[i])
                    i += 1
                    if !t2.isEmpty && !t2.hasPrefix("#") {
                        uri = t2
                        break
                    }
                }
                variants.append((variants.count, block, uri, -1))
            } else {
                if !seenVariant { headerLines.append(lines[i]) }
                else { trailingLines.append(lines[i]) }
                i += 1
            }
        }
        guard variants.count >= 2 else { return filteredMaster }

        let probeCount = min(variants.count, 6)
        await withTaskGroup(of: (Int, Int64).self) { group in
            for idx in 0..<probeCount {
                let uri = variants[idx].uri
                group.addTask {
                    guard !uri.isEmpty else { return (idx, -1) }
                    let sz = await self.probePlaylistMapOrSeg0Size(playlistUrl: uri, refererOrigin: refererOrigin)
                    return (idx, sz)
                }
            }
            for await (idx, sz) in group {
                variants[idx].seg0Bytes = sz
            }
        }

        func tier(_ bytes: Int64) -> Int {
            if bytes > Self.seg0HealthyMinBytes { return 0 } // confirmed healthy
            if bytes < 0 { return 1 } // unknown / timed out
            return 2 // confirmed <= 256B dead stub
        }

        let firstTier = tier(variants[0].seg0Bytes)
        let anyDiffer = variants.dropFirst().contains { tier($0.seg0Bytes) != firstTier }
        guard anyDiffer else { return filteredMaster }

        variants.sort { a, b in
            let ta = tier(a.seg0Bytes), tb = tier(b.seg0Bytes)
            if ta != tb { return ta < tb }
            return a.origIndex < b.origIndex
        }

        var out = headerLines
        for v in variants { out.append(contentsOf: v.block) }
        out.append(contentsOf: trailingLines)
        return out.joined(separator: "\n") + "\n"
    }

    public static func filterMasterM3u8(_ text: String, baseUrl: String) -> String {
        guard let base = URL(string: baseUrl) else { return text }
        let rawLines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespaces) }

        // Detect whether a Stereo AAC audio group ("aud") exists so we can strip Dolby EAC3/AC3 groups cleanly
        var hasStereoAudGroup = false
        for l in rawLines where isAudioMedia(l) {
            let low = l.lowercased()
            if low.contains("group-id=\"aud\"") || (!low.contains("ec-3") && !low.contains("ec3") && !low.contains("ac-3") && !low.contains("ac3")) {
                hasStereoAudGroup = true
                break
            }
        }

        var headerAndMedia: [String] = []
        var variants: [(inf: String, uri: String, isAvc: Bool, minDim: Int, bw: Int, isDolby: Bool)] = []
        var selectedVi = false

        var i = 0
        while i < rawLines.count {
            let trimmed = rawLines[i]
            if trimmed.isEmpty { i += 1; continue }

            if trimmed.uppercased().hasPrefix("#EXT-X-STREAM-INF:") {
                let infLine = resolveUriAttributes(in: trimmed, base: base)
                var uriLine = ""
                var j = i + 1
                while j < rawLines.count {
                    let cand = rawLines[j]
                    if cand.isEmpty { j += 1; continue }
                    if !cand.hasPrefix("#") {
                        uriLine = URL(string: cand, relativeTo: base)?.absoluteString ?? cand
                        i = j
                        break
                    }
                    j += 1
                }
                if !uriLine.isEmpty {
                    let lowInf = infLine.lowercased()
                    let isDolby = lowInf.contains("ec-3") || lowInf.contains("ac-3") || lowInf.contains("aud-ec3") || lowInf.contains("aud-ac3")
                    let isAvc = lowInf.contains("avc1")
                    var minDim = 0
                    let infNs = infLine as NSString
                    let infRange = NSRange(location: 0, length: infNs.length)
                    if let m = resAttrRe.firstMatch(in: infLine, range: infRange), m.numberOfRanges >= 3,
                       let w = Int(infNs.substring(with: m.range(at: 1))),
                       let h = Int(infNs.substring(with: m.range(at: 2))) {
                        minDim = min(w, h)
                    }
                    var bw = 0
                    if let m = bwAttrRe.firstMatch(in: infLine, range: infRange), m.numberOfRanges >= 2 {
                        bw = Int(infNs.substring(with: m.range(at: 1))) ?? 0
                    }
                    variants.append((infLine, uriLine, isAvc, minDim, bw, isDolby))
                }
                i += 1
                continue
            }

            if !trimmed.hasPrefix("#") {
                headerAndMedia.append(URL(string: trimmed, relativeTo: base)?.absoluteString ?? trimmed)
                i += 1
                continue
            }

            var updated = resolveUriAttributes(in: trimmed, base: base)
            if updated.uppercased().hasPrefix("#EXT-X-MEDIA:") {
                // Strip Dolby EAC3/AC3 audio groups when Stereo AAC group exists (avoids audio decode failures on older iOS)
                if isAudioMedia(updated) && hasStereoAudGroup {
                    let low = updated.lowercased()
                    if low.contains("aud-ec3") || low.contains("aud-ac3") || low.contains("eac3") || low.contains("ec-3") || low.contains("ac-3") {
                        i += 1
                        continue
                    }
                }
                updated = cleanBrandFromMediaName(updated)
            }
            if isSubtitleMedia(updated) {
                let isVi = isVietnameseSubtitle(updated)
                let makeDef = isVi && !selectedVi
                if makeDef { selectedVi = true }
                updated = setHlsBoolAttr(updated, key: "DEFAULT", value: makeDef ? "YES" : "NO")
                if makeDef {
                    updated = setHlsBoolAttr(updated, key: "AUTOSELECT", value: "YES")
                }
            }
            headerAndMedia.append(updated)
            i += 1
        }

        // Ensure at least one AUDIO rendition has DEFAULT=YES so AVPlayer outputs sound immediately
        var firstAudioIdx: Int? = nil
        var hasDefaultAudio = false
        for (idx, line) in headerAndMedia.enumerated() where isAudioMedia(line) {
            if firstAudioIdx == nil { firstAudioIdx = idx }
            if line.range(of: "DEFAULT=YES", options: .caseInsensitive) != nil {
                hasDefaultAudio = true
                break
            }
        }
        if let idx = firstAudioIdx, !hasDefaultAudio {
            headerAndMedia[idx] = setHlsBoolAttr(headerAndMedia[idx], key: "DEFAULT", value: "YES")
        }

        // Strip Dolby-only stream variants when Stereo AAC variants exist
        let nonDolby = variants.filter { !$0.isDolby }
        var finalVariants = nonDolby.isEmpty ? variants : nonDolby

        // Put 1080p/800p H.264 (avc1) FIRST so AVPlayer starts instantly without stalling on 50+ MB 4K segments,
        // while keeping 4K HEVC selectable in the Resolution picker!
        if finalVariants.count > 1 {
            finalVariants.sort { a, b in
                let aPref = (a.isAvc && a.minDim >= 700 && a.minDim <= 1200) ? 0 : (a.minDim <= 1200 ? 1 : 2)
                let bPref = (b.isAvc && b.minDim >= 700 && b.minDim <= 1200) ? 0 : (b.minDim <= 1200 ? 1 : 2)
                if aPref != bPref { return aPref < bPref }
                return a.bw < b.bw
            }
        }

        var output = headerAndMedia
        for v in finalVariants {
            output.append(v.inf)
            output.append(v.uri)
        }
        return output.joined(separator: "\n") + "\n"
    }

    public static func cleanBrandFromMediaName(_ line: String) -> String {
        let ns = line as NSString
        guard let m = nameAttrRe.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return line }
        let origName = ns.substring(with: m.range(at: 1))
        let isSub = isSubtitleMedia(line)

        var cleaned = brandFilm4kRe.stringByReplacingMatches(
            in: origName,
            range: NSRange(location: 0, length: (origName as NSString).length),
            withTemplate: ""
        )
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—|·/:•")))

        if isSub && isVietnameseSubtitle(line) {
            cleaned = "Phụ đề VN"
        } else if cleaned.isEmpty {
            cleaned = isSub ? "Phụ đề" : origName
        }

        guard let range = Range(m.range(at: 0), in: line) else { return line }
        var result = line
        result.replaceSubrange(range, with: "NAME=\"\(cleaned)\"")
        return result
    }

    private func fetchText(urlString: String, baseOrigin: String) async throws -> String {
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.setValue(Self.browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("\(baseOrigin)/", forHTTPHeaderField: "Referer")
        req.setValue(baseOrigin, forHTTPHeaderField: "Origin")
        req.timeoutInterval = 16
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8) else {
            throw URLError(.badServerResponse)
        }
        return text
    }

    // MARK: - Helpers

    private static func isSubtitleMedia(_ line: String) -> Bool {
        line.uppercased().hasPrefix("#EXT-X-MEDIA:") && line.uppercased().contains("TYPE=SUBTITLES")
    }

    private static func isAudioMedia(_ line: String) -> Bool {
        line.uppercased().hasPrefix("#EXT-X-MEDIA:") && line.uppercased().contains("TYPE=AUDIO")
    }

    private static func isVietnameseSubtitle(_ line: String) -> Bool {
        let lower = line.lowercased()
        return lower.contains("language=\"vi\"")
            || lower.contains("language=\"vie\"")
            || lower.contains("name=\"vi\"")
            || lower.contains("name=\"vie\"")
            || lower.contains("name=\"vi ")
            || lower.contains("vietnamese")
            || lower.contains("tiếng việt")
            || lower.contains("phụ đề vn")
    }

    private static func setHlsBoolAttr(_ line: String, key: String, value: String) -> String {
        let upper = key.uppercased()
        let re: NSRegularExpression?
        if upper == "DEFAULT" { re = defaultAttrRe }
        else if upper == "AUTOSELECT" { re = autoselectAttrRe }
        else { re = try? NSRegularExpression(pattern: #"\b"# + key + #"=(?:YES|NO)\b"#, options: .caseInsensitive) }
        if let re {
            let ns = line as NSString
            if re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) != nil {
                return re.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: ns.length), withTemplate: "\(key)=\(value)")
            }
        }
        return "\(line),\(key)=\(value)"
    }

    private static func resolveUriAttributes(in line: String, base: URL) -> String {
        let ns = line as NSString
        let matches = uriAttrRe.matches(in: line, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return line }
        var result = line
        for m in matches.reversed() {
            let rawUri = ns.substring(with: m.range(at: 1))
            if let resolved = URL(string: rawUri, relativeTo: base)?.absoluteString,
               let r = Range(m.range(at: 0), in: result) {
                result.replaceSubrange(r, with: "URI=\"\(resolved)\"")
            }
        }
        return result
    }

    private static func resolveHlsUrl(_ raw: String?, baseOrigin: String) -> String? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if s.hasPrefix("http://") || s.hasPrefix("https://") { return s }
        if s.hasPrefix("/") { return baseOrigin + s }
        return baseOrigin + "/" + s
    }

    public static func pickLocalizedString(_ val: Any?) -> String {
        guard let val else { return "" }
        if let s = val as? String {
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let n = val as? NSNumber {
            return n.stringValue
        }
        if let dict = val as? [String: Any] {
            for k in ["vi", "vn", "en", "default", "original"] {
                if let s = dict[k] as? String {
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { return t }
                }
            }
            for (_, v) in dict {
                if let s = v as? String {
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { return t }
                }
            }
        }
        return ""
    }

    private static func extractTitle(_ item: [String: Any], fallback: String) -> String {
        for k in ["title", "name", "originTitle", "original_title"] {
            let v = pickLocalizedString(item[k])
            if !v.isEmpty { return v }
        }
        return fallback
    }

    private static func extractPoster(_ item: [String: Any], baseOrigin: String) -> String {
        for k in ["poster", "posterUrl", "thumb", "thumbnail", "image", "backdrop"] {
            let s = pickLocalizedString(item[k])
            if !s.isEmpty {
                if s.hasPrefix("http://") || s.hasPrefix("https://") { return s }
                if s.hasPrefix("//") { return "https:" + s }
                if s.hasPrefix("/") { return baseOrigin + s }
                return baseOrigin + "/" + s
            }
        }
        return ""
    }

    private static func extractInt(_ val: Any?, default defVal: Int = 0) -> Int {
        if let i = val as? Int { return i }
        if let n = val as? NSNumber { return n.intValue }
        if let s = val as? String, let i = Int(s) { return i }
        return defVal
    }

    private static func isValidSlug(_ s: String) -> Bool {
        guard !s.isEmpty && s.count <= 240 else { return false }
        for sc in s.unicodeScalars {
            let v = sc.value
            let ok = (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 45 || v == 95
            if !ok { return false }
        }
        return true
    }

    private static func cleanAttr(_ s: String) -> String {
        s.replacingOccurrences(of: "\"", with: "'")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
