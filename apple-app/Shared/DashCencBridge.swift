import Foundation
import CommonCrypto

/// Pure-Swift MPEG-DASH (.mpd) -> HLS v7 (fMP4) bridge + ISO BMFF CENC (AES-128-CTR ClearKey) decryptor.
/// Enables Apple AVPlayer on BOTH iOS/iPadOS and tvOS (Apple TV) to play encrypted live/VOD DASH IPTV
/// streams (VTVcab On Sports 50fps, HBO, BBC, SCTV15, VTVPrime, TV360+, etc.) with native hardware
/// VideoToolbox decoding, multi-bitrate HD resolution picker, PiP, and AirPlay.
public final class DashCencBridge: @unchecked Sendable {
    public static let shared = DashCencBridge()

    public struct DashSegEntry: Sendable {
        public let time: Int64
        public let duration: Int64
        public let number: Int64
    }

    public struct DashRep: Sendable {
        public let id: String
        public let isVideo: Bool
        public let isAudio: Bool
        public let mimeType: String
        public let codecs: String
        public let bandwidth: Int
        public let width: Int
        public let height: Int
        public let frameRate: String
        public let lang: String
        public let baseUrl: URL
        public let initTemplate: String
        public let mediaTemplate: String
        public let timescale: Int64
        public let segDuration: Int64
        public let startNumber: Int64
        public let timeline: [DashSegEntry]
        public let defaultKidHex: String
    }

    public struct ParsedMpd: Sendable {
        public let finalUrl: URL
        public let isLive: Bool
        public let minUpdatePeriod: Double
        public let availabilityStartTime: Date?
        public let publishTime: Date?
        public let videoReps: [DashRep]
        public let audioReps: [DashRep]
    }

    private struct CachedMpd {
        let parsed: ParsedMpd
        let fetchedAt: Date
    }

    private struct CachedTrackCrypto {
        let ivSize: Int
        let kidHex: String
    }

    private struct TimelineSeqState {
        var timeToSeq: [Int64: Int64] = [:]
        var nextSeq: Int64 = 1
        var orderedTimes: [Int64] = []
    }

    private let lock = NSLock()
    private var mpdCache: [String: CachedMpd] = [:]
    private var pinnedFinalUrl: [String: URL] = [:]
    private var trackCryptoCache: [String: CachedTrackCrypto] = [:]
    private var seqTracker: [String: TimelineSeqState] = [:]

    private init() {}

    // MARK: - MPD Cache & Pinned Redirect URL

    public func cachedMpd(for key: String, maxAge: TimeInterval = 1.1) -> ParsedMpd? {
        lock.lock()
        defer { lock.unlock() }
        guard let c = mpdCache[key] else { return nil }
        let adaptiveTtl = c.parsed.isLive
            ? min(3.5, max(maxAge, c.parsed.minUpdatePeriod * 0.72))
            : max(maxAge, 15.0)
        guard Date().timeIntervalSince(c.fetchedAt) <= adaptiveTtl else {
            return nil
        }
        return c.parsed
    }

    public func storeMpd(_ parsed: ParsedMpd, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        if mpdCache.count > 48 { mpdCache.removeAll(keepingCapacity: true) }
        mpdCache[key] = CachedMpd(parsed: parsed, fetchedAt: Date())
        if pinnedFinalUrl.count > 48 { pinnedFinalUrl.removeAll(keepingCapacity: true) }
        pinnedFinalUrl[key] = parsed.finalUrl
    }

    public func preferredFetchUrl(for originalUrl: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        return pinnedFinalUrl[originalUrl]?.absoluteString ?? originalUrl
    }

    public func clearPinnedUrl(for originalUrl: String) {
        lock.lock()
        defer { lock.unlock() }
        pinnedFinalUrl.removeValue(forKey: originalUrl)
        mpdCache.removeValue(forKey: originalUrl)
    }

    public func storeTrackCrypto(trackKey: String, ivSize: Int, kidHex: String) {
        lock.lock()
        defer { lock.unlock() }
        if trackCryptoCache.count > 128 { trackCryptoCache.removeAll(keepingCapacity: true) }
        trackCryptoCache[trackKey] = CachedTrackCrypto(ivSize: ivSize, kidHex: kidHex)
    }

