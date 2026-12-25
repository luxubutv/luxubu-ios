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
    let movieKey: String

    init(
        channel: ChannelItem,
        sourceId: String,
        siblingChannels: [ChannelItem],
        episodes: [EpisodeItem],
        currentEpisodeIndex: Int,
        isTivi: Bool = false,
        isSports: Bool = false,
        isMovie: Bool = false,
        isYoutube: Bool = false,
        movieKey: String = ""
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
        self.movieKey = movieKey.isEmpty ? KeychainStore.shared.channelKey(channel) : movieKey
    }
}

struct ActiveWatchDetailItem: Identifiable {
    let id = UUID()
    let channel: ChannelItem
    let detail: WatchFilmDetail
    let movieKey: String
}

struct CatalogView: View {
    let source: SourceItem
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var parsed: ParsedM3U? = nil
    @State private var selectedGroup: String = ""
    @State private var isLoading: Bool = true
    @State private var isRefreshingSports: Bool = false
    @State private var errorMsg: String? = nil

    // Android-parity 8-Cinema Search, Dedicated HH 3D Search & YouTube Online Search
    @State private var searchText: String = ""
    @FocusState private var isSearchFocused: Bool
    @State private var searchScope: String = "all"
    @State private var hh3dSiteScope: String = "all"
    @State private var searchPage: Int = 1
    @State private var searchHasMore: Bool = false
    @State private var remoteChannels: [ChannelItem] = []
    @State private var hasExecutedRemoteSearch: Bool = false
    @State private var isSearchingRemote: Bool = false
    @State private var searchStatusNote: String? = nil

    @State private var loadingEpisodesFor: ChannelItem? = nil
    @State private var episodeErrorBanner: String? = nil
    @State private var favToastMessage: String? = nil
    @State private var activeWatchDetail: ActiveWatchDetailItem? = nil
    @State private var activePlayback: PlaybackRequest? = nil
    @State private var showManageCustomSheet: Bool = false

    private let specialWatched = "PHIM ĐÃ XEM"
    private let specialFav = "PHIM YÊU THÍCH"

