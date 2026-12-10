import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var showActivation = false
    @State private var statusBanner: String? = nil
    @State private var copiedId = false

    private var deviceId: String { KeychainStore.shared.getOrCreateDeviceId() }

    var body: some View {
        NavigationView {
            ZStack {
                LxbTheme.backgroundGradient

                ScrollView {
                    VStack(spacing: 12) {
                        if let banner = statusBanner {
                            Text(banner)
                                .font(.footnote.weight(.semibold))
                                .foregroundColor(LxbTheme.accentCyan)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .lxbGlassCard(active: true, cornerRadius: 12)
                        }

                        infoSection

                        serverSection

                        actionsSection
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Cài đặt · LuXuBu TV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Đóng") { dismiss() }
                        .foregroundColor(LxbTheme.accentCyan)
                }
            }
            .sheet(isPresented: $showActivation) {
                ActivationView(isModal: true)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var infoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("Phiên bản", "\(BackendClient.appVersionName) (Build \(BackendClient.appVersionCode))")
            row("Gói quyền", appState.tierLabel)
            row("Hạn sử dụng key", appState.licenseExpiryLabel)
            row("Máy chủ đang dùng", appState.activeHost == BackendClient.primaryHost ? "Chính (tvluxubu)" : "Dự phòng (luxubutv)")

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("ID thiết bị (Keychain)")
                        .font(.caption)
                        .foregroundColor(LxbTheme.textSecondary)
                    Text(String(deviceId.prefix(20)) + "...")
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundColor(.white)
                }
                Spacer()
                Button(copiedId ? "Đã chép" : "Sao chép ID") {
                    UIPasteboard.general.string = deviceId
                    copiedId = true
                }
                .font(.caption.weight(.bold))
                .foregroundColor(LxbTheme.accentCyan)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .lxbGlassCard(cornerRadius: 8)
            }
        }
        .padding(14)
        .lxbGlassCard(cornerRadius: 14)
    }

    private var serverSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Chế độ máy chủ")
                .font(.subheadline.weight(.bold))
                .foregroundColor(.white)
            Text("Mặc định tự động chuyển sang máy chủ Dự phòng nếu Chính bị lỗi hoặc bị nhà mạng chặn.")
                .font(.caption)
                .foregroundColor(LxbTheme.textSecondary)

            HStack(spacing: 10) {
                Button {
                    Task {
                        await appState.switchServerMode(.auto)
                        statusBanner = "Đã chuyển chế độ Tự động (Ưu tiên Chính)."
                    }
                } label: {
                    Text("Tự động (Chính)")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .lxbGlassCard(active: appState.serverMode == .auto, cornerRadius: 10)
                }

                Button {
                    Task {
                        await appState.switchServerMode(.standby)
                        statusBanner = "Đã ghim Máy chủ Dự phòng (luxubutv)."
                    }
                } label: {
                    Text("Ghim Dự phòng")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .lxbGlassCard(active: appState.serverMode == .standby, cornerRadius: 10)
                }
            }
        }
        .padding(14)
        .lxbGlassCard(cornerRadius: 14)
    }

    private var actionsSection: some View {
        VStack(spacing: 10) {
            settingsButton("Kiểm tra cập nhật", icon: "arrow.down.circle.fill") {
                Task {
                    statusBanner = await appState.checkForUpdatesManually()
                }
            }

            settingsButton("Nhập mã kích hoạt mới", icon: "key.fill") {
                showActivation = true
            }

            settingsButton("Mở trang tải & Nguồn cập nhật (/app)", icon: "safari.fill") {
                if let url = URL(string: "https://tvluxubu.pages.dev/") {
                    UIApplication.shared.open(url)
                }
            }

            settingsButton("Tải lại toàn bộ danh sách", icon: "arrow.clockwise") {
                Task {
                    await appState.bootstrap()
                    statusBanner = "Đã làm mới toàn bộ danh sách!"
                }
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundColor(LxbTheme.textSecondary)
            Spacer()
            Text(value)
                .font(.footnote.weight(.semibold))
                .foregroundColor(.white)
        }
    }

    private func settingsButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundColor(LxbTheme.accentCyan)
                    .frame(width: 22)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(LxbTheme.textSecondary)
            }
            .padding(14)
            .lxbGlassCard(cornerRadius: 12)
        }
        .buttonStyle(.plain)
    }
}
