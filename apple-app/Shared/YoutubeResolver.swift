import Foundation
#if canImport(UIKit)
import UIKit
#endif

public struct YoutubeAdaptiveTrack: Sendable {
    public let itag: Int
    public let url: URL
    public let mimeType: String
    public let codecs: String
    public let width: Int
    public let height: Int
    public let bandwidth: Int
    public let initStart: Int64
    public let initEnd: Int64
    public let indexStart: Int64
    public let indexEnd: Int64
    public let contentLength: Int64
    public let durationMs: Int64
    public let isAudio: Bool
}

public struct YoutubeAdaptiveBundle: Sendable {
    public let videoId: String
    public let userAgent: String
    public let videoTracks: [YoutubeAdaptiveTrack]
    public let audioTrack: YoutubeAdaptiveTrack
}

public struct YoutubeTvResolution: Sendable {
    public let hlsUrl: URL?
    public let adaptive: YoutubeAdaptiveBundle?
    public let progressiveUrl: URL?
    public let hlsUserAgent: String
    public let progressiveUserAgent: String
}

/// YouTube URL parser & hybrid resolver for iOS / iPad / Apple TV (Phim AI, Karaoke, Highlight).
/// - Layer 1 (Native AVPlayer HLS): InnerTube IOS (with visitorData) hlsManifestUrl when YouTube serves verified HLS
///   (gives full 4K/2K/1080p/720p/480p/360p/240p/144p native AVPlayer playback + AirPlay + PiP).
/// - Layer 2 (Apple TV tvOS HD Adaptive fMP4): InnerTube IOS (with visitorData) avc1 + mp4a adaptive tracks
///   synthesized into a standard Apple HLS v7 BYTERANGE fMP4 playlist via LocalProxyServer (1080p/720p/480p/360p!).
/// - Layer 3 (Apple TV tvOS Guaranteed Progressive MP4): verified ANDROID_VR 1.71.26 (with visitorData) MP4
///   proxied over /proxy/video.mp4 with HEAD -> GET Range:0-0 translation so 100% of videos play without unknown error.
/// - Layer 4 (iOS/iPad WKWebView): dedicated HTTPS player page (https://tvluxubu.pages.dev/yt-player.html).
public actor YoutubeResolver {
    public static let shared = YoutubeResolver()

    public static let iosPlayerBaseUrl = "https://tvluxubu.pages.dev/yt-player.html"
    public static let desktopSafariUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"
    private static let iosInnerTubeUA = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
    private static let vrInnerTubeUA = "com.google.android.apps.youtube.vr.oculus/1.71.26 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"

    private let session: URLSession
    private var cachedVisitorData: String = ""
    private var visitorFetchedAt: Date = .distantPast

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 15
        self.session = URLSession(configuration: cfg)
    }

    @MainActor
    public static func preferredWebViewUserAgent() -> String {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
            return desktopSafariUA
        }
        let ver = UIDevice.current.systemVersion
        let verUnderscore = ver.replacingOccurrences(of: ".", with: "_")
        let parts = ver.split(separator: ".")
        let majorMinor = parts.count >= 2 ? "\(parts[0]).\(parts[1])" : (parts.first.map(String.init) ?? "16.0")
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(verUnderscore) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(majorMinor) Mobile/15E148 Safari/604.1"
        #else
        return desktopSafariUA
        #endif
    }

    private static let ytBaseIdRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?:youtube\.com/embed/|youtu\.be/|youtube\.com/shorts/|youtube\.com/live/)([A-Za-z0-9_-]{11})"#, options: .caseInsensitive),
        try! NSRegularExpression(pattern: #"[?&]v=([A-Za-z0-9_-]{11})"#, options: .caseInsensitive),
        try! NSRegularExpression(pattern: #"[?&]yt=([A-Za-z0-9_-]{11})"#, options: .caseInsensitive)
    ]
    private static let ytEventIdRegex = try! NSRegularExpression(pattern: #"[?&]event=([A-Za-z0-9_-]{11})"#, options: .caseInsensitive)
    private static let codecsRegex = try! NSRegularExpression(pattern: #"codecs="([^"]+)""#, options: .caseInsensitive)
    private static let visitorDataRegex = try! NSRegularExpression(pattern: #""(Cg[A-Za-z0-9_%-]{16,})""#)

    public static func extractVideoId(from rawUrl: String) -> String? {
        let ns = rawUrl as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        for re in ytBaseIdRegexes {
            if let m = re.firstMatch(in: rawUrl, range: fullRange), m.numberOfRanges >= 2 {
                return ns.substring(with: m.range(at: 1))
            }
        }
        if rawUrl.contains("highlight-youtube.html") || rawUrl.contains("provider=yt") {
            if let m = ytEventIdRegex.firstMatch(in: rawUrl, range: fullRange), m.numberOfRanges >= 2 {
                return ns.substring(with: m.range(at: 1))
            }
        }
        return nil
    }

    public static func iosPlayerURL(
        videoId: String,
        hideControls: Bool = true,
        quality: String? = nil,
        startSeconds: Int = 0
    ) -> URL? {
        guard !videoId.isEmpty else { return nil }
        var parts = ["v=\(videoId)"]
        if hideControls { parts.append("controls=0") }
        if let q = quality, !q.isEmpty, q != "auto", q != "default" {
            parts.append("vq=\(q)")
        }
        if startSeconds > 0 {
            parts.append("start=\(startSeconds)")
        }
        return URL(string: "\(iosPlayerBaseUrl)?\(parts.joined(separator: "&"))")
    }

    public static func qualityOptions(fromYouTubeLevels levels: [String]) -> [StreamQualityOption] {
        let map: [String: (String, String, Int)] = [
            "highres": ("UHD 4K", "UHD 4K", 2160),
            "hd2160": ("UHD 4K", "UHD 4K", 2160),
            "hd1440": ("QHD 2K", "QHD 2K", 1440),
            "hd1080": ("FHD 1080p", "FHD 1080p", 1080),
            "hd720": ("HD 720p", "HD 720p", 720),
            "large": ("SD 480p", "SD 480p", 480),
            "medium": ("SD 360p", "SD 360p", 360),
            "small": ("SD 240p", "SD 240p", 240),
            "tiny": ("SD 144p", "SD 144p", 144)
        ]
        var out: [StreamQualityOption] = [.auto]
        var seen = Set<String>()
        for raw in levels {
            let key = raw.lowercased()
            if key == "auto" || key == "default" || seen.contains(key) { continue }
            if let info = map[key] {
                seen.insert(key)
                out.append(StreamQualityOption(
                    id: key,
                    label: info.0,
                    shortLabel: info.1,
                    minDimension: info.2,
                    bandwidth: 0,
                    variantIndex: -1
                ))
            }
        }
        if out.count <= 2 {
            let defaults: [(String, String, String, Int)] = [
                ("hd1080", "FHD 1080p", "FHD 1080p", 1080),
                ("hd720", "HD 720p", "HD 720p", 720),
                ("large", "SD 480p", "SD 480p", 480),
                ("medium", "SD 360p", "SD 360p", 360),
                ("small", "SD 240p", "SD 240p", 240)
            ]
            for d in defaults where !seen.contains(d.0) {
                seen.insert(d.0)
                out.append(StreamQualityOption(id: d.0, label: d.1, shortLabel: d.2, minDimension: d.3, bandwidth: 0, variantIndex: -1))
            }
        }
        let sorted = out.dropFirst().sorted { $0.minDimension > $1.minDimension }
        return [.auto] + sorted
    }

    private func fetchIosPlayerJson(videoId: String) async -> [String: Any]? {
        guard let apiUrl = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            return nil
        }
        let vd = await fetchVisitorData()
        var client: [String: Any] = [
            "clientName": "IOS",
            "clientVersion": "20.10.4",
            "deviceMake": "Apple",
            "deviceModel": "iPhone16,2",
            "osName": "iPhone",
            "osVersion": "18.3.2.22D82",
            "hl": "vi",
            "gl": "VN"
        ]
        if !vd.isEmpty { client["visitorData"] = vd }
        let bodyObj: [String: Any] = [
            "videoId": videoId,
            "context": ["client": client],
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj) else { return nil }

        var req = URLRequest(url: apiUrl)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.timeoutInterval = 7
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.iosInnerTubeUA, forHTTPHeaderField: "User-Agent")
        req.setValue("5", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue("20.10.4", forHTTPHeaderField: "X-YouTube-Client-Version")
        if !vd.isEmpty { req.setValue(vd, forHTTPHeaderField: "X-Goog-Visitor-Id") }

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json
    }

    private func verifyHlsManifest(_ hlsUrl: URL, userAgent: String) async -> Bool {
        var checkReq = URLRequest(url: hlsUrl)
        checkReq.httpMethod = "GET"
        checkReq.timeoutInterval = 6
        checkReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (mData, mResp) = try? await session.data(for: checkReq),
              let mHttp = mResp as? HTTPURLResponse, (200..<300).contains(mHttp.statusCode),
              let head = String(data: mData.prefix(32), encoding: .utf8),
              head.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
            return false
        }
        return true
    }

    /// Verifies a googlevideo.com URL via a tiny 2-byte GET Range probe (never HEAD, which YouTube rejects with 403).
    private func verifyRangeReachable(_ url: URL, userAgent: String) async -> Bool {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 6
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        guard let (_, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse else {
            return false
        }
        return http.statusCode == 200 || http.statusCode == 206
    }

    /// Tries to resolve a verified native HLS master manifest from YouTube InnerTube IOS (with visitorData).
    public func resolveVerifiedHlsUrl(videoId: String) async -> URL? {
        guard let json = await fetchIosPlayerJson(videoId: videoId),
              let streamingData = json["streamingData"] as? [String: Any],
              let hlsStr = streamingData["hlsManifestUrl"] as? String,
              let hlsUrl = URL(string: hlsStr) else {
            return nil
        }
        return await verifyHlsManifest(hlsUrl, userAgent: Self.iosInnerTubeUA) ? hlsUrl : nil
    }

    /// Full multi-tier resolver for Apple TV (tvOS):
    /// 1) Verified IOS InnerTube HLS (full adaptive up to 1080p/4K)
    /// 2) Verified IOS InnerTube Adaptive fMP4 (avc1 1080p/720p/480p/360p + mp4a AAC -> HLS v7 BYTERANGE)
    /// 3) Verified ANDROID_VR 1.71.26 progressive MP4 fallback (proxied over /proxy/video.mp4)
    public func resolveForTv(videoId: String) async -> YoutubeTvResolution? {
        var verifiedHls: URL? = nil
        var adaptiveBundle: YoutubeAdaptiveBundle? = nil

        if let json = await fetchIosPlayerJson(videoId: videoId),
           let streamingData = json["streamingData"] as? [String: Any] {
            if let hlsStr = streamingData["hlsManifestUrl"] as? String,
               let hlsUrl = URL(string: hlsStr),
               await verifyHlsManifest(hlsUrl, userAgent: Self.iosInnerTubeUA) {
                verifiedHls = hlsUrl
            }
            if verifiedHls == nil, let adap = parseAdaptiveBundle(videoId: videoId, streamingData: streamingData) {
                if let sample = adap.videoTracks.first,
                   await verifyRangeReachable(sample.url, userAgent: Self.iosInnerTubeUA),
                   await verifyRangeReachable(adap.audioTrack.url, userAgent: Self.iosInnerTubeUA) {
                    adaptiveBundle = adap
                }
            }
        }

        if let verifiedHls {
            return YoutubeTvResolution(
                hlsUrl: verifiedHls,
                adaptive: nil,
                progressiveUrl: nil,
                hlsUserAgent: Self.iosInnerTubeUA,
                progressiveUserAgent: Self.vrInnerTubeUA
            )
        }

        // Also resolve progressive MP4 fallback (used immediately if adaptive is unavailable, or as runtime fallback)
        let vrRes = await resolveAndroidVrStream(videoId: videoId)
        if let vrHls = vrRes.hlsUrl {
            return YoutubeTvResolution(
                hlsUrl: vrHls,
                adaptive: adaptiveBundle,
                progressiveUrl: vrRes.progressiveUrl,
                hlsUserAgent: Self.vrInnerTubeUA,
                progressiveUserAgent: Self.vrInnerTubeUA
            )
        }

        if adaptiveBundle != nil || vrRes.progressiveUrl != nil {
            return YoutubeTvResolution(
                hlsUrl: nil,
                adaptive: adaptiveBundle,
                progressiveUrl: vrRes.progressiveUrl,
                hlsUserAgent: Self.iosInnerTubeUA,
                progressiveUserAgent: Self.vrInnerTubeUA
            )
        }
        return nil
    }

    public func resolveStreamUrl(videoId: String) async -> (url: URL, userAgent: String, isHls: Bool)? {
        if let hls = await resolveVerifiedHlsUrl(videoId: videoId) {
            return (hls, Self.iosInnerTubeUA, true)
        }
        let vr = await resolveAndroidVrStream(videoId: videoId)
        if let vrHls = vr.hlsUrl {
            return (vrHls, Self.vrInnerTubeUA, true)
        }
        if let vrMp4 = vr.progressiveUrl {
            return (vrMp4, Self.vrInnerTubeUA, false)
        }
        return nil
    }

    private func parseInt64(_ raw: Any?) -> Int64 {
        if let n = raw as? Int64 { return n }
        if let n = raw as? Int { return Int64(n) }
        if let n = raw as? NSNumber { return n.int64Value }
        if let s = raw as? String, let v = Int64(s.trimmingCharacters(in: .whitespaces)) { return v }
        return 0
    }

    private func extractCodecs(from mime: String) -> String {
        let ns = mime as NSString
        guard let m = Self.codecsRegex.firstMatch(in: mime, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges >= 2 else {
            return ""
        }
        return ns.substring(with: m.range(at: 1))
    }

    private func parseAdaptiveBundle(videoId: String, streamingData: [String: Any]) -> YoutubeAdaptiveBundle? {
        guard let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] else { return nil }
        var videos: [YoutubeAdaptiveTrack] = []
        var audios: [YoutubeAdaptiveTrack] = []
        var seenVideoItags = Set<Int>()

        for f in adaptive {
            guard let urlStr = f["url"] as? String, urlStr.hasPrefix("http"),
                  let url = URL(string: urlStr),
                  let mime = f["mimeType"] as? String else { continue }
            let lowMime = mime.lowercased()
            let isVideoAvc = lowMime.contains("video/mp4") && lowMime.contains("avc1")
            let isAudioAac = lowMime.contains("audio/mp4") && lowMime.contains("mp4a")
            guard isVideoAvc || isAudioAac else { continue }

            guard let initR = f["initRange"] as? [String: Any],
                  let idxR = f["indexRange"] as? [String: Any] else { continue }
            let initStart = parseInt64(initR["start"])
            let initEnd = parseInt64(initR["end"])
            let idxStart = parseInt64(idxR["start"])
            let idxEnd = parseInt64(idxR["end"])
            guard initEnd > initStart, idxEnd > idxStart else { continue }

            let itag = (f["itag"] as? Int) ?? (f["itag"] as? NSNumber)?.intValue ?? 0
            let w = (f["width"] as? Int) ?? (f["width"] as? NSNumber)?.intValue ?? 0
            let h = (f["height"] as? Int) ?? (f["height"] as? NSNumber)?.intValue ?? 0
            let bw = (f["bitrate"] as? Int) ?? (f["bitrate"] as? NSNumber)?.intValue ?? 500_000
            let clen = parseInt64(f["contentLength"])
            let durMs = parseInt64(f["approxDurationMs"])
            let codecs = extractCodecs(from: mime)

            let track = YoutubeAdaptiveTrack(
                itag: itag,
                url: url,
                mimeType: lowMime.components(separatedBy: ";").first ?? (isAudioAac ? "audio/mp4" : "video/mp4"),
                codecs: codecs.isEmpty ? (isAudioAac ? "mp4a.40.2" : "avc1.64001f") : codecs,
                width: w,
                height: h,
                bandwidth: max(64_000, bw),
                initStart: initStart,
                initEnd: initEnd,
                indexStart: idxStart,
                indexEnd: idxEnd,
                contentLength: clen,
                durationMs: durMs,
                isAudio: isAudioAac
            )
            if isVideoAvc && w > 0 && h > 0 && seenVideoItags.insert(itag).inserted {
                videos.append(track)
            } else if isAudioAac {
                audios.append(track)
            }
        }

        // Prefer AAC-LC (itag 140) or highest bitrate mp4a audio track
        audios.sort { a, b in
            if (a.itag == 140) != (b.itag == 140) { return a.itag == 140 }
            return a.bandwidth > b.bandwidth
        }
        guard let bestAudio = audios.first, !videos.isEmpty else { return nil }

        // Sort videos highest resolution first, keep up to 5 crisp H.264 rungs (1080p..240p)
        videos.sort { a, b in
            let ma = min(a.width, a.height), mb = min(b.width, b.height)
            if ma != mb { return ma > mb }
            return a.bandwidth > b.bandwidth
        }
        let filteredVideos = Array(videos.prefix(5))
        return YoutubeAdaptiveBundle(
            videoId: videoId,
            userAgent: Self.iosInnerTubeUA,
            videoTracks: filteredVideos,
            audioTrack: bestAudio
        )
    }

    private func fetchVisitorData() async -> String {
        if !cachedVisitorData.isEmpty && Date().timeIntervalSince(visitorFetchedAt) < 1800 {
            return cachedVisitorData
        }
        guard let url = URL(string: "https://www.youtube.com/sw.js_data") else { return cachedVisitorData }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        req.setValue(Self.desktopSafariUA, forHTTPHeaderField: "User-Agent")
        if let (data, resp) = try? await session.data(for: req),
           let http = resp as? HTTPURLResponse, http.statusCode == 200,
           let text = String(data: data, encoding: .utf8),
           let m = Self.visitorDataRegex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
           m.numberOfRanges >= 2 {
            let vd = (text as NSString).substring(with: m.range(at: 1))
            if !vd.isEmpty {
                cachedVisitorData = vd
                visitorFetchedAt = Date()
            }
        }
        return cachedVisitorData
    }

    private func resolveAndroidVrStream(videoId: String) async -> (hlsUrl: URL?, progressiveUrl: URL?) {
        guard let apiUrl = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            return (nil, nil)
        }
        let vd = await fetchVisitorData()
        var client: [String: Any] = [
            "clientName": "ANDROID_VR",
            "clientVersion": "1.71.26",
            "deviceMake": "Oculus",
            "deviceModel": "Quest 3",
            "osName": "Android",
            "osVersion": "12L",
            "androidSdkVersion": 32,
            "hl": "vi",
            "gl": "VN"
        ]
        if !vd.isEmpty { client["visitorData"] = vd }
        let bodyObj: [String: Any] = [
            "videoId": videoId,
            "context": ["client": client],
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj) else { return (nil, nil) }

        var req = URLRequest(url: apiUrl)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.timeoutInterval = 8
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.vrInnerTubeUA, forHTTPHeaderField: "User-Agent")
        req.setValue("28", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue("1.71.26", forHTTPHeaderField: "X-YouTube-Client-Version")
        if !vd.isEmpty { req.setValue(vd, forHTTPHeaderField: "X-Goog-Visitor-Id") }

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streamingData = json["streamingData"] as? [String: Any] else {
            return (nil, nil)
        }

        if let hls = streamingData["hlsManifestUrl"] as? String,
           let u = URL(string: hls),
           await verifyHlsManifest(u, userAgent: Self.vrInnerTubeUA) {
            return (u, nil)
        }
        if let formats = streamingData["formats"] as? [[String: Any]] {
            let candidates = formats.compactMap { f -> (url: URL, height: Int)? in
                guard let uStr = f["url"] as? String, uStr.hasPrefix("http"), let u = URL(string: uStr) else { return nil }
                let h = (f["height"] as? Int) ?? (f["height"] as? NSNumber)?.intValue ?? 0
                return (u, h)
            }.sorted { $0.height > $1.height }

            for cand in candidates {
                if await verifyRangeReachable(cand.url, userAgent: Self.vrInnerTubeUA) {
                    return (nil, cand.url)
                }
            }
        }
        return (nil, nil)
    }
}
