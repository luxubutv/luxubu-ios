import Foundation
import SwiftUI
import AVFoundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Android-Parity Subtitle Customization Model (Persisted in UserDefaults)

public struct SubtitleColorOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let hex: String

    public init(label: String, hex: String) {
        self.id = hex
        self.label = label
        self.hex = hex
    }
}

public struct SubtitleIntOption: Identifiable, Hashable, Sendable {
    public let id: Int
    public let label: String
    public let value: Int

    public init(label: String, value: Int) {
        self.id = value
        self.label = label
        self.value = value
    }
}

public struct SubtitleStyleConfig: Codable, Equatable, Sendable {
    public var fontScalePct: Int        // 60...200 (default 100 -> 19sp)
    public var bottomOffsetPct: Int     // 0...40 (default 0%)
    public var textColorHex: String     // default #FFFFFF
    public var bgOpacityPct: Int        // 0, 35, 65, 90 (default 0 -> Viền bóng)
    public var edgeType: Int            // 0=Không, 1=Viền, 2=Đổ bóng, 3=Nổi, 4=Chìm
    public var edgeColorHex: String     // default #000000
    public var delayMs: Int             // -30000...30000, step 500ms

    public static let defaults = SubtitleStyleConfig(
        fontScalePct: 100,
        bottomOffsetPct: 0,
        textColorHex: "#FFFFFF",
        bgOpacityPct: 0,
        edgeType: 1,
        edgeColorHex: "#000000",
        delayMs: 0
    )

    public static let textColorPresets: [SubtitleColorOption] = [
        SubtitleColorOption(label: "Trắng", hex: "#FFFFFF"),
        SubtitleColorOption(label: "Vàng", hex: "#FFE04B"),
        SubtitleColorOption(label: "Xanh băng", hex: "#5CE1E6"),
        SubtitleColorOption(label: "Xanh ngọc", hex: "#4ADE80"),
        SubtitleColorOption(label: "Hồng", hex: "#FF85C0"),
        SubtitleColorOption(label: "Đỏ", hex: "#FF6B6B")
    ]

    public static let bgOpacityPresets: [SubtitleIntOption] = [
        SubtitleIntOption(label: "Viền bóng", value: 0),
        SubtitleIntOption(label: "Mờ 35%", value: 35),
        SubtitleIntOption(label: "Mờ 65%", value: 65),
        SubtitleIntOption(label: "Đen 90%", value: 90)
    ]

    public static let edgeTypePresets: [SubtitleIntOption] = [
        SubtitleIntOption(label: "Không", value: 0),
        SubtitleIntOption(label: "Viền", value: 1),
        SubtitleIntOption(label: "Đổ bóng", value: 2),
        SubtitleIntOption(label: "Nổi", value: 3),
        SubtitleIntOption(label: "Chìm", value: 4)
    ]

    public static let edgeColorPresets: [SubtitleColorOption] = [
        SubtitleColorOption(label: "Đen", hex: "#000000"),
        SubtitleColorOption(label: "Xanh", hex: "#0B1C38"),
        SubtitleColorOption(label: "Xám", hex: "#4B5563"),
        SubtitleColorOption(label: "Trắng", hex: "#FFFFFF"),
        SubtitleColorOption(label: "Vàng", hex: "#FACC15")
    ]

    public var fontSpReadout: String {
        let sp = Int((19.0 * Double(fontScalePct) / 100.0).rounded())
        return "\(sp)sp (\(fontScalePct)%)"
    }

    public var bottomOffsetReadout: String {
        "\(bottomOffsetPct)%"
    }

    public var delayReadout: String {
        let sec = Double(delayMs) / 1000.0
        if abs(sec) < 0.01 { return "0.0s" }
        return String(format: "%+.1fs", sec)
    }

    public func normalized() -> SubtitleStyleConfig {
        var copy = self
        copy.fontScalePct = max(60, min(200, fontScalePct))
        copy.bottomOffsetPct = max(0, min(40, bottomOffsetPct))
        copy.bgOpacityPct = [0, 35, 65, 90].contains(bgOpacityPct) ? bgOpacityPct : 0
        copy.edgeType = max(0, min(4, edgeType))
        copy.delayMs = max(-30_000, min(30_000, (delayMs / 500) * 500))
        if !Self.textColorPresets.contains(where: { $0.hex.caseInsensitiveCompare(copy.textColorHex) == .orderedSame }) {
            copy.textColorHex = "#FFFFFF"
        }
        if !Self.edgeColorPresets.contains(where: { $0.hex.caseInsensitiveCompare(copy.edgeColorHex) == .orderedSame }) {
            copy.edgeColorHex = "#000000"
        }
        return copy
    }

