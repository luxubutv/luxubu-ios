import SwiftUI

struct PlaybackRequest: Identifiable {
    let id = UUID()
    let channel: ChannelItem
    let sourceId: String
    let siblingChannels: [ChannelItem]
    let episodes: [EpisodeItem]
    let currentEpisodeIndex: Int
    let isTivi: Bool
    let isSports: Bool
    let isMovie: Bool
    let isYoutube: Bool

    init(
        channel: ChannelItem,
        sourceId: String,
        siblingChannels: [ChannelItem],
        episodes: [EpisodeItem],
        currentEpisodeIndex: Int,
        isTivi: Bool = false,
        isSports: Bool = false,
        isMovie: Bool = false,
        isYoutube: Bool = false
    ) {
        self.channel = channel
        self.sourceId = sourceId
        self.siblingChannels = siblingChannels
        self.episodes = episodes
        self.currentEpisodeIndex = currentEpisodeIndex
        self.isTivi = isTivi
        self.isSports = isSports
        self.isMovie = isMovie
        self.isYoutube = isYoutube
    }
}

struct CatalogView: View {
    let source: SourceItem
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var parsed: ParsedM3U? = nil
    @State private var selectedGroup: String = ""
    @State private var isLoading: Bool = true
    @State private var isRefreshingSports: Bool = false
    @State private var errorMsg: String? = nil

    // Android-parity 7-Cinema Search & YouTube Online Search
    @State private var searchText: String = ""
    @State private var searchScope: String = "all"
    @State private var searchPage: Int = 1
    @State private var searchHasMore: Bool = false
    @State private var remoteChannels: [ChannelItem] = []
    @State private var hasExecutedRemoteSearch: Bool = false
    @State private var isSearchingRemote: Bool = false
    @State private var searchStatusNote: String? = nil

    @State private var loadingEpisodesFor: ChannelItem? = nil
    @State private var episodeErrorBanner: String? = nil
    @State private var activeWatchDetail: (channel: ChannelItem, detail: WatchFilmDetail)? = nil
    @State private var activePlayback: PlaybackRequest? = nil

    private let specialWatched = "PHIM ĐÃ XEM"
    private let specialFav = "PHIM YÊU THÍCH"

