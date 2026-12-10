import SwiftUI

struct PlaybackRequest: Identifiable {
    let id = UUID()
    let channel: ChannelItem
    let sourceId: String
    let siblingChannels: [ChannelItem]
    let episodes: [EpisodeItem]
    let currentEpisodeIndex: Int
}

struct CatalogView: View {
    let source: SourceItem
    @EnvironmentObject var appState: AppState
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
    @State private var activePlayback: PlaybackRequest? = nil

    private let specialWatched = "PHIM ĐÃ XEM"
    private let specialFav = "PHIM YÊU THÍCH"

    private let gridColumns = [
        GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 12)
    ]

    var body: some View {
        ZStack {
            LxbTheme.backgroundGradient

            VStack(spacing: 0) {
                topBar

                searchBar
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)

                if isLoading && parsed == nil {
                    Spacer()
                    VStack(spacing: 12) {
                        ProgressView().tint(LxbTheme.accentCyan).scaleEffect(1.2)
                        Text("Đang tải \(source.name)...")
                            .font(.subheadline)
                            .foregroundColor(LxbTheme.textSecondary)
                    }
                    Spacer()
                } else if let err = errorMsg, parsed == nil {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 36))
                            .foregroundColor(.orange)
                        Text(err)
                            .font(.subheadline)
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button("Tải lại") {
                            Task { await loadPlaylist(forceFresh: true) }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .lxbGlassCard(active: true, cornerRadius: 12)
                    }
                    Spacer()
                } else {
                    if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                        categoryBar
                            .padding(.bottom, 10)
                    }
                    contentGrid
                }
            }

            if loadingEpisodesFor != nil {
                Color.black.opacity(0.45).ignoresSafeArea()
                VStack(spacing: 12) {
                    ProgressView().tint(LxbTheme.accentCyan).scaleEffect(1.2)
                    Text("Đang tải danh sách tập...")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.white)
                }
                .padding(22)
                .lxbGlassCard(cornerRadius: 14)
            }
        }
        .navigationBarHidden(true)
        .task {
            await loadPlaylist(forceFresh: false)
        }
        .sheet(isPresented: Binding(
            get: { activeWatchDetail != nil },
            set: { if !$0 { activeWatchDetail = nil } }
        )) {
            if let pair = activeWatchDetail {
                EpisodesSheetView(
                    channel: pair.channel,
                    detail: pair.detail,
                    onSelectEpisode: { idx in
                        let eps = pair.detail.episodes
                        activeWatchDetail = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            appState.recordWatched(pair.channel, sourceId: source.id)
                            activePlayback = PlaybackRequest(
                                channel: pair.channel,
                                sourceId: source.id,
                                siblingChannels: currentVisibleChannels,
                                episodes: eps,
                                currentEpisodeIndex: idx
                            )
                        }
                    }
                )
            }
        }
        .fullScreenCover(item: $activePlayback) { req in
            PlayerScreen(request: req)
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .bold))
                    Text("Home")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .lxbGlassCard(cornerRadius: 11)
            }

            Text(source.name)
                .font(.headline.weight(.bold))
                .foregroundColor(.white)
                .lineLimit(1)

            Spacer()

            Button {
                Task { await loadPlaylist(forceFresh: true) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .lxbGlassCard(cornerRadius: 11)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(LxbTheme.textSecondary)
            TextField(source.searchUrl != nil ? "Tìm phim / kênh..." : "Lọc nhanh trong danh sách...", text: $searchText)
                .foregroundColor(.white)
                .disableAutocorrection(true)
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
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(LxbTheme.textSecondary)
                }
            }
            if source.searchUrl != nil && !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                Button {
                    Task { await runRemoteSearch() }
                } label: {
                    if isSearchingRemote {
                        ProgressView().tint(LxbTheme.accentCyan).scaleEffect(0.8)
                    } else {
                        Text("Tìm")
                            .font(.caption.weight(.bold))
                            .foregroundColor(LxbTheme.accentCyan)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .lxbGlassCard(cornerRadius: 12)
    }

    private var allCategories: [String] {
        var list = parsed?.groups ?? []
        if source.isMovie {
            if !list.contains(specialWatched) { list.append(specialWatched) }
            if !list.contains(specialFav) { list.append(specialFav) }
        }
        return list
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(allCategories, id: \.self) { grp in
                    let isSelected = (grp == selectedGroup)
                    Button {
                        selectedGroup = grp
                    } label: {
                        Text(grp)
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .lxbGlassCard(active: isSelected, cornerRadius: 12)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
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
                VStack(spacing: 10) {
                    Image(systemName: "film")
                        .font(.system(size: 32))
                        .foregroundColor(LxbTheme.textSecondary)
                    Text("Chưa có mục nào trong danh mục này")
                        .font(.subheadline)
                        .foregroundColor(LxbTheme.textSecondary)
                }
                .padding(.top, 60)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 12) {
                    ForEach(items) { ch in
                        Button {
                            handleChannelTap(ch)
                        } label: {
                            VStack(spacing: 8) {
                                RemotePosterImage(urlString: ch.logo, contentMode: .fit)
                                    .frame(maxWidth: .infinity)
                                    .aspectRatio(16/9, contentMode: .fit)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .padding(.top, 8)
                                    .padding(.horizontal, 8)

                                Text(ch.name)
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.white.opacity(0.95))
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .center)
                                    .padding(.horizontal, 8)
                                    .padding(.bottom, 8)
                            }
                            .lxbGlassCard(cornerRadius: 14)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 28)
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
                // Default to first real content group if possible, keeping LUXUBU TV accessible in the pill bar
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
                        activePlayback = PlaybackRequest(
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
                    activePlayback = PlaybackRequest(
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
        activePlayback = PlaybackRequest(
            channel: ch,
            sourceId: source.id,
            siblingChannels: currentVisibleChannels.filter { !$0.isInfoCard },
            episodes: [],
            currentEpisodeIndex: 0
        )
    }
}
