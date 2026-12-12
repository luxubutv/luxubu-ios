import Foundation

/// Direct client-side resolver for Rap Phim 7 (film4k) running from the user's iOS IP.
/// Faithful Swift port of Android Film4kDirect.java / Windows Film4kResolver.cs.
/// Keeps HEVC 4K renditions enabled because iOS 15+ devices decode HEVC in hardware via VideoToolbox.
public actor Film4kResolver {
    public static let shared = Film4kResolver()

    public static let browserUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

    private let pagesPerGroup = 4
    private let maxItemsPerGroup = 96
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

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 28
        cfg.httpMaximumConnectionsPerHost = 6
        self.session = URLSession(configuration: cfg)
    }

    public static func normalizeOrigin(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if s.hasPrefix("https://") || s.hasPrefix("http://") { return s }
        return "https://film4k.pl"
    }

    public func buildFullPlaylistM3u(
        origin: String,
        customGroupNames: [String: String],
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
        let sig = labels.joined(separator: "|")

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
                group.addTask {
                    let chunk = (try? await self.fetchGroupM3u(baseOrigin: baseOrigin, label: label, apiPath: apiPath, backendHost: host)) ?? ""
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

    private func fetchGroupM3u(baseOrigin: String, label: String, apiPath: String, backendHost: String) async throws -> String {
        let sep = apiPath.contains("?") ? "&page=" : "?page="
        var bodies = Array<String?>(repeating: nil, count: pagesPerGroup)

        await withTaskGroup(of: (Int, String?).self) { group in
            for p in 0..<pagesPerGroup {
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
        for p in 0..<pagesPerGroup {
            guard let body = bodies[p],
                  let data = body.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = obj["list"] as? [[String: Any]], !list.isEmpty else {
                break
            }
            var added = 0
            for item in list where seen.count < maxItemsPerGroup {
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
            if added == 0 || !hasMore || seen.count >= maxItemsPerGroup { break }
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
        return (filtered, finalUrl)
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
                    if let resRange = infLine.range(of: #"RESOLUTION=(\d+)x(\d+)"#, options: [.regularExpression, .caseInsensitive]) {
                        let digits = String(infLine[resRange]).replacingOccurrences(of: "RESOLUTION=", with: "", options: .caseInsensitive)
                        let parts = digits.split(separator: "x")
                        if parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) {
                            minDim = min(w, h)
                        }
                    }
                    var bw = 0
                    if let bwRange = infLine.range(of: #"(?:^|,)BANDWIDTH=(\d+)"#, options: [.regularExpression, .caseInsensitive]) {
                        let bwStr = String(infLine[bwRange]).replacingOccurrences(of: ",", with: "")
                            .replacingOccurrences(of: "BANDWIDTH=", with: "", options: .caseInsensitive)
                        bw = Int(bwStr) ?? 0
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
        let pattern = #"NAME="([^"]*)""#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return line }
        let ns = line as NSString
        guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return line }
        let origName = ns.substring(with: m.range(at: 1))
        let isSub = isSubtitleMedia(line)

        var cleaned = origName
        if let brandRe = try? NSRegularExpression(pattern: #"(?:\s*[-–—|·/:•]\s*|\s*[\[\(]\s*)?(?:https?://)?(?:www\.)?film4k\.[a-z0-9.-]+(?:\s*[\]\)])?"#, options: .caseInsensitive) {
            cleaned = brandRe.stringByReplacingMatches(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length), withTemplate: "")
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—|·/:•")))

        if isSub && isVietnameseSubtitle(line) {
            cleaned = "Phụ đề VN"
        } else if cleaned.isEmpty {
            cleaned = isSub ? "Phụ đề" : origName
        }

        let range = Range(m.range(at: 0), in: line)!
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
        let pattern = #"\b"# + key + #"=(?:YES|NO)\b"#
        if let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
            let ns = line as NSString
            if re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) != nil {
                return re.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: ns.length), withTemplate: "\(key)=\(value)")
            }
        }
        return "\(line),\(key)=\(value)"
    }

    private static func resolveUriAttributes(in line: String, base: URL) -> String {
        let pattern = #"URI="([^"]+)""#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return line }
        let ns = line as NSString
        let matches = re.matches(in: line, range: NSRange(location: 0, length: ns.length))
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
