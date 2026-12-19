import Foundation

/// Swift port of LuXuBu TV PngUnwrapper (Android BackendFailover.unwrapPngMedia v1.0.15 parity).
/// Strips leading fake-PNG image headers (both legacy post-IEND disguised segments AND Film4k
/// APNG custom `raWa` multi-100MB chunks) and tracks per-URL media layouts so HTTP 206 Range
/// resumes translate cleanly without feeding trailing 16B PNG CRC+IEND bytes to AVPlayer.
public struct PngUnwrapResult: Sendable {
    public let data: Data
    public let wasUnwrapped: Bool
    public let isEmptyPngStub: Bool
    public let detectedMime: String?
    public let mediaOffset: Int
    public let mediaLength: Int64 // > 0 for APNG raWa exact payload length, -1 for legacy post-IEND
    public let isRaWa: Bool
    public let stubBytes: Int

    public init(
        data: Data,
        wasUnwrapped: Bool,
        isEmptyPngStub: Bool,
        detectedMime: String?,
        mediaOffset: Int = 0,
        mediaLength: Int64 = -1,
        isRaWa: Bool = false,
        stubBytes: Int = 0
    ) {
        self.data = data
        self.wasUnwrapped = wasUnwrapped
        self.isEmptyPngStub = isEmptyPngStub
        self.detectedMime = detectedMime
        self.mediaOffset = mediaOffset
        self.mediaLength = mediaLength
        self.isRaWa = isRaWa
        self.stubBytes = stubBytes
    }
}

public struct PngStreamingPrefixResult: Sendable {
    public let mediaOffset: Int
    public let mediaLength: Int64 // > 0 for APNG raWa exact payload length, -1 for legacy post-IEND
    public let wasUnwrapped: Bool
    public let isEmptyPngStub: Bool
    public let isRaWa: Bool
    public let detectedMime: String?
    public let stubBytes: Int

    public init(
        mediaOffset: Int,
        mediaLength: Int64 = -1,
        wasUnwrapped: Bool,
        isEmptyPngStub: Bool,
        isRaWa: Bool = false,
        detectedMime: String?,
        stubBytes: Int = 0
    ) {
        self.mediaOffset = mediaOffset
        self.mediaLength = mediaLength
        self.wasUnwrapped = wasUnwrapped
        self.isEmptyPngStub = isEmptyPngStub
        self.isRaWa = isRaWa
        self.detectedMime = detectedMime
        self.stubBytes = stubBytes
    }
}

public struct PngMediaLayout: Sendable {
    public let offset: Int
    public let mediaLength: Int64 // > 0 for APNG raWa, -1 for legacy post-IEND

    public init(offset: Int, mediaLength: Int64) {
        self.offset = offset
        self.mediaLength = mediaLength
    }
}

public struct TranslatedPngRange: Sendable {
    public let upstreamRangeHeader: String
    public let mediaStart: Int64
    public let mediaEnd: Int64?
    public let mediaTotal: Int64? // > 0 when raWa layout knows exact media length
    public let clampedLength: Int64? // exact byte limit to prevent trailing 16B CRC+IEND leak
}

public enum PngUnwrapper {
    private static let pngSig: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let mediaScanWindow = 4096
    private static let maxLegacyChunkLen: Int64 = 131_072
    private static let maxLayoutCacheEntries = 256

    private static let cacheLock = NSLock()
    private static var layoutCache: [String: PngMediaLayout] = [:]
    private static var layoutOrder: [String] = []

    // MARK: - Layout Cache & HTTP Range Translation (clampPngResumeStream Parity)

    public static func recordMediaLayout(url: String?, mediaOffset: Int, mediaLength: Int64) {
        guard mediaOffset > 0, let raw = url?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        layoutCache[raw] = PngMediaLayout(offset: mediaOffset, mediaLength: mediaLength)
        if let idx = layoutOrder.firstIndex(of: raw) {
            layoutOrder.remove(at: idx)
        }
        layoutOrder.append(raw)
        while layoutOrder.count > maxLayoutCacheEntries {
            let evicted = layoutOrder.removeFirst()
            layoutCache.removeValue(forKey: evicted)
        }
    }

