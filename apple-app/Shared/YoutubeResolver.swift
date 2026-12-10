import Foundation

/// YouTube URL parser & helper for iOS / iPad / Apple TV (Phim AI, Karaoke, Highlight).
/// - On iOS/iPad: plays via dedicated HTTPS player page (https://tvluxubu.pages.dev/yt-player.html?v=<id>)
///   with strict-origin-when-cross-origin Referer & matching origin param (eliminates YouTube Error 153),
///   plus full YouTube IFrame JS bridge for seeking, quality selection, playback speed & auto-next.
/// - On tvOS (no WKWebView): attempts direct InnerTube IOS 20.10.4 HLS/muxed resolution if available.
public actor YoutubeResolver {
    public static let shared = YoutubeResolver()

    public static let iosPlayerBaseUrl = "https://tvluxubu.pages.dev/yt-player.html"
    public static let safariMobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"

    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: cfg)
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

    public static func iosPlayerURL(videoId: String) -> URL? {
        guard !videoId.isEmpty else { return nil }
        return URL(string: "\(iosPlayerBaseUrl)?v=\(videoId)")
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
        if out.count == 1 {
            // Provide standard YouTube manual quality choices even before levels are reported
            out.append(StreamQualityOption(id: "hd1080", label: "1080p Full HD", shortLabel: "1080p", minDimension: 1080, bandwidth: 0, variantIndex: -1))
            out.append(StreamQualityOption(id: "hd720", label: "720p HD", shortLabel: "720p", minDimension: 720, bandwidth: 0, variantIndex: -1))
            out.append(StreamQualityOption(id: "large", label: "480p SD", shortLabel: "480p", minDimension: 480, bandwidth: 0, variantIndex: -1))
            out.append(StreamQualityOption(id: "medium", label: "360p", shortLabel: "360p", minDimension: 360, bandwidth: 0, variantIndex: -1))
        }
        return out
    }

    /// Direct stream lookup (used primarily on Apple TV where WKWebView is unavailable).
    public func resolveStreamUrl(videoId: String) async -> URL? {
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
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)", forHTTPHeaderField: "User-Agent")
        req.setValue("5", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue("20.10.4", forHTTPHeaderField: "X-YouTube-Client-Version")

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