    private let gridColumns = [
        GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 12)
    ]

    private var currentSource: SourceItem {
        source.isCustom ? (appState.customSources.first(where: { $0.id == source.id }) ?? source) : source
    }

    private var supportsOnlineSearch: Bool {
        source.isMovie || source.isYoutube || source.isHh3d
    }

    private var hh3dSites: [Hh3dSiteInfo] {
        Hh3dResolver.shared.configuredSites()
    }

    var body: some View {
        ZStack {
            LxbTheme.backgroundGradient

            VStack(spacing: 0) {
                topBar

                searchBar
                    .padding(.horizontal, 14)
                    .padding(.bottom, (source.isMovie || source.isHh3d) ? 6 : 8)

                if source.isHh3d {
                    hh3dScopeBar
                        .padding(.bottom, 8)
                } else if source.isMovie {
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
                                .foregroundColor(LxbTheme.skyBlue)
                            Spacer()
                            if source.isMovie && !source.isHh3d && hasExecutedRemoteSearch {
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

            if let toast = favToastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.black.opacity(0.82))
                        .overlay(Capsule().stroke(LxbTheme.skyBlue, lineWidth: 1.2))
                        .clipShape(Capsule())
                        .padding(.bottom, 26)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .navigationBarHidden(true)
        .task(id: source.id) {
            await loadPlaylist(forceFresh: source.isSports, silent: false)
            guard source.isSports else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000_000) // Silent 2-minute refresh on Sports
                if Task.isCancelled { break }
                guard scenePhase == .active, activePlayback == nil, activeWatchDetail == nil, loadingEpisodesFor == nil else { continue }
                await loadPlaylist(forceFresh: true, silent: true)
            }
        }
        .onChange(of: appState.sources) { latest in
            if !source.isCustom && !latest.contains(where: { $0.id == source.id }) {
                activePlayback = nil
                activeWatchDetail = nil
                dismiss()
            }
        }
        .onChange(of: appState.customSources) { latestCustom in
            if source.isCustom && !latestCustom.contains(where: { $0.id == source.id }) {
                activePlayback = nil
                activeWatchDetail = nil
                dismiss()
            }
        }
        .sheet(isPresented: $showManageCustomSheet) {
            CustomSourceSheet(
                editingSource: appState.customSources.first(where: { $0.id == source.id }) ?? source,
                onSaved: { _ in
                    Task { await loadPlaylist(forceFresh: true) }
                },
                onDeleted: { _ in
                    dismiss()
                }
            )
        }
        .onChange(of: appState.needsActivation) { revoked in
            if revoked {
                activePlayback = nil
                activeWatchDetail = nil
                dismiss()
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
        .fullScreenCover(item: $activeWatchDetail) { item in
            EpisodesSheetView(
                channel: item.channel,
                sourceId: source.id,
                detail: item.detail,
                movieKey: item.movieKey,
                activeEpisodeIndex: nil,
                onSelectEpisode: { idx in
                    let eps = item.detail.episodes
                    let ch = item.channel
                    let mKey = item.movieKey
                    activeWatchDetail = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        appState.recordWatched(ch, sourceId: source.id)
                        if eps.indices.contains(idx) {
                            KeychainStore.shared.saveSeriesResume(
                                movieKey: mKey,
                                episodeIndex: idx,
                                episodeUrl: eps[idx].url,
                                episodeName: eps[idx].name,
                                positionSec: KeychainStore.shared.loadResumePosition(url: eps[idx].url),
                                durationSec: 0
                            )
                        }
                        activePlayback = makePlaybackRequest(
                            channel: ch,
                            episodes: eps,
                            currentEpisodeIndex: idx,
                            movieKey: mKey
                        )
                    }
                }
            )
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

            HStack(spacing: 8) {
                BrandedSourceIconView(
                    source: source,
                    size: 28,
                    cornerRadius: 7,
                    fallbackSymbol: catalogFallbackSymbol,
                    fallbackSymbolSize: 13,
                    accentColor: LxbTheme.accentCyan
                )
                Text(currentSource.name)
                    .font(.headline.weight(.bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
            }

            Spacer()

            if source.isCustom {
                Button {
                    showManageCustomSheet = true
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(LxbTheme.accentCyan)
                        .frame(width: 36, height: 36)
                        .lxbGlassCard(cornerRadius: 11)
                }
            }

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

    private var catalogFallbackSymbol: String {
        if source.isCustom { return "antenna.radiowaves.left.and.right" }
        if source.isSports { return "sportscourt" }
        if source.isTivi { return "tv.fill" }
        if source.isYoutube { return "music.mic" }
        if source.isFilm4k { return "4k.tv.fill" }
        if source.isMovie { return "film.fill" }
        return "play.rectangle.fill"
    }

    private var searchPlaceholder: String {
        if source.isHh3d { return "Tìm phim Hoạt Hình 3D..." }
        if source.isMovie { return "Tìm phim trên cả 8 rạp..." }
        if source.isYoutube { return "Tìm video YouTube (\(source.name))..." }
        return "Lọc nhanh trong danh sách..."
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(isSearchFocused ? LxbTheme.skyBlue : LxbTheme.textSecondary)
            TextField(searchPlaceholder, text: $searchText)
                .focused($isSearchFocused)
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
                    isSearchFocused = false
                    Task { await runRemoteSearch(page: 1) }
                } label: {
                    if isSearchingRemote {
                        ProgressView().tint(LxbTheme.skyBlue).scaleEffect(0.8)
                    } else {
                        Text("Tìm")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 8).fill(LxbTheme.cardFillActive))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(LxbTheme.skyBlue, lineWidth: 1.4))
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSearchFocused ? LxbTheme.cardFillActive : LxbTheme.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isSearchFocused ? LxbTheme.skyBlue : LxbTheme.borderSubtle, lineWidth: isSearchFocused ? 2 : 1)
        )
    }

    private var authorizedCinemaOptions: [CinemaProviderOption] {
        let allowed = Set(appState.sources.compactMap { $0.isMovie && !$0.movieProvider.isEmpty ? $0.movieProvider.lowercased() : nil })
        guard !allowed.isEmpty else { return CinemaProviderOption.allOptions }
        let matched = CinemaProviderOption.allOptions.filter { $0.id != "all" && allowed.contains($0.id) }
        if matched.count > 1 {
            let allLabel = matched.count >= 8 ? "Cả 8 rạp" : "Tất cả (\(matched.count) rạp)"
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
                            .background(RoundedRectangle(cornerRadius: 10).fill(active ? LxbTheme.cardFillActive : LxbTheme.cardFill))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(active ? LxbTheme.skyBlue : LxbTheme.borderSubtle, lineWidth: active ? 1.8 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
        }
    }

    private var hh3dScopeBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                let allActive = (hh3dSiteScope == "all")
                Button {
                    hh3dSiteScope = "all"
                    if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Task { await runRemoteSearch(page: 1) }
                    }
                } label: {
                    Text("TẤT CẢ")
                        .font(.caption.weight(.bold))
                        .foregroundColor(allActive ? .white : LxbTheme.textSecondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 10).fill(allActive ? LxbTheme.cardFillActive : LxbTheme.cardFill))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(allActive ? LxbTheme.skyBlue : LxbTheme.borderSubtle, lineWidth: allActive ? 1.8 : 1))
                }
                .buttonStyle(.plain)

                ForEach(hh3dSites) { site in
                    let active = (hh3dSiteScope == site.id)
                    Button {
                        hh3dSiteScope = site.id
                        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Task { await runRemoteSearch(page: 1) }
                        }
                    } label: {
                        Text(site.name)
                            .font(.caption.weight(.bold))
                            .foregroundColor(active ? .white : LxbTheme.textSecondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 10).fill(active ? LxbTheme.cardFillActive : LxbTheme.cardFill))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(active ? LxbTheme.skyBlue : LxbTheme.borderSubtle, lineWidth: active ? 1.8 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
        }
    }

    private var allCategories: [String] {
        var list = parsed?.groups ?? []
        if source.isHh3d {
            // Put PHIM YÊU THÍCH FIRST in HH 3D (Android v1.0.15 parity)
            list.removeAll { $0 == specialFav || $0 == specialWatched }
            list.insert(specialFav, at: 0)
            list.append(specialWatched)
        } else if source.isMovie {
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
            if hasExecutedRemoteSearch {
                return remoteChannels
            }
            return (parsed?.channels ?? []).filter {
                !$0.isInfoCard && Self.normalizeSearch($0.name).contains(q)
            }
        }

        // Strictly isolated per-cinema bucketed Recents & Favorites!
        if selectedGroup == specialWatched {
            return appState.recents(forSource: source).map { $0.toChannelItem() }
        }
        if selectedGroup == specialFav {
            return appState.favorites(forSource: source).map { $0.toChannelItem() }
        }
        return parsed?.byGroup[selectedGroup] ?? []
    }

    private var contentGrid: some View {
        ScrollView {
            let items = currentVisibleChannels
            if isSearchingRemote && items.isEmpty {
                VStack(spacing: 12) {
                    ProgressView().tint(LxbTheme.skyBlue).scaleEffect(1.2)
                    Text(source.isHh3d ? "Đang tìm trên các kho Hoạt Hình 3D..." : (source.isMovie ? "Đang tìm kiếm trên các rạp phim..." : "Đang tìm kiếm YouTube..."))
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
                        let cleanBadge = SubtitleSanitizer.sanitizeCastSubtitle(ch.searchBadge)
                        let favNow = KeychainStore.shared.isFavorite(channel: ch)
                        Button {
                            handleChannelTap(ch)
                        } label: {
                            VStack(spacing: 6) {
                                ZStack(alignment: .topLeading) {
                                    RemotePosterImage(urlString: ch.logo, contentMode: .fit)
                                        .frame(maxWidth: .infinity)
                                        .aspectRatio(16/9, contentMode: .fit)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                    if !cleanBadge.isEmpty {
                                        Text(cleanBadge)
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 3)
                                            .background(Color.black.opacity(0.75))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .stroke(LxbTheme.skyBlue.opacity(0.65), lineWidth: 0.8)
                                            )
                                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                            .padding(5)
                                    }
                                }
                                .padding(.top, 8)
                                .padding(.horizontal, 8)

                                Text(SubtitleSanitizer.cleanMovieTitle(ch.name))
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
                        .contextMenu {
                            if !ch.isInfoCard {
                                Button {
                                    let added = appState.toggleFavorite(ch, sourceId: source.id)
                                    flashFavToast(added ? "Đã thêm vào PHIM YÊU THÍCH" : "Đã bỏ khỏi PHIM YÊU THÍCH")
                                } label: {
                                    Label(
                                        favNow ? "Bỏ khỏi PHIM YÊU THÍCH" : "Thêm vào PHIM YÊU THÍCH",
                                        systemImage: favNow ? "star.slash.fill" : "star.fill"
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)

                // Pagination controls for 8-Cinema online search
                if source.isMovie && !source.isHh3d && hasExecutedRemoteSearch && (searchPage > 1 || searchHasMore) {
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

    private func flashFavToast(_ text: String) {
        withAnimation(.easeOut(duration: 0.15)) {
            favToastMessage = text
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if favToastMessage == text {
                withAnimation(.easeIn(duration: 0.2)) {
                    favToastMessage = nil
                }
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
        let targetSrc = currentSource
        if !silent {
            isLoading = true
            errorMsg = nil
        }
        do {
            let result = try await BackendClient.shared.fetchPlaylist(source: targetSrc, forceFresh: forceFresh)
            parsed = result
            if selectedGroup.isEmpty || !allCategories.contains(selectedGroup) {
                if let firstContent = result.groups.first(where: { !$0.uppercased().contains("LUXUBU TV") && $0 != specialFav && $0 != specialWatched }) {
                    selectedGroup = firstContent
                } else {
                    selectedGroup = result.groups.first ?? allCategories.first ?? ""
                }
            }
        } catch {
            if !silent {
                if targetSrc.isCustom {
                    errorMsg = "Không tải được \(targetSrc.name): \(error.localizedDescription)"
                } else {
                    errorMsg = "Không tải được danh sách \(targetSrc.name). Vui lòng thử lại."
                }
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

        if source.isHh3d {
            let res = await Hh3dResolver.shared.searchHh3dMovies(query: q, siteFilter: hh3dSiteScope)
            remoteChannels = res.hits.map { $0.toChannelItem() }
            hasExecutedRemoteSearch = true
            searchHasMore = false
            let scopeName = hh3dSiteScope == "all"
                ? "tất cả kho 3D"
                : (hh3dSites.first(where: { $0.id == hh3dSiteScope })?.name ?? "kho 3D")
            searchStatusNote = res.hits.isEmpty
                ? "Không thấy phim 3D \"\(q)\" trên \(scopeName)"
                : "Tìm thấy \(res.hits.count) phim 3D (\(scopeName))"
        } else if source.isMovie {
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

    private func makePlaybackRequest(
        channel: ChannelItem,
        episodes: [EpisodeItem],
        currentEpisodeIndex: Int,
        movieKey: String = ""
    ) -> PlaybackRequest {
        PlaybackRequest(
            channel: channel,
            sourceId: source.id,
            siblingChannels: currentVisibleChannels.filter { !$0.isInfoCard },
            episodes: episodes,
            currentEpisodeIndex: currentEpisodeIndex,
            isTivi: source.isTivi,
            isSports: source.isSports,
            isMovie: source.isMovie,
            isYoutube: source.isYoutube,
            movieKey: movieKey.isEmpty ? KeychainStore.shared.channelKey(channel) : movieKey
        )
    }

    private func handleChannelTap(_ ch: ChannelItem) {
        if ch.isInfoCard { return }
        episodeErrorBanner = nil

        // Enforce VIP / Admin source allowance before opening any Recent/Favorite/Search item
        if !appState.isSourceAllowed(sourceId: source.id, movieProvider: ch.searchProvider) {
            episodeErrorBanner = "Nguồn phát này hiện không khả dụng cho gói hiện tại của bạn."
            return
        }

        let mKey = KeychainStore.shared.channelKey(ch)

        // 1. Searched movie across any of the 8 cinemas or HH 3D
        if !ch.searchProvider.isEmpty && !ch.searchSlug.isEmpty {
            loadingEpisodesFor = ch
            Task {
                do {
                    let detail = try await BackendClient.shared.prepareSearchedMovie(ch)
                    loadingEpisodesFor = nil
                    if detail.episodes.count > 1 {
                        activeWatchDetail = ActiveWatchDetailItem(channel: ch, detail: detail, movieKey: mKey)
                    } else {
                        // Direct Play for 1-episode movies!
                        appState.recordWatched(ch, sourceId: source.id)
                        activePlayback = makePlaybackRequest(
                            channel: ch,
                            episodes: detail.episodes,
                            currentEpisodeIndex: 0,
                            movieKey: mKey
                        )
                    }
                } catch {
                    loadingEpisodesFor = nil
                    episodeErrorBanner = "Không lấy được link phát cho \"\(SubtitleSanitizer.cleanMovieTitle(ch.name))\". Vui lòng chọn rạp hoặc phim khác."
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
                        activeWatchDetail = ActiveWatchDetailItem(channel: ch, detail: detail, movieKey: mKey)
                    } else {
                        // Direct Play for 1-episode movies!
                        appState.recordWatched(ch, sourceId: source.id)
                        activePlayback = makePlaybackRequest(
                            channel: ch,
                            episodes: detail.episodes,
                            currentEpisodeIndex: 0,
                            movieKey: mKey
                        )
                    }
                } catch {
                    loadingEpisodesFor = nil
                    appState.recordWatched(ch, sourceId: source.id)
                    activePlayback = makePlaybackRequest(
                        channel: ch,
                        episodes: [],
                        currentEpisodeIndex: 0,
                        movieKey: mKey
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
            currentEpisodeIndex: 0,
            movieKey: mKey
        )
    }
}
