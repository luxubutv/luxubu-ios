import Foundation

/// Lightweight YouTube extractor for iOS (Karaoke / Phim AI / YouTube Highlights).
/// Calls InnerTube IOS client endpoint to obtain a direct HLS or MP4 stream for AVPlayer,
/// with automatic fallback to YouTube embed URL if InnerTube requires verification.
public actor YoutubeResolver {
    public static let shared = YoutubeResolver()

    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: cfg)
    }

    public static func extractVideoId(from rawUrl: String) -> String? {
        let patterns = [
            #"(?:youtube\.com/embed/|youtu\.be/)([A-Za-z0-9_-]{11})"#,
            #"[?&]v=([A-Za-z0-9_-]{11})"#,
            #"[?&]yt=([A-Za-z0-9_-]{11})"#
        ]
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

    public func resolveStreamUrl(videoId: String) async -> URL? {
        guard let apiUrl = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            return nil
        }
        let bodyObj: [String: Any] = [
            "videoId": videoId,
            "context": [
                "client": [
                    "clientName": "IOS",
                    "clientVersion": "19.29.1",
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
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
        req.setValue("com.google.ios.youtube/19.29.1 (iPhone16,2; U; CPU iOS 17_5_1 like Mac OS X)", forHTTPHeaderField: "User-Agent")

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streamingData = json["streamingData"] as? [String: Any] else {
            return nil
        }

        // 1. Prefer native HLS manifest (best for AVPlayer + AirPlay + PiP)
        if let hls = streamingData["hlsManifestUrl"] as? String, let u = URL(string: hls) {
            return u
        }

        // 2. Fallback to best muxed MP4 format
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