    public static func getMediaLayout(url: String?) -> PngMediaLayout? {
        guard let raw = url?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return layoutCache[raw]
    }

    /// Translates a media-space byte offset (>0) back into raw HTTP file space for segments
    /// previously observed with a PNG prefix (legacy 1x1 PNG or Film4k APNG `raWa`).
    public static func adjustPngRangePosition(url: String?, position: Int64) -> Int64 {
        guard position > 0, let layout = getMediaLayout(url: url), layout.offset > 0 else { return position }
        let delta = Int64(layout.offset)
        return position <= Int64.max - delta ? position + delta : position
    }

    /// Translates an incoming HTTP `Range: bytes=start-end` header in media-space to upstream raw PNG-space
    /// and computes the exact clamped remaining length so trailing 16B `CRC+IEND` bytes are never forwarded.
    public static func translateRangeHeader(url: String?, rangeHeader: String) -> TranslatedPngRange? {
        guard let layout = getMediaLayout(url: url), layout.offset > 0 else { return nil }
        let lower = rangeHeader.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard lower.hasPrefix("bytes=") else { return nil }
        let spec = String(lower.dropFirst("bytes=".count)).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, let reqStart = Int64(parts[0]), reqStart >= 0 else { return nil }

        let offset = Int64(layout.offset)
        let rawStart = reqStart + offset
        let reqEndOpt: Int64? = parts[1].isEmpty ? nil : Int64(parts[1])

        if layout.mediaLength > 0 {
            if reqStart >= layout.mediaLength {
                return nil
            }
            let maxMediaEnd = layout.mediaLength - 1
            let clampedMediaEnd = reqEndOpt.map { min($0, maxMediaEnd) } ?? maxMediaEnd
            guard clampedMediaEnd >= reqStart else { return nil }
            let rawEnd = clampedMediaEnd + offset
            let clampedLen = clampedMediaEnd - reqStart + 1
            return TranslatedPngRange(
                upstreamRangeHeader: "bytes=\(rawStart)-\(rawEnd)",
                mediaStart: reqStart,
                mediaEnd: clampedMediaEnd,
                mediaTotal: layout.mediaLength,
                clampedLength: clampedLen
            )
        } else {
            if let reqEnd = reqEndOpt, reqEnd >= reqStart {
                let rawEnd = reqEnd + offset
                return TranslatedPngRange(
                    upstreamRangeHeader: "bytes=\(rawStart)-\(rawEnd)",
                    mediaStart: reqStart,
                    mediaEnd: reqEnd,
                    mediaTotal: nil,
                    clampedLength: reqEnd - reqStart + 1
                )
            }
            return TranslatedPngRange(
                upstreamRangeHeader: "bytes=\(rawStart)-",
                mediaStart: reqStart,
                mediaEnd: nil,
                mediaTotal: nil,
                clampedLength: nil
            )
        }
    }

    /// Clamps a mid-segment HTTP Range resume buffer (`originalMediaPos > 0`) on a cached APNG `raWa`
    /// segment so trailing PNG chunk CRC + IEND bytes (16 bytes) are never fed to AVPlayer's fMP4 parser.
    public static func clampPngResumeStream(url: String?, originalMediaPos: Int64, data: Data) -> Data {
        guard originalMediaPos > 0, let layout = getMediaLayout(url: url), layout.mediaLength > 0 else {
            return data
        }
        let maxRemaining = max(Int64(0), layout.mediaLength - originalMediaPos)
        if Int64(data.count) <= maxRemaining {
            return data
        }
        return data.prefix(Int(maxRemaining))
    }

    // MARK: - Zero-Copy Streaming Prefix Analyzer (APNG raWa + Legacy Post-IEND)