    private let gridColumns = [
        GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 12)
    ]

    private var supportsOnlineSearch: Bool {
        source.isMovie || source.isYoutube
    }

    var body: some View {
        ZStack {
            LxbTheme.backgroundGradient

            VStack(spacing: 0) {
                topBar

                searchBar
                    .padding(.horizontal, 14)
                    .padding(.bottom, source.isMovie ? 6 : 8)

                if source.isMovie {
                    cinemaScopeBar
                        .padding(.bottom, 8)
                }

                if let banner = episodeErrorBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text(banner)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.white)
                            .lineLimit(2)
                        Spacer()
                        Button { episodeErrorBanner = nil } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.bold))
                                .foregroundColor(LxbTheme.textSecondary)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .lxbGlassCard(cornerRadius: 10)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                }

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
                    } else if let note = searchStatusNote {
                        HStack {
                            Text(note)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(LxbTheme.accentCyan)
                            Spacer()
                            if source.isMovie && hasExecutedRemoteSearch {
                                Text("Trang \(searchPage)")
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(LxbTheme.textSecondary)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 6)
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
        .task(id: source.id) {
            await loadPlaylist(forceFresh: source.isSports, silent: false)
            guard source.isSports else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000_000) // Silent 2-minute refresh on Sports
                if Task.isCancelled { break }
                guard activePlayback == nil, activeWatchDetail == nil, loadingEpisodesFor == nil else { continue }
                await loadPlaylist(forceFresh: true, silent: true)
            }
        }
        .onChange(of: authorizedCinemaOptions) { opts in
            if !opts.contains(where: { $0.id == searchScope }) {
                searchScope = opts.first?.id ?? "all"
            }
        }
        .onChange(of: searchText) { newVal in
            if newVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                remoteChannels = []
                hasExecutedRemoteSearch = false
                searchStatusNote = nil
                searchPage = 1
                searchHasMore = false
            }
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
                            activePlayback = makePlaybackRequest(
                                channel: pair.channel,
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

            if source.isSports {
                Button {
                    Task { await manualSportsRefresh() }
                } label: {
                    HStack(spacing: 5) {
                        if isRefreshingSports {
                            ProgressView().tint(LxbTheme.accentCyan).scaleEffect(0.75)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 14, weight: .bold))
                        }
                        Text("Làm mới")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .lxbGlassCard(active: true, cornerRadius: 11)
                }
                .disabled(isRefreshingSports)
            } else {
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
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var searchPlaceholder: String {
        if source.isMovie { return "Tìm phim trên cả 7 rạp..." }
        if source.isYoutube { return "Tìm video YouTube (\(source.name))..." }
        return "Lọc nhanh trong danh sách..."
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(LxbTheme.textSecondary)
            TextField(searchPlaceholder, text: $searchText)
                .foregroundColor(.white)
                .disableAutocorrection(true)
                .submitLabel(.search)
                .onSubmit {
                    if supportsOnlineSearch {
                        Task { await runRemoteSearch(page: 1) }
                    }
                }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    remoteChannels = []
                    hasExecutedRemoteSearch = false
                    searchStatusNote = nil
                    searchPage = 1
                    searchHasMore = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(LxbTheme.textSecondary)
                }
            }
            if supportsOnlineSearch && !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                Button {
                    Task { await runRemoteSearch(page: 1) }
                } label: {
                    if isSearchingRemote {
                        ProgressView().tint(LxbTheme.accentCyan).scaleEffect(0.8)
                    } else {
                        Text("Tìm")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .lxbGlassCard(active: true, cornerRadius: 8)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .lxbGlassCard(cornerRadius: 12)
    }

    private var authorizedCinemaOptions: [CinemaProviderOption] {
        let allowed = Set(appState.sources.compactMap { $0.isMovie && !$0.movieProvider.isEmpty ? $0.movieProvider.lowercased() : nil })
        guard !allowed.isEmpty else { return CinemaProviderOption.allOptions }
        let matched = CinemaProviderOption.allOptions.filter { $0.id != "all" && allowed.contains($0.id) }
        if matched.count > 1 {
            let allLabel = matched.count == 7 ? "Cả 7 rạp" : "Tất cả (\(matched.count) rạp)"
            return [CinemaProviderOption(id: "all", shortLabel: allLabel, fullLabel: "Tìm \(allLabel)")] + matched
        }
        return matched.isEmpty ? CinemaProviderOption.allOptions : matched
    }

    private var cinemaScopeBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(authorizedCinemaOptions) { opt in
                    let active = (searchScope == opt.id)
                    Button {
                        searchScope = opt.id
                        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Task { await runRemoteSearch(page: 1) }
                        }
                    } label: {
                        Text(opt.shortLabel)
                            .font(.caption.weight(.bold))
                            .foregroundColor(active ? .white : LxbTheme.textSecondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .lxbGlassCard(active: active, cornerRadius: 10)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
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

    private static func normalizeSearch(_ s: String) -> String {
        s.replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "d")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var currentVisibleChannels: [ChannelItem] {
        let q = Self.normalizeSearch(searchText)
        if !q.isEmpty {
            if hasExecutedRemoteSearch && !remoteChannels.isEmpty {
                return remoteChannels
            }
            return (parsed?.channels ?? []).filter {
                !$0.isInfoCard && Self.normalizeSearch($0.name).contains(q)
            }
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
            if isSearchingRemote && items.isEmpty {
                VStack(spacing: 12) {
                    ProgressView().tint(LxbTheme.accentCyan).scaleEffect(1.2)
                    Text(source.isMovie ? "Đang tìm kiếm trên các rạp phim..." : "Đang tìm kiếm YouTube...")
                        .font(.subheadline)
                        .foregroundColor(LxbTheme.textSecondary)
                }
                .padding(.top, 60)
            } else if items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: supportsOnlineSearch && !searchText.isEmpty ? "magnifyingglass" : "film")
                        .font(.system(size: 32))
                        .foregroundColor(LxbTheme.textSecondary)
                    Text(searchText.isEmpty ? "Chưa có mục nào trong danh mục này" : "Không tìm thấy kết quả phù hợp")
                        .font(.subheadline)
                        .foregroundColor(LxbTheme.textSecondary)
                    if supportsOnlineSearch && !searchText.trimmingCharacters(in: .whitespaces).isEmpty && !hasExecutedRemoteSearch {
                        Button("Tìm trực tuyến ngay") {
                            Task { await runRemoteSearch(page: 1) }
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .lxbGlassCard(active: true, cornerRadius: 10)
                        .padding(.top, 4)
                    }
                }
                .padding(.top, 60)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 12) {
                    ForEach(items) { ch in
                        Button {
                            handleChannelTap(ch)
                        } label: {
                            VStack(spacing: 6) {
                                ZStack(alignment: .topLeading) {
                                    RemotePosterImage(urlString: ch.logo, contentMode: .fit)
                                        .frame(maxWidth: .infinity)
                                        .aspectRatio(16/9, contentMode: .fit)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                    if !ch.searchBadge.isEmpty {
                                        Text(ch.searchBadge)
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 3)
                                            .background(Color.black.opacity(0.75))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .stroke(LxbTheme.accentCyan.opacity(0.6), lineWidth: 0.8)
                                            )
                                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                            .padding(5)
                                    }
                                }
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

                // Pagination controls for 7-Cinema online search
                if source.isMovie && hasExecutedRemoteSearch && (searchPage > 1 || searchHasMore) {
                    HStack(spacing: 14) {
                        Button {
                            Task { await runRemoteSearch(page: max(1, searchPage - 1)) }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                Text("Trang trước")
                            }
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(searchPage > 1 ? .white : LxbTheme.textSecondary.opacity(0.45))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .lxbGlassCard(cornerRadius: 10)
                        }
                        .disabled(searchPage <= 1 || isSearchingRemote)

                        Text("Trang \(searchPage)")
                            .font(.caption.weight(.bold))
                            .foregroundColor(LxbTheme.accentCyan)

                        Button {
                            Task { await runRemoteSearch(page: searchPage + 1) }
                        } label: {
                            HStack(spacing: 4) {
                                Text("Trang sau")
                                Image(systemName: "chevron.right")
                            }
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(searchHasMore ? .white : LxbTheme.textSecondary.opacity(0.45))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .lxbGlassCard(active: searchHasMore, cornerRadius: 10)
                        }
                        .disabled(!searchHasMore || isSearchingRemote)
                    }
                    .padding(.vertical, 18)
                }

                Spacer(minLength: 28)
            }
        }
    }

    private func manualSportsRefresh() async {
        guard !isRefreshingSports else { return }
        isRefreshingSports = true
        await loadPlaylist(forceFresh: true, silent: parsed != nil)
        isRefreshingSports = false
    }

    private func loadPlaylist(forceFresh: Bool, silent: Bool = false) async {
        if !silent {
            isLoading = true
            errorMsg = nil
        }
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
            if !silent {
                errorMsg = "Không tải được danh sách \(source.name). Vui lòng thử lại."
            }
        }
        if !silent {
            isLoading = false
        }
    }

    private func runRemoteSearch(page: Int) async {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearchingRemote = true
        episodeErrorBanner = nil

        if source.isMovie {
            let res = await BackendClient.shared.searchAllCinemas(query: q, scope: searchScope, page: page)
            searchPage = page
            searchHasMore = res.hasMore
            remoteChannels = res.items
            hasExecutedRemoteSearch = true
            let scopeName = authorizedCinemaOptions.first(where: { $0.id == searchScope })?.shortLabel ?? "Các rạp"
            if res.items.isEmpty {
                searchStatusNote = "Không thấy phim \"\(q)\" trên \(scopeName)"
            } else {
                searchStatusNote = "Tìm thấy \(res.items.count) phim (\(scopeName))"
            }
        } else if source.isYoutube {
            do {
                let rows = try await BackendClient.shared.searchYoutubeCatalog(source: source, query: q)
                remoteChannels = rows
                hasExecutedRemoteSearch = true
                searchHasMore = false
                if rows.isEmpty {
                    searchStatusNote = "Không thấy video YouTube cho \"\(q)\" — đang lọc danh sách sẵn có"
                } else {
                    searchStatusNote = "Tìm thấy \(rows.count) video YouTube trực tuyến"
                }
            } catch {
                remoteChannels = []
                hasExecutedRemoteSearch = false
                searchStatusNote = "Tìm trực tuyến tạm bận — đang lọc danh sách có sẵn"
            }
        }

        isSearchingRemote = false
    }

    private func makePlaybackRequest(channel: ChannelItem, episodes: [EpisodeItem], currentEpisodeIndex: Int) -> PlaybackRequest {
        PlaybackRequest(
            channel: channel,
            sourceId: source.id,
            siblingChannels: currentVisibleChannels.filter { !$0.isInfoCard },
            episodes: episodes,
            currentEpisodeIndex: currentEpisodeIndex,
            isTivi: source.isTivi,
            isSports: source.isSports,
            isMovie: source.isMovie,
            isYoutube: source.isYoutube
        )
    }

    private func handleChannelTap(_ ch: ChannelItem) {
        if ch.isInfoCard { return }
        episodeErrorBanner = nil

        // 1. Searched movie across any of the 7 cinemas (Android-parity prepareSearchedMovie!)
        if !ch.searchProvider.isEmpty && !ch.searchSlug.isEmpty {
            loadingEpisodesFor = ch
            Task {
                do {
                    let detail = try await BackendClient.shared.prepareSearchedMovie(ch)
                    loadingEpisodesFor = nil
                    if detail.episodes.count > 1 {
                        activeWatchDetail = (ch, detail)
                    } else {
                        appState.recordWatched(ch, sourceId: source.id)
                        activePlayback = makePlaybackRequest(
                            channel: ch,
                            episodes: detail.episodes,
                            currentEpisodeIndex: 0
                        )
                    }
                } catch {
                    loadingEpisodesFor = nil
                    episodeErrorBanner = "Không lấy được link phát cho \"\(ch.name)\". Vui lòng chọn rạp hoặc phim khác."
                }
            }
            return
        }

        // 2. Standard series/movie with episodes-url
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
                        activePlayback = makePlaybackRequest(
                            channel: ch,
                            episodes: detail.episodes,
                            currentEpisodeIndex: 0
                        )
                    }
                } catch {
                    loadingEpisodesFor = nil
                    appState.recordWatched(ch, sourceId: source.id)
                    activePlayback = makePlaybackRequest(
                        channel: ch,
                        episodes: [],
                        currentEpisodeIndex: 0
                    )
                }
            }
            return
        }

        // 3. Direct channel / Live TV / Live Sports / Highlight / Full Match / YouTube video
        appState.recordWatched(ch, sourceId: source.id)
        activePlayback = makePlaybackRequest(
            channel: ch,
            episodes: [],
            currentEpisodeIndex: 0
        )
    }
}
