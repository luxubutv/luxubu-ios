import Foundation

/// Direct client-side resolver for xoilac-fullmatch /hl?id=<okruId> highlights.
/// Resolves adaptive HLS directly from ok.ru on the user's iOS IP; falls back to Worker URL on any failure.
public actor OkruHighlightResolver {
    public static let shared = OkruHighlightResolver()

    public static let browserUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

    public struct ResolvedHls: Sendable {
        public let okruId: String
        public let finalUrl: String
        public let manifestText: String
        public let userAgent: String
        public let fetchedAt: Date
    }

    private var cache: [String: ResolvedHls] = [:]
    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 4.5
        cfg.timeoutIntervalForResource = 8.0
        self.session = URLSession(configuration: cfg)
    }

    public static func extractOkruId(from targetUrl: String) -> String? {
        guard let url = URL(string: targetUrl) else { return nil }
        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased()
        if path == "/hl",
           let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let id = comps.queryItems?.first(where: { $0.name.lowercased() == "id" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
           id.count >= 5 && id.count <= 20,
           id.allSatisfy({ $0.isNumber }) {
            return id
        }
        if host == "ok.ru" || host.hasSuffix(".ok.ru") {
            let parts = url.pathComponents.filter { $0 != "/" }
            if parts.count >= 2 && (parts[0].lowercased() == "video" || parts[0].lowercased() == "videoembed") {
                let id = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                if id.count >= 5 && id.count <= 20 && id.allSatisfy({ $0.isNumber }) {
                    return id
                }
            }
        }
        return nil
    }

    public func tryResolveMasterHls(okruId: String, allowEmbedFallback: Bool = true) async -> ResolvedHls? {
        if let cached = cache[okruId], Date().timeIntervalSince(cached.fetchedAt) < 180 {
            return cached
        }
        var hlsUrl = await fetchHlsUrlFromDk(okruId: okruId)
        if hlsUrl == nil && allowEmbedFallback {
            hlsUrl = await fetchHlsUrlFromEmbed(okruId: okruId)
        }
        guard let hlsUrl else {
            return nil
        }
        guard let url = URL(string: hlsUrl) else { return nil }
        var req = URLRequest(url: url)
        req.setValue(Self.browserUA, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8),
              text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
            return nil
        }
        let resolved = ResolvedHls(
            okruId: okruId,
            finalUrl: resp.url?.absoluteString ?? hlsUrl,
            manifestText: text,
            userAgent: Self.browserUA,
            fetchedAt: Date()
        )
        if cache.count >= 64 { cache.removeAll(keepingCapacity: true) }
        cache[okruId] = resolved
        return resolved
    }

    private func fetchHlsUrlFromDk(okruId: String) async -> String? {
        guard let url = URL(string: "https://ok.ru/dk?cmd=videoPlayerMetadata&mid=\(okruId)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(Self.browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://ok.ru/videoembed/\(okruId)", forHTTPHeaderField: "Referer")
        req.setValue("https://ok.ru", forHTTPHeaderField: "Origin")
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        for key in ["hlsManifestUrl", "hlsMasterPlaylistUrl", "ondemandHls"] {
            if let s = obj[key] as? String, s.hasPrefix("http") { return s }
        }
        return nil
    }

    private func fetchHlsUrlFromEmbed(okruId: String) async -> String? {
        guard let url = URL(string: "https://ok.ru/videoembed/\(okruId)") else { return nil }
        var req = URLRequest(url: url)
        req.setValue(Self.browserUA, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else {
            return nil
        }
        guard let re = try? NSRegularExpression(pattern: #"data-options="([^"]+)""#, options: .caseInsensitive) else { return nil }
        let ns = html as NSString
        guard let m = re.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let encoded = ns.substring(with: m.range(at: 1))
        let unescaped = encoded
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
        guard let optData = unescaped.data(using: .utf8),
              let optObj = try? JSONSerialization.jsonObject(with: optData) as? [String: Any],
              let flashvars = optObj["flashvars"] as? [String: Any],
              let metaStr = flashvars["metadata"] as? String,
              let metaData = metaStr.data(using: .utf8),
              let metaObj = try? JSONSerialization.jsonObject(with: metaData) as? [String: Any] else {
            return nil
        }
        for key in ["hlsManifestUrl", "hlsMasterPlaylistUrl", "ondemandHls"] {
            if let s = metaObj[key] as? String, s.hasPrefix("http") { return s }
        }
        return nil
    }
}
