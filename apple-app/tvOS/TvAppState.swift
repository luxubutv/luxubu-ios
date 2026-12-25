import Foundation
import SwiftUI

@MainActor
final class TvAppState: ObservableObject {
    @Published var isLoading: Bool = true
    @Published var errorMessage: String? = nil
    @Published var needsActivation: Bool = false
    @Published var activationMessage: String = "Vui lòng nhập mã kích hoạt."
    @Published var homeTitle: String = "LuXuBu TV"
    @Published var tierLabel: String = "Miễn phí"
    @Published var licenseExpiryLabel: String = "Đang kiểm tra..."
    @Published var announcementTitle: String? = nil
    @Published var announcementMessage: String? = nil
    @Published var sources: [SourceItem] = []
    @Published var customSources: [SourceItem] = KeychainStore.shared.loadCustomSources()
    @Published var activeHost: String = BackendClient.primaryHost

    var allSources: [SourceItem] {
        sources + customSources
    }

    @Published var pendingUpdate: IosUpdatePayload? = nil
    @Published var showUpdateSheet: Bool = false
    @Published var updateRequired: Bool = false
    @Published var accessRevokedBanner: String? = nil

    private var skippedUpdateThisSession: Bool = false
    private var heartbeatTask: Task<Void, Never>? = nil
    private var lastAccessCheckAt: Date = .distantPast
    private var lastAccessSignature: String = ""
    private var accessSeq: Int = 0
    private var isCheckingAccess: Bool = false

    private static let accessSnapKey = "lxb_tvos_access_snap_v1"
    private static let accessFreshTtlSec: TimeInterval = 300   // 5 minutes warm start
    private static let accessGraceTtlSec: TimeInterval = 1800  // 30 minutes offline grace

    private struct CachedAccessSnapshot: Codable {
        let savedAt: TimeInterval
        let homeTitle: String
        let tierLabel: String
        let licenseExpiryLabel: String
        let accessSignature: String
        let sources: [SourceItem]
    }

    @Published var favorites: [FavoriteRecord] = KeychainStore.shared.loadFavorites()
    @Published var recents: [FavoriteRecord] = KeychainStore.shared.loadRecent()

    private func loadCachedSnapshot() -> (snap: CachedAccessSnapshot, isFresh: Bool)? {
        guard let data = UserDefaults.standard.data(forKey: Self.accessSnapKey),
              let snap = try? JSONDecoder().decode(CachedAccessSnapshot.self, from: data),
              !snap.sources.isEmpty else {
            return nil
        }
        let age = Date().timeIntervalSince1970 - snap.savedAt
        guard age >= 0 && age <= Self.accessGraceTtlSec else { return nil }
        return (snap, age <= Self.accessFreshTtlSec)
    }

    private func saveCachedSnapshot(sources: [SourceItem]) {
        guard !sources.isEmpty else { return }
        let snap = CachedAccessSnapshot(
            savedAt: Date().timeIntervalSince1970,
            homeTitle: homeTitle,
            tierLabel: tierLabel,
            licenseExpiryLabel: licenseExpiryLabel,
            accessSignature: lastAccessSignature,
            sources: sources
        )
        if let data = try? JSONEncoder().encode(snap) {
            UserDefaults.standard.set(data, forKey: Self.accessSnapKey)
        }
    }

    private func clearCachedSnapshot() {
        UserDefaults.standard.removeObject(forKey: Self.accessSnapKey)
    }

