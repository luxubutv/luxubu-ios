import Foundation
import Security
import CryptoKit
#if canImport(UIKit)
import UIKit
#endif

public final class KeychainStore: @unchecked Sendable {
    public static let shared = KeychainStore()

    #if os(tvOS)
    private let service = "app.luxubu.tvos.storage"
    #else
    private let service = "app.luxubu.ios.storage"
    #endif
    private let deviceIdAccount = "device_id_sha256"
    private let tokenAccount = "access_token"
    private let paidTokenAccount = "paid_access_token"
    private let defaults = UserDefaults.standard
    private let lock = NSLock()

    private let kServerMode = "lxb_server_mode"
    private let kSessionType = "lxb_session_type"
    private let kFavorites = "lxb_favorites_v1"
    private let kResumes = "lxb_resumes_v1"
    private let kSeriesResumes = "lxb_series_resumes_v1"
    private let kRecent = "lxb_recent_v1"
    private let kCatalogRevision = "lxb_sources_catalog_rev"
    private let kFilm4kOrigin = "lxb_film4k_origin"
    private let kFilm4kGroupNames = "lxb_film4k_group_names"
    private let kFilm4kDisplayLimits = "lxb_film4k_display_limits"
    private let kHh3dSites = "lxb_hh3d_sites_v1"
    private let kHh3dTicketUrl = "lxb_hh3d_ticket_url"
    private let kNguoncOrigin = "lxb_nguonc_origin"
    private let kNguoncTicketUrl = "lxb_nguonc_ticket_url"
    private let kAuthorizedSourceIds = "lxb_authorized_source_ids"
    private let kAuthorizedMovieProviders = "lxb_authorized_movie_providers"
    private let kCustomSources = "lxb_custom_sources_v1"
    private let kMaxCustomSources = 30
    private let kMaxResumeEntries = 200
    private let kMaxRecentEntries = 80

    private init() {}

    public func getOrCreateDeviceId() -> String {
        lock.lock()
        defer { lock.unlock() }

        if let existing = readKeychainString(account: deviceIdAccount), isHex64(existing) {
            return existing
        }
        if let fallback = defaults.string(forKey: "lxb_device_id_fallback"), isHex64(fallback) {
            saveKeychainString(fallback, account: deviceIdAccount)
            return fallback
        }

        var seed = UUID().uuidString
        #if canImport(UIKit)
        if let idfv = UIDevice.current.identifierForVendor?.uuidString, !idfv.isEmpty {
            #if os(tvOS)
            seed = "luxubu-tvos:\(idfv):\(UUID().uuidString)"
            #else
            seed = "luxubu-ios:\(idfv):\(UUID().uuidString)"
            #endif
        }
        #endif
        let digest = SHA256.hash(data: Data(seed.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        saveKeychainString(hex, account: deviceIdAccount)
        defaults.set(hex, forKey: "lxb_device_id_fallback")
        return hex
    }

    public func loadSessionToken() -> String {
        lock.lock()
        defer { lock.unlock() }
        if let k = readKeychainString(account: tokenAccount), isHex64(k) {
            return k
        }
        let d = defaults.string(forKey: "lxb_token_fallback") ?? ""
        return isHex64(d) ? d : ""
    }

    public func saveSessionToken(_ token: String) {
        lock.lock()
        defer { lock.unlock() }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if isHex64(trimmed) {
            saveKeychainString(trimmed, account: tokenAccount)
            defaults.set(trimmed, forKey: "lxb_token_fallback")
        }
    }

    public func clearSessionToken() {
        lock.lock()
        defer { lock.unlock() }
        deleteKeychain(account: tokenAccount)
        deleteKeychain(account: paidTokenAccount)
        defaults.removeObject(forKey: "lxb_token_fallback")
        defaults.removeObject(forKey: "lxb_paid_token_fallback")
        defaults.removeObject(forKey: kSessionType)
    }

    public func loadPaidSessionToken() -> String {
        lock.lock()
        defer { lock.unlock() }
        if let k = readKeychainString(account: paidTokenAccount), isHex64(k) {
            return k
        }
        let d = defaults.string(forKey: "lxb_paid_token_fallback") ?? ""
        return isHex64(d) ? d : ""
    }

    public func savePaidSessionToken(_ token: String) {
        lock.lock()
        defer { lock.unlock() }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if isHex64(trimmed) {
            saveKeychainString(trimmed, account: paidTokenAccount)
            defaults.set(trimmed, forKey: "lxb_paid_token_fallback")
        }
    }

    public func clearPaidSessionToken() {
        lock.lock()
        defer { lock.unlock() }
        deleteKeychain(account: paidTokenAccount)
        defaults.removeObject(forKey: "lxb_paid_token_fallback")
    }

    public var sessionType: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            return defaults.string(forKey: kSessionType) ?? ""
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            defaults.set(newValue, forKey: kSessionType)
        }
    }

