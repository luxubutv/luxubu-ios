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
    var isRequired: Bool = false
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

                if isRequired {
                    Text("Phiên bản này bắt buộc cập nhật để tiếp tục sử dụng.")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.orange)
                        .multilineTextAlignment(.center)
                }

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

                    if !isRequired {
                        Button("BỎ QUA") {
                            onSkip()
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(LxbTheme.textSecondary)
                        .padding(.top, 4)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 440)
        }
        .preferredColorScheme(.dark)
    }
}

/// Full-screen Cinema-8-parity Series Episode Picker (Android APK v1.0.15 SeriesEpisodePickerDialog).
/// Dark #0D1119 background, 4-column grid, circular Back <, clean title, "{N} tập · Chọn tập để xem",
/// "Tập mới nhất ↓" (>24 eps), "▶ Tiếp tục xem: Tập X (MM:SS)", watched highlight (#1A2A3A/#3A9BCA),
/// and smart Server/Audio pills (Thuyết minh -> Lồng tiếng -> Vietsub -> Khác, hidden for single-server).
struct EpisodesSheetView: View {
    let channel: ChannelItem
    let sourceId: String
    let detail: WatchFilmDetail
    let movieKey: String
    let activeEpisodeIndex: Int?
    let onSelectEpisode: (Int) -> Void

    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var selectedServerIdx: Int = 0
    @State private var isFav: Bool = false
    @State private var didInit: Bool = false

    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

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
            LxbTheme.pickerBg.ignoresSafeArea()

            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    // Header Bar
                    HStack(spacing: 12) {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 38, height: 38)
                                .background(Color.white.opacity(0.14))
                                .clipShape(Circle())
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.cleanTitle)
                                .font(.headline.weight(.bold))
                                .foregroundColor(.white)
                                .lineLimit(2)
                            Text(SeriesPickerModel.formatPickerSubtitle(
                                episodeCount: currentEpisodes.count,
                                activeServerName: currentServer?.displayName ?? "",
                                totalServers: model.servers.count
                            ))
                            .font(.caption.weight(.medium))
                            .foregroundColor(Color(red: 184/255, green: 187/255, blue: 194/255))
                            .lineLimit(1)
                        }

                        Spacer(minLength: 6)

                        if currentEpisodes.count > SeriesPickerModel.jumpLatestThreshold, let lastEp = currentEpisodes.last {
                            Button {
                                withAnimation(.easeInOut(duration: 0.35)) {
                                    proxy.scrollTo(lastEp.id, anchor: .bottom)
                                }
                            } label: {
                                Text("Tập mới nhất ↓")
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 7)
                                    .background(LxbTheme.pickerAccent.opacity(0.28))
                                    .overlay(
                                        Capsule().stroke(LxbTheme.pickerAccent, lineWidth: 1)
                                    )
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            isFav = appState.toggleFavorite(channel, sourceId: sourceId)
                        } label: {
                            Image(systemName: isFav ? "star.fill" : "star")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(isFav ? .yellow : .white)
                                .frame(width: 36, height: 36)
                                .background(Color.white.opacity(0.12))
                                .clipShape(Circle())
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 10)

                    // Resume Button (▶ Tiếp tục xem: Tập X (MM:SS))
                    if let resumeText = resumeButtonText, model.savedRawIndex >= 0 {
                        HStack {
                            Button {
                                onSelectEpisode(model.savedRawIndex)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 12, weight: .bold))
                                    Text(resumeText)
                                        .font(.subheadline.weight(.bold))
                                        .lineLimit(1)
                                }
                                .foregroundColor(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(LxbTheme.pickerResumeBg)
                                .overlay(
                                    Capsule().stroke(LxbTheme.pickerAccent, lineWidth: 1.4)
                                )
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                    }

                    // Smart Server / Audio Pills (HIDDEN when single-server!)
                    if model.servers.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Array(model.servers.enumerated()), id: \.element.id) { idx, srv in
                                    let active = (idx == selectedServerIdx)
                                    Button {
                                        selectedServerIdx = idx
                                    } label: {
                                        Text(srv.displayName)
                                            .font(.caption.weight(.bold))
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 8)
                                            .background(active ? LxbTheme.pickerAccent.opacity(0.32) : Color.white.opacity(0.10))
                                            .overlay(
                                                Capsule().stroke(active ? LxbTheme.pickerAccent : Color.white.opacity(0.18), lineWidth: active ? 1.5 : 1)
                                            )
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .padding(.bottom, 10)
                    }

                    Divider().background(Color.white.opacity(0.13))

                    // 4-Column Episode Grid
                    ScrollView {
                        LazyVGrid(columns: gridColumns, spacing: 10) {
                            ForEach(currentEpisodes) { ep in
                                let isWatched = (ep.originalIndex == model.savedRawIndex)
                                Button {
                                    onSelectEpisode(ep.originalIndex)
                                } label: {
                                    Text(ep.displayLabel)
                                        .font(.caption.weight(.bold))
                                        .foregroundColor(isWatched ? LxbTheme.pickerAccent : .white)
                                        .lineLimit(2)
                                        .minimumScaleFactor(0.82)
                                        .multilineTextAlignment(.center)
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(isWatched ? LxbTheme.pickerCardWatched : LxbTheme.pickerCardNormal)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(isWatched ? LxbTheme.pickerAccent : Color.white.opacity(0.15), lineWidth: isWatched ? 1.6 : 1)
                                        )
                                }
                                .buttonStyle(.plain)
                                .id(ep.id)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                    }
                    .onAppear {
                        if !didInit {
                            didInit = true
                            selectedServerIdx = model.defaultServerIndex
                            isFav = KeychainStore.shared.isFavorite(channel: channel)
                            if model.savedRawIndex >= 0,
                               let target = currentEpisodes.first(where: { $0.originalIndex == model.savedRawIndex }) {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                    proxy.scrollTo(target.id, anchor: .center)
                                }
                            }
                        }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Smart fallback search sheet triggered when Film4k (Cinema 7) hits severely broken 67B PNG stubs:
/// searches strictly across authorized Rạp 1–6 providers so the user can switch seamlessly.
struct Cinema1To6FallbackSheet: View {
    let initialQuery: String
    let onSelectMovie: (ChannelItem, WatchFilmDetail) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var query: String = ""
    @State private var results: [ChannelItem] = []
    @State private var isSearching: Bool = false
    @State private var isPreparing: Bool = false
    @State private var statusText: String? = nil

    private let columns = [
        GridItem(.adaptive(minimum: 145, maximum: 200), spacing: 12)
    ]

    var body: some View {
        NavigationView {
            ZStack {
                LxbTheme.backgroundGradient

                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(LxbTheme.skyBlue)
                        TextField("Tìm trên Rạp 1–6...", text: $query)
                            .foregroundColor(.white)
                            .disableAutocorrection(true)
                            .submitLabel(.search)
                            .onSubmit {
                                Task { await runSearch() }
                            }
                        Button {
                            Task { await runSearch() }
                        } label: {
                            Text("Tìm")
                                .font(.caption.weight(.bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .lxbGlassCard(active: true, cornerRadius: 8)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 12).fill(LxbTheme.cardFill))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(LxbTheme.skyBlue, lineWidth: 1.5))
                    .padding(.horizontal, 14)

                    if let status = statusText {
                        Text(status)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(LxbTheme.skyBlue)
                            .padding(.horizontal, 16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if isSearching {
                        Spacer()
                        ProgressView().tint(LxbTheme.skyBlue).scaleEffect(1.2)
                        Text("Đang tìm bản dự phòng ở Rạp 1–6...")
                            .font(.subheadline)
                            .foregroundColor(LxbTheme.textSecondary)
                            .padding(.top, 8)
                        Spacer()
                    } else if results.isEmpty {
                        Spacer()
                        Text("Không tìm thấy kết quả trên Rạp 1–6. Hãy thử sửa lại từ khóa.")
                            .font(.subheadline)
                            .foregroundColor(LxbTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Spacer()
                    } else {
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: 12) {
                                ForEach(results) { ch in
                                    Button {
                                        pickMovie(ch)
                                    } label: {
                                        VStack(spacing: 6) {
                                            ZStack(alignment: .topLeading) {
                                                RemotePosterImage(urlString: ch.logo, contentMode: .fit)
                                                    .frame(maxWidth: .infinity)
                                                    .aspectRatio(16/9, contentMode: .fit)
                                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                if !ch.searchBadge.isEmpty {
                                                    Text(SubtitleSanitizer.sanitizeCastSubtitle(ch.searchBadge))
                                                        .font(.system(size: 9.5, weight: .bold))
                                                        .foregroundColor(.white)
                                                        .lineLimit(1)
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 3)
                                                        .background(Color.black.opacity(0.75))
                                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                                        .padding(5)
                                                }
                                            }
                                            .padding(.top, 8)
                                            .padding(.horizontal, 8)

                                            Text(SubtitleSanitizer.cleanMovieTitle(ch.name))
                                                .font(.caption.weight(.semibold))
                                                .foregroundColor(.white)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.center)
                                                .frame(maxWidth: .infinity, minHeight: 34)
                                                .padding(.horizontal, 8)
                                                .padding(.bottom, 8)
                                        }
                                        .lxbGlassCard(cornerRadius: 12)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(14)
                        }
                    }
                }
                .padding(.top, 8)

                if isPreparing {
                    Color.black.opacity(0.55).ignoresSafeArea()
                    VStack(spacing: 10) {
                        ProgressView().tint(LxbTheme.skyBlue).scaleEffect(1.2)
                        Text("Đang mở bản Rạp 1–6...")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                    }
                    .padding(20)
                    .lxbGlassCard(cornerRadius: 14)
                }
            }
            .navigationTitle("Chuyển sang bản ở Rạp 1–6")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Đóng") { dismiss() }
                        .foregroundColor(LxbTheme.skyBlue)
                }
            }
        }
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
                statusText = "Không lấy được link phát cho \"\(ch.name)\". Hãy thử phim/rạp khác."
            }
        }
    }
}