    public static func classifyAccessError(_ access: AccessResponse) -> String {
        if let msg = access.message, !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return msg
        }
        let reason = (access.reason ?? "").lowercased()
        if reason.contains("expired") { return "Mã kích hoạt đã hết hạn. Vui lòng gia hạn hoặc nhập mã mới." }
        if reason.contains("revoked") { return "Mã kích hoạt đã bị thu hồi bởi quản trị viên." }
        if reason.contains("device_limit") || reason.contains("limit") { return "Mã đã đạt giới hạn số thiết bị cho phép." }
        if reason.contains("invalid") || reason.contains("not_found") { return "Mã kích hoạt không đúng. Vui lòng kiểm tra lại." }
        if reason.contains("forbidden") { return "Thiết bị hoặc nguồn phát đang bị giới hạn quyền truy cập." }
        return "Vui lòng nhập mã kích hoạt."
    }

    func bootstrap(forceFresh: Bool = false) async {
        accessSeq += 1
        let mySeq = accessSeq
        errorMessage = nil
        accessRevokedBanner = nil
        LocalProxyServer.shared.startIfNeeded()

        let cached = !forceFresh ? loadCachedSnapshot() : nil
        var hydratedEarly = false
        if let cached, cached.isFresh {
            hydratedEarly = true
            homeTitle = cached.snap.homeTitle
            tierLabel = cached.snap.tierLabel
            licenseExpiryLabel = cached.snap.licenseExpiryLabel
            lastAccessSignature = cached.snap.accessSignature
            sources = cached.snap.sources
            needsActivation = false
            isLoading = false
            startHeartbeatLoop()
        } else {
            isLoading = true
        }

        isCheckingAccess = true
        defer { isCheckingAccess = false }

        do {
            let access = try await BackendClient.shared.postAccess(action: "check", skipUpdate: skippedUpdateThisSession, fresh: true)
            guard mySeq == accessSeq else { return }
            lastAccessCheckAt = Date()
            activeHost = await BackendClient.shared.currentActiveHost()
            applyAccessResponse(access)
            lastAccessSignature = Self.accessSignature(for: access)
            startHeartbeatLoop()

            // STRICT: tvOS uses access.tvosUpdate ONLY (never fall back to access.iosUpdate!)
            let isMandatory = (access.updateRequired == true)
            if let upd = access.tvosUpdate, upd.enabled == true,
               (upd.updateAvailable == true || isMandatory),
               (isMandatory || !skippedUpdateThisSession) {
                pendingUpdate = upd
                updateRequired = isMandatory
                showUpdateSheet = true
            } else if isMandatory {
                pendingUpdate = IosUpdatePayload(
                    versionName: "Bản chính thức mới nhất",
                    appPageUrl: "https://tvluxubu.pages.dev/",
                    releaseNotes: access.message ?? "Phiên bản hiện tại đã ngừng hỗ trợ. Vui lòng tải bản LuXuBu TV chính thức tại tvluxubu.pages.dev."
                )
                updateRequired = true
                showUpdateSheet = true
            } else {
                updateRequired = false
            }

            if access.ok {
                needsActivation = false
                let loaded = try await BackendClient.shared.fetchSources(fresh: true)
                guard mySeq == accessSeq else { return }
                sources = loaded
                activeHost = await BackendClient.shared.currentActiveHost()
                saveCachedSnapshot(sources: loaded)
            } else {
                sources = []
                clearCachedSnapshot()
                await BackendClient.shared.clearAllowance()
                needsActivation = true
                activationMessage = Self.classifyAccessError(access)
            }
        } catch {
            guard mySeq == accessSeq else { return }
            if !hydratedEarly, let cached {
                homeTitle = cached.snap.homeTitle
                tierLabel = cached.snap.tierLabel
                licenseExpiryLabel = cached.snap.licenseExpiryLabel
                lastAccessSignature = cached.snap.accessSignature
                sources = cached.snap.sources
                needsActivation = false
                startHeartbeatLoop()
            } else if !hydratedEarly {
                errorMessage = "Không kết nối được máy chủ LuXuBu TV. Kiểm tra mạng và thử lại."
            }
        }
        isLoading = false
    }

    func activate(code: String) async -> (ok: Bool, message: String) {
        do {
            let res = try await BackendClient.shared.postAccess(action: "activate", code: code, skipUpdate: skippedUpdateThisSession, fresh: true)
            lastAccessCheckAt = Date()
            activeHost = await BackendClient.shared.currentActiveHost()
            applyAccessResponse(res)
            lastAccessSignature = Self.accessSignature(for: res)
            if res.ok {
                needsActivation = false
                accessRevokedBanner = nil
                await BackendClient.shared.invalidateAllCaches()
                startHeartbeatLoop()
                let loaded = try await BackendClient.shared.fetchSources(fresh: true)
                sources = loaded
                return (true, res.message ?? "Kích hoạt thành công!")
            }
            return (false, res.message ?? "Mã kích hoạt không hợp lệ.")
        } catch {
            return (false, "Lỗi kết nối máy chủ. Vui lòng thử lại.")
        }
    }

    func checkForUpdatesManually() async -> String {
        if let upd = await BackendClient.shared.checkIosUpdate() {
            if upd.enabled == true && upd.updateAvailable == true {
                pendingUpdate = upd
                showUpdateSheet = true
                return "Có bản mới \(upd.versionName ?? "")!"
            }
            return "Bạn đang dùng phiên bản mới nhất (\(BackendClient.appVersionName))."
        }
        return "Không kiểm tra được cập nhật lúc này."
    }

    func dismissUpdateForSession() {
        guard !updateRequired else { return }
        skippedUpdateThisSession = true
        showUpdateSheet = false
    }

    func startHeartbeatLoop() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 180_000_000_000) // 3 minutes
                if Task.isCancelled { break }
                await self?.performHeartbeatCheck()
            }
        }
    }

    func handleReturnToForeground() {
        LocalProxyServer.shared.ensureRunning()
        guard !isLoading else { return }
        if Date().timeIntervalSince(lastAccessCheckAt) >= 30 {
            Task { [weak self] in
                await self?.performHeartbeatCheck()
            }
        }
    }

    private static func accessSignature(for access: AccessResponse) -> String {
        "\(access.ok)|\(access.activationMode ?? "")|\(access.policyMode ?? "")|\(access.policyRevision ?? "")|\(access.catalogRevision ?? "")"
    }

    private func performHeartbeatCheck() async {
        guard !isCheckingAccess else { return }
        accessSeq += 1
        let mySeq = accessSeq
        isCheckingAccess = true
        defer { isCheckingAccess = false }
        do {
            let access = try await BackendClient.shared.postAccess(action: "check", skipUpdate: true, fresh: true)
            guard mySeq == accessSeq else { return }
            lastAccessCheckAt = Date()
            activeHost = await BackendClient.shared.currentActiveHost()
            applyAccessResponse(access)
            let sig = Self.accessSignature(for: access)
            let changed = !lastAccessSignature.isEmpty && sig != lastAccessSignature
            lastAccessSignature = sig

            if access.updateRequired == true {
                if let upd = access.tvosUpdate, upd.enabled == true {
                    pendingUpdate = upd
                } else {
                    pendingUpdate = IosUpdatePayload(
                        versionName: "Bản chính thức mới nhất",
                        appPageUrl: "https://tvluxubu.pages.dev/",
                        releaseNotes: access.message ?? "Phiên bản hiện tại đã ngừng hỗ trợ. Vui lòng tải bản LuXuBu TV chính thức tại tvluxubu.pages.dev."
                    )
                }
                updateRequired = true
                showUpdateSheet = true
            }

            if !access.ok {
                sources = []
                clearCachedSnapshot()
                await BackendClient.shared.clearAllowance()
                needsActivation = true
                activationMessage = Self.classifyAccessError(access)
            } else {
                needsActivation = false
                if changed || sources.isEmpty {
                    if let loaded = try? await BackendClient.shared.fetchSources(fresh: true) {
                        guard mySeq == accessSeq else { return }
                        sources = loaded
                        activeHost = await BackendClient.shared.currentActiveHost()
                        saveCachedSnapshot(sources: loaded)
                    }
                } else {
                    saveCachedSnapshot(sources: sources)
                }
            }
        } catch {
            // Transient network error during background heartbeat: keep watching uninterrupted
        }
    }

    func isSourceAllowed(sourceId: String, movieProvider: String = "") -> Bool {
        if needsActivation { return false }
        let lid = sourceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prov = movieProvider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if prov.isEmpty && !lid.isEmpty && customSources.contains(where: { $0.id.lowercased() == lid }) {
            return true
        }
        guard !sources.isEmpty else { return false }
        if !lid.isEmpty && sources.contains(where: { $0.id.lowercased() == lid }) {
            return true
        }
        if !prov.isEmpty {
            if prov == "hh3d" {
                return sources.contains(where: { $0.isHh3d })
            }
            return sources.contains(where: { $0.movieProvider.lowercased() == prov })
        }
        return false
    }

    func refreshCustomSources() {
        customSources = KeychainStore.shared.loadCustomSources()
    }

    func addCustomSource(name: String, url: String) -> (ok: Bool, source: SourceItem?, message: String) {
        let res = KeychainStore.shared.addCustomSource(name: name, url: url)
        refreshCustomSources()
        if res.ok, let src = res.source {
            return (true, src, "Đã thêm nguồn \"\(src.name)\"")
        }
        return (false, nil, res.error ?? "Không thể thêm nguồn M3U.")
    }

    func updateCustomSource(id: String, name: String, url: String) -> (ok: Bool, source: SourceItem?, message: String) {
        let res = KeychainStore.shared.updateCustomSource(id: id, name: name, url: url)
        refreshCustomSources()
        if res.ok, let src = res.source {
            return (true, src, "Đã cập nhật nguồn \"\(src.name)\"")
        }
        return (false, nil, res.error ?? "Không thể cập nhật nguồn M3U.")
    }

    func removeCustomSource(id: String) {
        KeychainStore.shared.removeCustomSource(id: id)
        refreshCustomSources()
    }

    func refreshLocalLists() {
        favorites = KeychainStore.shared.loadFavorites()
        recents = KeychainStore.shared.loadRecent()
    }

    func favorites(forSource source: SourceItem) -> [FavoriteRecord] {
        let bucket = KeychainStore.shared.cinemaBucket(for: source.id, channel: nil)
        return favorites.filter { rec in
            guard KeychainStore.shared.cinemaBucket(for: rec) == bucket else { return false }
            return rec.searchProvider.isEmpty
                ? isSourceAllowed(sourceId: rec.sourceId, movieProvider: "")
                : isSourceAllowed(sourceId: "", movieProvider: rec.searchProvider)
        }
    }

    func recents(forSource source: SourceItem) -> [FavoriteRecord] {
        let bucket = KeychainStore.shared.cinemaBucket(for: source.id, channel: nil)
        return recents.filter { rec in
            guard KeychainStore.shared.cinemaBucket(for: rec) == bucket else { return false }
            return rec.searchProvider.isEmpty
                ? isSourceAllowed(sourceId: rec.sourceId, movieProvider: "")
                : isSourceAllowed(sourceId: "", movieProvider: rec.searchProvider)
        }
    }

    func toggleFavorite(_ channel: ChannelItem, sourceId: String) -> Bool {
        let added = KeychainStore.shared.toggleFavorite(channel: channel, sourceId: sourceId)
        refreshLocalLists()
        return added
    }

    func recordWatched(_ channel: ChannelItem, sourceId: String) {
        KeychainStore.shared.recordRecent(channel: channel, sourceId: sourceId)
        refreshLocalLists()
    }

    private func applyAccessResponse(_ access: AccessResponse) {
        if let title = access.homeTitle, !title.trimmingCharacters(in: .whitespaces).isEmpty {
            homeTitle = title
        }
        switch (access.activationMode ?? access.tier ?? "").lowercased() {
        case "vip": tierLabel = "VIP"
        case "standard": tierLabel = "Tiêu chuẩn"
        case "free": tierLabel = "Miễn phí"
        default: tierLabel = access.ok ? "Đã kích hoạt" : "Chưa kích hoạt"
        }
        licenseExpiryLabel = access.formattedLicenseExpiry()
        if let ann = access.announcement, ann.enabled == true,
           let msg = ann.message, !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            announcementTitle = ann.title
            announcementMessage = msg
        } else {
            announcementTitle = nil
            announcementMessage = nil
        }
    }
}
