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
    private let defaults = UserDefaults.standard
    private let lock = NSLock()

    private let kServerMode = "lxb_server_mode"
    private let kFavorites = "lxb_favorites_v1"
    private let kResumes = "lxb_resumes_v1"
    private let kRecent = "lxb_recent_v1"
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
        defaults.removeObject(forKey: "lxb_token_fallback")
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
