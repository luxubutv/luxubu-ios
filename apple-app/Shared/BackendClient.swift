import Foundation
#if canImport(UIKit)
import UIKit
#endif

public actor BackendClient {
    public static let shared = BackendClient()

    public static let primaryHost = "luxubu-free-test.tvluxubu.workers.dev"
    public static let standbyHost = "luxubu-free-test.luxubutv.workers.dev"
    #if os(tvOS)
    public static let appPackage = "app.luxubu.tvos"

    public static var appVersionName: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        return short.hasPrefix("tvOS-") ? short : "tvOS-\(short)"
    }
    #else
    public static let appPackage = "app.luxubu.ios"

    public static var appVersionName: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        return short.hasPrefix("iOS-") ? short : "iOS-\(short)"
    }
    #endif

    public static var appVersionCode: Int {
        let raw = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return max(1, Int(raw) ?? 1)
    }

    private var activeHost: String
    private var manualPinnedStandby: Bool
    private var retryPrimaryAfter: Date = .distantPast
    private var film4kOrigin: String = "https://film4k.pl"
    private var film4kGroupNames: [String: String] = [:]
    private var lastFilm4kPingAt: Date = .distantPast
    private var sessionToken: String

    private let session: URLSession

    public init() {
        let mode = KeychainStore.shared.serverMode
        self.manualPinnedStandby = (mode == .standby)
        self.activeHost = (mode == .standby) ? Self.standbyHost : Self.primaryHost
        self.sessionToken = KeychainStore.shared.loadSessionToken()

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 35
        cfg.waitsForConnectivity = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)
    }

    public func currentActiveHost() -> String { activeHost }
    public func currentServerMode() -> ServerMode { manualPinnedStandby ? .standby : .auto }
    public func currentFilm4kOrigin() -> String { film4kOrigin }
    public func currentFilm4kGroupNames() -> [String: String] { film4kGroupNames }
    public func currentToken() -> String { sessionToken }

    public func setServerMode(_ mode: ServerMode) {
        KeychainStore.shared.serverMode = mode
        if mode == .standby {
            manualPinnedStandby = true
            activeHost = Self.standbyHost
            retryPrimaryAfter = .distantFuture
        } else {
            manualPinnedStandby = false
            activeHost = Self.primaryHost
            retryPrimaryAfter = .distantPast
        }
    }

    public static func isBackendHost(_ host: String?) -> Bool {
        guard let h = host?.lowercased() else { return false }
        return h == primaryHost || h == standbyHost
    }

    private func candidateHosts() -> [String] {
        if manualPinnedStandby {
            return [Self.standbyHost, Self.primaryHost]
        }
        if activeHost == Self.standbyHost && Date() < retryPrimaryAfter {
            return [Self.standbyHost, Self.primaryHost]
        }
        return [Self.primaryHost, Self.standbyHost]
    }

    private func markSuccess(_ host: String) {
        activeHost = host
        if manualPinnedStandby {
            if host == Self.standbyHost { retryPrimaryAfter = .distantFuture }
            return
        }
        if host == Self.standbyHost {
            retryPrimaryAfter = Date().addingTimeInterval(60)
        } else {
            retryPrimaryAfter = .distantPast
        }
    }

    private func markPrimaryFailed() {
        if !manualPinnedStandby {
            activeHost = Self.standbyHost
            retryPrimaryAfter = Date().addingTimeInterval(60)
        }
    }

    private func buildAccessPayload(action: String, code: String?, token: String?, skipUpdate: Bool) -> [String: Any] {
        let deviceId = KeychainStore.shared.getOrCreateDeviceId()
        #if os(tvOS)
        var modelName = "AppleTV"
        var osDesc = "tvOS"
        let deviceKindStr = "tvos"
        #if canImport(UIKit)
        modelName = Self.hardwareModelIdentifier()
        osDesc = "tvOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        #endif
        #else
        var modelName = "iPhone"
        var osDesc = "iOS"
        let deviceKindStr = "ios"
        #if canImport(UIKit)
        modelName = Self.hardwareModelIdentifier()
        osDesc = "iOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        #endif
        #endif

        var dict: [String: Any] = [
            "action": action == "activate" ? "activate" : "check",
            "device": deviceId,
            "packageName": Self.appPackage,
            "versionCode": Self.appVersionCode,
            "versionName": Self.appVersionName,
            "deviceManufacturer": "Apple",
            "deviceModel": modelName,
            "deviceKind": deviceKindStr,
            "deviceFirmware": osDesc
        ]
        #if os(tvOS)
        dict["tvosVersionCode"] = Self.appVersionCode
        #else
        dict["iosVersionCode"] = Self.appVersionCode
        #endif
        if skipUpdate { dict["skipUpdate"] = true }
        if let c = code?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty {
            dict["code"] = c
        }
        let tok = (token ?? sessionToken).trimmingCharacters(in: .whitespacesAndNewlines)
        if !tok.isEmpty {
            dict["token"] = tok
        }
        return dict
    }

    private static func hardwareModelIdentifier() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        let mirror = Mirror(reflecting: sysinfo.machine)
        let id = mirror.children.reduce("") { acc, el in
            guard let v = el.value as? Int8, v != 0 else { return acc }
            return acc + String(UnicodeScalar(UInt8(v)))
        }
        #if os(tvOS)
        return id.isEmpty ? "AppleTV" : id
        #else
        return id.isEmpty ? "iPhone" : id
        #endif
    }

    // MARK: - Access & Activation

    public func postAccess(action: String = "check", code: String? = nil, skipUpdate: Bool = false) async throws -> AccessResponse {
        let payload = buildAccessPayload(action: action, code: code, token: sessionToken, skipUpdate: skipUpdate)
        let bodyData = try JSONSerialization.data(withJSONObject: payload)
        var lastError: Error?

        for host in candidateHosts() {
            guard let url = URL(string: "https://\(host)/getlink/access-api.php") else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.httpBody = bodyData
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.timeoutInterval = 12
            do {
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else { continue }
                if http.statusCode >= 500 || http.statusCode == 429 || http.statusCode == 403 {
                    if let decoded = try? JSONDecoder().decode(AccessResponse.self, from: data), decoded.message != nil {
                        markSuccess(host)
                        return decoded
                    }
                    if host == Self.primaryHost { markPrimaryFailed() }
                    continue
                }
                let decoded = try JSONDecoder().decode(AccessResponse.self, from: data)
                markSuccess(host)
                if let tok = decoded.token, tok.count == 64 {
                    sessionToken = tok
                    KeychainStore.shared.saveSessionToken(tok)
                }
                return decoded
            } catch {
                lastError = error
                if host == Self.primaryHost { markPrimaryFailed() }
            }
        }
        throw lastError ?? URLError(.cannotConnectToHost)
    }

    // MARK: - Sources

    public func fetchSources() async throws -> [SourceItem] {
        let deviceId = KeychainStore.shared.getOrCreateDeviceId()
        var lastError: Error?

        for host in candidateHosts() {
            guard let url = URL(string: "https://\(host)/getlink/sources.php?sportsBackend=1&movieFull=1&youtube=1") else { continue }
            do {
                var (data, http) = try await executeAuthedGet(url: url, deviceId: deviceId, token: sessionToken)
                if (http.statusCode == 401 || http.statusCode == 403), isJsonError(data) {
                    if let refreshed = await refreshTokenOnHost(host) {
                        sessionToken = refreshed
                        KeychainStore.shared.saveSessionToken(refreshed)
                        (data, http) = try await executeAuthedGet(url: url, deviceId: deviceId, token: refreshed)
                    }
                }
                guard http.statusCode == 200 else {
                    if host == Self.primaryHost { markPrimaryFailed() }
                    continue
                }
                guard let jsonObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let rawSources = jsonObj["sources"] as? [[String: Any]] else {
                    if host == Self.primaryHost { markPrimaryFailed() }
                    continue
                }
                markSuccess(host)
                absorbFilm4kConfig(jsonObj)
                return parseSourcesArray(rawSources, activeHost: host)
            } catch {
                lastError = error
                if host == Self.primaryHost { markPrimaryFailed() }
            }
        }
        throw lastError ?? URLError(.cannotLoadFromNetwork)
    }

    private func absorbFilm4kConfig(_ obj: [String: Any]) {
        if let ori = obj["film4kOrigin"] as? String {
            let trimmed = ori.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://") {
                film4kOrigin = trimmed
            }
        }
        if let map = obj["film4kGroupNames"] as? [String: Any] {
            var next: [String: String] = [:]
            for (k, v) in map {
                if let s = v as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty {
                    next[k] = s.trimmingCharacters(in: .whitespaces)
                }
            }
            if !next.isEmpty { film4kGroupNames = next }
        }
    }

    private func parseSourcesArray(_ arr: [[String: Any]], activeHost: String) -> [SourceItem] {
        var out: [SourceItem] = []
        for item in arr {
            let id = (item["id"] as? String) ?? UUID().uuidString
            let name = (item["name"] as? String) ?? id
            let rawUrl = (item["url"] as? String) ?? ""
            guard !rawUrl.isEmpty else { continue }
            let lowerId = id.lowercased()
            let lowerName = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            let isFilm4k = lowerId == "movie-film4k-test" || rawUrl.contains("id=movie-film4k-test")
            let isMovie = lowerId.contains("movie") || lowerName.contains("rap phim") || lowerName.contains("phim")
            let isSports = lowerId.contains("sport") || lowerName.contains("the thao") || lowerName.contains("highlight")
            let isTivi = lowerId.contains("tivi") || lowerName == "tivi"
            let isYoutube = lowerId.contains("youtube") || lowerName.contains("karaoke") || lowerName.contains("phim ai")

            var searchUrl: String? = nil
            if isFilm4k {
                searchUrl = "https://\(activeHost)/getlink/extra-search.php?provider=film4k"
            } else if let s = item["searchUrl"] as? String, !s.isEmpty {
                searchUrl = s
            } else if lowerId.contains("vsmov") || rawUrl.contains("id=movie-vsmov") {
                searchUrl = "https://\(activeHost)/getlink/extra-search.php?provider=vsmov"
            } else if lowerId.contains("kk") {
                searchUrl = "https://\(activeHost)/getlink/extra-search.php?provider=kk"
            } else if lowerId.contains("mam") {
                searchUrl = "https://\(activeHost)/getlink/extra-search.php?provider=mam"
            } else if lowerId.contains("hihi") {
                searchUrl = "https://\(activeHost)/getlink/extra-search.php?provider=hihi"
            } else if lowerId.contains("nguonphim") || lowerId.contains("np") {
                searchUrl = "https://\(activeHost)/getlink/extra-search.php?provider=np"
            } else if lowerId.contains("cobe") {
                searchUrl = "https://\(activeHost)/getlink/extra-search.php?provider=cobe"
            }

            out.append(
                SourceItem(
                    id: id,
                    name: name,
                    url: rawUrl,
                    isFilm4k: isFilm4k,
                    isMovie: isMovie,
                    isSports: isSports,
                    isTivi: isTivi,
                    isYoutube: isYoutube,
                    searchUrl: searchUrl
                )
            )
        }
        return out
    }

    // MARK: - Playlist Loading

    public func fetchPlaylist(source: SourceItem, forceFresh: Bool = false) async throws -> ParsedM3U {
        if source.isFilm4k {
            let m3u = try await Film4kResolver.shared.buildFullPlaylistM3u(
                origin: film4kOrigin,
                customGroupNames: film4kGroupNames,
                backendHost: activeHost,
                forceFresh: forceFresh
            )
            let byteCount = m3u.utf8.count
            let signedUrl = source.url
            Task(priority: .utility) {
                await self.sendFilm4kStatsPing(sourceUrl: signedUrl, bytes: byteCount)
            }
            return M3UParser.parse(m3u)
        }

        let data = try await fetchBackendOrExternal(rawUrl: source.url, expectM3U: true)
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw URLError(.cannotDecodeContentData)
        }
        return M3UParser.parse(text)
    }

    // MARK: - Episodes & Search

    public func fetchEpisodes(episodesUrl: String) async throws -> WatchFilmDetail {
        if episodesUrl.lowercased().hasPrefix("data:") {
            guard let commaIdx = episodesUrl.firstIndex(of: ",") else {
                throw URLError(.cannotParseResponse)
            }
            let meta = String(episodesUrl[..<commaIdx]).lowercased()
            let payloadStr = String(episodesUrl[episodesUrl.index(after: commaIdx)...])
            let rawData: Data
            if meta.contains(";base64") {
                guard let decoded = Data(base64Encoded: payloadStr, options: [.ignoreUnknownCharacters]) else {
                    throw URLError(.cannotDecodeContentData)
                }
                rawData = decoded
            } else {
                rawData = Data((payloadStr.removingPercentEncoding ?? payloadStr).utf8)
            }
            return try parseWatchFilmDetail(from: rawData)
        }

        if let u = URL(string: episodesUrl),
           Self.isBackendHost(u.host),
           (u.path == "/getlink/extra-movie.php" || u.path == "/getlink/extra-episodes.php"),
           let comps = URLComponents(url: u, resolvingAgainstBaseURL: false),
           comps.queryItems?.first(where: { $0.name == "provider" })?.value == "film4k",
           let slug = comps.queryItems?.first(where: { $0.name == "slug" })?.value {
            return try await Film4kResolver.shared.getWatchDetail(origin: film4kOrigin, slug: slug, forceFresh: false)
        }

        let data = try await fetchBackendOrExternal(rawUrl: episodesUrl, expectM3U: false)
        return try parseWatchFilmDetail(from: data)
    }

    private func parseWatchFilmDetail(from data: Data) throws -> WatchFilmDetail {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        let title = (obj["title"] as? String) ?? (obj["name"] as? String) ?? "Danh sách tập"
        let poster = (obj["poster"] as? String) ?? ""
        var episodes: [EpisodeItem] = []

        if let arr = obj["episodes"] as? [[String: Any]] {
            for (idx, ep) in arr.enumerated() {
                if let url = ep["url"] as? String, !url.isEmpty {
                    let name = (ep["name"] as? String) ?? "Tập \(idx + 1)"
                    let server = (ep["server"] as? String) ?? "Server 1"
                    episodes.append(EpisodeItem(id: "\(idx)-\(url.hashValue)", name: name, server: server, url: url))
                } else if let serverName = ep["server_name"] as? String, let items = ep["server_data"] as? [[String: Any]] {
                    for (j, item) in items.enumerated() {
                        let url = (item["link_m3u8"] as? String) ?? (item["url"] as? String) ?? ""
                        guard !url.isEmpty else { continue }
                        let name = (item["name"] as? String) ?? "Tập \(j + 1)"
                        episodes.append(EpisodeItem(id: "\(idx)-\(j)-\(url.hashValue)", name: name, server: serverName, url: url))
                    }
                }
            }
        }
        let first = (obj["first"] as? String) ?? episodes.first?.url ?? ""
        return WatchFilmDetail(title: title, poster: poster, episodes: episodes, firstUrl: first)
    }

    public func forceRefreshToken() async -> String? {
        for host in candidateHosts() {
            if let fresh = await refreshTokenOnHost(host) {
                sessionToken = fresh
                KeychainStore.shared.saveSessionToken(fresh)
                markSuccess(host)
                return fresh
            }
        }
        return nil
    }

    public func searchMovies(source: SourceItem, query: String, page: Int = 1) async throws -> [MovieSearchItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if source.isFilm4k {
            return try await Film4kResolver.shared.search(origin: film4kOrigin, query: trimmed, page: page)
        }
        guard let baseSearch = source.searchUrl,
              var comps = URLComponents(string: baseSearch) else {
            return []
        }
        var items = comps.queryItems ?? []
        items.append(URLQueryItem(name: "q", value: trimmed))
        items.append(URLQueryItem(name: "page", value: String(page)))
        comps.queryItems = items
        guard let urlStr = comps.url?.absoluteString else { return [] }

        let data = try await fetchBackendOrExternal(rawUrl: urlStr, expectM3U: false)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["items"] as? [[String: Any]] else {
            return []
        }
        let provider = comps.queryItems?.first(where: { $0.name == "provider" })?.value ?? ""
        var out: [MovieSearchItem] = []
        for (i, row) in list.enumerated() {
            let slug = (row["slug"] as? String) ?? (row["id"] as? String) ?? "\(i)"
            let name = (row["name"] as? String) ?? (row["title"] as? String) ?? slug
            let poster = (row["poster"] as? String) ?? ""
            let lang = (row["lang"] as? String) ?? ""
            let year = (row["year"] as? String) ?? ""
            let epUrl = (row["episodesUrl"] as? String)
                ?? "https://\(activeHost)/getlink/extra-episodes.php?provider=\(provider)&slug=\(slug)"
            let playUrl = (row["url"] as? String)
                ?? "https://\(activeHost)/getlink/extra-play.m3u8?provider=\(provider)&slug=\(slug)&ep=first"
            out.append(
                MovieSearchItem(
                    id: "\(provider)-\(slug)-\(i)",
                    slug: slug,
                    name: name,
                    poster: poster,
                    lang: lang,
                    year: year,
                    episodesUrl: epUrl,
                    playUrl: playUrl
                )
            )
        }
        return out
    }

    public func checkIosUpdate() async -> IosUpdatePayload? {
        #if os(tvOS)
        let endpoint = "tvos-update.php"
        #else
        let endpoint = "ios-update.php"
        #endif
        for host in candidateHosts() {
            guard let url = URL(string: "https://\(host)/getlink/\(endpoint)?versionCode=\(Self.appVersionCode)") else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 10
            if let (data, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let parsed = try? JSONDecoder().decode(IosUpdatePayload.self, from: data) {
                markSuccess(host)
                return parsed
            }
        }
        return nil
    }

    // MARK: - Failover Helper

    public func fetchBackendOrExternal(rawUrl: String, expectM3U: Bool) async throws -> Data {
        let deviceId = KeychainStore.shared.getOrCreateDeviceId()
        guard let initialUrl = URL(string: rawUrl) else { throw URLError(.badURL) }

        if !Self.isBackendHost(initialUrl.host) {
            var req = URLRequest(url: initialUrl)
            req.timeoutInterval = 20
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            return data
        }

        let pathAndQuery = initialUrl.path + (initialUrl.query.map { "?\($0)" } ?? "")
        var lastError: Error?
        for host in candidateHosts() {
            guard let target = URL(string: "https://\(host)\(pathAndQuery)") else { continue }
            do {
                var (data, http) = try await executeAuthedGet(url: target, deviceId: deviceId, token: sessionToken)
                if (http.statusCode == 401 || http.statusCode == 403), isJsonError(data) {
                    if let refreshed = await refreshTokenOnHost(host) {
                        sessionToken = refreshed
                        KeychainStore.shared.saveSessionToken(refreshed)
                        (data, http) = try await executeAuthedGet(url: target, deviceId: deviceId, token: refreshed)
                    }
                }
                guard (200..<300).contains(http.statusCode) else {
                    if host == Self.primaryHost { markPrimaryFailed() }
                    continue
                }
                if expectM3U {
                    let head = String(data: data.prefix(64), encoding: .utf8) ?? ""
                    if !head.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") {
                        if host == Self.primaryHost { markPrimaryFailed() }
                        continue
                    }
                }
                markSuccess(host)
                return data
            } catch {
                lastError = error
                if host == Self.primaryHost { markPrimaryFailed() }
            }
        }
        throw lastError ?? URLError(.cannotLoadFromNetwork)
    }

    private func executeAuthedGet(url: URL, deviceId: String, token: String) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 18
        req.setValue(deviceId, forHTTPHeaderField: "X-Device")
        if !token.isEmpty {
            req.setValue(token, forHTTPHeaderField: "X-Access-Token")
        }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    private func refreshTokenOnHost(_ host: String) async -> String? {
        guard let url = URL(string: "https://\(host)/getlink/access-api.php") else { return nil }
        let payload = buildAccessPayload(action: "check", code: nil, token: sessionToken, skipUpdate: true)
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 10
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(AccessResponse.self, from: data),
              decoded.ok else {
            return nil
        }
        if let t = decoded.token, t.count == 64 { return t }
        return sessionToken.count == 64 ? sessionToken : nil
    }

    private func sendFilm4kStatsPing(sourceUrl: String, bytes: Int) async {
        guard !sourceUrl.isEmpty,
              sourceUrl.contains("id=movie-film4k-test"),
              !sourceUrl.contains("ping=1") else { return }
        let now = Date()
        guard now.timeIntervalSince(lastFilm4kPingAt) >= 60 else { return }
        lastFilm4kPingAt = now
        let sep = sourceUrl.contains("?") ? "&" : "?"
        guard let url = URL(string: "\(sourceUrl)\(sep)ping=1&bytes=\(max(0, bytes))") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 5
        _ = try? await session.data(for: req)
    }

    private func isJsonError(_ data: Data) -> Bool {
        let prefix = String(data: data.prefix(16), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return prefix.hasPrefix("{")
    }
}