    public static func analyzeStreamingPrefix(_ prefix: Data, isCompleteFile: Bool, url: String? = nil) -> PngStreamingPrefixResult {
        let count = prefix.count
        guard count >= 8 else {
            return PngStreamingPrefixResult(mediaOffset: 0, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
        }
        return prefix.withUnsafeBytes { rawBuf -> PngStreamingPrefixResult in
            guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return PngStreamingPrefixResult(mediaOffset: 0, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
            }
            for i in 0..<8 {
                if ptr[i] != pngSig[i] {
                    return PngStreamingPrefixResult(mediaOffset: 0, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
                }
            }

            switch scanPngChunks(ptr, len: count) {
            case .raWa(let dataStart, let chunkLen):
                guard chunkLen > 0 else {
                    return PngStreamingPrefixResult(
                        mediaOffset: count,
                        mediaLength: 0,
                        wasUnwrapped: true,
                        isEmptyPngStub: true,
                        isRaWa: true,
                        detectedMime: "video/mp4",
                        stubBytes: count
                    )
                }
                recordMediaLayout(url: url, mediaOffset: dataStart, mediaLength: chunkLen)
                let mime = dataStart < count ? detectMimeAt(ptr, pos: dataStart, len: count) : "video/mp4"
                return PngStreamingPrefixResult(
                    mediaOffset: dataStart,
                    mediaLength: chunkLen,
                    wasUnwrapped: true,
                    isEmptyPngStub: false,
                    isRaWa: true,
                    detectedMime: mime
                )

            case .iend(let iendEnd):
                if iendEnd < count {
                    if let mediaOffset = findMediaPayloadOffset(ptr, offset: iendEnd, len: count) {
                        recordMediaLayout(url: url, mediaOffset: mediaOffset, mediaLength: -1)
                        let mime = detectMimeAt(ptr, pos: mediaOffset, len: count)
                        return PngStreamingPrefixResult(
                            mediaOffset: mediaOffset,
                            mediaLength: -1,
                            wasUnwrapped: true,
                            isEmptyPngStub: false,
                            isRaWa: false,
                            detectedMime: mime
                        )
                    }
                    return PngStreamingPrefixResult(mediaOffset: 0, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
                }
                if isCompleteFile && count == iendEnd && count <= 256 {
                    return PngStreamingPrefixResult(
                        mediaOffset: count,
                        mediaLength: 0,
                        wasUnwrapped: true,
                        isEmptyPngStub: true,
                        isRaWa: false,
                        detectedMime: "video/mp4",
                        stubBytes: count
                    )
                }
                return PngStreamingPrefixResult(mediaOffset: 0, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)

            case .none:
                return PngStreamingPrefixResult(mediaOffset: 0, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
            }
        }
    }

    // MARK: - Buffered Unwrapper (APNG raWa + Legacy Post-IEND)

    public static func unwrapIfNeeded(_ input: Data, url: String? = nil) -> PngUnwrapResult {
        let count = input.count
        guard count >= 8 else {
            return PngUnwrapResult(data: input, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
        }

        return input.withUnsafeBytes { rawBuf -> PngUnwrapResult in
            guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return PngUnwrapResult(data: input, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
            }
            for i in 0..<8 {
                if ptr[i] != pngSig[i] {
                    return PngUnwrapResult(data: input, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
                }
            }

            switch scanPngChunks(ptr, len: count) {
            case .raWa(let dataStart, let chunkLen):
                guard chunkLen > 0, dataStart < count else {
                    return PngUnwrapResult(
                        data: Data(),
                        wasUnwrapped: true,
                        isEmptyPngStub: true,
                        detectedMime: "video/mp4",
                        mediaOffset: dataStart,
                        mediaLength: 0,
                        isRaWa: true,
                        stubBytes: count
                    )
                }
                recordMediaLayout(url: url, mediaOffset: dataStart, mediaLength: chunkLen)
                let end = min(count, dataStart + Int(min(chunkLen, Int64(count - dataStart))))
                let stripped = input.subdata(in: dataStart..<end)
                let mime = detectMimeAt(ptr, pos: dataStart, len: end)
                return PngUnwrapResult(
                    data: stripped,
                    wasUnwrapped: true,
                    isEmptyPngStub: false,
                    detectedMime: mime,
                    mediaOffset: dataStart,
                    mediaLength: chunkLen,
                    isRaWa: true
                )

            case .iend(let iendEnd):
                if iendEnd < count {
                    if let mediaOffset = findMediaPayloadOffset(ptr, offset: iendEnd, len: count) {
                        recordMediaLayout(url: url, mediaOffset: mediaOffset, mediaLength: -1)
                        let stripped = input.subdata(in: mediaOffset..<count)
                        let mime = detectMimeAt(ptr, pos: mediaOffset, len: count)
                        return PngUnwrapResult(
                            data: stripped,
                            wasUnwrapped: true,
                            isEmptyPngStub: false,
                            detectedMime: mime,
                            mediaOffset: mediaOffset,
                            mediaLength: -1,
                            isRaWa: false
                        )
                    }
                    return PngUnwrapResult(data: input, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
                }

                // Standalone 1x1 PNG stub (e.g. film4k / TikTok CDN 67-byte empty segment with 0 payload bytes after IEND)
                if count == iendEnd && count <= 256 {
                    return PngUnwrapResult(
                        data: Data(),
                        wasUnwrapped: true,
                        isEmptyPngStub: true,
                        detectedMime: "video/mp4",
                        mediaOffset: count,
                        mediaLength: 0,
                        isRaWa: false,
                        stubBytes: count
                    )
                }
                return PngUnwrapResult(data: input, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)

            case .none:
                return PngUnwrapResult(data: input, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
            }
        }
    }

    // MARK: - Chunk Scanner (supports multi-100MB APNG `raWa` chunks & legacy `IEND`)

    private enum PngScanOutcome {
        case none
        case iend(Int)
        case raWa(dataStart: Int, chunkLen: Int64)
    }

    private static func scanPngChunks(_ buf: UnsafePointer<UInt8>, len: Int) -> PngScanOutcome {
        var pos = 8
        while pos + 8 <= len {
            let chunkLen = (Int64(buf[pos]) << 24)
                | (Int64(buf[pos + 1]) << 16)
                | (Int64(buf[pos + 2]) << 8)
                | Int64(buf[pos + 3])
            for i in 4..<8 {
                let c = buf[pos + i]
                let isAlpha = (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
                if !isAlpha { return .none }
            }
            // APNG custom 'raWa' chunk (raw fMP4 payload inside PNG) — no 131072B cap!
            if buf[pos + 4] == 0x72 && buf[pos + 5] == 0x61
                && buf[pos + 6] == 0x57 && buf[pos + 7] == 0x61 {
                return .raWa(dataStart: pos + 8, chunkLen: chunkLen)
            }
            if chunkLen < 0 || chunkLen > maxLegacyChunkLen { return .none }
            let next64 = Int64(pos) + 12 + chunkLen
            if next64 > Int64(len) { return .none }
            let isIend = buf[pos + 4] == 0x49 && buf[pos + 5] == 0x45
                && buf[pos + 6] == 0x4E && buf[pos + 7] == 0x44
            pos = Int(next64)
            if isIend { return .iend(pos) }
        }
        return .none
    }

    private static func findMediaPayloadOffset(_ buf: UnsafePointer<UInt8>, offset: Int, len: Int) -> Int? {
        guard offset >= 0 && offset < len else { return nil }
        var pos = offset
        while pos < len {
            let b = buf[pos]
            if b == 0xFF {
                if pos + 1 < len && (buf[pos + 1] & 0xF6) == 0xF0 { break }
                pos += 1
                continue
            }
            if b == 0x00 {
                if isFmp4BoxHeader(buf, pos: pos, len: len) { break }
                pos += 1
                continue
            }
            break
        }
        if pos < len && matchesMediaStart(buf, pos: pos, len: len) {
            return pos
        }
        let scanLimit = min(len, offset + min(512, mediaScanWindow))
        var i = offset
        while i < scanLimit {
            if matchesStrongMediaSync(buf, pos: i, len: len) {
                return i
            }
            i += 1
        }
        return nil
    }

    private static func matchesMediaStart(_ buf: UnsafePointer<UInt8>, pos: Int, len: Int) -> Bool {
        let b0 = buf[pos]
        if b0 == 0x47 {
            if pos + 188 < len { return buf[pos + 188] == 0x47 }
            return (len - pos) >= 188
        }
        if isFmp4BoxHeader(buf, pos: pos, len: len) { return true }
        if b0 == 0x1A && pos + 3 < len && buf[pos + 1] == 0x45 && buf[pos + 2] == 0xDF && buf[pos + 3] == 0xA3 {
            return true
        }
        if b0 == 0x49 && pos + 9 < len && buf[pos + 1] == 0x44 && buf[pos + 2] == 0x33 { // ID3
            return true
        }
        if b0 == 0xFF && pos + 6 < len && (buf[pos + 1] & 0xF6) == 0xF0 {
            let frameLen = ((Int(buf[pos + 3]) & 0x03) << 11)
                | (Int(buf[pos + 4]) << 3)
                | ((Int(buf[pos + 5]) & 0xE0) >> 5)
            if frameLen >= 7 && pos + frameLen + 1 < len {
                return buf[pos + frameLen] == 0xFF && (buf[pos + frameLen + 1] & 0xF6) == 0xF0
            }
            return frameLen >= 7 && pos + frameLen <= len
        }
        // #EXTM3U
        if b0 == 0x23 && pos + 6 < len && buf[pos + 1] == 0x45 && buf[pos + 2] == 0x58
            && buf[pos + 3] == 0x54 && buf[pos + 4] == 0x4D && buf[pos + 5] == 0x33 && buf[pos + 6] == 0x55 {
            return true
        }
        // WEBVTT
        if b0 == 0x57 && pos + 5 < len && buf[pos + 1] == 0x45 && buf[pos + 2] == 0x42
            && buf[pos + 3] == 0x56 && buf[pos + 4] == 0x54 && buf[pos + 5] == 0x54 {
            return true
        }
        return false
    }

    private static func matchesStrongMediaSync(_ buf: UnsafePointer<UInt8>, pos: Int, len: Int) -> Bool {
        if buf[pos] == 0x47 {
            if pos + 376 < len { return buf[pos + 188] == 0x47 && buf[pos + 376] == 0x47 }
            if pos + 188 < len { return buf[pos + 188] == 0x47 }
            return (len - pos) == 188
        }
        return isFmp4BoxHeader(buf, pos: pos, len: len)
    }

    private static func detectMimeAt(_ buf: UnsafePointer<UInt8>, pos: Int, len: Int) -> String {
        guard pos >= 0 && pos < len else { return "application/octet-stream" }
        if isFmp4BoxHeader(buf, pos: pos, len: len) { return "video/mp4" }
        let b0 = buf[pos]
        if b0 == 0x47 { return "video/mp2t" }
        if b0 == 0x1A && pos + 3 < len && buf[pos + 1] == 0x45 && buf[pos + 2] == 0xDF && buf[pos + 3] == 0xA3 {
            return "video/webm"
        }
        if b0 == 0x49 && pos + 2 < len && buf[pos + 1] == 0x44 && buf[pos + 2] == 0x33 {
            return "audio/aac"
        }
        if b0 == 0xFF && pos + 1 < len && (buf[pos + 1] & 0xF6) == 0xF0 {
            return "audio/aac"
        }
        if b0 == 0x57 && pos + 5 < len && buf[pos + 1] == 0x45 && buf[pos + 2] == 0x42
            && buf[pos + 3] == 0x56 && buf[pos + 4] == 0x54 && buf[pos + 5] == 0x54 {
            return "text/vtt"
        }
        if b0 == 0x23 && pos + 6 < len && buf[pos + 1] == 0x45 && buf[pos + 2] == 0x58
            && buf[pos + 3] == 0x54 && buf[pos + 4] == 0x4D && buf[pos + 5] == 0x33 && buf[pos + 6] == 0x55 {
            return "application/vnd.apple.mpegurl"
        }
        return "video/mp2t"
    }

    private static func isFmp4BoxHeader(_ buf: UnsafePointer<UInt8>, pos: Int, len: Int) -> Bool {
        guard pos + 8 <= len else { return false }
        let boxSize = (UInt64(buf[pos]) << 24)
            | (UInt64(buf[pos + 1]) << 16)
            | (UInt64(buf[pos + 2]) << 8)
            | UInt64(buf[pos + 3])
        if boxSize < 8 || boxSize > 64 * 1024 * 1024 { return false }
        let c4 = buf[pos + 4], c5 = buf[pos + 5], c6 = buf[pos + 6], c7 = buf[pos + 7]
        let tag = String(bytes: [c4, c5, c6, c7], encoding: .ascii) ?? ""
        switch tag {
        case "ftyp", "styp", "moof", "moov", "sidx", "mdat", "free", "emsg", "prft", "skip":
            return true
        default:
            return false
        }
    }
}
