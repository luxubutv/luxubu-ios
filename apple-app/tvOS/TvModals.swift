import SwiftUI

struct TvActivationView: View {
    let isModal: Bool
    @EnvironmentObject var appState: TvAppState
    @Environment(\.dismiss) private var dismiss

    @State private var code: String = ""
    @State private var isSubmitting: Bool = false
    @State private var feedback: String? = nil
    @State private var isSuccess: Bool = false

    var body: some View {
        ZStack {
            TvTheme.backgroundGradient

            VStack(spacing: 28) {
                Image("LuXuBuLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 70)

                Text("Kích hoạt LuXuBu TV · Apple TV")
                    .font(.title2.weight(.bold))
                    .foregroundColor(.white)

                Text(appState.activationMessage)
                    .font(.body)
                    .foregroundColor(TvTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 700)

                TextField("Nhập mã kích hoạt...", text: $code)
                    .disableAutocorrection(true)
                    .frame(width: 560)

                if let msg = feedback {
                    Text(msg)
                        .font(.headline)
                        .foregroundColor(isSuccess ? .green : .orange)
                        .multilineTextAlignment(.center)
                }

                HStack(spacing: 22) {
                    if isModal {
                        Button { dismiss() } label: {
                            Text("Đóng")
                                .font(.headline)
                                .foregroundColor(.white)
                                .padding(.horizontal, 42)
                                .padding(.vertical, 16)
                        }
                        .buttonStyle(TvFocusCardStyle(cornerRadius: 16))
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
                            ProgressView()
                                .padding(.horizontal, 42)
                                .padding(.vertical, 16)
                        } else {
                            Text("Kích hoạt")
                                .font(.headline.weight(.bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 48)
                                .padding(.vertical, 16)
                        }
                    }
                    .buttonStyle(TvFocusCardStyle(active: true, cornerRadius: 16))
                    .disabled(isSubmitting || code.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(54)
            .tvGlassCard(cornerRadius: 26)
        }
        .preferredColorScheme(.dark)
    }
}

struct TvUpdateSheetView: View {
    let update: IosUpdatePayload
    let onSkip: () -> Void

    var body: some View {
        ZStack {
            TvTheme.backgroundGradient

            VStack(spacing: 24) {
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 64))
                    .foregroundColor(TvTheme.accentCyan)

                Text("Có bản cập nhật Apple TV mới \(update.versionName ?? "")")
                    .font(.title2.weight(.bold))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)

                if let notes = update.releaseNotes, !notes.isEmpty {
                    Text(notes)
                        .font(.body)
                        .foregroundColor(.white.opacity(0.9))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: 820, alignment: .leading)
                        .padding(22)
                        .tvGlassCard(cornerRadius: 16)
                }

                VStack(spacing: 8) {
                    Text("Tải file LuXuBuTV-AppleTV.ipa mới nhất trên máy tính tại:")
                        .font(.callout)
                        .foregroundColor(TvTheme.textSecondary)
                    Text(update.appPageUrl ?? "https://tvluxubu.pages.dev/")
                        .font(.system(.headline, design: .monospaced))
                        .foregroundColor(TvTheme.accentCyan)
                    Text("Sau đó cài đè qua Sideloadly (Wi-Fi) hoặc Xcode mà không mất bản quyền.")
                        .font(.caption)
                        .foregroundColor(TvTheme.textSecondary)
                }
                .padding(18)
                .tvGlassCard(cornerRadius: 16)

                Button {
                    onSkip()
                } label: {
                    Text("BỎ QUA")
                        .font(.headline.weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 48)
                        .padding(.vertical, 16)
                }
                .buttonStyle(TvFocusCardStyle(active: true, cornerRadius: 16))
            }
            .padding(48)
            .tvGlassCard(cornerRadius: 26)
        }
        .preferredColorScheme(.dark)
    }
}

struct TvEpisodesSheetView: View {
    let channel: ChannelItem
    let sourceId: String
    let detail: WatchFilmDetail
    let onSelectEpisode: (Int) -> Void

    @EnvironmentObject var appState: TvAppState
    @Environment(\.dismiss) private var dismiss
    @State private var isFav: Bool = false

    private let columns = [
        GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 20)
    ]

    var body: some View {
        ZStack {
            TvTheme.backgroundGradient

            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    HStack(spacing: 24) {
                        TvPosterImage(urlString: detail.poster.isEmpty ? channel.logo : detail.poster, contentMode: .fit)
                            .frame(width: 240, height: 150)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                        VStack(alignment: .leading, spacing: 10) {
                            Text(detail.title)
                                .font(.title2.weight(.bold))
                                .foregroundColor(.white)
                            Text("\(detail.episodes.count) tập / nguồn phát · Vuốt xuống trên Siri Remote khi xem để chọn Âm thanh & Phụ đề VN")
                                .font(.callout)
                                .foregroundColor(TvTheme.accentCyan)

                            HStack(spacing: 16) {
                                Button {
                                    onSelectEpisode(0)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "play.fill")
                                        Text("Phát ngay")
                                    }
                                    .font(.headline)
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 28)
                                    .padding(.vertical, 14)
                                }
                                .buttonStyle(TvFocusCardStyle(active: true, cornerRadius: 14))

                                Button {
                                    isFav = appState.toggleFavorite(channel, sourceId: sourceId)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: isFav ? "star.fill" : "star")
                                            .foregroundColor(isFav ? .yellow : .white)
                                        Text(isFav ? "Đã yêu thích" : "Yêu thích")
                                    }
                                    .font(.headline)
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 26)
                                    .padding(.vertical, 14)
                                }
                                .buttonStyle(TvFocusCardStyle(cornerRadius: 14))

                                Button { dismiss() } label: {
                                    Text("Đóng")
                                        .font(.headline)
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 26)
                                        .padding(.vertical, 14)
                                }
                                .buttonStyle(TvFocusCardStyle(cornerRadius: 14))
                            }
                            .padding(.top, 6)
                        }

                        Spacer()
                    }
                    .padding(24)
                    .tvGlassCard(cornerRadius: 20)

                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(Array(detail.episodes.enumerated()), id: \.offset) { idx, ep in
                            Button {
                                onSelectEpisode(idx)
                            } label: {
                                VStack(spacing: 6) {
                                    Text(ep.name)
                                        .font(.headline)
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    if !ep.server.isEmpty {
                                        Text(ep.server)
                                            .font(.caption)
                                            .foregroundColor(TvTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 18)
                                .padding(.horizontal, 12)
                            }
                            .buttonStyle(TvFocusCardStyle(cornerRadius: 14))
                        }
                    }
                    .padding(.vertical, 10)
                }
                .padding(54)
            }
        }
        .onAppear {
            isFav = KeychainStore.shared.isFavorite(channel: channel)
        }
        .preferredColorScheme(.dark)
    }
}
