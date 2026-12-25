import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var showActivation = false
    @State private var showCustomSources = false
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
            .sheet(isPresented: $showCustomSources) {
                CustomSourceSheet(editingSource: nil)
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .foregroundColor(LxbTheme.accentCyan)
                Text("Chuyển đổi máy chủ tự động")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(.white)
            }
            Text("Luôn ưu tiên máy chủ Chính (tvluxubu) và tự động chuyển sang máy chủ Dự phòng (luxubutv) khi bị lỗi hoặc nhà mạng chặn, sau đó tự quay lại Chính khi kết nối ổn định.")
                .font(.caption)
                .foregroundColor(LxbTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

            settingsButton("Thêm / Quản lý nguồn M3U cá nhân (\(appState.customSources.count))", icon: "plus.rectangle.on.folder.fill") {
                showCustomSources = true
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
