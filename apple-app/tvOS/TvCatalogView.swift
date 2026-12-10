import SwiftUI

struct TvPlaybackRequest: Identifiable {
    let id = UUID()
    let channel: ChannelItem
    let sourceId: String
    let siblingChannels: [ChannelItem]
    let episodes: [EpisodeItem]
    let currentEpisodeIndex: Int
}

struct TvCatalogView: View {
    let source: SourceItem
    @EnvironmentObject var appState: TvAppState
    @Environment(\.dismiss) private var dismiss

    @State private var parsed: ParsedM3U? = nil
    @State private var selectedGroup: String = ""
    @State private var isLoading: Bool = true
    @State private var errorMsg: String? = nil

    @State private var searchText: String = ""
    @State private var remoteResults: [MovieSearchItem] = []
    @State private var isSearchingRemote: Bool = false

    @State private var loadingEpisodesFor: ChannelItem? = nil
    @State private var activeWatchDetail: (channel: ChannelItem, detail: WatchFilmDetail)? = nil
    @State private var activePlayback: TvPlaybackRequest? = nil

    private let specialWatched = "PHIM ĐÃ XEM"
    private let specialFav = "PHIM YÊU THÍCH"

    private let gridColumns = [
        GridItem(.adaptive(minimum: 270, maximum: 340), spacing: 26)
    ]

