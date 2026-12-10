import SwiftUI
import UIKit

struct ActivationView: View {
    let isModal: Bool
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var code: String = ""
    @State private var isSubmitting: Bool = false
    @State private var feedback: String? = nil
    @State private var isSuccess: Bool = false

    var body: some View {
        ZStack {
            LxbTheme.backgroundGradient

            VStack(spacing: 18) {
                Image("LuXuBuLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 46)

                Text("Kích hoạt LuXuBu TV")
                    .font(.title3.weight(.bold))
                    .foregroundColor(.white)

                Text(appState.activationMessage)
                    .font(.footnote)
                    .foregroundColor(LxbTheme.textSecondary)
                    .multilineTextAlignment(.center)

                TextField("Nhập mã kích hoạt...", text: $code)
                    .textInputAutocapitalization(.characters)
                    .disableAutocorrection(true)
                    .foregroundColor(.white)
                    .padding(14)
                    .lxbGlassCard(cornerRadius: 12)

                if let msg = feedback {
                    Text(msg)
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(isSuccess ? .green : .orange)
                        .multilineTextAlignment(.center)
                }

                HStack(spacing: 12) {
                    if isModal {
                        Button("Đóng") { dismiss() }
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .lxbGlassCard(cornerRadius: 12)
                    }

                    Button {
                        Task {
                            isSubmitting = true
                            let res = await appState.activate(code: code)
                            isSuccess = res.ok
                            feedback = res.message
                            isSubmitting = false
                            if res.ok && isModal {
                                try? await Task.sleep(nanoseconds: 700_000_000)
                                dismiss()
                            }
                        }
                    } label: {
                        if isSubmitting {
                            ProgressView().tint(.white)
                        } else {
                            Text("Kích hoạt")
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.white)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .lxbGlassCard(active: true, cornerRadius: 12)
                    .disabled(isSubmitting || code.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(24)
            .frame(maxWidth: 420)
        }
        .preferredColorScheme(.dark)
    }
}

struct UpdateSheetView: View {
    let update: IosUpdatePayload
    let onSkip: () -> Void

    var body: some View {
        ZStack {
            LxbTheme.backgroundGradient

            VStack(spacing: 18) {
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 46))
                    .foregroundColor(LxbTheme.accentCyan)

                Text("Có bản cập nhật mới \(update.versionName ?? "")")
                    .font(.title3.weight(.bold))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)

                if let notes = update.releaseNotes, !notes.isEmpty {
                    ScrollView {
                        Text(notes)
                            .font(.footnote)
                            .foregroundColor(.white.opacity(0.9))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                    .padding(12)
                    .lxbGlassCard(cornerRadius: 12)
                }

                VStack(spacing: 10) {
                    if let tipa = update.tipaUrl,
                       let enc = tipa.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                       let tsUrl = URL(string: "apple-magnifier://install?url=\(enc)") {
                        Button {
                            UIApplication.shared.open(tsUrl)
                        } label: {
                            Label("Cập nhật nhanh bằng TrollStore", systemImage: "bolt.fill")
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .lxbGlassCard(active: true, cornerRadius: 12)
                        }
                    }

                    Button {
                        let page = update.appPageUrl ?? "https://tvluxubu.pages.dev/"
                        if let u = URL(string: page) { UIApplication.shared.open(u) }
                    } label: {
                        Label("Mở trang tải / Trình ký (AltStore, SideStore, Feather)", systemImage: "safari.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .lxbGlassCard(cornerRadius: 12)
                    }

                    Button("BỎ QUA") {
                        onSkip()
                    }
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(LxbTheme.textSecondary)
                    .padding(.top, 4)
                }
            }
            .padding(24)
            .frame(maxWidth: 440)
        }
        .preferredColorScheme(.dark)
    }
}

struct EpisodesSheetView: View {
    let channel: ChannelItem
    let detail: WatchFilmDetail
    let onSelectEpisode: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    private let columns = [
        GridItem(.adaptive(minimum: 105, maximum: 150), spacing: 10)
    ]

    var body: some View {
        NavigationView {
            ZStack {
                LxbTheme.backgroundGradient

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 12) {
                            RemotePosterImage(urlString: detail.poster.isEmpty ? channel.logo : detail.poster, contentMode: .fit)
                                .frame(width: 96, height: 68)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(detail.title)
                                    .font(.headline.weight(.bold))
                                    .foregroundColor(.white)
                                Text("\(detail.episodes.count) tập / nguồn phát")
                                    .font(.caption)
                                    .foregroundColor(LxbTheme.accentCyan)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .lxbGlassCard(cornerRadius: 14)

                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(Array(detail.episodes.enumerated()), id: \.offset) { idx, ep in
                                Button {
                                    onSelectEpisode(idx)
                                } label: {
                                    VStack(spacing: 3) {
                                        Text(ep.name)
                                            .font(.caption.weight(.bold))
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                        if !ep.server.isEmpty {
                                            Text(ep.server)
                                                .font(.caption2)
                                                .foregroundColor(LxbTheme.textSecondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .padding(.horizontal, 6)
                                    .lxbGlassCard(cornerRadius: 10)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(14)
                }
            }
            .navigationTitle("Chọn tập phim")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Đóng") { dismiss() }.foregroundColor(LxbTheme.accentCyan)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
