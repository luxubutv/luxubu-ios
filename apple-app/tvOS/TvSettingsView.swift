import SwiftUI

struct TvSettingsView: View {
    @EnvironmentObject var appState: TvAppState
    @Environment(\.dismiss) private var dismiss

    @State private var showActivation = false
    @State private var statusBanner: String? = nil

    private var deviceId: String { KeychainStore.shared.getOrCreateDeviceId() }

    var body: some View {
        ZStack {
            TvTheme.backgroundGradient

            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    HStack {
                        Text("Cài đặt · LuXuBu TV (Apple TV)")
                            .font(.title2.weight(.bold))
                            .foregroundColor(.white)
                        Spacer()
                        Button { dismiss() } label: {
                            Text("Đóng")
                                .font(.headline)
                                .foregroundColor(.white)
                                .padding(.horizontal, 30)
                                .padding(.vertical, 14)
                        }
                        .buttonStyle(TvFocusCardStyle(cornerRadius: 16))
                    }

                    if let banner = statusBanner {
                        Text(banner)
                            .font(.headline)
                            .foregroundColor(TvTheme.accentCyan)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(20)
                            .tvGlassCard(active: true, cornerRadius: 16)
                    }

                    infoSection
                    serverSection
                    actionsSection
                }
                .padding(54)
            }
        }
        .sheet(isPresented: $showActivation) {
            TvActivationView(isModal: true)
        }
        .preferredColorScheme(.dark)
    }

    private var infoSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("Phiên bản", "\(BackendClient.appVersionName) (Build \(BackendClient.appVersionCode))")
            row("Gói quyền", appState.tierLabel)
            row("Hạn sử dụng key", appState.licenseExpiryLabel)
            row("Máy chủ đang dùng", appState.activeHost == BackendClient.primaryHost ? "Chính (tvluxubu)" : "Dự phòng (luxubutv)")
            row("ID thiết bị (Keychain)", String(deviceId.prefix(28)) + "...")
            row("Trang tải bản mới", "https://tvluxubu.pages.dev/")
        }
        .padding(26)
        .tvGlassCard(cornerRadius: 20)
    }

    private var serverSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Chế độ máy chủ")
                .font(.headline)
                .foregroundColor(.white)
            Text("Mặc định tự động chuyển sang máy chủ Dự phòng nếu máy chủ Chính bị lỗi hoặc bị nhà mạng chặn.")
                .font(.callout)
                .foregroundColor(TvTheme.textSecondary)

            HStack(spacing: 22) {
                Button {
                    Task {
                        await appState.switchServerMode(.auto)
                        statusBanner = "Đã chuyển chế độ Tự động (Ưu tiên Chính)."
                    }
                } label: {
                    Text("Tự động (Ưu tiên Chính)")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                }
                .buttonStyle(TvFocusCardStyle(active: appState.serverMode == .auto, cornerRadius: 16))

                Button {
                    Task {
                        await appState.switchServerMode(.standby)
                        statusBanner = "Đã ghim Máy chủ Dự phòng (luxubutv)."
                    }
                } label: {
                    Text("Ghim Máy chủ Dự phòng")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                }
                .buttonStyle(TvFocusCardStyle(active: appState.serverMode == .standby, cornerRadius: 16))
            }
        }
        .padding(26)
        .tvGlassCard(cornerRadius: 20)
    }

    private var actionsSection: some View {
        HStack(spacing: 22) {
            actionBtn("Kiểm tra cập nhật", icon: "arrow.down.circle.fill") {
                Task {
                    statusBanner = await appState.checkForUpdatesManually()
                }
            }
            actionBtn("Nhập mã kích hoạt", icon: "key.fill") {
                showActivation = true
            }
            actionBtn("Tải lại danh sách", icon: "arrow.clockwise") {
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
                .font(.callout)
                .foregroundColor(TvTheme.textSecondary)
            Spacer()
            Text(value)
                .font(.callout.weight(.semibold))
                .foregroundColor(.white)
        }
    }

    private func actionBtn(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundColor(TvTheme.accentCyan)
                Text(title)
                    .font(.headline)
                    .foregroundColor(.white)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .padding(.horizontal, 16)
        }
        .buttonStyle(TvFocusCardStyle(cornerRadius: 16))
    }
}
