import SwiftUI

struct TvSettingsView: View {
    @EnvironmentObject var appState: TvAppState
    @Environment(\.dismiss) private var dismiss

    @State private var showActivation = false
    @State private var showCustomSources = false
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
        .sheet(isPresented: $showCustomSources) {
            TvCustomSourceSheet(editingSource: nil)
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .foregroundColor(TvTheme.accentCyan)
                Text("Chuyển đổi máy chủ tự động")
                    .font(.headline)
                    .foregroundColor(.white)
            }
            Text("Luôn ưu tiên máy chủ Chính (tvluxubu) và tự động chuyển sang máy chủ Dự phòng (luxubutv) khi bị lỗi hoặc nhà mạng chặn, sau đó tự quay lại Chính khi ổn định.")
                .font(.callout)
                .foregroundColor(TvTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
            actionBtn("Nguồn M3U (\(appState.customSources.count))", icon: "plus.rectangle.on.folder.fill") {
                showCustomSources = true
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
