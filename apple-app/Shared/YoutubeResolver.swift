import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// YouTube URL parser & hybrid resolver for iOS / iPad / Apple TV (Phim AI, Karaoke, Highlight).
/// - Layer 1 (Native AVPlayer HLS): tries InnerTube IOS hlsManifestUrl when YouTube serves verified HLS
///   (gives full 4K/2K/1080p/720p/480p/360p/240p/144p native AVPlayer playback + AirPlay + PiP).
/// - Layer 2 (iOS/iPad WKWebView): plays via dedicated HTTPS player page
///   (https://tvluxubu.pages.dev/yt-player.html?v=<id>&controls=0) using native device Safari UA
///   (never spoofs iOS 18 on iOS 16 devices!) and Desktop Safari mode on iPad for full 1080p/4K adaptive quality.
/// - Layer 3 (Apple TV tvOS fallback): falls back to ANDROID_VR progressive MP4 when HLS is unavailable
///   so 100% of YouTube Karaoke / Highlight / Phim AI videos play on Apple TV.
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
        cfg.timeoutIntervalForResource = 14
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

    public static func extractVideoId(from rawUrl: String) -> String? {
        var patterns = [
            #"(?:youtube\.com/embed/|youtu\.be/|youtube\.com/shorts/|youtube\.com/live/)([A-Za-z0-9_-]{11})"#,
            #"[?&]v=([A-Za-z0-9_-]{11})"#,
            #"[?&]yt=([A-Za-z0-9_-]{11})"#
        ]
        if rawUrl.contains("highlight-youtube.html") || rawUrl.contains("provider=yt") {
            patterns.append(#"[?&]event=([A-Za-z0-9_-]{11})"#)
        }
        let ns = rawUrl as NSString
        for pat in patterns {
            if let re = try? NSRegularExpression(pattern: pat, options: .caseInsensitive),
               let m = re.firstMatch(in: rawUrl, range: NSRange(location: 0, length: ns.length)),
               m.numberOfRanges >= 2 {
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
            "highres": ("4K+ (Gốc)", "4K+", 2160),
            "hd2160": ("4K (2160p)", "4K", 2160),
            "hd1440": ("2K (1440p)", "2K", 1440),
            "hd1080": ("1080p Full HD", "1080p", 1080),
            "hd720": ("720p HD", "720p", 720),
            "large": ("480p SD", "480p", 480),
            "medium": ("360p", "360p", 360),
            "small": ("240p", "240p", 240),
            "tiny": ("144p", "144p", 144)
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
        // Always include standard HD/SD choices so users can request 1080p/720p/480p/360p via loadVideoById
        if out.count <= 2 {
            let defaults: [(String, String, String, Int)] = [
                ("hd1080", "1080p Full HD", "1080p", 1080),
                ("hd720", "720p HD", "720p", 720),
                ("large", "480p SD", "480p", 480),
                ("medium", "360p", "360p", 360),
                ("small", "240p", "240p", 240)
            ]
            for d in defaults where !seen.contains(d.0) {
                seen.insert(d.0)
                out.append(StreamQualityOption(id: d.0, label: d.1, shortLabel: d.2, minDimension: d.3, bandwidth: 0, variantIndex: -1))
            }
        }
        let sorted = out.dropFirst().sorted { $0.minDimension > $1.minDimension }
        return [.auto] + sorted
    }

    /// Tries to resolve a verified native HLS master manifest from YouTube InnerTube IOS.
    /// Returns nil quickly if YouTube doesn't offer HLS for this video (caller falls back to WKWebView on iOS or VR MP4 on tvOS).
    public func resolveVerifiedHlsUrl(videoId: String) async -> URL? {
        guard let apiUrl = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            return nil
        }
        let bodyObj: [String: Any] = [
            "videoId": videoId,
            "context": [
                "client": [
                    "clientName": "IOS",
                    "clientVersion": "20.10.4",
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
                    "osName": "iPhone",
                    "osVersion": "18.3.2.22D82",
                    "hl": "vi",
                    "gl": "VN"
                ]
            ],
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj) else { return nil }

        var req = URLRequest(url: apiUrl)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.timeoutInterval = 5
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.iosInnerTubeUA, forHTTPHeaderField: "User-Agent")
        req.setValue("5", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue("20.10.4", forHTTPHeaderField: "X-YouTube-Client-Version")

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streamingData = json["streamingData"] as? [String: Any],
              let hlsStr = streamingData["hlsManifestUrl"] as? String,
              let hlsUrl = URL(string: hlsStr) else {
            return nil
        }

        // Fast verification that the HLS manifest actually returns #EXTM3U (200 OK)
        var checkReq = URLRequest(url: hlsUrl)
        checkReq.httpMethod = "GET"
        checkReq.timeoutInterval = 5
        checkReq.setValue(Self.iosInnerTubeUA, forHTTPHeaderField: "User-Agent")
        guard let (mData, mResp) = try? await session.data(for: checkReq),
              let mHttp = mResp as? HTTPURLResponse, (200..<300).contains(mHttp.statusCode),
              let head = String(data: mData.prefix(32), encoding: .utf8),
              head.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
            return nil
        }
        return hlsUrl
    }

    /// Direct stream lookup for Apple TV (tvOS has no WKWebView):
    /// 1) Verified IOS InnerTube HLS (full adaptive up to 1080p/4K)
    /// 2) ANDROID_VR 1.71.26 with visitorData progressive MP4 fallback (guaranteed playback when HLS is absent)
    public func resolveStreamUrl(videoId: String) async -> (url: URL, userAgent: String, isHls: Bool)? {
        if let hls = await resolveVerifiedHlsUrl(videoId: videoId) {
            return (hls, Self.iosInnerTubeUA, true)
        }
        if let vrUrl = await resolveAndroidVrProgressiveUrl(videoId: videoId) {
            return (vrUrl, Self.vrInnerTubeUA, false)
        }
        return nil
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
           let re = try? NSRegularExpression(pattern: #""(Cg[A-Za-z0-9_%-]{16,})""#),
           let m = re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
           m.numberOfRanges >= 2 {
            let vd = (text as NSString).substring(with: m.range(at: 1))
            if !vd.isEmpty {
                cachedVisitorData = vd
                visitorFetchedAt = Date()
            }
        }
        return cachedVisitorData
    }

    private func resolveAndroidVrProgressiveUrl(videoId: String) async -> URL? {
        guard let apiUrl = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else { return nil }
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
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj) else { return nil }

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
            return nil
        }

        if let hls = streamingData["hlsManifestUrl"] as? String, let u = URL(string: hls) {
            return u
        }
        if let formats = streamingData["formats"] as? [[String: Any]] {
            var bestUrl: String?
            var bestHeight = -1
            for f in formats {
                guard let u = f["url"] as? String, u.hasPrefix("http") else { continue }
                let h = (f["height"] as? Int) ?? 0
                if h >= bestHeight {
                    bestHeight = h
                    bestUrl = u
                }
            }
            if let bestUrl, let u = URL(string: bestUrl) {
                return u
            }
        }
        return nil
    }
}
