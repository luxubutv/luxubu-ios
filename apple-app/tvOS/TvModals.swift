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
    var isRequired: Bool = false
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

                if isRequired {
                    Text("Phiên bản này bắt buộc cập nhật để tiếp tục sử dụng.")
                        .font(.headline)
                        .foregroundColor(.orange)
                        .multilineTextAlignment(.center)
                }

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

                if !isRequired {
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
            }
            .padding(48)
            .tvGlassCard(cornerRadius: 26)
        }
        .preferredColorScheme(.dark)
    }
}

/// Full-screen Cinema-8-parity Series Episode Picker for Apple TV (tvOS 15+).
/// Dark #0D1119 background, 6-column Siri Remote focus grid (#3A9BCA focus border + 1.04x scale),
/// circular Back <, clean title, "{N} tập · Chọn tập để xem", "Tập mới nhất ↓" (>24 eps),
/// "▶ Tiếp tục xem: Tập X (MM:SS)", watched highlight (#1A2A3A/#3A9BCA) + focus restoration,
/// and smart Server/Audio pills (Thuyết minh -> Lồng tiếng -> Vietsub -> Khác, hidden for single-server).
struct TvEpisodesSheetView: View {
    let channel: ChannelItem
    let sourceId: String
    let detail: WatchFilmDetail
    let movieKey: String
    let activeEpisodeIndex: Int?
    let onSelectEpisode: (Int) -> Void

    @EnvironmentObject var appState: TvAppState
    @Environment(\.dismiss) private var dismiss

