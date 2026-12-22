import Foundation

/// Shared subtitle/title sanitization, episode ordering, series picker grouping,
/// standardized resolution badges, and adaptive device buffer helpers (Android v1.0.15 parity).
public enum SubtitleSanitizer {
    // MARK: - Precompiled Regexes (compiled once, thread-safe in Foundation)

    private static let whitespaceRe = try! NSRegularExpression(pattern: #"\s+"#)
    private static let outerBracketRe = try! NSRegularExpression(pattern: #"^[\(\[\s]+|[\)\]\s]+$"#)
    private static let danglingSepRe = try! NSRegularExpression(pattern: #"^[\s·•|\-–—]+|[\s·•|\-–—]+$"#)
    private static let primarySplitRe = try! NSRegularExpression(pattern: #"\s*[·•|]+\s*"#)
    private static let dashSplitRe = try! NSRegularExpression(pattern: #"\s+[\-–—]+\s+"#)
    private static let bracketedSourceRe = try! NSRegularExpression(
        pattern: #"\s*[\(\[]\s*(?:r[aạ]p\s+phim\s+9(?:\s*[\-–—·•|]+\s*nguonc)?|nguonc|ngu[oồ]n\s+phim)\s*[\)\]]"#,
        options: [.caseInsensitive]
    )
    private static let hardcodedNguonPhimRe = try! NSRegularExpression(pattern: #"^nguon\s+phim(?:\s*#?\d+)?$"#)
    private static let hardcodedNguoncRe = try! NSRegularExpression(pattern: #"^nguonc(?:\s*#?\d+)?$"#)
    private static let hardcodedRap9Re = try! NSRegularExpression(
        pattern: #"^rap\s+phim\s+9(?:\s*(?:[\-–—·•|/(]+\s*)?nguonc\)?\s*)?$"#
    )

    private static let upstreamTitleDomainRe = try! NSRegularExpression(
        pattern: #"\s*[\-–—|·]\s*(?:https?://)?(?:www\.)?(?:nguonphim[a-z0-9.-]*|film4k\.[a-z0-9.-]+)\s*$"#,
        options: [.caseInsensitive]
    )
    private static let trailingLangBracketRe = try! NSRegularExpression(
        pattern: #"\s*[\[\(]([^\[\]\(\)]+)[\]\)]\s*$"#
    )
    private static let fallbackBracketRe = try! NSRegularExpression(pattern: #"\s*\[[^\]]*\]\s*"#)
    private static let fallbackYearRe = try! NSRegularExpression(pattern: #"\s*\((?:19|20)\d{2}\)\s*"#)
    private static let fallbackSeasonEpTailRe = try! NSRegularExpression(
        pattern: #"\s*(?:[\-–—/]\s*)?(?:phần|phan|season|mùa|mua|tập|tap|ep\.?|server|sv)\s*\d+.*$"#,
        options: [.caseInsensitive]
    )
    private static let fallbackQualityLangTailRe = try! NSRegularExpression(
        pattern: #"\s*(?:[\-–—/]\s*)?(?:vietsub|thuyết\s*minh|thuyet\s*minh|lồng\s*tiếng|long\s*tieng|4k|uhd|fhd|1080p|720p).*$"#,
        options: [.caseInsensitive]
    )

    private static let tmWordRe = try! NSRegularExpression(pattern: #"\btm\b"#)
    private static let ltWordRe = try! NSRegularExpression(pattern: #"\blt\b"#)
    private static let dubWordRe = try! NSRegularExpression(pattern: #"\bdub(?:bed)?\b"#)
    private static let genericServerRe = try! NSRegularExpression(
        pattern: #"^(?:server|sv|may chu|máy chủ)\s*#?\d+$"#,
        options: [.caseInsensitive]
    )

    // MARK: - Core String Utilities

    public static func foldAsciiLower(_ s: String?) -> String {
        guard let s, !s.isEmpty else { return "" }
        let folded = s
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "d")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let ns = folded as NSString
        let collapsed = whitespaceRe.stringByReplacingMatches(
            in: folded,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: " "
        )
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matchesFull(_ re: NSRegularExpression, _ text: String) -> Bool {
        let ns = text as NSString
        return re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }

    private static func replaceAll(_ re: NSRegularExpression, in text: String, with replacement: String) -> String {
        let ns = text as NSString
        return re.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: replacement
        )
    }

    private static func splitByRegex(_ re: NSRegularExpression, _ text: String) -> [String] {
        let ns = text as NSString
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [text] }
        var out: [String] = []
        var cursor = 0
        for m in matches {
            let range = m.range
            if range.location >= cursor {
                out.append(ns.substring(with: NSRange(location: cursor, length: range.location - cursor)))
            }
            cursor = range.location + range.length
        }
        if cursor <= ns.length {
            out.append(ns.substring(from: cursor))
        }
        return out
    }

    private static func isHardcodedSourceSegment(_ segment: String) -> Bool {
        let f = foldAsciiLower(segment)
        if f.isEmpty { return true }
        let unwrapped = replaceAll(outerBracketRe, in: f, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if unwrapped.isEmpty { return true }
        switch unwrapped {
        case "nguon phim", "nguonc", "rap phim 9", "rap phim 9 nguonc", "rap phim 9 (nguonc)", "rap phim 9 - nguonc":
            return true
        default:
            break
        }
        return matchesFull(hardcodedNguonPhimRe, unwrapped)
            || matchesFull(hardcodedNguoncRe, unwrapped)
            || matchesFull(hardcodedRap9Re, unwrapped)
    }

    private static func stripDanglingSeparators(_ s: String) -> String {
        replaceAll(danglingSepRe, in: s, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Strips hardcoded source labels ("Nguồn Phim", "Rạp phim 9 · NguonC", "Rạp phim 9 - NguonC",
    /// "Rạp phim 9 (NguonC)", "Rạp phim 9", "NguonC") and dangling separators without touching
    /// legitimate labels like "Vietsub #1", "Thuyết minh #1", "PHIM LẺ", "YanHH3D (4K)".
    public static func sanitizeCastSubtitle(_ raw: String?) -> String {
        guard let raw else { return "" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let primaryParts = splitByRegex(primarySplitRe, trimmed)
        var kept: [String] = []
        for rawPart in primaryParts {
            let part = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            if part.isEmpty || isHardcodedSourceSegment(part) {
                continue
            }
            var cleanedPart = part
            let dashParts = splitByRegex(dashSplitRe, part)
            if dashParts.count > 1 {
                var removedAny = false
                var keptDash: [String] = []
                for rawDash in dashParts {
                    let dp = rawDash.trimmingCharacters(in: .whitespacesAndNewlines)
                    if dp.isEmpty || isHardcodedSourceSegment(dp) {
                        removedAny = true
                        continue
                    }
                    keptDash.append(dp)
                }
                if removedAny {
                    cleanedPart = keptDash.joined(separator: " - ").trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            cleanedPart = replaceAll(bracketedSourceRe, in: cleanedPart, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            cleanedPart = stripDanglingSeparators(cleanedPart)
            if cleanedPart.isEmpty || isHardcodedSourceSegment(cleanedPart) {
                continue
            }
            kept.append(cleanedPart)
        }
        return stripDanglingSeparators(kept.joined(separator: " · "))
    }

    public static func detectServerPriority(_ rawServer: String) -> Int {
        let f = foldAsciiLower(rawServer)
        if f.isEmpty { return 3 }
        if f.contains("thuyet minh") || matchesFull(tmWordRe, f) { return 0 }
        if f.contains("long tieng") || matchesFull(ltWordRe, f) || matchesFull(dubWordRe, f) { return 1 }
        if f.contains("vietsub") || f.contains("viet sub") || f.contains("phu de") { return 2 }
        return 3
    }

    public static func baseServerLabel(_ rawServer: String, priority: Int) -> String {
        if priority == 0 { return "Thuyết minh" }
        if priority == 1 { return "Lồng tiếng" }
        if priority == 2 { return "Vietsub" }
        let clean = sanitizeCastSubtitle(rawServer)
        return clean.isEmpty ? "" : clean
    }

    public static func isGenericServerName(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let folded = foldAsciiLower(trimmed)
        if folded == "3d embed" || folded == "nguonc" || folded == "nguon phim" { return true }
        return matchesFull(genericServerRe, trimmed)
    }

    /// Strips upstream domains (`- nguonphim1.site`, `- film4k.*`), trailing `[Vietsub]`/`(Thuyết minh)`,
    /// and trailing ` · Chọn tập` from movie titles.
    public static func cleanMovieTitle(_ rawTitle: String?) -> String {
        guard let rawTitle else { return "Chọn tập" }
        var t = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = t as NSString
        if let m = trailingLangBracketRe.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)),
           m.numberOfRanges >= 2 {
            let inside = ns.substring(with: m.range(at: 1))
            if detectServerPriority(inside) <= 2 || isHardcodedSourceSegment(inside) {
                t = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        t = replaceAll(upstreamTitleDomainRe, in: t, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasSuffix(" · Chọn tập") {
            t = String(t.dropLast(" · Chọn tập".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return t.isEmpty ? "Chọn tập" : t
    }

    /// Extracts a clean search keyword for the "Chuyển sang bản ở Rạp 1–6" fallback flow.
    public static func extractFallbackSearchQuery(_ rawTitle: String) -> String {
        var s = cleanMovieTitle(rawTitle)
        if s.isEmpty || s == "Chọn tập" { s = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let sep = s.range(of: " · "), sep.lowerBound > s.startIndex {
            s = String(s[..<sep.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let pipe = s.range(of: " | "), pipe.lowerBound > s.startIndex {
            s = String(s[..<pipe.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        s = replaceAll(fallbackBracketRe, in: s, with: " ")
        s = replaceAll(fallbackYearRe, in: s, with: " ")
        s = replaceAll(fallbackSeasonEpTailRe, in: s, with: "")
        s = replaceAll(fallbackQualityLangTailRe, in: s, with: "")
        s = replaceAll(whitespaceRe, in: s, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count > 96 {
            s = String(s.prefix(96)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s.isEmpty ? rawTitle.trimmingCharacters(in: .whitespacesAndNewlines) : s
    }

    // MARK: - Standardized Resolution Badges (fixes "HD 4K" / "HD 480p")

    /// Handles cinema widescreen resolutions cleanly (1920x816 -> "FHD 1080p", 3840x1632 -> "UHD 4K").
    public static func formatResolutionBadge(width: Int, height: Int) -> String {
        guard width > 0 || height > 0 else { return "" }
        let maxDim = max(width, height)
        let minDim = (width > 0 && height > 0) ? min(width, height) : maxDim
        if minDim >= 2000 || maxDim >= 3600 { return "UHD 4K" }
        if minDim >= 1350 || maxDim >= 2400 { return "QHD 2K" }
        if minDim >= 1000 || maxDim >= 1800 { return "FHD 1080p" }
        if minDim >= 700 || maxDim >= 1200 { return "HD 720p" }
        if minDim >= 520 || maxDim >= 940 { return minDim >= 560 ? "SD 576p" : "SD 540p" }
        if minDim >= 440 || maxDim >= 800 { return "SD 480p" }
        if minDim >= 320 || maxDim >= 600 { return "SD 360p" }
        if minDim >= 220 || maxDim >= 400 { return "SD 240p" }
        return "SD \(minDim)p"
    }

    public static func formatResolutionBadge(minDim: Int) -> String {
        guard minDim > 0 else { return "" }
        return formatResolutionBadge(width: 0, height: minDim)
    }

    public static func formatResolutionBadge(fromLabel raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lo = trimmed.lowercased()
        if lo == "auto" || lo == "default" || lo.contains("tự động") { return "Auto" }
        if lo.contains("4k") || lo.contains("2160") || lo.contains("uhd") || lo == "highres" { return "UHD 4K" }
        if lo.contains("2k") || lo.contains("1440") || lo.contains("qhd") { return "QHD 2K" }
        if lo.contains("1080") || lo.contains("fhd") { return "FHD 1080p" }
        if lo.contains("720") { return "HD 720p" }
        if lo.contains("576") { return "SD 576p" }
        if lo.contains("540") { return "SD 540p" }
        if lo.contains("480") { return "SD 480p" }
        if lo.contains("360") { return "SD 360p" }
        if lo.contains("240") { return "SD 240p" }
        if lo.contains("144") { return "SD 144p" }
        if lo == "hd" { return "HD" }
        return trimmed
    }

    public static func formatQualityOptionLabels(width: Int, height: Int, bandwidth: Int, index: Int) -> (label: String, shortLabel: String) {
        let badge = formatResolutionBadge(width: width, height: height)
        if !badge.isEmpty {
            return (badge, badge)
        }
        if bandwidth > 0 {
            let kbps = max(1, bandwidth / 1000)
            return ("\(kbps) kbps", "\(kbps)k")
        }
        return ("Chất lượng #\(index + 1)", "Q\(index + 1)")
    }

    public static func formatClock(seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    // MARK: - Adaptive Low-RAM Buffer Cap & Bounded Channel Window

    public static func isLowRamDevice() -> Bool {
        ProcessInfo.processInfo.physicalMemory <= 3_221_225_472 // <= 3 GB
    }

    public static func adaptiveForwardBufferDuration() -> TimeInterval {
        let mem = ProcessInfo.processInfo.physicalMemory
        if mem <= 3_221_225_472 { return 12.0 }
        if mem >= 4_000_000_000 { return 24.0 }
        return 16.0
    }

    /// Returns a centered window of at most `maxCount` channels around `currentId` (default 160).
    public static func centeredChannelWindow(_ channels: [ChannelItem], currentId: String, maxCount: Int = 160) -> [ChannelItem] {
        guard channels.count > maxCount, maxCount > 0 else { return channels }
        let curIdx = channels.firstIndex(where: { $0.id == currentId }) ?? 0
        let half = maxCount / 2
        var start = max(0, curIdx - half)
        var end = start + maxCount
        if end > channels.count {
            end = channels.count
            start = max(0, end - maxCount)
        }
        return Array(channels[start..<end])
    }
}

// MARK: - Episode Ordering & Cinema-8-Parity Series Picker Model

public struct SeriesEpisodeEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let displayLabel: String
    public let originalIndex: Int
    public let season: Int
    public let episodeNum: Double
    public let numericEp: Bool
    public let url: String

    public init(
        displayLabel: String,
        originalIndex: Int,
        season: Int,
        episodeNum: Double,
        numericEp: Bool,
        url: String
    ) {
        self.id = "\(originalIndex)-\(url.hashValue)"
        self.displayLabel = displayLabel
        self.originalIndex = originalIndex
        self.season = season
        self.episodeNum = episodeNum
        self.numericEp = numericEp
        self.url = url
    }
}

public struct SeriesServerGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let rawKey: String
    public let displayName: String
    public let priority: Int
    public let firstOriginalIndex: Int
    public let episodes: [SeriesEpisodeEntry]

    public var latestNumberedEpisode: SeriesEpisodeEntry? {
        episodes.last(where: { $0.numericEp }) ?? episodes.last
    }

    public init(
        rawKey: String,
        displayName: String,
        priority: Int,
        firstOriginalIndex: Int,
        episodes: [SeriesEpisodeEntry]
    ) {
        self.id = "\(priority)-\(firstOriginalIndex)-\(rawKey)"
        self.rawKey = rawKey
        self.displayName = displayName
        self.priority = priority
        self.firstOriginalIndex = firstOriginalIndex
        self.episodes = episodes
    }
}

public struct SeriesPickerModel: Sendable {
    public let cleanTitle: String
    public let servers: [SeriesServerGroup]
    public let defaultServerIndex: Int
    public let savedRawIndex: Int
    public let resumeEpisodeLabel: String
    public let keepSeason: Bool

    public static let jumpLatestThreshold = 24

    public static func formatPickerSubtitle(episodeCount: Int, activeServerName: String, totalServers: Int) -> String {
        let base = "\(max(0, episodeCount)) tập · Chọn tập để xem"
        if totalServers > 1 {
            let cleanSv = SubtitleSanitizer.sanitizeCastSubtitle(activeServerName)
            if !cleanSv.isEmpty {
                return "\(cleanSv) · \(base)"
            }
        }
        return base
    }

    public static func build(rawMovieTitle: String, episodes: [EpisodeItem], savedRawIndex: Int = -1) -> SeriesPickerModel {
        let title = SubtitleSanitizer.cleanMovieTitle(rawMovieTitle)
        guard !episodes.isEmpty else {
            return SeriesPickerModel(
                cleanTitle: title,
                servers: [],
                defaultServerIndex: 0,
                savedRawIndex: -1,
                resumeEpisodeLabel: "",
                keepSeason: false
            )
        }

        let keepSeason = EpisodeOrder.detectKeepSeason(episodes)
        let safeSaved = (savedRawIndex >= 0 && savedRawIndex < episodes.count) ? savedRawIndex : -1

        var serverOrder: [String] = []
        var byServer: [String: [SeriesEpisodeEntry]] = [:]
        var firstIdxByServer: [String: Int] = [:]

        for (i, ep) in episodes.enumerated() {
            let split = EpisodeOrder.splitEpisodeAndServer(ep.name)
            let rawSrv: String
            if !split.server.isEmpty {
                rawSrv = split.server
            } else if !SubtitleSanitizer.isGenericServerName(ep.server) {
                rawSrv = ep.server
            } else if let parenSrv = EpisodeOrder.extractTrailingServerTag(ep.name) {
                rawSrv = parenSrv
            } else {
                rawSrv = ep.server
            }

            let key = SubtitleSanitizer.isGenericServerName(rawSrv)
                ? ""
                : SubtitleSanitizer.sanitizeCastSubtitle(rawSrv)

            if byServer[key] == nil {
                serverOrder.append(key)
                byServer[key] = []
                firstIdxByServer[key] = i
            }
            let parsed = EpisodeOrder.parseEntry(
                rawLabel: ep.name,
                url: ep.url,
                originalIndex: i,
                keepSeason: keepSeason
            )
            byServer[key, default: []].append(parsed)
        }

        var baseCounts: [String: Int] = [:]
        var baseLabels: [String: String] = [:]
        var priorities: [String: Int] = [:]
        for k in serverOrder {
            let p = SubtitleSanitizer.detectServerPriority(k)
            let base = SubtitleSanitizer.baseServerLabel(k, priority: p)
            priorities[k] = p
            baseLabels[k] = base
            baseCounts[base, default: 0] += 1
        }

        let sortedKeys = serverOrder.sorted { a, b in
            let pa = priorities[a] ?? 3
            let pb = priorities[b] ?? 3
            if pa != pb { return pa < pb }
            return (firstIdxByServer[a] ?? 0) < (firstIdxByServer[b] ?? 0)
        }

        var baseSeen: [String: Int] = [:]
        var groups: [SeriesServerGroup] = []
        var defaultServerIdx = 0
        var resumeLabel = ""

        for (si, k) in sortedKeys.enumerated() {
            let p = priorities[k] ?? 3
            let base = baseLabels[k] ?? ""
            let displayName: String
            if base.isEmpty {
                displayName = sortedKeys.count > 1 ? "Máy chủ #\(si + 1)" : ""
            } else if (baseCounts[base] ?? 0) > 1 {
                let seq = (baseSeen[base] ?? 0) + 1
                baseSeen[base] = seq
                displayName = "\(base) #\(seq)"
            } else {
                displayName = base
            }

            let rawSortedEps = (byServer[k] ?? []).sorted(by: EpisodeOrder.entrySort)
            var seenEpKeys = Set<String>()
            var sortedEps: [SeriesEpisodeEntry] = []
            for ep in rawSortedEps {
                let dedupeKey = ep.numericEp
                    ? "n:\(ep.season):\(ep.episodeNum)"
                    : "x:\(ep.displayLabel.lowercased()):\(ep.url)"
                if ep.originalIndex == safeSaved {
                    if let existingIdx = sortedEps.firstIndex(where: { $0.numericEp == ep.numericEp && $0.season == ep.season && $0.episodeNum == ep.episodeNum }) {
                        sortedEps[existingIdx] = ep
                        continue
                    }
                }
                if seenEpKeys.insert(dedupeKey).inserted {
                    sortedEps.append(ep)
                }
            }
            if safeSaved >= 0, let found = sortedEps.first(where: { $0.originalIndex == safeSaved }) {
                defaultServerIdx = si
                resumeLabel = found.displayLabel
            }
            groups.append(
                SeriesServerGroup(
                    rawKey: k,
                    displayName: displayName,
                    priority: p,
                    firstOriginalIndex: firstIdxByServer[k] ?? 0,
                    episodes: sortedEps
                )
            )
        }

        return SeriesPickerModel(
            cleanTitle: title,
            servers: groups,
            defaultServerIndex: defaultServerIdx,
            savedRawIndex: safeSaved,
            resumeEpisodeLabel: resumeLabel,
            keepSeason: keepSeason
        )
    }
}

public enum EpisodeOrder {
    private static let seasonPrefixRe = try! NSRegularExpression(
        pattern: #"^\s*(?:Phần|Phan|P)\s*(\d+)\s*[·:–—\-]?\s*"#,
        options: [.caseInsensitive]
    )
    private static let tapPrefixRe = try! NSRegularExpression(
        pattern: #"^(?:Tập\s*[:.\-]?\s*|Tap\s*[:.\-]?\s*)+"#,
        options: [.caseInsensitive]
    )
    private static let leadingNumRe = try! NSRegularExpression(pattern: #"^0*(\d+(?:\.\d+)?)"#)
    private static let pureIntRe = try! NSRegularExpression(pattern: #"^\d+$"#)
    private static let pureFloatRe = try! NSRegularExpression(pattern: #"^\d+\.\d+$"#)
    private static let leadingZerosIntRe = try! NSRegularExpression(pattern: #"^0+(?!$)"#)
    private static let leadingZerosNumRe = try! NSRegularExpression(pattern: #"^0+(?=\d)"#)
    private static let trailingParenRe = try! NSRegularExpression(pattern: #"\s*[\(\[]([^\(\)\[\]]+)[\)\]]\s*$"#)
    private static let qualityTagRe = try! NSRegularExpression(
        pattern: #"\s*[\[\(]\s*(?:4k|2k|uhd|fhd|hd|sd|1080p|720p|480p|full|raw|end|hoàn\s*tất)\s*[\]\)]"#,
        options: [.caseInsensitive]
    )
    private static let extraKeywordRe = try! NSRegularExpression(
        pattern: #"(?:^|\b)(?:trailer|teaser|pv|ova|oad|special|extra|bonus|ngoại\s*truyện|tập\s*đặc\s*biệt|đặc\s*biệt)(?:\b|$)"#,
        options: [.caseInsensitive]
    )
    private static let numTokenRe = try! NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)"#)

    public static func entrySort(_ a: SeriesEpisodeEntry, _ b: SeriesEpisodeEntry) -> Bool {
        if a.numericEp != b.numericEp { return a.numericEp }
        if a.season != b.season { return a.season < b.season }
        if a.numericEp && a.episodeNum != b.episodeNum { return a.episodeNum < b.episodeNum }
        return a.originalIndex < b.originalIndex
    }

    public static func sort(_ episodes: [EpisodeItem]) -> [EpisodeItem] {
        guard episodes.count > 1 else { return episodes }
        let keepSeason = detectKeepSeason(episodes)
        let indexed = episodes.enumerated().map { (idx, ep) -> (ep: EpisodeItem, entry: SeriesEpisodeEntry) in
            (ep, parseEntry(rawLabel: ep.name, url: ep.url, originalIndex: idx, keepSeason: keepSeason))
        }
        return indexed.sorted { lhs, rhs in
            if lhs.entry.season != rhs.entry.season { return lhs.entry.season < rhs.entry.season }
            if lhs.entry.numericEp != rhs.entry.numericEp { return lhs.entry.numericEp }
            if lhs.entry.numericEp && lhs.entry.episodeNum != rhs.entry.episodeNum {
                return lhs.entry.episodeNum < rhs.entry.episodeNum
            }
            let pa = SubtitleSanitizer.detectServerPriority(lhs.ep.server)
            let pb = SubtitleSanitizer.detectServerPriority(rhs.ep.server)
            if pa != pb { return pa < pb }
            return lhs.entry.originalIndex < rhs.entry.originalIndex
        }.map(\.ep)
    }

    static func looksLikeEpisodeToken(_ part: String) -> Bool {
        let lo = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lo.hasPrefix("tập") || lo.hasPrefix("tap ") || lo.hasPrefix("ep ")
            || lo.hasPrefix("ep.") || lo.hasPrefix("episode") || lo == "full" {
            return true
        }
        let ns = lo as NSString
        return pureIntRe.firstMatch(in: lo, range: NSRange(location: 0, length: ns.length)) != nil
            || pureFloatRe.firstMatch(in: lo, range: NSRange(location: 0, length: ns.length)) != nil
    }

    static func splitEpisodeAndServer(_ raw: String) -> (ep: String, server: String) {
        let parts = raw.components(separatedBy: " · ")
        if parts.count <= 1 {
            return (raw.trimmingCharacters(in: .whitespacesAndNewlines), "")
        }
        let p0 = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let p1 = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        let p0Ns = p0 as NSString
        let p0IsSeason = seasonPrefixRe.firstMatch(in: p0, range: NSRange(location: 0, length: p0Ns.length))?.range.length == p0Ns.length
        let twoPartSeasonEp = p0IsSeason && looksLikeEpisodeToken(p1)
        if parts.count == 2 && twoPartSeasonEp {
            return ("\(p0) · \(p1)", "")
        }
        let srvStart = (parts.count >= 3 && (twoPartSeasonEp || looksLikeEpisodeToken(p1))) ? 2 : 1
        let ep = srvStart == 2 ? "\(p0) · \(p1)" : p0
        let srvParts = parts.dropFirst(srvStart).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return (ep, srvParts.joined(separator: " · "))
    }

    static func extractTrailingServerTag(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = trimmed as NSString
        guard let m = trailingParenRe.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        let inside = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        if SubtitleSanitizer.detectServerPriority(inside) <= 2 {
            return inside
        }
        return nil
    }

    static func detectKeepSeason(_ episodes: [EpisodeItem]) -> Bool {
        var seasons = Set<Int>()
        for ep in episodes {
            let epPart = splitEpisodeAndServer(ep.name).ep
            let ns = epPart as NSString
            if let m = seasonPrefixRe.firstMatch(in: epPart, range: NSRange(location: 0, length: ns.length)),
               m.numberOfRanges >= 2,
               let s = Int(ns.substring(with: m.range(at: 1))) {
                seasons.insert(s)
                if s > 1 { return true }
            }
        }
        return seasons.count > 1
    }

    static func parseEntry(rawLabel: String, url: String, originalIndex: Int, keepSeason: Bool) -> SeriesEpisodeEntry {
        var epPart = splitEpisodeAndServer(rawLabel).ep

        // Strip quality tags such as [4K], [1080p], [HD] before parsing episode numbers
        epPart = qualityTagRe.stringByReplacingMatches(
            in: epPart,
            range: NSRange(location: 0, length: (epPart as NSString).length),
            withTemplate: ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip trailing redundant server/language parentheses such as "(Vietsub)", "(Thuyết minh)", "(Server 1)"
        let epNs0 = epPart as NSString
        if let pm = trailingParenRe.firstMatch(in: epPart, range: NSRange(location: 0, length: epNs0.length)),
           pm.numberOfRanges >= 2 {
            let inside = epNs0.substring(with: pm.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if SubtitleSanitizer.detectServerPriority(inside) <= 2 || SubtitleSanitizer.isGenericServerName(inside) {
                epPart = epNs0.substring(to: pm.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Extras (Trailer / OVA / Special / Tập đặc biệt) always sort after numbered episodes
        let epPartNsForExtra = epPart as NSString
        if extraKeywordRe.firstMatch(in: epPart, range: NSRange(location: 0, length: epPartNsForExtra.length)) != nil {
            let cleanExtra = SubtitleSanitizer.sanitizeCastSubtitle(epPart)
            return SeriesEpisodeEntry(
                displayLabel: cleanExtra.isEmpty ? epPart : cleanExtra,
                originalIndex: originalIndex,
                season: 999,
                episodeNum: Double.greatestFiniteMagnitude,
                numericEp: false,
                url: url
            )
        }

        var season = 1
        var seasonPrefix = ""
        let ns1 = epPart as NSString
        if let sm = seasonPrefixRe.firstMatch(in: epPart, range: NSRange(location: 0, length: ns1.length)),
           sm.numberOfRanges >= 2 {
            if let s = Int(ns1.substring(with: sm.range(at: 1))) {
                season = max(1, s)
            }
            if keepSeason {
                seasonPrefix = "Phần \(season) · "
            }
            epPart = ns1.substring(from: sm.range.location + sm.range.length).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let ns2 = epPart as NSString
        let tapMatch = tapPrefixRe.firstMatch(in: epPart, range: NSRange(location: 0, length: ns2.length))
        let hadTapPrefix = (tapMatch != nil)
        var core: String
        if let tm = tapMatch {
            core = ns2.substring(from: tm.range.location + tm.range.length).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            core = epPart
        }
        core = SubtitleSanitizer.sanitizeCastSubtitle(core)
        if core.isEmpty {
            core = SubtitleSanitizer.sanitizeCastSubtitle(epPart)
        }

        var numeric = false
        var epNum = Double.greatestFiniteMagnitude
        let display: String
        let coreNs = core as NSString

        if core.isEmpty {
            display = "\(seasonPrefix)Tập \(originalIndex + 1)"
            numeric = true
            epNum = Double(originalIndex + 1)
        } else if pureIntRe.firstMatch(in: core, range: NSRange(location: 0, length: coreNs.length)) != nil {
            let stripped = leadingZerosIntRe.stringByReplacingMatches(in: core, range: NSRange(location: 0, length: coreNs.length), withTemplate: "")
            display = "\(seasonPrefix)Tập \(stripped)"
            numeric = true
            epNum = Double(stripped) ?? Double(originalIndex + 1)
        } else if pureFloatRe.firstMatch(in: core, range: NSRange(location: 0, length: coreNs.length)) != nil {
            let stripped = leadingZerosNumRe.stringByReplacingMatches(in: core, range: NSRange(location: 0, length: coreNs.length), withTemplate: "")
            display = "\(seasonPrefix)Tập \(stripped)"
            numeric = true
            epNum = Double(stripped) ?? Double(originalIndex + 1)
        } else if core.caseInsensitiveCompare("full") == .orderedSame {
            display = "\(seasonPrefix)Full"
            numeric = true
            epNum = 1.0
        } else if let nm = leadingNumRe.firstMatch(in: core, range: NSRange(location: 0, length: coreNs.length)), nm.numberOfRanges >= 2 {
            numeric = true
            epNum = Double(coreNs.substring(with: nm.range(at: 1))) ?? Double(originalIndex + 1)
            let normalizedCore = leadingZerosNumRe.stringByReplacingMatches(in: core, range: NSRange(location: 0, length: coreNs.length), withTemplate: "")
            display = "\(seasonPrefix)Tập \(normalizedCore)"
        } else if hadTapPrefix {
            if let fm = numTokenRe.firstMatch(in: core, range: NSRange(location: 0, length: coreNs.length)), fm.numberOfRanges >= 2 {
                numeric = true
                epNum = Double(coreNs.substring(with: fm.range(at: 1))) ?? Double.greatestFiniteMagnitude
            }
            display = "\(seasonPrefix)Tập \(core)"
        } else {
            display = "\(seasonPrefix)\(core)"
        }

        return SeriesEpisodeEntry(
            displayLabel: display,
            originalIndex: originalIndex,
            season: season,
            episodeNum: epNum,
            numericEp: numeric,
            url: url
        )
    }
}
