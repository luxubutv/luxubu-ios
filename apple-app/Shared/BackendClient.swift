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
    private var retryPrimaryAfter: Date = .distantPast
    private var film4kOrigin: String
    private var film4kForceGateway: Bool
    private var film4kGroupNames: [String: String]
    private var film4kDisplayLimits: [String: Int]
    private var cinemaOrigins: [String: String]
    private var catalogRevision: String
    private var hasFetchedSources: Bool = false
    private var authorizedSourceIds: Set<String> = []
    private var authorizedMovieProviders: Set<String> = []
    private var lastFilm4kPingAt: Date = .distantPast
    private var hh3dTicketUrl: String = ""
    private var lastHh3dPingAt: Date = .distantPast
    private var nguoncTicketUrl: String = ""
    private var lastNguoncPingAt: Date = .distantPast
    private var sessionToken: String
    private var paidSessionToken: String
    private var standbyGuestToken: String = ""

    private static let mamDataRe = try! NSRegularExpression(pattern: #"const\s+data\s*=\s*(\{[\s\S]*?\});"#)
    private static let mamSeasonRe = try! NSRegularExpression(pattern: #"jw-season-label[^>]*data-number="(\d+)""#)
    private static let mamNumRe = try! NSRegularExpression(pattern: #"(\d+)(?:[^0-9]*)$"#)

    private static let diskSwrFreshTtlSec: TimeInterval = 300 // 5m before background revalidation
    private static let diskSwrMaxAgeSec: TimeInterval = 1800 // 30m max stale serve

    private let session: URLSession

    public init() {
        // Match Android BackendFailover.java 100%: always default to Primary (tvluxubu),
        // ignoring any legacy manual standby setting from older installs.
        if KeychainStore.shared.serverMode != .auto {
            KeychainStore.shared.serverMode = .auto
        }
        self.activeHost = Self.primaryHost
        self.sessionToken = KeychainStore.shared.loadSessionToken()
        self.paidSessionToken = KeychainStore.shared.loadPaidSessionToken()
        if self.paidSessionToken.isEmpty && KeychainStore.shared.sessionType == "paid" && self.sessionToken.count == 64 {
            self.paidSessionToken = self.sessionToken
            KeychainStore.shared.savePaidSessionToken(self.sessionToken)
        }
        self.film4kOrigin = KeychainStore.shared.persistedFilm4kOrigin
        self.film4kForceGateway = KeychainStore.shared.persistedFilm4kForceGateway
        self.film4kGroupNames = KeychainStore.shared.persistedFilm4kGroupNames
        self.film4kDisplayLimits = KeychainStore.shared.persistedFilm4kDisplayLimits
        var loadedOrigins: [String: String] = [
            "kk": "https://phimapi.com",
            "mam": "https://api.mamphim.site",
            "mamWeb": "https://mamphim.space",
            "vs": "https://vsmov.com"
        ]
        for (k, v) in KeychainStore.shared.persistedCinemaOrigins where (v.hasPrefix("https://") || v.hasPrefix("http://")) {
            loadedOrigins[k] = v.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        self.cinemaOrigins = loadedOrigins
        Hh3dResolver.shared.updateCinemaOrigins(loadedOrigins)
        self.catalogRevision = KeychainStore.shared.catalogRevision
        self.hh3dTicketUrl = KeychainStore.shared.persistedHh3dTicketUrl
        self.nguoncTicketUrl = KeychainStore.shared.persistedNguoncTicketUrl
        if let savedIds = KeychainStore.shared.loadAuthorizedSourceIds(),
           let savedProvs = KeychainStore.shared.loadAuthorizedMovieProviders() {
            self.authorizedSourceIds = savedIds
            self.authorizedMovieProviders = savedProvs
            self.hasFetchedSources = true
        }

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 35
        cfg.waitsForConnectivity = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)
    }

    public func currentActiveHost() -> String { activeHost }
    public func currentServerMode() -> ServerMode { .auto }
    public func currentFilm4kOrigin() -> String { film4kOrigin }
    public func isFilm4kForceGateway() -> Bool { film4kForceGateway }
    public func currentCinemaOrigin(_ key: String, fallback: String) -> String {
        if let v = cinemaOrigins[key], !v.isEmpty { return v }
        return fallback
    }
    public func currentFilm4kGroupNames() -> [String: String] { film4kGroupNames }
    public func currentFilm4kDisplayLimits() -> [String: Int] { film4kDisplayLimits }
    public func currentToken() -> String { tokenForHost(activeHost) }

    private func tokenForHost(_ host: String) -> String {
        if host == Self.primaryHost {
            return !paidSessionToken.isEmpty ? paidSessionToken : sessionToken
        }
        if host == Self.standbyHost && standbyGuestToken.count == 64 {
            return standbyGuestToken
        }
        return !sessionToken.isEmpty ? sessionToken : paidSessionToken
    }

    private func persistSessionToken(_ rawToken: String, sessionType: String?, host: String) {
        let clean = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count == 64 else { return }
        let st = (sessionType ?? "").lowercased()
        let isStandby = (host == Self.standbyHost)
        if st == "paid" {
            standbyGuestToken = ""
            paidSessionToken = clean
            sessionToken = clean
            KeychainStore.shared.savePaidSessionToken(clean)
            KeychainStore.shared.saveSessionToken(clean)
            KeychainStore.shared.sessionType = "paid"
            return
        }
        if isStandby && !paidSessionToken.isEmpty && (st == "guest" || st.isEmpty) {
            // Bug #4 fix: NEVER overwrite a persisted Paid (VIP/Standard) token on disk with a Standby guest token.
            standbyGuestToken = clean
            return
        }
        sessionToken = clean
        KeychainStore.shared.saveSessionToken(clean)
        if st == "guest" && !isStandby {
            standbyGuestToken = ""
            paidSessionToken = ""
            KeychainStore.shared.clearPaidSessionToken()
            KeychainStore.shared.sessionType = "guest"
        }
    }

    public func clearAllowance() {
        // Strict fail-closed: keep hasFetchedSources = true with empty allowance sets
        hasFetchedSources = true
        authorizedSourceIds = []
        authorizedMovieProviders = []
        hh3dTicketUrl = ""
        nguoncTicketUrl = ""
        Hh3dResolver.shared.updateTicketUrl("")
        Hh3dResolver.shared.updateNguoncTicketUrl("")
        KeychainStore.shared.clearAllowance()
    }

    public func invalidateAllCaches() async {
        Self.clearFilm4kDiskCache()
        await Film4kResolver.shared.invalidatePlaylistCache()
    }

    public func updateCatalogRevision(_ rev: String?) async {
        let next = (rev ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !next.isEmpty, next != catalogRevision else { return }
        catalogRevision = next
        KeychainStore.shared.catalogRevision = next
        await invalidateAllCaches()
    }

    public func isSourceAllowed(sourceId: String, movieProvider: String = "") -> Bool {
        guard hasFetchedSources else { return false }
        let lid = sourceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !lid.isEmpty && authorizedSourceIds.contains(lid) {
            return true
        }
        let prov = movieProvider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !prov.isEmpty && authorizedMovieProviders.contains(prov) {
            return true
        }
        return false
    }

    public func setServerMode(_ mode: ServerMode) {
        // Automatic Primary-first failover only (matches Android APK BackendFailover.java)
        KeychainStore.shared.serverMode = .auto
        activeHost = Self.primaryHost
        retryPrimaryAfter = .distantPast
    }

    public static func isBackendHost(_ host: String?) -> Bool {
        guard let h = host?.lowercased() else { return false }
        return h == primaryHost || h == standbyHost
    }

    private func candidateHosts() -> [String] {
        if activeHost == Self.standbyHost && Date() < retryPrimaryAfter {
            return [Self.standbyHost, Self.primaryHost]
        }
        return [Self.primaryHost, Self.standbyHost]
    }

    private func markSuccess(_ host: String) {
        activeHost = host
        if host == Self.standbyHost {
            retryPrimaryAfter = Date().addingTimeInterval(60)
        } else {
            retryPrimaryAfter = .distantPast
        }
    }

    private func markPrimaryFailed() {
        activeHost = Self.standbyHost
        retryPrimaryAfter = Date().addingTimeInterval(60)
    }

    private func buildAccessPayload(action: String, code: String?, token: String?, skipUpdate: Bool, fresh: Bool = false) -> [String: Any] {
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
        if fresh { dict["fresh"] = true }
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

    public func postAccess(action: String = "check", code: String? = nil, skipUpdate: Bool = false, fresh: Bool = false) async throws -> AccessResponse {
        var lastError: Error?

        for host in candidateHosts() {
            guard let url = URL(string: "https://\(host)/getlink/access-api.php") else { continue }
            // On Standby check, prefer sending paidSessionToken first so synced VIP/Standard bindings stay active.
            let sendTok = (host == Self.standbyHost && !paidSessionToken.isEmpty) ? paidSessionToken : tokenForHost(host)
            let payload = buildAccessPayload(action: action, code: code, token: sendTok, skipUpdate: skipUpdate, fresh: fresh)
            let bodyData = try JSONSerialization.data(withJSONObject: payload)
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.httpBody = bodyData
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.timeoutInterval = 12
            do {
                let (data, http) = try await sendSignedRequest(req)
                if http.statusCode >= 500 || http.statusCode == 429 {
                    if host == Self.primaryHost { markPrimaryFailed() }
                    continue
                }
                if http.statusCode != 200 {
                    if (http.statusCode == 400 || http.statusCode == 403),
                       let decoded = try? JSONDecoder().decode(AccessResponse.self, from: data),
                       decoded.message != nil {
                        markSuccess(host)
                        return decoded
                    }
                    if host == Self.primaryHost { markPrimaryFailed() }
                    continue
                }
                let decoded = try JSONDecoder().decode(AccessResponse.self, from: data)
                markSuccess(host)
                if let tok = decoded.token, tok.count == 64 {
                    persistSessionToken(tok, sessionType: decoded.sessionType, host: host)
                } else if decoded.ok, (decoded.sessionType ?? "").lowercased() == "paid", sendTok.count == 64 {
                    persistSessionToken(sendTok, sessionType: "paid", host: host)
                } else if decoded.ok, (decoded.sessionType ?? "").lowercased() == "guest", host == Self.primaryHost {
                    standbyGuestToken = ""
                    paidSessionToken = ""
                    KeychainStore.shared.clearPaidSessionToken()
                    KeychainStore.shared.sessionType = "guest"
                }
                if !decoded.ok && action != "activate" && host == Self.primaryHost {
                    paidSessionToken = ""
                    KeychainStore.shared.clearPaidSessionToken()
                    KeychainStore.shared.sessionType = "guest"
                }
                if let rev = decoded.catalogRevision, !rev.isEmpty {
                    await updateCatalogRevision(rev)
                }
                if let branding = decoded.branding {
                    await MainActor.run {
                        BrandingManager.shared.syncFromServer(branding)
                    }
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

    public func fetchSources(fresh: Bool = false) async throws -> [SourceItem] {
        let deviceId = KeychainStore.shared.getOrCreateDeviceId()
        var lastError: Error?

        // Pass &embed3d=1 on BOTH iOS and tvOS (Android APK v1.0.15 parity)
        let sourcesQuery = "sportsBackend=1&movieFull=1&youtube=1&embed3d=1" + (fresh ? "&fresh=1" : "")

        for host in candidateHosts() {
            guard let url = URL(string: "https://\(host)/getlink/sources.php?\(sourcesQuery)") else { continue }
            do {
                let hostTok = tokenForHost(host)
                var (data, http) = try await executeAuthedGet(url: url, deviceId: deviceId, token: hostTok)
                if (http.statusCode == 401 || http.statusCode == 403), isJsonError(data) {
                    if let refreshed = await refreshTokenOnHost(host, fresh: fresh) {
                        (data, http) = try await executeAuthedGet(url: url, deviceId: deviceId, token: refreshed)
                    } else {
                        // Genuine activation/permission denial from server: do NOT falsely fail over to Standby.
                        markSuccess(host)
                        hasFetchedSources = true
                        authorizedSourceIds = []
                        authorizedMovieProviders = []
                        KeychainStore.shared.clearAllowance()
                        throw URLError(.userAuthenticationRequired)
                    }
                }
                if (http.statusCode == 401 || http.statusCode == 403), isJsonError(data) {
                    markSuccess(host)
                    hasFetchedSources = true
                    authorizedSourceIds = []
                    authorizedMovieProviders = []
                    KeychainStore.shared.clearAllowance()
                    throw URLError(.userAuthenticationRequired)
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
                await absorbFilm4kConfig(jsonObj)
                let parsed = parseSourcesArray(rawSources, activeHost: host)
                hasFetchedSources = true
                authorizedSourceIds = Set(parsed.map { $0.id.lowercased() })
                authorizedMovieProviders = Set(parsed.compactMap { $0.movieProvider.isEmpty ? nil : $0.movieProvider.lowercased() })
                KeychainStore.shared.saveSourceAllowance(sourceIds: authorizedSourceIds, movieProviders: authorizedMovieProviders)
                hh3dTicketUrl = parsed.first(where: { $0.id.lowercased() == "movie-hh3d-test" })?.url ?? ""
                Hh3dResolver.shared.updateTicketUrl(hh3dTicketUrl)
                nguoncTicketUrl = parsed.first(where: { $0.id.lowercased() == "movie-nguonc-test" })?.url ?? ""
                Hh3dResolver.shared.updateNguoncTicketUrl(nguoncTicketUrl)
                return parsed
            } catch {
                lastError = error
                if host == Self.primaryHost { markPrimaryFailed() }
            }
        }
        throw lastError ?? URLError(.cannotLoadFromNetwork)
    }

    private func absorbFilm4kConfig(_ obj: [String: Any]) async {
        if let rev = obj["catalogRevision"] as? String, !rev.isEmpty {
            await updateCatalogRevision(rev)
        }
        if let brandObj = obj["branding"] as? [String: Any] {
            let parsedBrand = AppBrandingPayload.fromDictionary(brandObj)
            await MainActor.run {
                BrandingManager.shared.syncFromServer(parsedBrand)
            }
        }
        if let ori = obj["film4kOrigin"] as? String {
            let trimmed = ori.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://") {
                if trimmed != film4kOrigin {
                    film4kOrigin = trimmed
                    KeychainStore.shared.persistedFilm4kOrigin = trimmed
                    await invalidateAllCaches()
                }
            }
        }
        if let fg = obj["film4kForceGateway"] as? Bool {
            if fg != film4kForceGateway {
                film4kForceGateway = fg
                KeychainStore.shared.persistedFilm4kForceGateway = fg
            }
        }
        if let coMap = obj["cinemaOrigins"] as? [String: Any] {
            var nextOrigins = cinemaOrigins
            for k in ["kk", "mam", "mamWeb", "vs"] {
                if let s = coMap[k] as? String {
                    let clean = s.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    if clean.hasPrefix("https://") || clean.hasPrefix("http://") {
                        nextOrigins[k] = clean
                    }
                }
            }
            cinemaOrigins = nextOrigins
            KeychainStore.shared.persistedCinemaOrigins = nextOrigins
            Hh3dResolver.shared.updateCinemaOrigins(nextOrigins)
        }
        if let hh3dCfg = obj["hh3dConfig"] as? [String: Any] {
            Hh3dResolver.shared.updateConfig(hh3dCfg)
        }
        if let nguoncCfg = obj["nguoncConfig"] as? [String: Any] {
            Hh3dResolver.shared.updateNguoncConfig(nguoncCfg)
        }
        if let map = obj["film4kGroupNames"] as? [String: Any] {
            var next: [String: String] = [:]
            for (k, v) in map {
                if let s = v as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty {
                    next[k] = s.trimmingCharacters(in: .whitespaces)
                }
            }
            if !next.isEmpty {
                film4kGroupNames = next
                KeychainStore.shared.persistedFilm4kGroupNames = next
            }
        }
        if let limMap = obj["film4kDisplayLimits"] as? [String: Any] {
            var nextLim: [String: Int] = [:]
            for (k, v) in limMap {
                if let n = v as? Int, n >= 1 {
                    nextLim[k] = n
                } else if let n = v as? NSNumber, n.intValue >= 1 {
                    nextLim[k] = n.intValue
                }
            }
            film4kDisplayLimits = nextLim
            KeychainStore.shared.persistedFilm4kDisplayLimits = nextLim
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
            let lowerName = name
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                .replacingOccurrences(of: "đ", with: "d")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let lowerRawUrl = rawUrl.lowercased()
            let isFilm4k = lowerId == "movie-film4k-test" || lowerRawUrl.contains("id=movie-film4k-test")
            let isYoutube = lowerId == "highlight-test"
                || lowerId == "karaoke-test"
                || lowerId == "phimai-test"
                || lowerId.contains("youtube")
                || lowerName == "highlight"
                || lowerName == "karaoke"
                || lowerName == "phim ai"
            let isMovie = !isYoutube && (lowerId.contains("movie") || lowerName.contains("rap phim") || lowerName.contains("phim"))
            let isSports = !isYoutube && (lowerId.contains("sport") || lowerName.contains("the thao") || lowerName.contains("bong da") || lowerRawUrl.contains("bongda"))
            let isTivi = lowerId.contains("tivi") || lowerName == "tivi"

            var movieProvider = ""
            if isFilm4k { movieProvider = "film4k" }
            else if lowerId.contains("vsmov") || rawUrl.contains("id=movie-vsmov") { movieProvider = "vs" }
            else if lowerId.contains("kk") { movieProvider = "kk" }
            else if lowerId.contains("mam") { movieProvider = "mam" }
            else if lowerId.contains("hihi") { movieProvider = "hihi" }
            else if lowerId.contains("nguonphim") || lowerId.contains("np") { movieProvider = "np" }
            else if lowerId.contains("cobe") { movieProvider = "cobe" }
            else if lowerId.contains("nguonc") { movieProvider = "nguonc" }
            else if lowerId.contains("cpc") || rawUrl.contains("id=movie-cpc-test") { movieProvider = "cpc" }

            var searchUrl: String? = nil
            if let s = item["searchUrl"] as? String, !s.isEmpty {
                searchUrl = s
            } else if movieProvider == "cpc" {
                searchUrl = "https://\(activeHost)/getlink/cpc-search.php"
            } else if ["hihi", "np", "cobe", "film4k"].contains(movieProvider) {
                searchUrl = "https://\(activeHost)/getlink/extra-search.php?provider=\(movieProvider)"
            }

            let logoUrl = ((item["logo"] as? String) ?? (item["iconUrl"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            out.append(
                SourceItem(
                    id: id,
                    name: name,
                    url: rawUrl,
                    logo: logoUrl,
                    isFilm4k: isFilm4k,
                    isMovie: isMovie,
                    isSports: isSports,
                    isTivi: isTivi,
                    isYoutube: isYoutube,
                    movieProvider: movieProvider,
                    searchUrl: searchUrl
                )
            )
        }
        return out
    }

    // MARK: - Film4k Disk SWR Cache & Off-Actor M3U Parsing

    private struct Film4kDiskMeta: Codable {
        let catalogRevision: String
        let origin: String
        let savedAt: TimeInterval
    }

    private static func film4kDiskCacheUrls() -> (m3u: URL, meta: URL)? {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return (
            dir.appendingPathComponent("film4k_playlist_v2.m3u"),
            dir.appendingPathComponent("film4k_playlist_v2.meta")
        )
    }

    private static func readFilm4kDiskCache(expectedRev: String, expectedOrigin: String) -> (m3u: String, age: TimeInterval)? {
        guard let urls = film4kDiskCacheUrls(),
              let metaData = try? Data(contentsOf: urls.meta),
              let meta = try? JSONDecoder().decode(Film4kDiskMeta.self, from: metaData) else {
            return nil
        }
        if !expectedRev.isEmpty && meta.catalogRevision != expectedRev {
            clearFilm4kDiskCache()
            return nil
        }
        if !expectedOrigin.isEmpty && meta.origin != expectedOrigin {
            return nil
        }
        let age = Date().timeIntervalSince1970 - meta.savedAt
        guard age >= 0 && age <= diskSwrMaxAgeSec,
              let m3u = try? String(contentsOf: urls.m3u, encoding: .utf8),
              m3u.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
            return nil
        }
        return (m3u, age)
    }

    private static func writeFilm4kDiskCache(_ m3u: String, rev: String, origin: String) {
        guard let urls = film4kDiskCacheUrls(),
              m3u.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else { return }
        let meta = Film4kDiskMeta(catalogRevision: rev, origin: origin, savedAt: Date().timeIntervalSince1970)
        try? m3u.write(to: urls.m3u, atomically: true, encoding: .utf8)
        if let metaData = try? JSONEncoder().encode(meta) {
            try? metaData.write(to: urls.meta, options: .atomic)
        }
    }

    private static func clearFilm4kDiskCache() {
        guard let urls = film4kDiskCacheUrls() else { return }
        try? FileManager.default.removeItem(at: urls.m3u)
        try? FileManager.default.removeItem(at: urls.meta)
    }

    private func fetchFilm4kPlaylistFreshText(source: SourceItem, forceFresh: Bool) async throws -> String {
        let isR2Endpoint = source.url.lowercased().contains("/getlink/film4k-playlist.php")
        if film4kForceGateway || isR2Endpoint {
            if let data = try? await fetchBackendOrExternal(rawUrl: source.url, expectM3U: true),
               let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
               text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") {
                Self.writeFilm4kDiskCache(text, rev: catalogRevision, origin: film4kOrigin)
                return text
            }
            if film4kForceGateway {
                throw URLError(.cannotLoadFromNetwork)
            }
            // Automatic fallback to on-device Film4kResolver when R2 playlist endpoint fails!
        }

        do {
            let m3u = try await Film4kResolver.shared.buildFullPlaylistM3u(
                origin: film4kOrigin,
                customGroupNames: film4kGroupNames,
                customDisplayLimits: film4kDisplayLimits,
                backendHost: activeHost,
                forceFresh: forceFresh
            )
            Self.writeFilm4kDiskCache(m3u, rev: catalogRevision, origin: film4kOrigin)
            let byteCount = m3u.utf8.count
            let signedUrl = source.url
            Task(priority: .utility) {
                await self.sendFilm4kStatsPing(sourceUrl: signedUrl, bytes: byteCount)
            }
            return m3u
        } catch {
            let data = try await fetchBackendOrExternal(rawUrl: source.url, expectM3U: true)
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
                  text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
                throw error
            }
            Self.writeFilm4kDiskCache(text, rev: catalogRevision, origin: film4kOrigin)
            return text
        }
    }

    // MARK: - Playlist Loading

    public func fetchPlaylist(source: SourceItem, forceFresh: Bool = false) async throws -> ParsedM3U {
        if source.isCustom {
            let trimmedUrl = source.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard KeychainStore.isValidCustomSourceUrl(trimmedUrl), let targetUrl = URL(string: trimmedUrl) else {
                throw NSError(domain: "LuXuBuTV", code: -10, userInfo: [NSLocalizedDescriptionKey: "Link nguồn M3U cá nhân không hợp lệ."])
            }
            var req = URLRequest(url: targetUrl)
            req.timeoutInterval = 20
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                throw NSError(domain: "LuXuBuTV", code: code, userInfo: [NSLocalizedDescriptionKey: "Không tải được link M3U (HTTP \(code))."])
            }
            guard var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                throw URLError(.cannotDecodeContentData)
            }
            if text.hasPrefix("\u{FEFF}") {
                text.removeFirst()
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                throw NSError(domain: "LuXuBuTV", code: -11, userInfo: [NSLocalizedDescriptionKey: "File M3U trống."])
            }
            let lowerHead = String(trimmed.prefix(32)).lowercased()
            if lowerHead.hasPrefix("<!doctype") || lowerHead.hasPrefix("<html") || lowerHead.hasPrefix("<head") || lowerHead.hasPrefix("<body") {
                throw NSError(domain: "LuXuBuTV", code: -12, userInfo: [NSLocalizedDescriptionKey: "Link trả về trang web HTML, không phải file playlist M3U."])
            }
            // Support direct single-stream HLS media/master playlists (.m3u8) pasted by users
            let isDirectHls = trimmed.hasPrefix("#EXTM3U")
                && !trimmed.contains("#EXTINF")
                && (trimmed.contains("#EXT-X-TARGETDURATION") || trimmed.contains("#EXT-X-STREAM-INF"))
            if isDirectHls {
                let grp = source.name.isEmpty ? "M3U Riêng" : source.name
                let ch = ChannelItem(
                    id: "custom-ch-\(source.id)",
                    name: source.name.isEmpty ? "Kênh trực tiếp" : source.name,
                    url: trimmedUrl,
                    logo: "",
                    group: grp
                )
                return ParsedM3U(groups: [grp], channels: [ch], byGroup: [grp: [ch]])
            }
            let finalText = text
            let parsed = await Task.detached(priority: .userInitiated) { M3UParser.parse(finalText) }.value
            if parsed.channels.isEmpty {
                throw NSError(domain: "LuXuBuTV", code: -13, userInfo: [NSLocalizedDescriptionKey: "Không tìm thấy kênh hợp lệ trong link M3U này."])
            }
            return parsed
        }
        if source.isFilm4k {
            if !forceFresh, let cached = Self.readFilm4kDiskCache(expectedRev: catalogRevision, expectedOrigin: film4kOrigin) {
                if cached.age >= Self.diskSwrFreshTtlSec {
                    let srcCopy = source
                    Task(priority: .utility) {
                        _ = try? await self.fetchFilm4kPlaylistFreshText(source: srcCopy, forceFresh: true)
                    }
                }
                let text = cached.m3u
                return await Task.detached(priority: .userInitiated) { M3UParser.parse(text) }.value
            }
            let text = try await fetchFilm4kPlaylistFreshText(source: source, forceFresh: forceFresh)
            return await Task.detached(priority: .userInitiated) { M3UParser.parse(text) }.value
        }

        let data = try await fetchBackendOrExternal(rawUrl: source.url, expectM3U: true)
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw URLError(.cannotDecodeContentData)
        }
        return await Task.detached(priority: .userInitiated) { M3UParser.parse(text) }.value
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

        if Hh3dResolver.isNguoncWatchUrl(episodesUrl) {
            Task(priority: .utility) {
                await self.sendNguoncStatsPing(bytes: 4096)
            }
            return try await Hh3dResolver.shared.fetchNguoncEpisodes(watchUrl: episodesUrl)
        }

        if Hh3dResolver.isWatchUrl(episodesUrl) {
            Task(priority: .utility) {
                await self.sendHh3dStatsPing(bytes: 4096)
            }
            return try await Hh3dResolver.shared.fetchEpisodes(watchUrl: episodesUrl)
        }

        if !film4kForceGateway,
           let u = URL(string: episodesUrl),
           Self.isBackendHost(u.host),
           (u.path == "/getlink/extra-movie.php" || u.path == "/getlink/extra-episodes.php"),
           let comps = URLComponents(url: u, resolvingAgainstBaseURL: false),
           comps.queryItems?.first(where: { $0.name == "provider" })?.value == "film4k",
           let slug = comps.queryItems?.first(where: { $0.name == "slug" })?.value {
            if let detail = try? await Film4kResolver.shared.getWatchDetail(origin: film4kOrigin, slug: slug, forceFresh: false) {
                return detail
            }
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
            if let fresh = await refreshTokenOnHost(host, fresh: false) {
                markSuccess(host)
                return fresh
            }
        }
        return nil
    }

    // MARK: - Android-Parity 8-Cinema Search & YouTube Online Search

    public func searchAllCinemas(query: String, scope: String = "all", page: Int = 1) async -> CinemaSearchResponse {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return CinemaSearchResponse(items: [], hasMore: false, failedProviders: []) }
        let p = max(1, page)
        let allOrder = ["film4k", "kk", "mam", "vs", "hihi", "np", "cobe", "nguonc", "cpc"]
        let rap1To6Order = ["kk", "mam", "vs", "hihi", "np", "cobe"]
        let normScope = scope.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let requested: [String]
        if normScope.isEmpty || normScope == "all" {
            requested = allOrder
        } else if normScope == "rap1to6" {
            requested = rap1To6Order
        } else {
            requested = [normScope]
        }
        // Strictly fail-closed: respect Admin hide/show & 3-tier key permissions from sources.php!
        guard hasFetchedSources else { return CinemaSearchResponse(items: [], hasMore: false, failedProviders: []) }
        let targets: [String] = requested.filter { authorizedMovieProviders.contains($0) }
        guard !targets.isEmpty else { return CinemaSearchResponse(items: [], hasMore: false, failedProviders: []) }

        var perProvider = Array(repeating: (rows: [ChannelItem](), more: false, ok: false, prov: ""), count: targets.count)

        await withTaskGroup(of: (Int, [ChannelItem], Bool, Bool, String).self) { group in
            for (idx, prov) in targets.enumerated() {
                group.addTask {
                    do {
                        let res = try await self.searchSingleCinema(provider: prov, query: q, page: p)
                        return (idx, res.rows, res.hasMore, true, prov)
                    } catch {
                        return (idx, [], false, false, prov)
                    }
                }
            }
            for await (idx, rows, more, ok, prov) in group {
                perProvider[idx] = (rows, more, ok, prov)
            }
        }

        var maxLen = 0
        var hasMore = false
        var failed: [String] = []
        for entry in perProvider {
            if entry.rows.count > maxLen { maxLen = entry.rows.count }
            if entry.more { hasMore = true }
            if !entry.ok { failed.append(CinemaProviderOption.shortName(for: entry.prov)) }
        }

        // Round-robin interleave across all 7 cinemas (exact Android MovieSearchApi parity)
        var items: [ChannelItem] = []
        for r in 0..<maxLen {
            for entry in perProvider {
                if r < entry.rows.count {
                    items.append(entry.rows[r])
                }
            }
        }
        return CinemaSearchResponse(items: items, hasMore: hasMore, failedProviders: failed)
    }

    private func makeSearchChannel(provider: String, slug: String, title: String, poster: String, lang: String, year: String, idx: Int) -> ChannelItem {
        let badge = CinemaProviderOption.shortName(for: provider)
        var parts = [badge]
        if !year.isEmpty { parts.append(year) }
        if !lang.isEmpty { parts.append(lang) }
        let meta = parts.joined(separator: " · ")
        return ChannelItem(
            id: "srch-\(provider)-\(idx)-\(slug)",
            name: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? slug : title.trimmingCharacters(in: .whitespacesAndNewlines),
            url: "",
            logo: poster,
            group: meta,
            episodesUrl: nil,
            isInfoCard: false,
            searchProvider: provider,
            searchSlug: slug,
            searchBadge: meta
        )
    }

    private static func absHttpUrl(_ raw: String, base: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        if s.lowercased().hasPrefix("http://") || s.lowercased().hasPrefix("https://") { return s }
        if s.hasPrefix("//") { return "https:" + s }
        let cleanBase = base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if cleanBase.isEmpty { return "" }
        return cleanBase + (s.hasPrefix("/") ? s : "/\(s)")
    }

    private func fetchPublicJson(_ urlString: String, timeout: TimeInterval = 12) async throws -> [String: Any] {
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.setValue(Film4kResolver.browserUA, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.badServerResponse)
        }
        return obj
    }

    private func searchSingleCinema(provider: String, query: String, page: Int) async throws -> (rows: [ChannelItem], hasMore: Bool) {
        let p = max(1, page)
        let encQ = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query

        if provider == "cpc" {
            let urlStr = "https://\(activeHost)/getlink/cpc-search.php?q=\(encQ)&page=\(p)"
            let data = try await fetchBackendOrExternal(rawUrl: urlStr, expectM3U: false)
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = obj["items"] as? [[String: Any]] else {
                return ([], false)
            }
            var rows: [ChannelItem] = []
            var seen = Set<String>()
            for (i, row) in list.enumerated() {
                let slug = ((row["slug"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !slug.isEmpty, seen.insert(slug).inserted else { continue }
                let title = Film4kResolver.pickLocalizedString(row["title"]).isEmpty
                    ? Film4kResolver.pickLocalizedString(row["name"])
                    : Film4kResolver.pickLocalizedString(row["title"])
                let poster = (row["poster"] as? String) ?? (row["logo"] as? String) ?? ""
                let epCnt = (row["episodesCount"] as? Int) ?? (row["episodesCount"] as? NSNumber)?.intValue ?? 0
                let epBadge = epCnt > 0 ? "\(epCnt) tập" : ""
                let badge = epBadge.isEmpty ? "Rạp 9" : "Rạp 9 · \(epBadge)"
                rows.append(ChannelItem(
                    id: "srch-cpc-\(i)-\(slug)",
                    name: title.isEmpty ? slug : title,
                    url: (row["url"] as? String) ?? "",
                    logo: poster,
                    group: badge,
                    episodesUrl: row["episodesUrl"] as? String,
                    isInfoCard: false,
                    searchProvider: "cpc",
                    searchSlug: slug,
                    searchBadge: badge
                ))
            }
            return (rows, false)
        }

        if provider == "kk" {
            let kkOrig = currentCinemaOrigin("kk", fallback: "https://phimapi.com")
            if let d = try? await fetchPublicJson("\(kkOrig)/v1/api/tim-kiem?keyword=\(encQ)&page=\(p)&limit=24") {
                let data = (d["data"] as? [String: Any]) ?? [:]
                let cdn = ((data["APP_DOMAIN_CDN_IMAGE"] as? String) ?? "https://phimimg.com").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let list = (data["items"] as? [[String: Any]]) ?? []
                var rows: [ChannelItem] = []
                var seen = Set<String>()
                for (i, it) in list.enumerated() {
                    let slug = ((it["slug"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !slug.isEmpty, seen.insert(slug).inserted else { continue }
                    let title = Film4kResolver.pickLocalizedString(it["name"]).isEmpty
                        ? Film4kResolver.pickLocalizedString(it["origin_name"])
                        : Film4kResolver.pickLocalizedString(it["name"])
                    let rawPoster = (it["poster_url"] as? String) ?? (it["thumb_url"] as? String) ?? ""
                    let poster = Self.absHttpUrl(rawPoster, base: cdn)
                    let lang = Film4kResolver.pickLocalizedString(it["lang"])
                    let yr = Film4kResolver.pickLocalizedString(it["year"])
                    rows.append(makeSearchChannel(provider: "kk", slug: slug, title: title, poster: poster, lang: lang, year: yr, idx: i))
                }
                let pag = ((data["params"] as? [String: Any])?["pagination"] as? [String: Any])
                let totalPages = (pag?["totalPages"] as? Int) ?? (pag?["totalPages"] as? NSNumber)?.intValue ?? p
                return (rows, p < totalPages)
            }
        }

        if provider == "mam" {
            let mamOrig = currentCinemaOrigin("mam", fallback: "https://api.mamphim.site")
            if let d = try? await fetchPublicJson("\(mamOrig)/api/v1/movies/filterV2?q=\(encQ)&exclude_status=Upcoming&page=\(p)&limit=24") {
                let res = (d["result"] as? [String: Any]) ?? [:]
                let list = (res["items"] as? [[String: Any]]) ?? []
                var rows: [ChannelItem] = []
                var seen = Set<String>()
                for (i, it) in list.enumerated() {
                    let slug = ((it["public_id"] as? String) ?? (it["slug"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !slug.isEmpty, seen.insert(slug).inserted else { continue }
                    var poster = (it["poster_url"] as? String) ?? (it["thumb_url"] as? String) ?? ""
                    if let imgs = it["images"] as? [String: Any],
                       let posters = imgs["posters"] as? [[String: Any]],
                       let firstPath = posters.first?["path"] as? String, !firstPath.isEmpty {
                        poster = firstPath
                    }
                    let title = Film4kResolver.pickLocalizedString(it["title"]).isEmpty
                        ? Film4kResolver.pickLocalizedString(it["name"])
                        : Film4kResolver.pickLocalizedString(it["title"])
                    rows.append(makeSearchChannel(
                        provider: "mam",
                        slug: slug,
                        title: title,
                        poster: Self.absHttpUrl(poster, base: mamOrig),
                        lang: Film4kResolver.pickLocalizedString(it["lang"]),
                        year: Film4kResolver.pickLocalizedString(it["year"]),
                        idx: i
                    ))
                }
                let hasMoreFlag = (res["has_more"] as? Bool) ?? false
                let totalPages = (res["totalPages"] as? Int) ?? (res["total_pages"] as? Int) ?? p
                return (rows, hasMoreFlag || p < totalPages)
            }
        }

        if provider == "vs" {
            let vsOrig = currentCinemaOrigin("vs", fallback: "https://vsmov.com")
            if let d = try? await fetchPublicJson("\(vsOrig)/api/tim-kiem?keyword=\(encQ)&page=\(p)&limit=24") {
                let list = (d["items"] as? [[String: Any]]) ?? []
                var rows: [ChannelItem] = []
                var seen = Set<String>()
                for (i, it) in list.enumerated() {
                    let slug = ((it["slug"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !slug.isEmpty, seen.insert(slug).inserted else { continue }
                    let rawPoster = (it["poster_url"] as? String) ?? (it["thumb_url"] as? String) ?? (it["poster"] as? String) ?? ""
                    let title = Film4kResolver.pickLocalizedString(it["name"]).isEmpty
                        ? Film4kResolver.pickLocalizedString(it["title"])
                        : Film4kResolver.pickLocalizedString(it["name"])
                    rows.append(makeSearchChannel(
                        provider: "vs",
                        slug: slug,
                        title: title,
                        poster: Self.absHttpUrl(rawPoster, base: vsOrig),
                        lang: Film4kResolver.pickLocalizedString(it["lang"]),
                        year: Film4kResolver.pickLocalizedString(it["year"]),
                        idx: i
                    ))
                }
                let pag = d["pagination"] as? [String: Any]
                let totalPages = (pag?["totalPages"] as? Int) ?? (pag?["totalPages"] as? NSNumber)?.intValue ?? p
                return (rows, p < totalPages)
            }
        }

        if provider == "nguonc" {
            let hits = try await Hh3dResolver.shared.searchNguoncMovies(query: query)
            let rows = hits.enumerated().map { idx, it in
                makeSearchChannel(provider: "nguonc", slug: it.slug, title: it.title, poster: it.poster, lang: it.badge, year: "", idx: idx)
            }
            return (rows, false)
        }

        if provider == "film4k" && !film4kForceGateway {
            if let items = try? await Film4kResolver.shared.search(origin: film4kOrigin, query: query, page: p) {
                let rows = items.enumerated().map { idx, it in
                    makeSearchChannel(provider: "film4k", slug: it.slug, title: it.name, poster: it.poster, lang: it.lang, year: it.year, idx: idx)
                }
                return (rows, items.count >= 20)
            }
        }

        // hihi, np, cobe (and film4k backend fallback) via authenticated /getlink/extra-search.php
        let urlStr = "https://\(activeHost)/getlink/extra-search.php?provider=\(provider)&q=\(encQ)&page=\(p)"
        let data = try await fetchBackendOrExternal(rawUrl: urlStr, expectM3U: false)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["items"] as? [[String: Any]] else {
            return ([], false)
        }
        var rows: [ChannelItem] = []
        var seen = Set<String>()
        for (i, row) in list.enumerated() {
            let slug = ((row["slug"] as? String) ?? (row["id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !slug.isEmpty, seen.insert(slug).inserted else { continue }
            let title = Film4kResolver.pickLocalizedString(row["name"]).isEmpty
                ? Film4kResolver.pickLocalizedString(row["title"])
                : Film4kResolver.pickLocalizedString(row["name"])
            rows.append(makeSearchChannel(
                provider: provider,
                slug: slug,
                title: title,
                poster: Film4kResolver.pickLocalizedString(row["poster"]),
                lang: Film4kResolver.pickLocalizedString(row["lang"]),
                year: Film4kResolver.pickLocalizedString(row["year"]),
                idx: i
            ))
        }
        let more = (obj["more"] as? Bool) ?? false
        return (rows, more)
    }

    public func prepareSearchedMovie(_ ch: ChannelItem) async throws -> WatchFilmDetail {
        let prov = ch.searchProvider.lowercased()
        let slug = ch.searchSlug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prov.isEmpty, !slug.isEmpty else { throw URLError(.badURL) }
        if prov == "hh3d" {
            if !hasFetchedSources || !authorizedSourceIds.contains("movie-hh3d-test") {
                throw URLError(.noPermissionsToReadFile)
            }
            let watchUrl = ch.episodesUrl ?? ch.url
            return try await fetchEpisodes(episodesUrl: watchUrl)
        }
        if !hasFetchedSources || !authorizedMovieProviders.contains(prov) {
            throw URLError(.noPermissionsToReadFile)
        }

        if prov == "nguonc" {
            Task(priority: .utility) {
                await self.sendNguoncStatsPing(bytes: 4096)
            }
            let enc = slug.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? slug
            return try await Hh3dResolver.shared.fetchNguoncEpisodes(watchUrl: "https://nguonc.luxubu.local/watch?menu=search&slug=\(enc)")
        }

        if prov == "cpc" {
            let enc = slug.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? slug
            let epUrl = (ch.episodesUrl?.contains("/getlink/cpc-episodes.php") == true)
                ? (ch.episodesUrl ?? "https://\(activeHost)/getlink/cpc-episodes.php?slug=\(enc)")
                : "https://\(activeHost)/getlink/cpc-episodes.php?slug=\(enc)"
            return try await fetchEpisodes(episodesUrl: epUrl)
        }

        if prov == "film4k" {
            if !film4kForceGateway, let detail = try? await Film4kResolver.shared.getWatchDetail(origin: film4kOrigin, slug: slug, forceFresh: false) {
                return detail
            }
            let enc = slug.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? slug
            return try await fetchEpisodes(episodesUrl: "https://\(activeHost)/getlink/extra-episodes.php?provider=film4k&slug=\(enc)")
        }

        if prov == "kk" {
            let kkOrig = currentCinemaOrigin("kk", fallback: "https://phimapi.com")
            let enc = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
            if let d = try? await fetchPublicJson("\(kkOrig)/phim/\(enc)", timeout: 15) {
                var eps: [EpisodeItem] = []
                let groups = (d["episodes"] as? [[String: Any]]) ?? []
                for (i, grp) in groups.enumerated() {
                    let srv = ((grp["server_name"] as? String) ?? "Server \(i + 1)").trimmingCharacters(in: .whitespaces)
                    let sdata = (grp["server_data"] as? [[String: Any]]) ?? []
                    for (j, it) in sdata.enumerated() {
                        let u = ((it["link_m3u8"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard u.lowercased().hasPrefix("http") else { continue }
                        let epName = ((it["name"] as? String) ?? "Tập \(j + 1)").trimmingCharacters(in: .whitespaces)
                        let display = groups.count > 1 ? "\(epName) · \(srv)" : epName
                        eps.append(EpisodeItem(id: "kk-\(i)-\(j)", name: display, server: srv, url: u))
                    }
                }
                if !eps.isEmpty {
                    let movie = d["movie"] as? [String: Any]
                    let title = (movie?["name"] as? String) ?? ch.name
                    let poster = (movie?["poster_url"] as? String) ?? (movie?["thumb_url"] as? String) ?? ch.logo
                    return WatchFilmDetail(title: title, poster: poster, episodes: eps, firstUrl: eps[0].url)
                }
            }
        }

        if prov == "mam" {
            let mamOrig = currentCinemaOrigin("mam", fallback: "https://api.mamphim.site")
            let versions = [(1, "Vietsub"), (2, "Thuyết minh"), (3, "Lồng tiếng")]
            var eps: [EpisodeItem] = []
            var seenUrls = Set<String>()
            let dataRe = Self.mamDataRe
            let seasonRe = Self.mamSeasonRe
            let numRe = Self.mamNumRe

            for (ver, verLabel) in versions {
                var season = 0
                var number = 0
                var seenStep = Set<String>()
                for step in 0..<60 {
                    let sk = "\(season)|\(number)"
                    if !seenStep.insert(sk).inserted { break }
                    let enc = slug.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? slug
                    let q = "id=\(enc)&ver=\(ver)" + (season > 0 ? "&season=\(season)&episode=\(number)" : "")
                    guard let url = URL(string: "\(mamOrig)/api/v1/player/embed?\(q)") else { break }
                    var req = URLRequest(url: url)
                    req.timeoutInterval = 12
                    req.setValue(Film4kResolver.browserUA, forHTTPHeaderField: "User-Agent")
                    guard let (raw, resp) = try? await session.data(for: req),
                          let http = resp as? HTTPURLResponse, http.statusCode == 200,
                          let html = String(data: raw, encoding: .utf8) else { break }
                    let ns = html as NSString
                    guard let m = dataRe.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
                          m.numberOfRanges >= 2 else { break }
                    let jsonStr = ns.substring(with: m.range(at: 1))
                    guard let jData = jsonStr.data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: jData) as? [String: Any],
                          let epObj = obj["episode"] as? [String: Any],
                          let link = (epObj["link"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          link.lowercased().hasPrefix("http"), link.lowercased().contains(".m3u8") else { break }
                    if seenUrls.insert(link).inserted {
                        var curS = season
                        if curS <= 0, let sm = seasonRe.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)), sm.numberOfRanges >= 2 {
                            curS = Int(ns.substring(with: sm.range(at: 1))) ?? 1
                        }
                        if curS <= 0 { curS = 1 }
                        var curN = number
                        if curN <= 0 {
                            let labelStr = (epObj["slug"] as? String) ?? (epObj["name"] as? String) ?? ""
                            let lns = labelStr as NSString
                            if let nm = numRe.firstMatch(in: labelStr, range: NSRange(location: 0, length: lns.length)), nm.numberOfRanges >= 2 {
                                curN = Int(lns.substring(with: nm.range(at: 1))) ?? (step + 1)
                            } else {
                                curN = step + 1
                            }
                        }
                        let isSingle = (obj["isSingleMovie"] as? Bool) == true && (obj["nextEpisode"] as? [String: Any]) == nil
                        let epName = isSingle ? "Full · \(verLabel)" : ((curS > 1 ? "P\(curS) · " : "") + "Tập \(curN) · \(verLabel)")
                        eps.append(EpisodeItem(id: "mam-\(ver)-\(curS)-\(curN)", name: epName, server: verLabel, url: link))
                    }
                    guard let nxt = obj["nextEpisode"] as? [String: Any],
                          let nsNum = (nxt["season_number"] as? Int) ?? (nxt["season_number"] as? NSNumber)?.intValue,
                          let neNum = (nxt["episode"] as? Int) ?? (nxt["episode"] as? NSNumber)?.intValue,
                          nsNum > 0, neNum > 0 else { break }
                    season = nsNum
                    number = neNum
                }
                if eps.count >= 2 { break }
            }
            if !eps.isEmpty {
                return WatchFilmDetail(title: ch.name, poster: ch.logo, episodes: eps, firstUrl: eps[0].url)
            }
        }

        if prov == "vs" {
            let enc = slug.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? slug
            let data = try await fetchBackendOrExternal(rawUrl: "https://\(activeHost)/getlink/vsmov-movie.php?slug=\(enc)&version=0", expectM3U: false)
            let detail = try parseWatchFilmDetail(from: data)
            if !detail.episodes.isEmpty { return detail }
            if !detail.firstUrl.isEmpty {
                return WatchFilmDetail(title: detail.title, poster: detail.poster.isEmpty ? ch.logo : detail.poster, episodes: [EpisodeItem(id: "vs-0", name: "Full", server: "VSMOV", url: detail.firstUrl)], firstUrl: detail.firstUrl)
            }
            throw URLError(.resourceUnavailable)
        }

        // hihi, np, cobe via /getlink/extra-movie.php (returns signed playback tickets!)
        let enc = slug.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? slug
        let data = try await fetchBackendOrExternal(rawUrl: "https://\(activeHost)/getlink/extra-movie.php?provider=\(prov)&slug=\(enc)", expectM3U: false)
        let detail = try parseWatchFilmDetail(from: data)
        if !detail.episodes.isEmpty { return detail }
        if !detail.firstUrl.isEmpty {
            return WatchFilmDetail(title: detail.title, poster: detail.poster.isEmpty ? ch.logo : detail.poster, episodes: [EpisodeItem(id: "\(prov)-0", name: "Full", server: CinemaProviderOption.shortName(for: prov), url: detail.firstUrl)], firstUrl: detail.firstUrl)
        }
        throw URLError(.resourceUnavailable)
    }

    public func searchYoutubeCatalog(source: SourceItem, query: String) async throws -> [ChannelItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, var comps = URLComponents(string: source.url) else { return [] }
        if Self.isBackendHost(comps.host) {
            comps.host = activeHost
        }
        comps.path = "/getlink/youtube-search"
        var qItems = (comps.queryItems ?? []).filter { $0.name != "provider" && $0.name != "event" && $0.name != "q" }
        qItems.append(URLQueryItem(name: "provider", value: "yt"))
        qItems.append(URLQueryItem(name: "event", value: "search"))
        qItems.append(URLQueryItem(name: "q", value: q))
        comps.queryItems = qItems
        guard let targetUrl = comps.url else { return [] }

        var req = URLRequest(url: targetUrl)
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        let (data, http) = try await sendSignedRequest(req)
        guard (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = obj["rows"] as? [[String: Any]] else {
            throw URLError(.badServerResponse)
        }

        var out: [ChannelItem] = []
        for (idx, row) in rows.enumerated() {
            let vid = ((row["id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let pageUrl = ((row["page"] as? String) ?? (vid.isEmpty ? "" : "https://www.youtube.com/watch?v=\(vid)")).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pageUrl.isEmpty else { continue }
            let title = ((row["title"] as? String) ?? "Video #\(idx + 1)").trimmingCharacters(in: .whitespacesAndNewlines)
            let thumb = (row["thumbnail"] as? String) ?? (vid.isEmpty ? "" : "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg")
            var subParts: [String] = []
            if let chName = row["channel"] as? String, !chName.isEmpty { subParts.append(chName) }
            if let dur = row["duration"] as? String, !dur.isEmpty { subParts.append(dur) }
            let badge = subParts.isEmpty ? "YouTube" : subParts.joined(separator: " · ")
            out.append(
                ChannelItem(
                    id: "yt-s-\(idx)-\(vid)",
                    name: title,
                    url: pageUrl,
                    logo: thumb,
                    group: badge,
                    episodesUrl: nil,
                    isInfoCard: false,
                    searchBadge: badge
                )
            )
        }
        return out
    }

    public func searchMovies(source: SourceItem, query: String, page: Int = 1) async throws -> [MovieSearchItem] {
        let scope = source.movieProvider.isEmpty ? "all" : source.movieProvider
        let res = await searchAllCinemas(query: query, scope: scope, page: page)
        return res.items.map { ch in
            MovieSearchItem(
                id: ch.id,
                slug: ch.searchSlug,
                name: ch.name,
                poster: ch.logo,
                lang: ch.searchBadge,
                year: "",
                episodesUrl: ch.episodesUrl ?? "",
                playUrl: ch.url
            )
        }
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
            if let (data, http) = try? await sendSignedRequest(req),
               http.statusCode == 200,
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
                let hostTok = tokenForHost(host)
                var (data, http) = try await executeAuthedGet(url: target, deviceId: deviceId, token: hostTok)
                if (http.statusCode == 401 || http.statusCode == 403), isJsonError(data) {
                    if let refreshed = await refreshTokenOnHost(host, fresh: false) {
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

    private func sendSignedRequest(_ rawReq: URLRequest, retried: Bool = false) async throws -> (Data, HTTPURLResponse) {
        var req = rawReq
        let devId = KeychainStore.shared.getOrCreateDeviceId()
        AppProofSigner.shared.sign(request: &req, deviceId: devId)
        let (data, resp) = try await session.data(for: req)
        AppProofSigner.shared.syncFromResponse(resp)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 403 && !retried,
           let text = String(data: data, encoding: .utf8),
           text.contains("proof_clock_skew") {
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let srv = (obj["serverTime"] as? NSNumber)?.int64Value {
                AppProofSigner.shared.syncServerTime(srv)
            }
            return try await sendSignedRequest(rawReq, retried: true)
        }
        return (data, http)
    }

    private func executeAuthedGet(url: URL, deviceId: String, token: String) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 18
        req.setValue(deviceId, forHTTPHeaderField: "X-Device")
        if !token.isEmpty {
            req.setValue(token, forHTTPHeaderField: "X-Access-Token")
        }
        return try await sendSignedRequest(req)
    }

    private func refreshTokenOnHost(_ host: String, fresh: Bool = false) async -> String? {
        guard let url = URL(string: "https://\(host)/getlink/access-api.php") else { return nil }
        let sendTok = (host == Self.standbyHost && !paidSessionToken.isEmpty) ? paidSessionToken : tokenForHost(host)
        let payload = buildAccessPayload(action: "check", code: nil, token: sendTok, skipUpdate: true, fresh: fresh)
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 10
        guard let (data, http) = try? await sendSignedRequest(req),
              http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(AccessResponse.self, from: data),
              decoded.ok else {
            return nil
        }
        if let t = decoded.token, t.count == 64 {
            persistSessionToken(t, sessionType: decoded.sessionType, host: host)
            return t
        }
        let fallbackTok = tokenForHost(host)
        return fallbackTok.count == 64 ? fallbackTok : nil
    }

    private func sendFilm4kStatsPing(sourceUrl: String, bytes: Int) async {
        guard !sourceUrl.isEmpty,
              sourceUrl.contains("id=movie-film4k-test"),
              !sourceUrl.contains("ping=1") else { return }
        let now = Date()
        guard now.timeIntervalSince(lastFilm4kPingAt) >= 60 else { return }
        lastFilm4kPingAt = now
        var targetUrl = sourceUrl
        if var comps = URLComponents(string: sourceUrl), Self.isBackendHost(comps.host) {
            comps.host = activeHost
            if let rebuilt = comps.url?.absoluteString {
                targetUrl = rebuilt
            }
        }
        let sep = targetUrl.contains("?") ? "&" : "?"
        let safeBytes = max(0, min(10_000_000, bytes))
        guard let url = URL(string: "\(targetUrl)\(sep)ping=1&bytes=\(safeBytes)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 5
        _ = try? await sendSignedRequest(req)
    }

    public func sendHh3dStatsPing(bytes: Int = 4096) async {
        let sourceUrl = hh3dTicketUrl
        guard !sourceUrl.isEmpty,
              sourceUrl.contains("id=movie-hh3d-test"),
              !sourceUrl.contains("ping=1") else { return }
        let now = Date()
        guard now.timeIntervalSince(lastHh3dPingAt) >= 45 else { return }
        lastHh3dPingAt = now
        var targetUrl = sourceUrl
        if var comps = URLComponents(string: sourceUrl), Self.isBackendHost(comps.host) {
            comps.host = activeHost
            if let rebuilt = comps.url?.absoluteString {
                targetUrl = rebuilt
            }
        }
        let sep = targetUrl.contains("?") ? "&" : "?"
        let safeBytes = max(0, min(10_000_000, bytes))
        guard let url = URL(string: "\(targetUrl)\(sep)ping=1&bytes=\(safeBytes)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 5
        _ = try? await sendSignedRequest(req)
    }

    public func sendNguoncStatsPing(bytes: Int = 4096) async {
        let sourceUrl = nguoncTicketUrl
        guard !sourceUrl.isEmpty,
              sourceUrl.contains("id=movie-nguonc-test"),
              !sourceUrl.contains("ping=1") else { return }
        let now = Date()
        guard now.timeIntervalSince(lastNguoncPingAt) >= 45 else { return }
        lastNguoncPingAt = now
        var targetUrl = sourceUrl
        if var comps = URLComponents(string: sourceUrl), Self.isBackendHost(comps.host) {
            comps.host = activeHost
            if let rebuilt = comps.url?.absoluteString {
                targetUrl = rebuilt
            }
        }
        let sep = targetUrl.contains("?") ? "&" : "?"
        let safeBytes = max(0, min(10_000_000, bytes))
        guard let url = URL(string: "\(targetUrl)\(sep)ping=1&bytes=\(safeBytes)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 5
        _ = try? await sendSignedRequest(req)
    }

    private func isJsonError(_ data: Data) -> Bool {
        let prefix = String(data: data.prefix(16), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return prefix.hasPrefix("{")
    }
}