    @State private var selectedServerIdx: Int = 0
    @State private var isFav: Bool = false
    @State private var didInit: Bool = false
    @FocusState private var focusedEpId: String?

    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 18), count: 6)

    private var savedResume: SeriesResumeRecord? {
        KeychainStore.shared.loadSeriesResume(movieKey: movieKey)
    }

    private var effectiveSavedIndex: Int {
        if let active = activeEpisodeIndex, detail.episodes.indices.contains(active) {
            return active
        }
        if let rec = savedResume {
            if !rec.episodeUrl.isEmpty,
               let byUrl = detail.episodes.firstIndex(where: { $0.url == rec.episodeUrl }) {
                return byUrl
            }
            if detail.episodes.indices.contains(rec.episodeIndex) {
                return rec.episodeIndex
            }
        }
        return -1
    }

    private var model: SeriesPickerModel {
        let rawTitle = detail.title.isEmpty ? channel.name : detail.title
        return SeriesPickerModel.build(
            rawMovieTitle: rawTitle,
            episodes: detail.episodes,
            savedRawIndex: effectiveSavedIndex
        )
    }

    private var currentServer: SeriesServerGroup? {
        let servers = model.servers
        guard !servers.isEmpty else { return nil }
        if servers.indices.contains(selectedServerIdx) {
            return servers[selectedServerIdx]
        }
        return servers[0]
    }

    private var currentEpisodes: [SeriesEpisodeEntry] {
        currentServer?.episodes ?? []
    }

    private var resumeButtonText: String? {
        guard model.savedRawIndex >= 0 else { return nil }
        let epLabel = model.resumeEpisodeLabel.isEmpty
            ? (detail.episodes.indices.contains(model.savedRawIndex) ? detail.episodes[model.savedRawIndex].name : "Tập \(model.savedRawIndex + 1)")
            : model.resumeEpisodeLabel
        if let rec = savedResume, rec.positionSeconds >= 10 {
            return "Tiếp tục xem: \(epLabel) (\(SubtitleSanitizer.formatClock(seconds: rec.positionSeconds)))"
        }
        return "Tiếp tục xem: \(epLabel)"
    }

    var body: some View {
        ZStack {
            TvTheme.pickerBg.ignoresSafeArea()

            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: 20) {
                    // Header bar (focus section 1)
                    HStack(spacing: 22) {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 26, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 64, height: 64)
                        }
                        .buttonStyle(TvFocusCardStyle(cornerRadius: 32, focusScale: 1.06, focusBorderColor: TvTheme.pickerAccent))

                        VStack(alignment: .leading, spacing: 4) {
                            Text(model.cleanTitle)
                                .font(.title2.weight(.bold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Text(SeriesPickerModel.formatPickerSubtitle(
                                episodeCount: currentEpisodes.count,
                                activeServerName: currentServer?.displayName ?? "",
                                totalServers: model.servers.count
                            ))
                            .font(.callout.weight(.medium))
                            .foregroundColor(Color(red: 184/255, green: 187/255, blue: 194/255))
                            .lineLimit(1)
                        }

                        Spacer()

                        if currentEpisodes.count > SeriesPickerModel.jumpLatestThreshold, let lastEp = currentServer?.latestNumberedEpisode {
                            Button {
                                withAnimation(.easeInOut(duration: 0.35)) {
                                    proxy.scrollTo(lastEp.id, anchor: .bottom)
                                }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    focusedEpId = lastEp.id
                                }
                            } label: {
                                Text("Tập mới nhất ↓")
                                    .font(.headline.weight(.bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 26)
                                    .padding(.vertical, 14)
                            }
                            .buttonStyle(TvFocusCardStyle(active: true, cornerRadius: 24, focusScale: 1.04, focusBorderColor: TvTheme.pickerAccent))
                        }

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
                        .buttonStyle(TvFocusCardStyle(cornerRadius: 24, focusScale: 1.04, focusBorderColor: TvTheme.pickerAccent))
                    }
                    .focusSection()

                    // Resume Button (focus section 2)
                    if let resumeText = resumeButtonText, model.savedRawIndex >= 0 {
                        HStack {
                            Button {
                                onSelectEpisode(model.savedRawIndex)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "play.fill")
                                    Text(resumeText)
                                }
                                .font(.headline.weight(.bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 30)
                                .padding(.vertical, 16)
                            }
                            .buttonStyle(TvFocusCardStyle(active: true, cornerRadius: 26, focusScale: 1.04, focusBorderColor: TvTheme.pickerAccent))
                            Spacer()
                        }
                        .focusSection()
                    }

                    // Smart Server / Audio Pills (HIDDEN when single-server!)
                    if model.servers.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 16) {
                                ForEach(Array(model.servers.enumerated()), id: \.element.id) { idx, srv in
                                    let active = (idx == selectedServerIdx)
                                    Button {
                                        selectedServerIdx = idx
                                    } label: {
                                        Text(srv.displayName)
                                            .font(.headline.weight(.bold))
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 26)
                                            .padding(.vertical, 12)
                                    }
                                    .buttonStyle(TvFocusCardStyle(active: active, cornerRadius: 22, focusScale: 1.04, focusBorderColor: TvTheme.pickerAccent))
                                }
                            }
                            .padding(.vertical, 8)
                            .padding(.horizontal, 8)
                        }
                        .focusSection()
                    }

                    Divider().background(Color.white.opacity(0.14))

                    // 6-Column Episode Grid (focus section 4)
                    ScrollView {
                        LazyVGrid(columns: gridColumns, spacing: 18) {
                            ForEach(currentEpisodes) { ep in
                                let isWatched = (ep.originalIndex == model.savedRawIndex)
                                Button {
                                    onSelectEpisode(ep.originalIndex)
                                } label: {
                                    Text(ep.displayLabel)
                                        .font(.headline.weight(.bold))
                                        .foregroundColor(isWatched ? TvTheme.pickerAccent : .white)
                                        .lineLimit(2)
                                        .minimumScaleFactor(0.8)
                                        .multilineTextAlignment(.center)
                                        .frame(maxWidth: .infinity, minHeight: 74, maxHeight: 74)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 10)
                                }
                                .buttonStyle(TvEpisodeCardFocusStyle(isWatched: isWatched, cornerRadius: 14))
                                .focused($focusedEpId, equals: ep.id)
                                .id(ep.id)
                            }
                        }
                        .padding(.vertical, 18)
                        .padding(.horizontal, 12)
                    }
                    .focusSection()
                    .onAppear {
                        if !didInit {
                            didInit = true
                            selectedServerIdx = model.defaultServerIndex
                            isFav = KeychainStore.shared.isFavorite(channel: channel)
                            let targetEp = currentEpisodes.first(where: { $0.originalIndex == model.savedRawIndex }) ?? currentEpisodes.first
                            if let targetEp {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                                    proxy.scrollTo(targetEp.id, anchor: .center)
                                    focusedEpId = targetEp.id
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 60)
                .padding(.top, 38)
                .padding(.bottom, 34)
            }
        }
        .onExitCommand { dismiss() }
        .preferredColorScheme(.dark)
    }
}

/// Siri-Remote-accessible Rạp 1–6 fallback search sheet triggered when Film4k has severely broken 67B PNG stubs.
struct TvCinema1To6FallbackSheet: View {
    let initialQuery: String
    let onSelectMovie: (ChannelItem, WatchFilmDetail) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var query: String = ""
    @State private var results: [ChannelItem] = []
    @State private var isSearching: Bool = false
    @State private var isPreparing: Bool = false
    @State private var statusText: String? = nil

    private let columns = [
        GridItem(.adaptive(minimum: 270, maximum: 340), spacing: 26)
    ]