    private static let storageKey = "lxb_apple_sub_style_v1"

    public static func loadPersisted() -> SubtitleStyleConfig {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(SubtitleStyleConfig.self, from: data) else {
            return .defaults
        }
        return decoded.normalized()
    }

    public func savePersisted() {
        let clean = normalized()
        if let data = try? JSONEncoder().encode(clean) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    public static func color(fromHex hex: String) -> Color {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let val = UInt32(s, radix: 16) else { return .white }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}

@MainActor
public final class SubtitleStyleStore: ObservableObject {
    public static let shared = SubtitleStyleStore()

    @Published public var style: SubtitleStyleConfig {
        didSet {
            let clean = style.normalized()
            if clean != style {
                style = clean
                return
            }
            clean.savePersisted()
        }
    }

    private init() {
        self.style = SubtitleStyleConfig.loadPersisted()
    }

    public func resetToDefaults() {
        style = .defaults
    }

    public func adjustDelay(deltaMs: Int) {
        var next = style
        next.delayMs = max(-30_000, min(30_000, next.delayMs + deltaMs))
        style = next
    }
}

// MARK: - External HLS Subtitle Track & WebVTT/SRT Parser (Zero-Drift Cinema 3 & Cinema 7)

public struct ExternalSubtitleTrack: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let language: String
    public let url: String
    public let referer: String
    public let origin: String
    public let userAgent: String
    public let isVietnamese: Bool
    public let isEnglish: Bool
    public let isDefault: Bool
    public let isOff: Bool

    public static let off = ExternalSubtitleTrack(
        id: "off",
        label: "Tắt phụ đề",
        language: "",
        url: "",
        referer: "",
        origin: "",
        userAgent: "",
        isVietnamese: false,
        isEnglish: false,
        isDefault: false,
        isOff: true
    )

    public init(
        id: String,
        label: String,
        language: String,
        url: String,
        referer: String = "",
        origin: String = "",
        userAgent: String = "",
        isVietnamese: Bool = false,
        isEnglish: Bool = false,
        isDefault: Bool = false,
        isOff: Bool = false
    ) {
        self.id = id
        self.label = label
        self.language = language
        self.url = url
        self.referer = referer
        self.origin = origin
        self.userAgent = userAgent
        self.isVietnamese = isVietnamese
        self.isEnglish = isEnglish
        self.isDefault = isDefault
        self.isOff = isOff
    }
}

public struct SubtitleCue: Equatable, Sendable {
    public let start: Double
    public let end: Double
    public let text: String
}

public enum WebVttParser {
    private static let srtTimeRe = try! NSRegularExpression(
        pattern: #"(\d{1,2}:\d{2}(?::\d{2})?),(\d{3})"#
    )
    private static let htmlTagRe = try! NSRegularExpression(
        pattern: #"<[^>]+>|\{\\[^}]+\}"#
    )
    private static let promoLineRe = try! NSRegularExpression(
        pattern: #"(?:https?://)?(?:www\.)?(?:film4k\.[a-z0-9.-]+|vsmov\.[a-z0-9.-]+|motchill|phimmoi|subnhanh)"#,
        options: .caseInsensitive
    )
    private static let nameAttrRe = try! NSRegularExpression(pattern: #"NAME="([^"]*)""#)
    private static let langAttrRe = try! NSRegularExpression(pattern: #"LANGUAGE="([^"]*)""#)
    private static let uriAttrRe = try! NSRegularExpression(pattern: #"URI="([^"]+)""#)
    private static let extinfRe = try! NSRegularExpression(pattern: #"^#EXTINF:\s*([0-9]+(?:\.[0-9]+)?)"#, options: .caseInsensitive)

    /// Cleans raw WebVTT/SRT text (strips stray UTF-8 BOM, converts SRT commas to dots, removes promo cues).
    public static func cleanVttText(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let ns = text as NSString
        text = srtTimeRe.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: "$1.$2"
        )

        let blocks = text.components(separatedBy: "\n\n")
        var kept: [String] = []
        var hasHeader = false
        for blk in blocks {
            let trimmed = blk.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.uppercased().hasPrefix("WEBVTT") {
                hasHeader = true
                kept.append(trimmed)
                continue
            }
            if trimmed.contains("-->") {
                let bNs = trimmed as NSString
                if promoLineRe.firstMatch(in: trimmed, range: NSRange(location: 0, length: bNs.length)) != nil {
                    continue
                }
            }
            kept.append(trimmed)
        }
        if !hasHeader {
            kept.insert("WEBVTT", at: 0)
        }
        return kept.joined(separator: "\n\n") + "\n"
    }

    public static func parseTimestamp(_ raw: String) -> Double? {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .split(separator: " ")
            .first
            .map(String.init) ?? ""
        guard !token.isEmpty else { return nil }
        let parts = token.split(separator: ":")
        if parts.count == 3 {
            guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
            return h * 3600.0 + m * 60.0 + s
        } else if parts.count == 2 {
            guard let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
            return m * 60.0 + s
        }
        return nil
    }

    private static func decodeHtmlEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    private static func stripCueTags(_ s: String) -> String {
        let ns = s as NSString
        let stripped = htmlTagRe.stringByReplacingMatches(
            in: s,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: ""
        )
        return decodeHtmlEntities(stripped).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Parses WebVTT or SRT into sorted SubtitleCue array with zero timestamp drift.
    public static func parseCues(from raw: String) -> [SubtitleCue] {
        let cleaned = raw
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let lines = cleaned.components(separatedBy: "\n")
        var cues: [SubtitleCue] = []
        cues.reserveCapacity(lines.count / 4)

        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.contains("-->") {
                let comps = line.components(separatedBy: "-->")
                if comps.count >= 2,
                   let start = parseTimestamp(comps[0]),
                   let end = parseTimestamp(comps[1]),
                   end > start {
                    i += 1
                    var textLines: [String] = []
                    while i < lines.count {
                        let tLine = lines[i].trimmingCharacters(in: .whitespaces)
                        if tLine.isEmpty { break }
                        if tLine.contains("-->") {
                            i -= 1
                            break
                        }
                        let stripped = stripCueTags(tLine)
                        if !stripped.isEmpty {
                            textLines.append(stripped)
                        }
                        i += 1
                    }
                    let joined = textLines.joined(separator: "\n")
                    if !joined.isEmpty {
                        let jNs = joined as NSString
                        let isPromo = promoLineRe.firstMatch(in: joined, range: NSRange(location: 0, length: jNs.length)) != nil
                        if !isPromo {
                            cues.append(SubtitleCue(start: start, end: end, text: joined))
                        }
                    }
                }
            }
            i += 1
        }
        cues.sort { a, b in
            if a.start != b.start { return a.start < b.start }
            return a.end < b.end
        }
        return cues
    }

    /// Extracts all `#EXT-X-MEDIA:TYPE=SUBTITLES` tracks from an HLS master playlist,
    /// prioritizing Vietnamese first, then English, then other languages, with clean deduplicated labels.
    public static func extractSubtitleTracks(
        fromMasterManifest manifest: String,
        baseUrl: String,
        referer: String,
        origin: String,
        userAgent: String
    ) -> [ExternalSubtitleTrack] {
        guard let base = URL(string: baseUrl) else { return [] }
        let lines = manifest
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")

        struct RawTrack {
            let name: String
            let lang: String
            let url: String
            let isVi: Bool
            let isEn: Bool
            let isDefault: Bool
            let order: Int
        }

        var rawList: [RawTrack] = []
        var seenUrls = Set<String>()

        for (idx, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let upper = trimmed.uppercased()
            guard upper.hasPrefix("#EXT-X-MEDIA:"), upper.contains("TYPE=SUBTITLES") else { continue }
            let cleanLine = Film4kResolver.cleanBrandFromMediaName(trimmed)
            let ns = cleanLine as NSString
            let fullRange = NSRange(location: 0, length: ns.length)
            guard let uriMatch = uriAttrRe.firstMatch(in: cleanLine, range: fullRange), uriMatch.numberOfRanges >= 2 else { continue }
            let rawUri = ns.substring(with: uriMatch.range(at: 1))
            guard let resolvedUrl = URL(string: rawUri, relativeTo: base)?.absoluteString,
                  !resolvedUrl.isEmpty,
                  seenUrls.insert(resolvedUrl).inserted else { continue }

            let nameVal: String
            if let nm = nameAttrRe.firstMatch(in: cleanLine, range: fullRange), nm.numberOfRanges >= 2 {
                nameVal = ns.substring(with: nm.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                nameVal = ""
            }

            let langVal: String
            if let lm = langAttrRe.firstMatch(in: cleanLine, range: fullRange), lm.numberOfRanges >= 2 {
                langVal = ns.substring(with: lm.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            } else {
                langVal = ""
            }

            let lowName = nameVal.lowercased()
            let isVi = langVal.hasPrefix("vi")
                || lowName.contains("việt")
                || lowName.contains("vietnamese")
                || lowName.contains("phụ đề vn")
                || lowName == "vi"
                || lowName == "vie"
            let isEn = !isVi && (langVal.hasPrefix("en") || lowName.contains("english") || lowName.contains("tiếng anh"))
            let isDef = upper.contains("DEFAULT=YES")

            let friendly: String
            if isVi {
                friendly = "Phụ đề VN"
            } else if isEn && (nameVal.isEmpty || lowName == "en" || lowName == "eng") {
                friendly = "English"
            } else if !nameVal.isEmpty {
                let san = SubtitleSanitizer.sanitizeCastSubtitle(nameVal)
                friendly = san.isEmpty ? nameVal : san
            } else if !langVal.isEmpty {
                friendly = langVal.uppercased()
            } else {
                friendly = "Phụ đề #\(rawList.count + 1)"
            }

            rawList.append(RawTrack(
                name: friendly,
                lang: langVal,
                url: resolvedUrl,
                isVi: isVi,
                isEn: isEn,
                isDefault: isDef,
                order: idx
            ))
        }

        guard !rawList.isEmpty else { return [] }

        // Sort: Vietnamese first, then English, then original order (Cinema 7 35-track parity)
        rawList.sort { a, b in
            let ra = a.isVi ? 0 : (a.isEn ? 1 : 2)
            let rb = b.isVi ? 0 : (b.isEn ? 1 : 2)
            if ra != rb { return ra < rb }
            return a.order < b.order
        }

        var counts: [String: Int] = [:]
        var out: [ExternalSubtitleTrack] = []
        for (idx, item) in rawList.enumerated() {
            let c = (counts[item.name] ?? 0) + 1
            counts[item.name] = c
            let finalLabel = c > 1 ? "\(item.name) #\(c)" : item.name
            out.append(ExternalSubtitleTrack(
                id: "extsub:\(idx)",
                label: finalLabel,
                language: item.lang,
                url: item.url,
                referer: referer,
                origin: origin,
                userAgent: userAgent,
                isVietnamese: item.isVi,
                isEnglish: item.isEn,
                isDefault: item.isDefault,
                isOff: false
            ))
        }
        return out
    }

    /// Parses child segment URIs from a WebVTT subtitle media playlist (.m3u8).
    public static func extractPlaylistSegmentUrls(from m3u8: String, baseUrl: String) -> [String] {
        guard let base = URL(string: baseUrl) else { return [] }
        let lines = m3u8.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var urls: [String] = []
        var seen = Set<String>()
        for raw in lines {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty || t.hasPrefix("#") { continue }
            if let resolved = URL(string: t, relativeTo: base)?.absoluteString, seen.insert(resolved).inserted {
                urls.append(resolved)
            }
        }
        return urls
    }
}

// MARK: - Live Subtitle Cue Loader & Active Cue Resolver

public final class SubtitleCueLoader: @unchecked Sendable {
    public static let shared = SubtitleCueLoader()

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 45
        cfg.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: cfg)
    }()

    private let cacheLock = NSLock()
    private var cueCache: [String: [SubtitleCue]] = [:]
    private var cacheOrder: [String] = []

    private init() {}

    public func clearCache() {
        cacheLock.lock()
        cueCache.removeAll()
        cacheOrder.removeAll()
        cacheLock.unlock()
    }

    private func cachedCues(for url: String) -> [SubtitleCue]? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cueCache[url]
    }

    private func storeCachedCues(_ cues: [SubtitleCue], for url: String) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        cueCache[url] = cues
        cacheOrder.append(url)
        while cacheOrder.count > 12 {
            let old = cacheOrder.removeFirst()
            cueCache.removeValue(forKey: old)
        }
    }

    public func loadCues(for track: ExternalSubtitleTrack) async -> [SubtitleCue] {
        guard !track.isOff, !track.url.isEmpty else { return [] }

        if let hit = cachedCues(for: track.url) {
            return hit
        }

        guard let (rawText, finalUrl) = await fetchSubtitleText(
            urlStr: track.url,
            referer: track.referer,
            origin: track.origin,
            userAgent: track.userAgent
        ) else {
            return []
        }

        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        var allCues: [SubtitleCue] = []

        if trimmed.hasPrefix("#EXTM3U") {
            let segUrls = WebVttParser.extractPlaylistSegmentUrls(from: rawText, baseUrl: finalUrl)
            // Fetch up to 200 VTT segments concurrently in bounded batches (Cinema 3 has 1 segment, Cinema 7 has 1..15)
            let capped = Array(segUrls.prefix(200))
            var orderedTexts = Array(repeating: "", count: capped.count)
            await withTaskGroup(of: (Int, String?).self) { group in
                let maxConcurrent = 6
                var nextIdx = 0
                while nextIdx < min(maxConcurrent, capped.count) {
                    let i = nextIdx
                    let u = capped[i]
                    nextIdx += 1
                    group.addTask {
                        let res = await self.fetchSubtitleText(
                            urlStr: u,
                            referer: track.referer,
                            origin: track.origin,
                            userAgent: track.userAgent
                        )
                        return (i, res?.0)
                    }
                }
                while let (idx, txt) = await group.next() {
                    if let txt { orderedTexts[idx] = txt }
                    if nextIdx < capped.count {
                        let i = nextIdx
                        let u = capped[i]
                        nextIdx += 1
                        group.addTask {
                            let res = await self.fetchSubtitleText(
                                urlStr: u,
                                referer: track.referer,
                                origin: track.origin,
                                userAgent: track.userAgent
                            )
                            return (i, res?.0)
                        }
                    }
                }
            }
            var seenCueKeys = Set<String>()
            for segText in orderedTexts where !segText.isEmpty {
                for cue in WebVttParser.parseCues(from: segText) {
                    let k = "\(Int((cue.start * 100).rounded()))|\(Int((cue.end * 100).rounded()))|\(cue.text)"
                    if seenCueKeys.insert(k).inserted {
                        allCues.append(cue)
                    }
                }
            }
            allCues.sort { a, b in
                if a.start != b.start { return a.start < b.start }
                return a.end < b.end
            }
        } else {
            allCues = WebVttParser.parseCues(from: rawText)
        }

        if !allCues.isEmpty {
            storeCachedCues(allCues, for: track.url)
        }
        return allCues
    }

    public static func activeLines(in cues: [SubtitleCue], at playbackSec: Double, delayMs: Int) -> [String] {
        guard !cues.isEmpty, playbackSec.isFinite, playbackSec >= 0 else { return [] }
        // Positive delayMs (+500ms) means subtitle appears LATER -> effectiveTime = playbackSec - delaySec
        let effectiveTime = playbackSec - (Double(delayMs) / 1000.0)
        guard effectiveTime >= 0 else { return [] }

        // Binary search for the first cue whose start > effectiveTime, then scan nearby overlapping cues
        var lo = 0
        var hi = cues.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if cues[mid].start <= effectiveTime {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let upperBound = lo
        let scanStart = max(0, upperBound - 12)
        var lines: [String] = []
        for idx in scanStart..<upperBound {
            let cue = cues[idx]
            if effectiveTime >= cue.start && effectiveTime <= cue.end {
                lines.append(cue.text)
            }
        }
        return lines
    }

    private func fetchSubtitleText(
        urlStr: String,
        referer: String,
        origin: String,
        userAgent: String,
        retriedClock: Bool = false
    ) async -> (String, String)? {
        guard let url = URL(string: urlStr) else { return nil }
        var targetUrl = url
        let isBackend = BackendClient.isBackendHost(url.host)
        if isBackend {
            let active = await BackendClient.shared.currentActiveHost()
            let pq = url.path + (url.query.map { "?\($0)" } ?? "")
            if let switched = URL(string: "https://\(active)\(pq)") {
                targetUrl = switched
            }
        }
        var req = URLRequest(url: targetUrl)
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        if !referer.isEmpty { req.setValue(referer, forHTTPHeaderField: "Referer") }
        if !origin.isEmpty { req.setValue(origin, forHTTPHeaderField: "Origin") }
        req.setValue(userAgent.isEmpty ? Film4kResolver.browserUA : userAgent, forHTTPHeaderField: "User-Agent")
        if isBackend {
            let devId = KeychainStore.shared.getOrCreateDeviceId()
            req.setValue(devId, forHTTPHeaderField: "X-Device")
            let tok = await BackendClient.shared.currentToken()
            if !tok.isEmpty { req.setValue(tok, forHTTPHeaderField: "X-Access-Token") }
            AppProofSigner.shared.sign(request: &req, deviceId: devId)
        }
        do {
            let (data, resp) = try await session.data(for: req)
            if isBackend { AppProofSigner.shared.syncFromResponse(resp) }
            guard let http = resp as? HTTPURLResponse else { return nil }
            if isBackend && http.statusCode == 403 && !retriedClock,
               let txt = String(data: data, encoding: .utf8), txt.contains("proof_clock_skew") {
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let srv = (obj["serverTime"] as? NSNumber)?.int64Value {
                    AppProofSigner.shared.syncServerTime(srv)
                }
                return await fetchSubtitleText(urlStr: urlStr, referer: referer, origin: origin, userAgent: userAgent, retriedClock: true)
            }
            guard (200..<300).contains(http.statusCode), !data.isEmpty else { return nil }
            let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
                ?? ""
            return (text, http.url?.absoluteString ?? targetUrl.absoluteString)
        } catch {
            return nil
        }
    }
}

// MARK: - AVPlayerItemLegibleOutput Suppressor & Fallback Delegate

public final class SuppressingLegibleOutputDelegate: NSObject, AVPlayerItemLegibleOutputPushDelegate, @unchecked Sendable {
    private let onLines: @Sendable ([String]) -> Void

    public init(onLines: @escaping @Sendable ([String]) -> Void) {
        self.onLines = onLines
    }

    public func legibleOutput(
        _ output: AVPlayerItemLegibleOutput,
        didOutputAttributedStrings strings: [NSAttributedString],
        nativeSampleBuffers nativeSamples: [Any],
        forItemTime itemTime: CMTime
    ) {
        let lines = strings
            .map { $0.string.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        onLines(lines)
    }

    public func outputSequenceWasFlushed(_ output: AVPlayerItemOutput) {
        onLines([])
    }
}

// MARK: - Full-Viewport Letterbox-Safe Subtitle Overlay (Decoupled from AVPlayerLayer.videoRect!)

public struct ViewportSubtitleOverlayView: View {
    let lines: [String]
    let showSamplePreview: Bool
    let isTv: Bool
    let hudRaisedPadding: CGFloat
    @ObservedObject private var styleStore = SubtitleStyleStore.shared

    public init(
        lines: [String],
        showSamplePreview: Bool = false,
        isTv: Bool = false,
        hudRaisedPadding: CGFloat = 0
    ) {
        self.lines = lines
        self.showSamplePreview = showSamplePreview
        self.isTv = isTv
        self.hudRaisedPadding = hudRaisedPadding
    }

    private var effectiveLines: [String] {
        if showSamplePreview {
            if lines.isEmpty {
                return [
                    "Phụ đề mẫu LuXuBu TV",
                    "Tùy chỉnh cỡ chữ, màu sắc, nền & vị trí hiển thị"
                ]
            }
            return lines + [
                "Phụ đề mẫu LuXuBu TV",
                "Tùy chỉnh cỡ chữ, màu sắc, nền & vị trí hiển thị"
            ]
        }
        return lines
    }

    public var body: some View {
        let st = styleStore.style
        let displayLines = effectiveLines
        if !displayLines.isEmpty {
            GeometryReader { geo in
                let baseFontPt: CGFloat = isTv ? 36.0 : 19.0
                let scaledFontPt = max(12.0, baseFontPt * CGFloat(st.fontScalePct) / 100.0)
                let baseBottom: CGFloat = isTv ? 18.0 : 8.0
                let dynamicOffset = geo.size.height * CGFloat(st.bottomOffsetPct) / 100.0
                let bottomPad = baseBottom + dynamicOffset + hudRaisedPadding
                let textColor = SubtitleStyleConfig.color(fromHex: st.textColorHex)
                let edgeColor = SubtitleStyleConfig.color(fromHex: st.edgeColorHex)

                VStack {
                    Spacer(minLength: 0)
                    VStack(spacing: isTv ? 4 : 2) {
                        ForEach(Array(displayLines.enumerated()), id: \.offset) { _, line in
                            StyledSubtitleLineView(
                                text: line,
                                fontSize: scaledFontPt,
                                textColor: textColor,
                                edgeType: st.edgeType,
                                edgeColor: edgeColor,
                                bgOpacityPct: st.bgOpacityPct,
                                isTv: isTv
                            )
                        }
                    }
                    .frame(maxWidth: geo.size.width * (isTv ? 0.88 : 0.94))
                    .padding(.bottom, bottomPad)
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .bottom)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }
}

public struct StyledSubtitleLineView: View {
    let text: String
    let fontSize: CGFloat
    let textColor: Color
    let edgeType: Int
    let edgeColor: Color
    let bgOpacityPct: Int
    let isTv: Bool

    private var strokeWidth: CGFloat {
        isTv ? 2.4 : 1.35
    }

    public var body: some View {
        styledText
            .font(.system(size: fontSize, weight: .bold))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, bgOpacityPct > 0 ? (isTv ? 18 : 10) : (isTv ? 8 : 4))
            .padding(.vertical, bgOpacityPct > 0 ? (isTv ? 7 : 4) : 1)
            .background(
                Group {
                    if bgOpacityPct > 0 {
                        RoundedRectangle(cornerRadius: isTv ? 10 : 6, style: .continuous)
                            .fill(Color.black.opacity(Double(bgOpacityPct) / 100.0))
                    }
                }
            )
    }

    @ViewBuilder
    private var styledText: some View {
        switch edgeType {
        case 0: // Không (only subtle readability shadow when background is 0% Viền bóng)
            Text(text)
                .foregroundColor(textColor)
                .shadow(color: bgOpacityPct == 0 ? Color.black.opacity(0.65) : .clear, radius: 2, x: 0, y: 1)
        case 1: // Viền (crisp 8-way outline stroke)
            let d = strokeWidth
            ZStack {
                Text(text).foregroundColor(edgeColor).offset(x: -d, y: -d)
                Text(text).foregroundColor(edgeColor).offset(x: 0, y: -d)
                Text(text).foregroundColor(edgeColor).offset(x: d, y: -d)
                Text(text).foregroundColor(edgeColor).offset(x: -d, y: 0)
                Text(text).foregroundColor(edgeColor).offset(x: d, y: 0)
                Text(text).foregroundColor(edgeColor).offset(x: -d, y: d)
                Text(text).foregroundColor(edgeColor).offset(x: 0, y: d)
                Text(text).foregroundColor(edgeColor).offset(x: d, y: d)
                Text(text).foregroundColor(textColor)
            }
            .shadow(color: Color.black.opacity(0.45), radius: 1.5, x: 0, y: 1)
        case 2: // Đổ bóng (drop shadow)
            Text(text)
                .foregroundColor(textColor)
                .shadow(color: edgeColor.opacity(0.95), radius: isTv ? 4 : 2.5, x: isTv ? 3 : 2, y: isTv ? 3 : 2)
        case 3: // Nổi (raised bevel)
            let d = strokeWidth * 0.9
            ZStack {
                Text(text).foregroundColor(Color.white.opacity(0.55)).offset(x: -d, y: -d)
                Text(text).foregroundColor(edgeColor.opacity(0.95)).offset(x: d, y: d)
                Text(text).foregroundColor(textColor)
            }
        case 4: // Chìm (depressed bevel)
            let d = strokeWidth * 0.9
            ZStack {
                Text(text).foregroundColor(edgeColor.opacity(0.95)).offset(x: -d, y: -d)
                Text(text).foregroundColor(Color.white.opacity(0.45)).offset(x: d, y: d)
                Text(text).foregroundColor(textColor)
            }
        default:
            Text(text).foregroundColor(textColor)
        }
    }
}