    var body: some View {
        ZStack {
            TvTheme.backgroundGradient

            VStack(spacing: 22) {
                topBar

                if isLoading && parsed == nil {
                    Spacer()
                    VStack(spacing: 20) {
                        ProgressView().scaleEffect(1.5)
                        Text("Đang tải \(source.name)...")
                            .font(.title3)
                            .foregroundColor(TvTheme.textSecondary)
                    }
                    Spacer()
                } else if let err = errorMsg, parsed == nil {
                    Spacer()
                    VStack(spacing: 22) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 56))
                            .foregroundColor(.orange)
                        Text(err)
                            .font(.title3)
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 80)
                        Button {
                            Task { await loadPlaylist(forceFresh: true) }
                        } label: {
                            Text("Tải lại")
                                .font(.headline)
                                .foregroundColor(.white)
                                .padding(.horizontal, 36)
                                .padding(.vertical, 16)
                        }
                        .buttonStyle(TvFocusCardStyle(active: true, cornerRadius: 16))
                    }
                    Spacer()
                } else {
                    HStack(alignment: .top, spacing: 28) {
                        if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                            categorySidebar
                                .frame(width: 340)
                        }
                        contentGrid
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(.horizontal, 54)
            .padding(.top, 34)
            .padding(.bottom, 34)

            if loadingEpisodesFor != nil {
                Color.black.opacity(0.55).ignoresSafeArea()
                VStack(spacing: 18) {
                    ProgressView().scaleEffect(1.5)
                    Text("Đang tải danh sách tập...")
                        .font(.headline)
                        .foregroundColor(.white)
                }
                .padding(36)
                .tvGlassCard(cornerRadius: 20)
            }
        }
        .task {
            await loadPlaylist(forceFresh: false)
        }
        .sheet(isPresented: Binding(
            get: { activeWatchDetail != nil },
            set: { if !$0 { activeWatchDetail = nil } }
        )) {
            if let pair = activeWatchDetail {
                TvEpisodesSheetView(
                    channel: pair.channel,
                    sourceId: source.id,
                    detail: pair.detail,
                    onSelectEpisode: { idx in
                        let eps = pair.detail.episodes
                        activeWatchDetail = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            appState.recordWatched(pair.channel, sourceId: source.id)
                            activePlayback = TvPlaybackRequest(
                                channel: pair.channel,
                                sourceId: source.id,
                                siblingChannels: currentVisibleChannels.filter { !$0.isInfoCard },
                                episodes: eps,
                                currentEpisodeIndex: idx
                            )
                        }
                    }
                )
            }
        }
        .fullScreenCover(item: $activePlayback) { req in
            TvPlayerScreen(request: req)
        }
    }

    private var topBar: some View {
        HStack(spacing: 20) {
            Button {
                dismiss()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.left")
                    Text("Home")
                }
                .font(.headline)
                .foregroundColor(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
            }
            .buttonStyle(TvFocusCardStyle(cornerRadius: 16))

            Text(source.name)
                .font(.title2.weight(.bold))
                .foregroundColor(.white)
                .lineLimit(1)

            Spacer()

            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(TvTheme.textSecondary)
                TextField(source.searchUrl != nil ? "Tìm phim / kênh..." : "Lọc danh sách...", text: $searchText)
                    .frame(width: 360)
                    .onSubmit {
                        if source.searchUrl != nil {
                            Task { await runRemoteSearch() }
                        }
                    }
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                        remoteResults = []
                    } label: {
                        Text("Xóa")
                            .font(.callout.weight(.bold))
                            .foregroundColor(TvTheme.accentCyan)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(TvFocusCardStyle(cornerRadius: 12))
                }
                if source.searchUrl != nil && !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button {
                        Task { await runRemoteSearch() }
                    } label: {
                        if isSearchingRemote {
                            ProgressView()
                                .padding(.horizontal, 14)
                        } else {
                            Text("Tìm")
                                .font(.callout.weight(.bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 8)
                        }
                    }
                    .buttonStyle(TvFocusCardStyle(active: true, cornerRadius: 12))
                }
            }

            Button {
                Task { await loadPlaylist(forceFresh: true) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.headline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
            }
            .buttonStyle(TvFocusCardStyle(cornerRadius: 16))
        }
    }

    private var allCategories: [String] {
        var list = parsed?.groups ?? []
        if source.isMovie {
            if !list.contains(specialWatched) { list.append(specialWatched) }
            if !list.contains(specialFav) { list.append(specialFav) }
        }
        return list
    }

    private var categorySidebar: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 14) {
                ForEach(allCategories, id: \.self) { grp in
                    let isSelected = (grp == selectedGroup)
                    Button {
                        selectedGroup = grp
                    } label: {
                        HStack {
                            Text(grp)
                                .font(.callout.weight(.bold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 16)
                    }
                    .buttonStyle(TvFocusCardStyle(active: isSelected, cornerRadius: 16, focusScale: 1.03))
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 10)
        }
    }

    private var currentVisibleChannels: [ChannelItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        if !q.isEmpty {
            if !remoteResults.isEmpty {
                return remoteResults.map { item in
                    ChannelItem(
                        id: item.id,
                        name: item.name,
                        url: item.playUrl,
                        logo: item.poster,
                        group: "Kết quả tìm kiếm",
                        episodesUrl: item.episodesUrl,
                        isInfoCard: false
                    )
                }
            }
            return (parsed?.channels ?? []).filter { !$0.isInfoCard && $0.name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).contains(q) }
        }

        if selectedGroup == specialWatched {
            return appState.recents.filter { $0.sourceId == source.id || source.isMovie }.map { $0.toChannelItem() }
        }
        if selectedGroup == specialFav {
            return appState.favorites.filter { $0.sourceId == source.id || source.isMovie }.map { $0.toChannelItem() }
        }
        return parsed?.byGroup[selectedGroup] ?? []
    }

    private var contentGrid: some View {
        ScrollView {
            let items = currentVisibleChannels
            if items.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "film")
                        .font(.system(size: 52))
                        .foregroundColor(TvTheme.textSecondary)
                    Text("Chưa có mục nào trong danh mục này")
                        .font(.title3)
                        .foregroundColor(TvTheme.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 120)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 28) {
                    ForEach(items) { ch in
                        Button {
                            handleChannelTap(ch)
                        } label: {
                            VStack(spacing: 12) {
                                TvPosterImage(urlString: ch.logo, contentMode: .fit)
                                    .frame(maxWidth: .infinity)
                                    .aspectRatio(16/9, contentMode: .fit)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .padding(.top, 12)
                                    .padding(.horizontal, 12)

                                Text(ch.name)
                                    .font(.callout.weight(.semibold))
                                    .foregroundColor(.white.opacity(0.96))
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, minHeight: 58, alignment: .center)
                                    .padding(.horizontal, 12)
                                    .padding(.bottom, 12)
                            }
                        }
                        .buttonStyle(TvFocusCardStyle(cornerRadius: 18))
                    }
                }
                .padding(.vertical, 16)
                .padding(.horizontal, 14)
            }
        }
    }

    private func loadPlaylist(forceFresh: Bool) async {
        isLoading = true
        errorMsg = nil
        do {
            let result = try await BackendClient.shared.fetchPlaylist(source: source, forceFresh: forceFresh)
            parsed = result
            if selectedGroup.isEmpty || !allCategories.contains(selectedGroup) {
                if let firstContent = result.groups.first(where: { !$0.uppercased().contains("LUXUBU TV") }) {
                    selectedGroup = firstContent
                } else {
                    selectedGroup = result.groups.first ?? ""
                }
            }
        } catch {
            errorMsg = "Không tải được danh sách \(source.name). Vui lòng thử lại."
        }
        isLoading = false
    }

    private func runRemoteSearch() async {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearchingRemote = true
        do {
            remoteResults = try await BackendClient.shared.searchMovies(source: source, query: q, page: 1)
        } catch {
            remoteResults = []
        }
        isSearchingRemote = false
    }

    private func handleChannelTap(_ ch: ChannelItem) {
        if ch.isInfoCard { return }
        if YoutubeResolver.extractVideoId(from: ch.url) == nil, let epUrl = ch.episodesUrl, !epUrl.isEmpty, !epUrl.contains("highlight-youtube.html") {
            loadingEpisodesFor = ch
            Task {
                do {
                    let detail = try await BackendClient.shared.fetchEpisodes(episodesUrl: epUrl)
                    loadingEpisodesFor = nil
                    if detail.episodes.count > 1 {
                        activeWatchDetail = (ch, detail)
                    } else {
                        appState.recordWatched(ch, sourceId: source.id)
                        activePlayback = TvPlaybackRequest(
                            channel: ch,
                            sourceId: source.id,
                            siblingChannels: currentVisibleChannels.filter { !$0.isInfoCard },
                            episodes: detail.episodes,
                            currentEpisodeIndex: 0
                        )
                    }
                } catch {
                    loadingEpisodesFor = nil
                    appState.recordWatched(ch, sourceId: source.id)
                    activePlayback = TvPlaybackRequest(
                        channel: ch,
                        sourceId: source.id,
                        siblingChannels: currentVisibleChannels.filter { !$0.isInfoCard },
                        episodes: [],
                        currentEpisodeIndex: 0
                    )
                }
            }
            return
        }

        appState.recordWatched(ch, sourceId: source.id)
        activePlayback = TvPlaybackRequest(
            channel: ch,
            sourceId: source.id,
            siblingChannels: currentVisibleChannels.filter { !$0.isInfoCard },
            episodes: [],
            currentEpisodeIndex: 0
        )
    }
}
