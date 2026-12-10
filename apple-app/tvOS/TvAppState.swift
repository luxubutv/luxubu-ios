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
    @Published var activeHost: String = BackendClient.primaryHost
    @Published var serverMode: ServerMode = KeychainStore.shared.serverMode

    @Published var pendingUpdate: IosUpdatePayload? = nil
    @Published var showUpdateSheet: Bool = false
    private var skippedUpdateThisSession: Bool = false
    private var heartbeatTask: Task<Void, Never>? = nil
    private var lastAccessCheckAt: Date = .distantPast

    @Published var favorites: [FavoriteRecord] = KeychainStore.shared.loadFavorites()
    @Published var recents: [FavoriteRecord] = KeychainStore.shared.loadRecent()

    func bootstrap() async {
        isLoading = true
        errorMessage = nil
        LocalProxyServer.shared.startIfNeeded()

        do {
            let access = try await BackendClient.shared.postAccess(action: "check", skipUpdate: skippedUpdateThisSession)
            lastAccessCheckAt = Date()
            activeHost = await BackendClient.shared.currentActiveHost()
            serverMode = await BackendClient.shared.currentServerMode()
            applyAccessResponse(access)
            startHeartbeatLoop()

            if let upd = (access.tvosUpdate ?? access.iosUpdate), upd.enabled == true, upd.updateAvailable == true, !skippedUpdateThisSession {
                pendingUpdate = upd
                showUpdateSheet = true
            }

            if access.ok {
                needsActivation = false
                let loaded = try await BackendClient.shared.fetchSources()
                sources = loaded
                activeHost = await BackendClient.shared.currentActiveHost()
            } else {
                needsActivation = true
                activationMessage = access.message ?? "Vui lòng nhập mã kích hoạt."
            }
        } catch {
            errorMessage = "Không kết nối được máy chủ LuXuBu TV. Kiểm tra mạng và thử lại."
        }
        isLoading = false
    }

    func activate(code: String) async -> (ok: Bool, message: String) {
        do {
            let res = try await BackendClient.shared.postAccess(action: "activate", code: code, skipUpdate: skippedUpdateThisSession)
            lastAccessCheckAt = Date()
            activeHost = await BackendClient.shared.currentActiveHost()
            applyAccessResponse(res)
            if res.ok {
                needsActivation = false
                startHeartbeatLoop()
                let loaded = try await BackendClient.shared.fetchSources()
                sources = loaded
                return (true, res.message ?? "Kích hoạt thành công!")
            }
            return (false, res.message ?? "Mã kích hoạt không hợp lệ.")
        } catch {
            return (false, "Lỗi kết nối máy chủ. Vui lòng thử lại.")
        }
    }

    func switchServerMode(_ mode: ServerMode) async {
        await BackendClient.shared.setServerMode(mode)
        serverMode = mode
        await bootstrap()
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
        skippedUpdateThisSession = true
        showUpdateSheet = false
    }

    func startHeartbeatLoop() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 900_000_000_000) // 15 minutes
                if Task.isCancelled { break }
                await self?.performHeartbeatCheck()
            }
        }
    }

    func handleReturnToForeground() {
        LocalProxyServer.shared.ensureRunning()
        guard !isLoading else { return }
        if Date().timeIntervalSince(lastAccessCheckAt) >= 240 {
            Task { [weak self] in
                await self?.performHeartbeatCheck()
            }
        }
    }

    private func performHeartbeatCheck() async {
        do {
            let access = try await BackendClient.shared.postAccess(action: "check", skipUpdate: true)
            lastAccessCheckAt = Date()
            activeHost = await BackendClient.shared.currentActiveHost()
            applyAccessResponse(access)
            if !access.ok {
                needsActivation = true
                activationMessage = access.message ?? "Mã kích hoạt đã hết hạn hoặc bị thu hồi."
            }
        } catch {
            // Transient network error during background heartbeat: keep watching uninterrupted
        }
    }

    func refreshLocalLists() {
        favorites = KeychainStore.shared.loadFavorites()
        recents = KeychainStore.shared.loadRecent()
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