    public var serverMode: ServerMode {
        get {
            lock.lock()
            defer { lock.unlock() }
            let raw = defaults.string(forKey: kServerMode) ?? ServerMode.auto.rawValue
            return ServerMode(rawValue: raw) ?? .auto
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            defaults.set(newValue.rawValue, forKey: kServerMode)
        }
    }

    // MARK: - Local Custom M3U Sources (Android / Windows / Tizen / webOS Parity)

    public static func isValidCustomSourceUrl(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 2048 else { return false }
        let low = s.lowercased()
        guard low.hasPrefix("http://") || low.hasPrefix("https://") else { return false }
        guard let u = URL(string: s),
              let scheme = u.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = u.host, !host.isEmpty else {
            return false
        }
        return !BackendClient.isBackendHost(host)
    }

    public func loadCustomSources() -> [SourceItem] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: kCustomSources),
              let list = try? JSONDecoder().decode([SourceItem].self, from: data) else {
            return []
        }
        var out: [SourceItem] = []
        var seen = Set<String>()
        for item in list where out.count < kMaxCustomSources {
            let trimmedName = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedUrl = item.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard item.id.hasPrefix("custom-"),
                  !trimmedName.isEmpty,
                  Self.isValidCustomSourceUrl(trimmedUrl),
                  seen.insert(item.id).inserted else {
                continue
            }
            out.append(SourceItem(
                id: item.id,
                name: String(trimmedName.prefix(60)),
                url: trimmedUrl,
                logo: "",
                isCustom: true
            ))
        }
        return out
    }

    private func persistCustomSourcesLocked(_ list: [SourceItem]) {
        let capped = Array(list.prefix(kMaxCustomSources))
        if let encoded = try? JSONEncoder().encode(capped) {
            defaults.set(encoded, forKey: kCustomSources)
        }
    }

    public func addCustomSource(name rawName: String, url rawUrl: String) -> (ok: Bool, source: SourceItem?, error: String?) {
        let name = String(rawName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        let url = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            return (false, nil, "Vui lòng nhập tên nguồn hiển thị.")
        }
        let low = url.lowercased()
        if !(low.hasPrefix("http://") || low.hasPrefix("https://")) {
            return (false, nil, "Đường dẫn phải bắt đầu bằng http:// hoặc https:// hợp lệ.")
        }
        guard let parsed = URL(string: url), let host = parsed.host, !host.isEmpty else {
            return (false, nil, "Đường dẫn M3U không hợp lệ.")
        }
        if BackendClient.isBackendHost(host) {
            return (false, nil, "Không thể thêm máy chủ hệ thống làm nguồn cá nhân.")
        }

        lock.lock()
        defer { lock.unlock() }
        var list = (defaults.data(forKey: kCustomSources).flatMap { try? JSONDecoder().decode([SourceItem].self, from: $0) }) ?? []
        if let idx = list.firstIndex(where: { $0.url == url }) {
            let updated = SourceItem(id: list[idx].id, name: name, url: url, logo: "", isCustom: true)
            list[idx] = updated
            persistCustomSourcesLocked(list)
            return (true, updated, nil)
        }
        if list.count >= kMaxCustomSources {
            return (false, nil, "Đã đạt giới hạn tối đa \(kMaxCustomSources) nguồn cá nhân.")
        }
        let newId = "custom-\(Int64(Date().timeIntervalSince1970 * 1000))-\(Int.random(in: 1000...9999))"
        let created = SourceItem(id: newId, name: name, url: url, logo: "", isCustom: true)
        list.append(created)
        persistCustomSourcesLocked(list)
        return (true, created, nil)
    }

    public func updateCustomSource(id: String, name rawName: String, url rawUrl: String) -> (ok: Bool, source: SourceItem?, error: String?) {
        let name = String(rawName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        let url = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            return (false, nil, "Vui lòng nhập tên nguồn hiển thị.")
        }
        guard Self.isValidCustomSourceUrl(url) else {
            return (false, nil, "Đường dẫn M3U không hợp lệ (cần http:// hoặc https:// công khai).")
        }

        lock.lock()
        defer { lock.unlock() }
        var list = (defaults.data(forKey: kCustomSources).flatMap { try? JSONDecoder().decode([SourceItem].self, from: $0) }) ?? []
        guard let idx = list.firstIndex(where: { $0.id == id }) else {
            return (false, nil, "Không tìm thấy nguồn cần sửa.")
        }
        let updated = SourceItem(id: id, name: name, url: url, logo: "", isCustom: true)
        list[idx] = updated
        persistCustomSourcesLocked(list)
        return (true, updated, nil)
    }

    public func removeCustomSource(id: String) {
        lock.lock()
        defer { lock.unlock() }
        var list = (defaults.data(forKey: kCustomSources).flatMap { try? JSONDecoder().decode([SourceItem].self, from: $0) }) ?? []
        list.removeAll { $0.id == id }
        persistCustomSourcesLocked(list)
    }

    // MARK: - Favorites

    public func loadFavorites() -> [FavoriteRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: kFavorites),
              let list = try? JSONDecoder().decode([FavoriteRecord].self, from: data) else {
            return []
        }
        return list.sorted { $0.addedAt > $1.addedAt }
    }

    public func toggleFavorite(channel: ChannelItem, sourceId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var list = (defaults.data(forKey: kFavorites).flatMap { try? JSONDecoder().decode([FavoriteRecord].self, from: $0) }) ?? []
        let key = channelKey(channel)
        if let idx = list.firstIndex(where: { $0.key == key }) {
            list.remove(at: idx)
            if let encoded = try? JSONEncoder().encode(list) {
                defaults.set(encoded, forKey: kFavorites)
            }
            return false
        } else {
            let rec = FavoriteRecord(
                key: key,
                sourceId: sourceId,
                name: channel.name,
                url: channel.url,
                logo: channel.logo,
                group: channel.group,
                episodesUrl: channel.episodesUrl,
                referer: channel.referer,
                origin: channel.origin,
                userAgent: channel.userAgent,
                addedAt: Date().timeIntervalSince1970,
                manifestType: channel.manifestType,
                licenseType: channel.licenseType,
                clearKeyHex: channel.clearKeyHex,
                searchProvider: channel.searchProvider,
                searchSlug: channel.searchSlug,
                searchBadge: channel.searchBadge
            )
            list.insert(rec, at: 0)
            if list.count > 200 { list = Array(list.prefix(200)) }
            if let encoded = try? JSONEncoder().encode(list) {
                defaults.set(encoded, forKey: kFavorites)
            }
            return true
        }
    }

    public func isFavorite(channel: ChannelItem) -> Bool {
        let key = channelKey(channel)
        return loadFavorites().contains { $0.key == key }
    }

    // MARK: - Recently Watched & Resume Positions

    public func loadRecent() -> [FavoriteRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: kRecent),
              let list = try? JSONDecoder().decode([FavoriteRecord].self, from: data) else {
            return []
        }
        return list.sorted { $0.addedAt > $1.addedAt }
    }

    public func recordRecent(channel: ChannelItem, sourceId: String) {
        guard !channel.isInfoCard else { return }
        lock.lock()
        defer { lock.unlock() }
        var list = (defaults.data(forKey: kRecent).flatMap { try? JSONDecoder().decode([FavoriteRecord].self, from: $0) }) ?? []
        let key = channelKey(channel)
        list.removeAll { $0.key == key }
        let rec = FavoriteRecord(
            key: key,
            sourceId: sourceId,
            name: channel.name,
            url: channel.url,
            logo: channel.logo,
            group: channel.group,
            episodesUrl: channel.episodesUrl,
            referer: channel.referer,
            origin: channel.origin,
            userAgent: channel.userAgent,
            addedAt: Date().timeIntervalSince1970,
            manifestType: channel.manifestType,
            licenseType: channel.licenseType,
            clearKeyHex: channel.clearKeyHex,
            searchProvider: channel.searchProvider,
            searchSlug: channel.searchSlug,
            searchBadge: channel.searchBadge
        )
        list.insert(rec, at: 0)
        if list.count > kMaxRecentEntries {
            list = Array(list.prefix(kMaxRecentEntries))
        }
        if let encoded = try? JSONEncoder().encode(list) {
            defaults.set(encoded, forKey: kRecent)
        }
    }

    public func saveResume(url: String, title: String, poster: String, episodeName: String?, position: Double, duration: Double) {
        guard position >= 10, duration >= 60 else { return }
        // Clear resume when finished (>= 95%)
        let clearIfDone = position >= duration * 0.95
        lock.lock()
        defer { lock.unlock() }
        var dict = (defaults.data(forKey: kResumes).flatMap { try? JSONDecoder().decode([String: ResumeRecord].self, from: $0) }) ?? [:]
        let key = resumeKey(url)
        if clearIfDone {
            dict.removeValue(forKey: key)
        } else {
            dict[key] = ResumeRecord(
                key: key,
                title: title,
                poster: poster,
                url: url,
                episodeName: episodeName,
                positionSeconds: position,
                durationSeconds: duration,
                updatedAt: Date().timeIntervalSince1970
            )
            if dict.count > kMaxResumeEntries {
                let sortedKeys = dict.values.sorted { $0.updatedAt > $1.updatedAt }.prefix(kMaxResumeEntries).map { $0.key }
                let keep = Set(sortedKeys)
                dict = dict.filter { keep.contains($0.key) }
            }
        }
        if let encoded = try? JSONEncoder().encode(dict) {
            defaults.set(encoded, forKey: kResumes)
        }
    }

    public func loadResumePosition(url: String) -> Double {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: kResumes),
              let dict = try? JSONDecoder().decode([String: ResumeRecord].self, from: data),
              let rec = dict[resumeKey(url)] else {
            return 0
        }
        return rec.positionSeconds
    }

    // MARK: - Series-Level Resume Storage (Cinema 1-8 & HH 3D Parity)

    public func saveSeriesResume(
        movieKey: String,
        episodeIndex: Int,
        episodeUrl: String,
        episodeName: String,
        positionSec: Double,
        durationSec: Double
    ) {
        let cleanKey = movieKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty, episodeIndex >= 0 else { return }
        let safePos: Double
        if durationSec >= 60 && positionSec >= durationSec * 0.96 {
            safePos = 0
        } else {
            safePos = (positionSec.isFinite && positionSec >= 0) ? positionSec : 0
        }
        let safeDur = (durationSec.isFinite && durationSec >= 0) ? durationSec : 0

        lock.lock()
        defer { lock.unlock() }
        var dict = (defaults.data(forKey: kSeriesResumes).flatMap { try? JSONDecoder().decode([String: SeriesResumeRecord].self, from: $0) }) ?? [:]
        dict[cleanKey] = SeriesResumeRecord(
            movieKey: cleanKey,
            episodeIndex: episodeIndex,
            episodeUrl: episodeUrl,
            episodeName: episodeName,
            positionSeconds: safePos,
            durationSeconds: safeDur,
            updatedAt: Date().timeIntervalSince1970
        )
        if dict.count > kMaxResumeEntries {
            let keep = Set(dict.values.sorted { $0.updatedAt > $1.updatedAt }.prefix(kMaxResumeEntries).map { $0.movieKey })
            dict = dict.filter { keep.contains($0.key) }
        }
        if let encoded = try? JSONEncoder().encode(dict) {
            defaults.set(encoded, forKey: kSeriesResumes)
        }
    }

    public func loadSeriesResume(movieKey: String) -> SeriesResumeRecord? {
        let cleanKey = movieKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: kSeriesResumes),
              let dict = try? JSONDecoder().decode([String: SeriesResumeRecord].self, from: data) else {
            return nil
        }
        return dict[cleanKey]
    }

    // MARK: - Per-Cinema Bucketed Favorites & Recents Isolation

    public func cinemaBucket(for sourceId: String, channel: ChannelItem? = nil) -> String {
        if let ch = channel {
            let prov = ch.searchProvider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !prov.isEmpty {
                switch prov {
                case "vsmov": return "vs"
                case "nguonphim": return "np"
                default: return prov
                }
            }
            let ep = (ch.episodesUrl ?? "").lowercased()
            let u = ch.url.lowercased()
            if ep.contains("nguonc.luxubu.local") || ep.contains("/getlink/nguonc-watch") || u.contains("nguonc.luxubu.local") {
                return "nguonc"
            }
            if ep.contains("hh3d.luxubu.local") || ep.contains("/getlink/hh3d-watch") || u.contains("hh3d.luxubu.local") {
                return "hh3d"
            }
            if ep.contains("provider=film4k") || u.contains("provider=film4k") || u.contains("id=movie-film4k-test") {
                return "film4k"
            }
            if ep.contains("provider=hihi") || u.contains("provider=hihi") { return "hihi" }
            if ep.contains("provider=np") || u.contains("provider=np") { return "np" }
            if ep.contains("provider=cobe") || u.contains("provider=cobe") { return "cobe" }
            if ep.contains("vsmov") || u.contains("vsmov") { return "vs" }
        }

        let lid = sourceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lid.contains("hh3d") { return "hh3d" }
        if lid.contains("nguonc") { return "nguonc" }
        if lid.contains("film4k") { return "film4k" }
        if lid.contains("vsmov") { return "vs" }
        if lid.contains("kk") { return "kk" }
        if lid.contains("mam") { return "mam" }
        if lid.contains("hihi") { return "hihi" }
        if lid.contains("nguonphim") || lid == "movie-np-test" || lid.contains("-np-") { return "np" }
        if lid.contains("cobe") { return "cobe" }
        return lid
    }

    public func cinemaBucket(for record: FavoriteRecord) -> String {
        cinemaBucket(for: record.sourceId, channel: record.toChannelItem())
    }

    public func favorites(forSource source: SourceItem) -> [FavoriteRecord] {
        let targetBucket = cinemaBucket(for: source.id, channel: nil)
        return loadFavorites().filter { cinemaBucket(for: $0) == targetBucket }
    }

    public func recents(forSource source: SourceItem) -> [FavoriteRecord] {
        let targetBucket = cinemaBucket(for: source.id, channel: nil)
        return loadRecent().filter { cinemaBucket(for: $0) == targetBucket }
    }

    // MARK: - Dynamic Admin Configs & Source Allowances Persistence

    public var catalogRevision: String {
        get {
            lock.lock(); defer { lock.unlock() }
            return defaults.string(forKey: kCatalogRevision) ?? ""
        }
        set {
            lock.lock(); defer { lock.unlock() }
            defaults.set(newValue, forKey: kCatalogRevision)
        }
    }

    public var persistedFilm4kOrigin: String {
        get {
            lock.lock(); defer { lock.unlock() }
            return defaults.string(forKey: kFilm4kOrigin) ?? "https://film4k.pl"
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://") else { return }
            lock.lock(); defer { lock.unlock() }
            defaults.set(trimmed, forKey: kFilm4kOrigin)
        }
    }

    public var persistedFilm4kForceGateway: Bool {
        get {
            lock.lock(); defer { lock.unlock() }
            return defaults.bool(forKey: "lxb_film4k_force_gateway_v1")
        }
        set {
            lock.lock(); defer { lock.unlock() }
            defaults.set(newValue, forKey: "lxb_film4k_force_gateway_v1")
        }
    }

    public var persistedCinemaOrigins: [String: String] {
        get {
            lock.lock(); defer { lock.unlock() }
            guard let data = defaults.data(forKey: "lxb_cinema_origins_v1"),
                  let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
                return [:]
            }
            return dict
        }
        set {
            lock.lock(); defer { lock.unlock() }
            if let encoded = try? JSONEncoder().encode(newValue) {
                defaults.set(encoded, forKey: "lxb_cinema_origins_v1")
            }
        }
    }

    public var persistedFilm4kGroupNames: [String: String] {
        get {
            lock.lock(); defer { lock.unlock() }
            guard let data = defaults.data(forKey: kFilm4kGroupNames),
                  let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
                return [:]
            }
            return dict
        }
        set {
            lock.lock(); defer { lock.unlock() }
            if let encoded = try? JSONEncoder().encode(newValue) {
                defaults.set(encoded, forKey: kFilm4kGroupNames)
            }
        }
    }

    public var persistedFilm4kDisplayLimits: [String: Int] {
        get {
            lock.lock(); defer { lock.unlock() }
            guard let data = defaults.data(forKey: kFilm4kDisplayLimits),
                  let dict = try? JSONDecoder().decode([String: Int].self, from: data) else {
                return [:]
            }
            return dict
        }
        set {
            lock.lock(); defer { lock.unlock() }
            if let encoded = try? JSONEncoder().encode(newValue) {
                defaults.set(encoded, forKey: kFilm4kDisplayLimits)
            }
        }
    }

    public var persistedHh3dSites: [Hh3dSiteInfo]? {
        get {
            lock.lock(); defer { lock.unlock() }
            guard let data = defaults.data(forKey: kHh3dSites),
                  let list = try? JSONDecoder().decode([Hh3dSiteInfo].self, from: data),
                  !list.isEmpty else {
                return nil
            }
            return list
        }
        set {
            lock.lock(); defer { lock.unlock() }
            if let val = newValue, let encoded = try? JSONEncoder().encode(val) {
                defaults.set(encoded, forKey: kHh3dSites)
            } else {
                defaults.removeObject(forKey: kHh3dSites)
            }
        }
    }

    public var persistedHh3dTicketUrl: String {
        get {
            lock.lock(); defer { lock.unlock() }
            return defaults.string(forKey: kHh3dTicketUrl) ?? ""
        }
        set {
            lock.lock(); defer { lock.unlock() }
            defaults.set(newValue, forKey: kHh3dTicketUrl)
        }
    }

    public var persistedNguoncOrigin: String {
        get {
            lock.lock(); defer { lock.unlock() }
            return defaults.string(forKey: kNguoncOrigin) ?? "https://phim.nguonc.com"
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://") else { return }
            lock.lock(); defer { lock.unlock() }
            defaults.set(trimmed, forKey: kNguoncOrigin)
        }
    }

    public var persistedNguoncTicketUrl: String {
        get {
            lock.lock(); defer { lock.unlock() }
            return defaults.string(forKey: kNguoncTicketUrl) ?? ""
        }
        set {
            lock.lock(); defer { lock.unlock() }
            defaults.set(newValue, forKey: kNguoncTicketUrl)
        }
    }

    public func saveSourceAllowance(sourceIds: Set<String>, movieProviders: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        if let sData = try? JSONEncoder().encode(Array(sourceIds)) {
            defaults.set(sData, forKey: kAuthorizedSourceIds)
        }
        if let pData = try? JSONEncoder().encode(Array(movieProviders)) {
            defaults.set(pData, forKey: kAuthorizedMovieProviders)
        }
    }

    public func loadAuthorizedSourceIds() -> Set<String>? {
        lock.lock(); defer { lock.unlock() }
        guard let data = defaults.data(forKey: kAuthorizedSourceIds),
              let arr = try? JSONDecoder().decode([String].self, from: data) else {
            return nil
        }
        return Set(arr)
    }

    public func loadAuthorizedMovieProviders() -> Set<String>? {
        lock.lock(); defer { lock.unlock() }
        guard let data = defaults.data(forKey: kAuthorizedMovieProviders),
              let arr = try? JSONDecoder().decode([String].self, from: data) else {
            return nil
        }
        return Set(arr)
    }

    public func clearAllowance() {
        lock.lock(); defer { lock.unlock() }
        defaults.removeObject(forKey: kAuthorizedSourceIds)
        defaults.removeObject(forKey: kAuthorizedMovieProviders)
        defaults.removeObject(forKey: kHh3dTicketUrl)
        defaults.removeObject(forKey: kNguoncTicketUrl)
    }

    public func channelKey(_ ch: ChannelItem) -> String {
        let base: String
        if !ch.searchProvider.isEmpty && !ch.searchSlug.isEmpty {
            base = "search:\(ch.searchProvider):\(ch.searchSlug)"
        } else if let ep = ch.episodesUrl, !ep.isEmpty {
            base = ep
        } else {
            base = ch.url
        }
        let digest = SHA256.hash(data: Data(base.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private func resumeKey(_ url: String) -> String {
        let digest = SHA256.hash(data: Data(url.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private func isHex64(_ s: String) -> Bool {
        guard s.count == 64 else { return false }
        for ch in s.unicodeScalars {
            let v = ch.value
            let ok = (v >= 48 && v <= 57) || (v >= 97 && v <= 102) || (v >= 65 && v <= 70)
            if !ok { return false }
        }
        return true
    }

    // MARK: - Keychain Low-Level

    private func readKeychainString(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func saveKeychainString(_ value: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private func deleteKeychain(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