    public func getTrackCrypto(trackKey: String) -> (ivSize: Int, kidHex: String)? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = trackCryptoCache[trackKey] else { return nil }
        return (entry.ivSize, entry.kidHex)
    }

    // MARK: - MPD Parsing

    public func parseMpd(xmlData: Data, finalUrl: URL) -> ParsedMpd? {
        let delegate = MpdXmlDelegate(mpdUrl: finalUrl)
        let parser = XMLParser(data: xmlData)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        guard parser.parse() else { return nil }
        return delegate.buildResult()
    }

    // MARK: - HLS Master & Media Playlist Generation

    public func buildMasterHls(
        mpd: ParsedMpd,
        mpdOriginalUrl: String,
        referer: String,
        userAgent: String,
        origin: String,
        clearKey: String,
        makeMediaUrl: (_ repId: String, _ isVideo: Bool) -> String
    ) -> String {
        var out: [String] = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-INDEPENDENT-SEGMENTS"
        ]

        let audioGroupId = "aud"
        let hasAudio = !mpd.audioReps.isEmpty
        var defaultAudioCodec = ""

        if hasAudio {
            for (idx, a) in mpd.audioReps.enumerated() {
                if idx == 0 { defaultAudioCodec = a.codecs }
                let lang = a.lang.isEmpty || a.lang == "und" ? "vi" : a.lang
                let name = mpd.audioReps.count == 1 ? "Âm thanh" : "Âm thanh \(idx + 1) (\(lang.uppercased()))"
                let def = idx == 0 ? "YES" : "NO"
                let uri = makeMediaUrl(a.id, false)
                out.append("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"\(audioGroupId)\",NAME=\"\(name)\",LANGUAGE=\"\(lang)\",DEFAULT=\(def),AUTOSELECT=YES,URI=\"\(uri)\"")
            }
        }

        // Sort video representations highest -> lowest so quality picker & ABR order nicely
        let sortedVideos = mpd.videoReps.sorted { lhs, rhs in
            if lhs.height != rhs.height { return lhs.height > rhs.height }
            return lhs.bandwidth > rhs.bandwidth
        }

        if !sortedVideos.isEmpty {
            for v in sortedVideos {
                var attrs: [String] = ["BANDWIDTH=\(max(128_000, v.bandwidth))"]
                if v.width > 0 && v.height > 0 {
                    attrs.append("RESOLUTION=\(v.width)x\(v.height)")
                }
                if !v.frameRate.isEmpty, let fr = parseFrameRate(v.frameRate), fr > 0 {
                    attrs.append(String(format: "FRAME-RATE=%.3f", fr))
                }
                var codecParts: [String] = []
                if !v.codecs.isEmpty { codecParts.append(v.codecs) }
                if hasAudio && !defaultAudioCodec.isEmpty { codecParts.append(defaultAudioCodec) }
                if !codecParts.isEmpty {
                    attrs.append("CODECS=\"\(codecParts.joined(separator: ","))\"")
                }
                if hasAudio {
                    attrs.append("AUDIO=\"\(audioGroupId)\"")
                }
                out.append("#EXT-X-STREAM-INF:\(attrs.joined(separator: ","))")
                out.append(makeMediaUrl(v.id, true))
            }
        } else if let firstAudio = mpd.audioReps.first {
            // Audio-only MPD
            var attrs = ["BANDWIDTH=\(max(64_000, firstAudio.bandwidth))"]
            if !firstAudio.codecs.isEmpty { attrs.append("CODECS=\"\(firstAudio.codecs)\"") }
            out.append("#EXT-X-STREAM-INF:\(attrs.joined(separator: ","))")
            out.append(makeMediaUrl(firstAudio.id, false))
        }

        return out.joined(separator: "\n") + "\n"
    }

    public func buildMediaHls(
        mpd: ParsedMpd,
        mpdOriginalUrl: String,
        rep: DashRep,
        makeInitUrl: (_ initTargetUrl: String) -> String,
        makeSegUrl: (_ segTargetUrl: String) -> String
    ) -> String {
        let segments = computeSegments(mpd: mpd, rep: rep)
        let timescale = Double(max(1, rep.timescale))

        // For live streams keep latest 8 segments (or all if fewer) so AVPlayer starts fast & stays live
        let window: [DashSegEntry]
        if mpd.isLive && segments.count > 8 {
            window = Array(segments.suffix(8))
        } else {
            window = segments
        }

        let trackKey = "\(mpdOriginalUrl)|\(rep.id)"
        let mediaSeq = computeStableMediaSequence(trackKey: trackKey, window: window, isLive: mpd.isLive)

        var maxDurSec = 4.0
        for s in window {
            let d = Double(s.duration) / timescale
            if d > maxDurSec { maxDurSec = d }
        }
        let targetDur = max(1, Int(ceil(maxDurSec)))

        var out: [String] = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(targetDur)",
            "#EXT-X-MEDIA-SEQUENCE:\(mediaSeq)"
        ]
        if !mpd.isLive {
            out.append("#EXT-X-PLAYLIST-TYPE:VOD")
        }

        if !rep.initTemplate.isEmpty {
            let initRel = expandTemplate(rep.initTemplate, repId: rep.id, bandwidth: rep.bandwidth, number: rep.startNumber, time: window.first?.time ?? 0)
            if let initAbs = URL(string: initRel, relativeTo: rep.baseUrl)?.absoluteString {
                out.append("#EXT-X-MAP:URI=\"\(makeInitUrl(initAbs))\"")
            }
        }

        for seg in window {
            let durSec = max(0.1, Double(seg.duration) / timescale)
            let segRel = expandTemplate(rep.mediaTemplate, repId: rep.id, bandwidth: rep.bandwidth, number: seg.number, time: seg.time)
            guard let segAbs = URL(string: segRel, relativeTo: rep.baseUrl)?.absoluteString else { continue }
            out.append(String(format: "#EXTINF:%.3f,", durSec))
            out.append(makeSegUrl(segAbs))
        }

        if !mpd.isLive {
            out.append("#EXT-X-ENDLIST")
        }
        return out.joined(separator: "\n") + "\n"
    }

    private func computeSegments(mpd: ParsedMpd, rep: DashRep) -> [DashSegEntry] {
        if !rep.timeline.isEmpty {
            return rep.timeline
        }
        // Fallback: duration-based SegmentTemplate without <SegmentTimeline>
        guard rep.segDuration > 0, rep.timescale > 0 else { return [] }
        let segSec = Double(rep.segDuration) / Double(rep.timescale)
        guard segSec > 0.05 else { return [] }

        if mpd.isLive {
            let ast = mpd.availabilityStartTime ?? Date(timeIntervalSince1970: 0)
            let refNow = mpd.publishTime ?? Date()
            let elapsed = max(0, refNow.timeIntervalSince(ast) - segSec * 2.0)
            let latestIdx = Int64(floor(elapsed / segSec))
            let count: Int64 = 6
            let firstIdx = max(0, latestIdx - count + 1)
            var out: [DashSegEntry] = []
            for idx in firstIdx...latestIdx {
                out.append(DashSegEntry(time: idx * rep.segDuration, duration: rep.segDuration, number: rep.startNumber + idx))
            }
            return out
        } else {
            var out: [DashSegEntry] = []
            for idx in Int64(0)..<Int64(60) {
                out.append(DashSegEntry(time: idx * rep.segDuration, duration: rep.segDuration, number: rep.startNumber + idx))
            }
            return out
        }
    }

    private func computeStableMediaSequence(trackKey: String, window: [DashSegEntry], isLive: Bool) -> Int64 {
        guard isLive, let first = window.first else {
            return window.first?.number ?? 0
        }
        lock.lock()
        defer { lock.unlock() }
        if seqTracker.count > 64 { seqTracker.removeAll(keepingCapacity: true) }
        var state = seqTracker[trackKey] ?? TimelineSeqState()
        for seg in window {
            let token = seg.time != 0 ? seg.time : seg.number
            if state.timeToSeq[token] == nil {
                state.timeToSeq[token] = state.nextSeq
                state.nextSeq += 1
                state.orderedTimes.append(token)
            }
        }
        if state.orderedTimes.count > 120 {
            let dropCount = state.orderedTimes.count - 80
            for old in state.orderedTimes.prefix(dropCount) {
                state.timeToSeq.removeValue(forKey: old)
            }
            state.orderedTimes.removeFirst(dropCount)
        }
        seqTracker[trackKey] = state
        let firstToken = first.time != 0 ? first.time : first.number
        return state.timeToSeq[firstToken] ?? 1
    }

    private func expandTemplate(_ tpl: String, repId: String, bandwidth: Int, number: Int64, time: Int64) -> String {
        var s = tpl.replacingOccurrences(of: "$$", with: "\u{0001}")
        s = s.replacingOccurrences(of: "$RepresentationID$", with: repId)
        s = s.replacingOccurrences(of: "$Bandwidth$", with: String(bandwidth))
        s = s.replacingOccurrences(of: "$Number$", with: String(number))
        s = s.replacingOccurrences(of: "$Time$", with: String(time))

        // Handle printf-formatted $Number%05d$ / $Time%05d$
        if s.contains("$Number%") || s.contains("$Time%") {
            let pattern = #"\$(Number|Time)%0?(\d+)d\$"#
            if let re = try? NSRegularExpression(pattern: pattern) {
                let ns = s as NSString
                let matches = re.matches(in: s, range: NSRange(location: 0, length: ns.length))
                for m in matches.reversed() {
                    let kind = ns.substring(with: m.range(at: 1))
                    let width = Int(ns.substring(with: m.range(at: 2))) ?? 1
                    let val = (kind == "Number") ? number : time
                    let formatted = String(format: "%0\(width)lld", val)
                    if let r = Range(m.range(at: 0), in: s) {
                        s.replaceSubrange(r, with: formatted)
                    }
                }
            }
        }

        return s.replacingOccurrences(of: "\u{0001}", with: "$")
    }

    private func parseFrameRate(_ raw: String) -> Double? {
        if raw.contains("/") {
            let parts = raw.split(separator: "/")
            if parts.count == 2, let n = Double(parts[0]), let d = Double(parts[1]), d > 0 {
                return n / d
            }
        }
        return Double(raw)
    }

    // MARK: - ClearKey Lookup

    public static func parseClearKeyMap(_ raw: String) -> (byKid: [String: Data], fallback: Data?) {
        let normalized = M3UParser.normalizeClearKey(raw)
        var byKid: [String: Data] = [:]
        var fallback: Data? = nil
        for pair in normalized.split(separator: ",") {
            let parts = pair.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let kid = String(parts[0]).lowercased()
            if let keyData = hexToData(String(parts[1])), keyData.count == 16 {
                byKid[kid] = keyData
                if fallback == nil { fallback = keyData }
            }
        }
        return (byKid, fallback)
    }

    private static func hexToData(_ hex: String) -> Data? {
        let chars = Array(hex)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        var i = 0
        while i < chars.count {
            let byteStr = String(chars[i..<(i + 2)])
            guard let b = UInt8(byteStr, radix: 16) else { return nil }
            out.append(b)
            i += 2
        }
        return out
    }

    // MARK: - ISO BMFF CENC Decryption (Init + Media Segment)

    private struct Mp4Box {
        let type: String
        let offset: Int
        let size: Int
        let dataStart: Int
        let end: Int
    }

    private static func readU32(_ bytes: [UInt8], _ pos: Int) -> UInt32 {
        (UInt32(bytes[pos]) << 24)
            | (UInt32(bytes[pos + 1]) << 16)
            | (UInt32(bytes[pos + 2]) << 8)
            | UInt32(bytes[pos + 3])
    }

    private static func readI32(_ bytes: [UInt8], _ pos: Int) -> Int32 {
        Int32(bitPattern: readU32(bytes, pos))
    }

    private static func readU16(_ bytes: [UInt8], _ pos: Int) -> UInt16 {
        (UInt16(bytes[pos]) << 8) | UInt16(bytes[pos + 1])
    }

    private static func readU64(_ bytes: [UInt8], _ pos: Int) -> UInt64 {
        (UInt64(readU32(bytes, pos)) << 32) | UInt64(readU32(bytes, pos + 4))
    }

    private static func readFourCC(_ bytes: [UInt8], _ pos: Int) -> String {
        String(bytes: bytes[pos..<(pos + 4)], encoding: .ascii) ?? "????"
    }

    private static func writeFourCC(_ bytes: inout [UInt8], _ pos: Int, _ fourCC: String) {
        let ascii = Array(fourCC.utf8)
        guard ascii.count == 4, pos + 4 <= bytes.count else { return }
        bytes[pos] = ascii[0]
        bytes[pos + 1] = ascii[1]
        bytes[pos + 2] = ascii[2]
        bytes[pos + 3] = ascii[3]
    }

    private static func parseBoxes(_ bytes: [UInt8], start: Int, end: Int) -> [Mp4Box] {
        var result: [Mp4Box] = []
        var pos = start
        while pos + 8 <= end {
            var size = Int(readU32(bytes, pos))
            let type = readFourCC(bytes, pos + 4)
            var hdr = 8
            if size == 1 {
                guard pos + 16 <= end else { break }
                let s64 = readU64(bytes, pos + 8)
                guard s64 <= UInt64(end - pos) else { break }
                size = Int(s64)
                hdr = 16
            } else if size == 0 {
                size = end - pos
            }
            if size < hdr || pos + size > end { break }
            result.append(Mp4Box(type: type, offset: pos, size: size, dataStart: pos + hdr, end: pos + size))
            pos += size
        }
        return result
    }

    private static func neutralizeBoxToFree(_ bytes: inout [UInt8], _ box: Mp4Box) {
        writeFourCC(&bytes, box.offset + 4, "free")
        if box.dataStart < box.end {
            for idx in box.dataStart..<box.end {
                bytes[idx] = 0
            }
        }
    }

    /// Strips CENC protection markers (`encv`/`enca` -> original `frma`, `sinf` & `pssh` -> `free`)
    /// in-place while preserving exact box offsets so Apple AVPlayer accepts the fMP4 init segment.
    public static func decryptInitSegment(_ input: Data) -> (data: Data, ivSize: Int, defaultKidHex: String) {
        var bytes = [UInt8](input)
        var ivSize = 8
        var kidHex = ""

        func walk(_ start: Int, _ end: Int) {
            for box in parseBoxes(bytes, start: start, end: end) {
                switch box.type {
                case "moov", "trak", "mdia", "minf", "stbl":
                    walk(box.dataStart, box.end)
                case "pssh":
                    neutralizeBoxToFree(&bytes, box)
                case "stsd":
                    if box.dataStart + 8 <= box.end {
                        walk(box.dataStart + 8, box.end)
                    }
                case "encv", "enca":
                    let childOffset = box.dataStart + (box.type == "encv" ? 78 : 28)
                    guard childOffset < box.end else { break }
                    var origFmt: String? = nil
                    for sub in parseBoxes(bytes, start: childOffset, end: box.end) {
                        if sub.type == "sinf" {
                            for s2 in parseBoxes(bytes, start: sub.dataStart, end: sub.end) {
                                if s2.type == "frma", s2.dataStart + 4 <= s2.end {
                                    origFmt = readFourCC(bytes, s2.dataStart)
                                } else if s2.type == "schi" {
                                    for s3 in parseBoxes(bytes, start: s2.dataStart, end: s2.end) {
                                        if s3.type == "tenc", s3.dataStart + 24 <= s3.end {
                                            let ivS = Int(bytes[s3.dataStart + 7])
                                            if ivS > 0 { ivSize = ivS }
                                            kidHex = bytes[(s3.dataStart + 8)..<(s3.dataStart + 24)]
                                                .map { String(format: "%02x", $0) }
                                                .joined()
                                        }
                                    }
                                }
                            }
                            neutralizeBoxToFree(&bytes, sub)
                        }
                    }
                    if let origFmt, origFmt.count == 4 {
                        writeFourCC(&bytes, box.offset + 4, origFmt)
                    }
                default:
                    break
                }
            }
        }

        walk(0, bytes.count)
        return (Data(bytes), ivSize, kidHex)
    }

    /// Decrypts a CENC (AES-128-CTR) fMP4 media segment (`moof` + `mdat`) in-place using CommonCrypto
    /// and neutralizes `senc`/`saiz`/`saio`/`pssh` boxes to `free` while preserving exact `trun.dataOffset`.
    public static func decryptMediaSegment(_ input: Data, keyData: Data, defaultIvSize: Int = 8) -> Data {
        guard keyData.count == 16 else { return input }
        var bytes = [UInt8](input)
        let topBoxes = parseBoxes(bytes, start: 0, end: bytes.count)

        for (topIdx, moof) in topBoxes.enumerated() where moof.type == "moof" {
            let nextMdat = topBoxes[(topIdx + 1)...].first { $0.type == "mdat" }

            for child in parseBoxes(bytes, start: moof.dataStart, end: moof.end) {
                if child.type == "pssh" {
                    neutralizeBoxToFree(&bytes, child)
                    continue
                }
                guard child.type == "traf" else { continue }
                let trafBoxes = parseBoxes(bytes, start: child.dataStart, end: child.end)
                guard let trun = trafBoxes.first(where: { $0.type == "trun" }),
                      let senc = trafBoxes.first(where: { $0.type == "senc" }),
                      trun.dataStart + 8 <= trun.end,
                      senc.dataStart + 8 <= senc.end else {
                    continue
                }

                // 1. Parse tfhd for defaultSampleSize
                var defaultSampleSize = 0
                if let tfhd = trafBoxes.first(where: { $0.type == "tfhd" }), tfhd.dataStart + 8 <= tfhd.end {
                    let tfFlags = (Int(bytes[tfhd.dataStart + 1]) << 16)
                        | (Int(bytes[tfhd.dataStart + 2]) << 8)
                        | Int(bytes[tfhd.dataStart + 3])
                    var p = tfhd.dataStart + 8
                    if (tfFlags & 0x01) != 0 { p += 8 }
                    if (tfFlags & 0x02) != 0 { p += 4 }
                    if (tfFlags & 0x08) != 0 { p += 4 }
                    if (tfFlags & 0x10) != 0, p + 4 <= tfhd.end {
                        defaultSampleSize = Int(readU32(bytes, p))
                    }
                }

                // 2. Parse trun for dataOffset & per-sample sizes
                let trFlags = (Int(bytes[trun.dataStart + 1]) << 16)
                    | (Int(bytes[trun.dataStart + 2]) << 8)
                    | Int(bytes[trun.dataStart + 3])
                let sampleCount = Int(readU32(bytes, trun.dataStart + 4))
                var tp = trun.dataStart + 8
                let hasDataOffset = (trFlags & 0x01) != 0
                let dataOffset: Int
                if hasDataOffset, tp + 4 <= trun.end {
                    dataOffset = Int(readI32(bytes, tp))
                    tp += 4
                } else if let mdat = nextMdat {
                    dataOffset = mdat.dataStart - moof.offset
                } else {
                    continue
                }
                if (trFlags & 0x04) != 0 { tp += 4 }

                var sampleSizes = [Int](repeating: defaultSampleSize, count: sampleCount)
                for i in 0..<sampleCount {
                    if (trFlags & 0x100) != 0 { tp += 4 }
                    if (trFlags & 0x200) != 0 {
                        guard tp + 4 <= trun.end else { break }
                        sampleSizes[i] = Int(readU32(bytes, tp))
                        tp += 4
                    }
                    if (trFlags & 0x400) != 0 { tp += 4 }
                    if (trFlags & 0x800) != 0 { tp += 4 }
                }

                // 3. Parse senc and decrypt samples in-place inside mdat
                let sencFlags = (Int(bytes[senc.dataStart + 1]) << 16)
                    | (Int(bytes[senc.dataStart + 2]) << 8)
                    | Int(bytes[senc.dataStart + 3])
                let sencCount = Int(readU32(bytes, senc.dataStart + 4))
                let useSubsamples = (sencFlags & 0x02) != 0

                // Auto-verify ivSize for full-sample mode (handles both 8-byte and 16-byte IVs safely)
                var ivSize = max(8, defaultIvSize)
                if !useSubsamples && sencCount > 0 {
                    let payloadBytes = senc.end - (senc.dataStart + 8)
                    if payloadBytes == sencCount * 16 { ivSize = 16 }
                    else if payloadBytes == sencCount * 8 { ivSize = 8 }
                }

                var sp = senc.dataStart + 8
                var samplePos = moof.offset + dataOffset
                let countToDecrypt = min(sampleCount, sencCount)

                for i in 0..<countToDecrypt {
                    guard sp + ivSize <= senc.end else { break }
                    var iv = [UInt8](repeating: 0, count: 16)
                    for k in 0..<min(16, ivSize) {
                        iv[k] = bytes[sp + k]
                    }
                    sp += ivSize

                    var cryptor: CCCryptorRef? = nil
                    let st = keyData.withUnsafeBytes { keyPtr in
                        iv.withUnsafeBytes { ivPtr in
                            CCCryptorCreateWithMode(
                                CCOperation(kCCDecrypt),
                                CCMode(kCCModeCTR),
                                CCAlgorithm(kCCAlgorithmAES),
                                CCPadding(ccNoPadding),
                                ivPtr.baseAddress,
                                keyPtr.baseAddress,
                                keyData.count,
                                nil,
                                0,
                                0,
                                CCModeOptions(kCCModeOptionCTR_BE),
                                &cryptor
                            )
                        }
                    }

                    guard st == kCCSuccess, let cryptorRef = cryptor else {
                        if let c = cryptor { CCCryptorRelease(c) }
                        break
                    }

                    if useSubsamples {
                        guard sp + 2 <= senc.end else {
                            CCCryptorRelease(cryptorRef)
                            break
                        }
                        let subCount = Int(readU16(bytes, sp))
                        sp += 2
                        var pos = samplePos
                        for _ in 0..<subCount {
                            guard sp + 6 <= senc.end else { break }
                            let clearLen = Int(readU16(bytes, sp))
                            let encLen = Int(readU32(bytes, sp + 2))
                            sp += 6
                            pos += clearLen
                            if encLen > 0 && pos >= 0 && pos + encLen <= bytes.count {
                                var outMoved = 0
                                let cipherChunk = Array(bytes[pos..<(pos + encLen)])
                                var plainChunk = [UInt8](repeating: 0, count: encLen)
                                let uSt = CCCryptorUpdate(cryptorRef, cipherChunk, encLen, &plainChunk, encLen, &outMoved)
                                if uSt == kCCSuccess && outMoved == encLen {
                                    bytes.replaceSubrange(pos..<(pos + encLen), with: plainChunk)
                                }
                                pos += encLen
                            }
                        }
                    } else {
                        let sz = sampleSizes[i]
                        if sz > 0 && samplePos >= 0 && samplePos + sz <= bytes.count {
                            var outMoved = 0
                            let cipherChunk = Array(bytes[samplePos..<(samplePos + sz)])
                            var plainChunk = [UInt8](repeating: 0, count: sz)
                            let uSt = CCCryptorUpdate(cryptorRef, cipherChunk, sz, &plainChunk, sz, &outMoved)
                            if uSt == kCCSuccess && outMoved == sz {
                                bytes.replaceSubrange(samplePos..<(samplePos + sz), with: plainChunk)
                            }
                        }
                    }

                    CCCryptorRelease(cryptorRef)
                    samplePos += sampleSizes[i]
                }

                // 4. Neutralize senc/saiz/saio in traf while preserving exact offsets
                for b in trafBoxes where b.type == "senc" || b.type == "saiz" || b.type == "saio" {
                    neutralizeBoxToFree(&bytes, b)
                }
            }
        }

        return Data(bytes)
    }

    // MARK: - XMLParser Delegate for MPD

    private final class MpdXmlDelegate: NSObject, XMLParserDelegate {
        let mpdUrl: URL
        var isLive: Bool = false
        var minUpdatePeriod: Double = 2.0
        var availabilityStartTime: Date? = nil
        var publishTime: Date? = nil

        var mpdBaseUrl: URL
        var periodBaseUrl: URL?
        var adaptBaseUrl: URL?
        var repBaseUrl: URL?
        var collectingBaseUrlText = false
        var baseUrlBuffer = ""
        var baseUrlScope: String = ""

        var periodCount = 0
        var insideFirstPeriod = false

        // AdaptationSet state
        var inAdapt = false
        var adaptMime = ""
        var adaptContentType = ""
        var adaptCodecs = ""
        var adaptFrameRate = ""
        var adaptLang = ""
        var adaptKid = ""
        var adaptInit = ""
        var adaptMedia = ""
        var adaptTimescale: Int64 = 1
        var adaptDuration: Int64 = 0
        var adaptStartNumber: Int64 = 1
        var adaptTimeline: [DashSegEntry] = []

        // Representation state
        var inRep = false
        var repId = ""
        var repMime = ""
        var repCodecs = ""
        var repBandwidth = 0
        var repWidth = 0
        var repHeight = 0
        var repFrameRate = ""
        var repKid = ""
        var repInit = ""
        var repMedia = ""
        var repTimescale: Int64 = 0
        var repDuration: Int64 = 0
        var repStartNumber: Int64 = 0
        var repTimeline: [DashSegEntry] = []

        // SegmentTimeline cursor
        var inSegTimeline = false
        var timelineForRep = false
        var timelineCurrentTime: Int64 = 0
        var timelineCurrentNum: Int64 = 1

        var videoReps: [DashRep] = []
        var audioReps: [DashRep] = []

        init(mpdUrl: URL) {
            self.mpdUrl = mpdUrl
            var comps = URLComponents(url: mpdUrl, resolvingAgainstBaseURL: true)
            comps?.query = nil
            comps?.fragment = nil
            let cleanUrl = comps?.url ?? mpdUrl
            self.mpdBaseUrl = cleanUrl.deletingLastPathComponent()
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = stripNamespace(elementName)
            switch local {
            case "MPD":
                let typeAttr = (attributeDict["type"] ?? "static").lowercased()
                isLive = (typeAttr == "dynamic")
                if let mup = attributeDict["minimumUpdatePeriod"] {
                    minUpdatePeriod = parseIsoDuration(mup) ?? 2.0
                }
                if let ast = attributeDict["availabilityStartTime"] {
                    availabilityStartTime = parseIsoDate(ast)
                }
                if let pt = attributeDict["publishTime"] {
                    publishTime = parseIsoDate(pt)
                }
            case "Period":
                periodCount += 1
                // Use latest Period in multi-period live MPDs (or first if single)
                insideFirstPeriod = true
                periodBaseUrl = nil
                videoReps.removeAll(keepingCapacity: true)
                audioReps.removeAll(keepingCapacity: true)
            case "BaseURL":
                collectingBaseUrlText = true
                baseUrlBuffer = ""
                if inRep { baseUrlScope = "rep" }
                else if inAdapt { baseUrlScope = "adapt" }
                else if insideFirstPeriod { baseUrlScope = "period" }
                else { baseUrlScope = "mpd" }
            case "AdaptationSet":
                guard insideFirstPeriod else { return }
                inAdapt = true
                adaptBaseUrl = nil
                adaptMime = (attributeDict["mimeType"] ?? "").lowercased()
                adaptContentType = (attributeDict["contentType"] ?? "").lowercased()
                adaptCodecs = attributeDict["codecs"] ?? ""
                adaptFrameRate = attributeDict["frameRate"] ?? ""
                adaptLang = attributeDict["lang"] ?? ""
                adaptKid = ""
                adaptInit = ""
                adaptMedia = ""
                adaptTimescale = 1
                adaptDuration = 0
                adaptStartNumber = 1
                adaptTimeline = []
            case "Representation":
                guard inAdapt else { return }
                inRep = true
                repBaseUrl = nil
                repId = attributeDict["id"] ?? ""
                repMime = (attributeDict["mimeType"] ?? "").lowercased()
                repCodecs = attributeDict["codecs"] ?? ""
                repBandwidth = Int(attributeDict["bandwidth"] ?? "0") ?? 0
                repWidth = Int(attributeDict["width"] ?? "0") ?? 0
                repHeight = Int(attributeDict["height"] ?? "0") ?? 0
                repFrameRate = attributeDict["frameRate"] ?? ""
                repKid = ""
                repInit = ""
                repMedia = ""
                repTimescale = 0
                repDuration = 0
                repStartNumber = 0
                repTimeline = []
            case "ContentProtection":
                for (k, v) in attributeDict where stripNamespace(k).lowercased() == "default_kid" {
                    let clean = v.replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespaces).lowercased()
                    if clean.count == 32 {
                        if inRep { repKid = clean }
                        else if inAdapt { adaptKid = clean }
                    }
                }
            case "SegmentTemplate":
                let initAttr = attributeDict["initialization"] ?? ""
                let mediaAttr = attributeDict["media"] ?? ""
                let ts = Int64(attributeDict["timescale"] ?? "0") ?? 0
                let dur = Int64(attributeDict["duration"] ?? "0") ?? 0
                let sn = Int64(attributeDict["startNumber"] ?? "0") ?? 0
                if inRep {
                    if !initAttr.isEmpty { repInit = initAttr }
                    if !mediaAttr.isEmpty { repMedia = mediaAttr }
                    if ts > 0 { repTimescale = ts }
                    if dur > 0 { repDuration = dur }
                    if sn > 0 { repStartNumber = sn }
                } else if inAdapt {
                    if !initAttr.isEmpty { adaptInit = initAttr }
                    if !mediaAttr.isEmpty { adaptMedia = mediaAttr }
                    if ts > 0 { adaptTimescale = ts }
                    if dur > 0 { adaptDuration = dur }
                    if sn > 0 { adaptStartNumber = sn }
                }
            case "SegmentTimeline":
                inSegTimeline = true
                timelineForRep = inRep
                timelineCurrentTime = 0
                timelineCurrentNum = inRep ? (repStartNumber > 0 ? repStartNumber : adaptStartNumber) : adaptStartNumber
                if timelineForRep { repTimeline = [] } else { adaptTimeline = [] }
            case "S":
                guard inSegTimeline else { return }
                if let tStr = attributeDict["t"], let tVal = Int64(tStr) {
                    timelineCurrentTime = tVal
                }
                guard let dStr = attributeDict["d"], let dVal = Int64(dStr), dVal > 0 else { return }
                let rVal = Int(attributeDict["r"] ?? "0") ?? 0
                let repeatCount: Int
                if rVal < 0 {
                    // Open-ended repeat: cap at 12 segments for live safety
                    repeatCount = 6
                } else {
                    repeatCount = min(rVal, 2000)
                }
                for _ in 0...repeatCount {
                    let entry = DashSegEntry(time: timelineCurrentTime, duration: dVal, number: timelineCurrentNum)
                    if timelineForRep { repTimeline.append(entry) } else { adaptTimeline.append(entry) }
                    timelineCurrentTime += dVal
                    timelineCurrentNum += 1
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if collectingBaseUrlText {
                baseUrlBuffer += string
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let local = stripNamespace(elementName)
            switch local {
            case "BaseURL":
                collectingBaseUrlText = false
                let trimmed = baseUrlBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let parentBase: URL
                    switch baseUrlScope {
                    case "rep": parentBase = adaptBaseUrl ?? periodBaseUrl ?? mpdBaseUrl
                    case "adapt": parentBase = periodBaseUrl ?? mpdBaseUrl
                    case "period": parentBase = mpdBaseUrl
                    default: parentBase = mpdBaseUrl
                    }
                    if let resolved = URL(string: trimmed, relativeTo: parentBase)?.absoluteURL {
                        switch baseUrlScope {
                        case "rep": repBaseUrl = resolved
                        case "adapt": adaptBaseUrl = resolved
                        case "period": periodBaseUrl = resolved
                        default: mpdBaseUrl = resolved
                        }
                    }
                }
            case "SegmentTimeline":
                inSegTimeline = false
            case "Representation":
                guard inRep else { return }
                let finalMime = repMime.isEmpty ? adaptMime : repMime
                let finalCodecs = repCodecs.isEmpty ? adaptCodecs : repCodecs
                let finalFr = repFrameRate.isEmpty ? adaptFrameRate : repFrameRate
                let finalBase = repBaseUrl ?? adaptBaseUrl ?? periodBaseUrl ?? mpdBaseUrl
                let finalInit = repInit.isEmpty ? adaptInit : repInit
                let finalMedia = repMedia.isEmpty ? adaptMedia : repMedia
                let finalTs = repTimescale > 0 ? repTimescale : adaptTimescale
                let finalDur = repDuration > 0 ? repDuration : adaptDuration
                let finalSn = repStartNumber > 0 ? repStartNumber : adaptStartNumber
                let finalTimeline = repTimeline.isEmpty ? adaptTimeline : repTimeline
                let finalKid = repKid.isEmpty ? adaptKid : repKid

                let isVideo = finalMime.contains("video") || adaptContentType == "video" || (repWidth > 0 && repHeight > 0)
                let isAudio = !isVideo && (finalMime.contains("audio") || adaptContentType == "audio" || finalCodecs.lowercased().hasPrefix("mp4a") || finalCodecs.lowercased().hasPrefix("ec-3"))

                if !repId.isEmpty && !finalMedia.isEmpty && (isVideo || isAudio) {
                    let rep = DashRep(
                        id: repId,
                        isVideo: isVideo,
                        isAudio: isAudio,
                        mimeType: finalMime,
                        codecs: finalCodecs,
                        bandwidth: repBandwidth,
                        width: repWidth,
                        height: repHeight,
                        frameRate: finalFr,
                        lang: adaptLang,
                        baseUrl: finalBase,
                        initTemplate: finalInit,
                        mediaTemplate: finalMedia,
                        timescale: max(1, finalTs),
                        segDuration: finalDur,
                        startNumber: finalSn,
                        timeline: finalTimeline,
                        defaultKidHex: finalKid
                    )
                    if isVideo { videoReps.append(rep) }
                    else if isAudio { audioReps.append(rep) }
                }
                inRep = false
            case "AdaptationSet":
                inAdapt = false
            case "Period":
                insideFirstPeriod = false
            default:
                break
            }
        }

        func buildResult() -> ParsedMpd? {
            guard !videoReps.isEmpty || !audioReps.isEmpty else { return nil }
            return ParsedMpd(
                finalUrl: mpdUrl,
                isLive: isLive,
                minUpdatePeriod: minUpdatePeriod,
                availabilityStartTime: availabilityStartTime,
                publishTime: publishTime,
                videoReps: videoReps,
                audioReps: audioReps
            )
        }

        private func stripNamespace(_ name: String) -> String {
            if let colon = name.lastIndex(of: ":") {
                return String(name[name.index(after: colon)...])
            }
            return name
        }

        private func parseIsoDuration(_ raw: String) -> Double? {
            let s = raw.uppercased()
            guard s.hasPrefix("PT") else { return nil }
            var total = 0.0
            var num = ""
            for ch in s.dropFirst(2) {
                if ch.isNumber || ch == "." {
                    num.append(ch)
                } else {
                    let v = Double(num) ?? 0
                    num = ""
                    if ch == "H" { total += v * 3600 }
                    else if ch == "M" { total += v * 60 }
                    else if ch == "S" { total += v }
                }
            }
            return total > 0 ? total : nil
        }

        private func parseIsoDate(_ raw: String) -> Date? {
            let f1 = ISO8601DateFormatter()
            f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f1.date(from: raw) { return d }
            let f2 = ISO8601DateFormatter()
            f2.formatOptions = [.withInternetDateTime]
            return f2.date(from: raw)
        }
    }
}