    var body: some View {
        ZStack {
            TvTheme.backgroundGradient

            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 20) {
                    Button { dismiss() } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "chevron.left")
                            Text("Quay lại")
                        }
                        .font(.headline)
                        .foregroundColor(.white)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 14)
                    }
                    .buttonStyle(TvFocusCardStyle(cornerRadius: 16))

                    Text("Chuyển sang bản ở Rạp 1–6")
                        .font(.title2.weight(.bold))
                        .foregroundColor(.white)

                    Spacer()

                    TextField("Tìm trên Rạp 1–6...", text: $query)
                        .frame(width: 420)
                        .onSubmit { Task { await runSearch() } }

                    Button {
                        Task { await runSearch() }
                    } label: {
                        Text("Tìm")
                            .font(.headline.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 26)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(TvFocusCardStyle(active: true, cornerRadius: 16))
                }
                .focusSection()

                if let status = statusText {
                    Text(status)
                        .font(.callout.weight(.semibold))
                        .foregroundColor(TvTheme.skyBlue)
                }

                if isSearching {
                    Spacer()
                    HStack {
                        Spacer()
                        VStack(spacing: 18) {
                            ProgressView().scaleEffect(1.5)
                            Text("Đang tìm bản dự phòng ở Rạp 1–6...")
                                .font(.title3)
                                .foregroundColor(TvTheme.textSecondary)
                        }
                        Spacer()
                    }
                    Spacer()
                } else if results.isEmpty {
                    Spacer()
                    HStack {
                        Spacer()
                        Text("Không tìm thấy bản thay thế ở Rạp 1–6. Hãy thử sửa lại từ khóa.")
                            .font(.title3)
                            .foregroundColor(TvTheme.textSecondary)
                        Spacer()
                    }
                    Spacer()
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 28) {
                            ForEach(results) { ch in
                                Button { pickMovie(ch) } label: {
                                    VStack(spacing: 10) {
                                        ZStack(alignment: .topLeading) {
                                            TvPosterImage(urlString: ch.logo, contentMode: .fit)
                                                .frame(maxWidth: .infinity)
                                                .aspectRatio(16/9, contentMode: .fit)
                                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            let badge = SubtitleSanitizer.sanitizeCastSubtitle(ch.searchBadge)
                                            if !badge.isEmpty {
                                                Text(badge)
                                                    .font(.caption2.weight(.bold))
                                                    .foregroundColor(.white)
                                                    .lineLimit(1)
                                                    .padding(.horizontal, 10)
                                                    .padding(.vertical, 5)
                                                    .background(Color.black.opacity(0.78))
                                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                    .padding(8)
                                            }
                                        }
                                        .padding(.top, 12)
                                        .padding(.horizontal, 12)

                                        Text(SubtitleSanitizer.cleanMovieTitle(ch.name))
                                            .font(.callout.weight(.semibold))
                                            .foregroundColor(.white)
                                            .multilineTextAlignment(.center)
                                            .lineLimit(2)
                                            .frame(maxWidth: .infinity, minHeight: 58)
                                            .padding(.horizontal, 12)
                                            .padding(.bottom, 12)
                                    }
                                }
                                .buttonStyle(TvFocusCardStyle(cornerRadius: 18))
                            }
                        }
                        .padding(.vertical, 16)
                        .padding(.horizontal, 12)
                    }
                    .focusSection()
                }
            }
            .padding(.horizontal, 54)
            .padding(.vertical, 36)

            if isPreparing {
                Color.black.opacity(0.6).ignoresSafeArea()
                VStack(spacing: 18) {
                    ProgressView().scaleEffect(1.5)
                    Text("Đang mở bản Rạp 1–6...")
                        .font(.headline)
                        .foregroundColor(.white)
                }
                .padding(36)
                .tvGlassCard(cornerRadius: 20)
            }
        }
        .onExitCommand { dismiss() }
        .preferredColorScheme(.dark)
        .task {
            query = initialQuery
            await runSearch()
        }
    }

    private func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        statusText = nil
        let res = await BackendClient.shared.searchAllCinemas(query: q, scope: "rap1to6", page: 1)
        results = res.items
        statusText = res.items.isEmpty
            ? "Không thấy \"\(q)\" trên Rạp 1–6"
            : "Tìm thấy \(res.items.count) bản dự phòng ở Rạp 1–6"
        isSearching = false
    }

    private func pickMovie(_ ch: ChannelItem) {
        isPreparing = true
        Task {
            do {
                let detail = try await BackendClient.shared.prepareSearchedMovie(ch)
                isPreparing = false
                onSelectMovie(ch, detail)
                dismiss()
            } catch {
                isPreparing = false
                statusText = "Không lấy được link phát cho \"\(SubtitleSanitizer.cleanMovieTitle(ch.name))\"."
            }
        }
    }
}
