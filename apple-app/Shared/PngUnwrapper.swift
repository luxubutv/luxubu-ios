import Foundation

/// Swift port of LuXuBu TV PngUnwrapper (Android BackendFailover.unwrapPngMedia / Windows PngUnwrapper.cs).
/// Strips leading fake-PNG image headers (including 67-byte 1x1 PNG stubs and padding) from disguised
/// MPEG-TS / fMP4 / WebM / ID3 / ADTS / WebVTT / HLS segments before passing bytes to AVPlayer.
public struct PngUnwrapResult: Sendable {
    public let data: Data
    public let wasUnwrapped: Bool
    public let isEmptyPngStub: Bool
    public let detectedMime: String?
}

public struct PngStreamingPrefixResult: Sendable {
    public let mediaOffset: Int
    public let wasUnwrapped: Bool
    public let isEmptyPngStub: Bool
    public let detectedMime: String?
}

public enum PngUnwrapper {
    private static let pngSig: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let mediaScanWindow = 4096

    /// Zero-copy streaming prefix analyzer (inspects only the first 4–16 KB of a segment).
    /// Enables streaming 50+ MB Film4k/VSMOV fake-PNG segments straight to AVPlayer with ~0.15s TTFB
    /// and ~64 KB RAM instead of buffering full segments in memory (fixes CoreMediaErrorDomain -12889).
    public static func analyzeStreamingPrefix(_ prefix: Data, isCompleteFile: Bool) -> PngStreamingPrefixResult {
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
            guard let iendEnd = findPngEnd(ptr, len: count) else {
                return PngStreamingPrefixResult(mediaOffset: 0, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
            }
            if iendEnd < count {
                if let mediaOffset = findMediaPayloadOffset(ptr, offset: iendEnd, len: count) {
                    let mime = detectMimeAt(ptr, pos: mediaOffset, len: count)
                    return PngStreamingPrefixResult(mediaOffset: mediaOffset, wasUnwrapped: true, isEmptyPngStub: false, detectedMime: mime)
                }
                return PngStreamingPrefixResult(mediaOffset: 0, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
            }
            if isCompleteFile && count == iendEnd && count <= 256 {
                return PngStreamingPrefixResult(mediaOffset: count, wasUnwrapped: true, isEmptyPngStub: true, detectedMime: "video/mp4")
            }
            return PngStreamingPrefixResult(mediaOffset: 0, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
        }
    }

    public static func unwrapIfNeeded(_ input: Data) -> PngUnwrapResult {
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

            guard let iendEnd = findPngEnd(ptr, len: count) else {
                return PngUnwrapResult(data: input, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
            }

            if iendEnd < count {
                if let mediaOffset = findMediaPayloadOffset(ptr, offset: iendEnd, len: count) {
                    let stripped = input.subdata(in: mediaOffset..<count)
                    let mime = detectMimeAt(ptr, pos: mediaOffset, len: count)
                    return PngUnwrapResult(data: stripped, wasUnwrapped: true, isEmptyPngStub: false, detectedMime: mime)
                }
                return PngUnwrapResult(data: input, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
            }

            // Standalone 1x1 PNG stub (e.g. film4k / TikTok CDN 67-byte empty segment with 0 payload bytes after IEND)
            if count == iendEnd && count <= 256 {
                return PngUnwrapResult(data: Data(), wasUnwrapped: true, isEmptyPngStub: true, detectedMime: "video/mp4")
            }

            return PngUnwrapResult(data: input, wasUnwrapped: false, isEmptyPngStub: false, detectedMime: nil)
        }
    }

    private static func findPngEnd(_ buf: UnsafePointer<UInt8>, len: Int) -> Int? {
        var pos = 8
        while pos + 12 <= len {
            let chunkLen = (Int(buf[pos]) << 24)
                | (Int(buf[pos + 1]) << 16)
                | (Int(buf[pos + 2]) << 8)
                | Int(buf[pos + 3])
            if chunkLen < 0 || chunkLen > 131_072 { return nil }
            for i in 4..<8 {
                let c = buf[pos + i]
                let isAlpha = (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
                if !isAlpha { return nil }
            }
            let next = pos + 12 + chunkLen
            if next > len { return nil }
            let isIend = buf[pos + 4] == 0x49 && buf[pos + 5] == 0x45
                && buf[pos + 6] == 0x4E && buf[pos + 7] == 0x44
            pos = next
            if isIend { return pos }
        }
        return nil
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
        case "ftyp", "styp", "moof", "moov", "sidx", "mdat", "free", "emsg":
            return true
        default:
            return false
        }
    }
}
