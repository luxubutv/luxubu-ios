import SwiftUI
import UIKit

/// Invisible 1pt focusable sentinel placed right above the first item of Apple TV's left sidebar.
/// - When Siri Remote presses UP from the topmost sidebar item, UIFocusSystem enters this sentinel
///   with `focusHeading == .up`, triggering an immediate smooth wrap to the bottommost sidebar item.
/// - When Siri Remote presses DOWN from the topBar (`← Home`), `focusHeading == .down` transparently
///   forwards focus straight onto the topmost sidebar item.
private struct TvSidebarTopWrapSentinel: UIViewRepresentable {
    let enabled: Bool
    let onWrapToBottom: () -> Void
    let onEnterTop: () -> Void

    final class SentinelView: UIView {
        var wrapEnabled: Bool = true
        var onWrapToBottom: (() -> Void)?
        var onEnterTop: (() -> Void)?

        override var canBecomeFocused: Bool { wrapEnabled }

        override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in: context, with: coordinator)
            guard context.nextFocusedView === self else { return }
            if context.focusHeading.contains(.up) {
                onWrapToBottom?()
            } else {
                onEnterTop?()
            }
        }
    }

    func makeUIView(context: Context) -> SentinelView {
        let v = SentinelView(frame: .zero)
        v.backgroundColor = .clear
        v.wrapEnabled = enabled
        v.onWrapToBottom = onWrapToBottom
        v.onEnterTop = onEnterTop
        return v
    }

    func updateUIView(_ uiView: SentinelView, context: Context) {
        uiView.wrapEnabled = enabled
        uiView.onWrapToBottom = onWrapToBottom
        uiView.onEnterTop = onEnterTop
    }
}

/// Invisible 2pt focusable sentinel placed right below the very last item of Apple TV's left sidebar.
/// - ONLY when Siri Remote presses DOWN from the bottommost sidebar item, UIFocusSystem enters this
///   sentinel with `focusHeading == .down`, triggering an immediate smooth wrap to the topmost item.
/// - Any other entry transparently forwards focus back onto the bottommost item.
private struct TvSidebarBottomWrapSentinel: UIViewRepresentable {
    let enabled: Bool
    let onWrapToTop: () -> Void
    let onEnterBottom: () -> Void

    final class SentinelView: UIView {
        var wrapEnabled: Bool = true
        var onWrapToTop: (() -> Void)?
        var onEnterBottom: (() -> Void)?

        override var canBecomeFocused: Bool { wrapEnabled }

        override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in: context, with: coordinator)
            guard context.nextFocusedView === self else { return }
            if context.focusHeading.contains(.down) {
                onWrapToTop?()
            } else {
                onEnterBottom?()
            }
        }
    }

    func makeUIView(context: Context) -> SentinelView {
        let v = SentinelView(frame: .zero)
        v.backgroundColor = .clear
        v.wrapEnabled = enabled
        v.onWrapToTop = onWrapToTop
        v.onEnterBottom = onEnterBottom
        return v
    }

    func updateUIView(_ uiView: SentinelView, context: Context) {
        uiView.wrapEnabled = enabled
        uiView.onWrapToTop = onWrapToTop
        uiView.onEnterBottom = onEnterBottom
    }
}

struct TvPlaybackRequest: Identifiable {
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

struct TvActiveWatchDetailItem: Identifiable {
    let id = UUID()
    let channel: ChannelItem
    let detail: WatchFilmDetail
    let movieKey: String
}

struct TvCatalogView: View {
    let source: SourceItem
    @EnvironmentObject var appState: TvAppState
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
    @FocusState private var isHomeBtnFocused: Bool
    @FocusState private var focusedCategory: String?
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
    @State private var activeWatchDetail: TvActiveWatchDetailItem? = nil
    @State private var activePlayback: TvPlaybackRequest? = nil
    @State private var showManageCustomSheet: Bool = false

    private let sidebarSearch = "🔍 TÌM KIẾM"
    private let sidebarInfo = "ℹ INFO"
    private let specialFav = "★ YÊU THÍCH"
    private let specialWatched = "🕘 ĐÃ XEM"

    private let gridColumns = [
        GridItem(.adaptive(minimum: 270, maximum: 340), spacing: 26)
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
            TvTheme.backgroundGradient

            VStack(spacing: 18) {
                topBar
                    .focusSection()

                if source.isHh3d {
                    hh3dScopeBar
                        .focusSection()
                } else if source.isMovie {
                    cinemaScopeBar
                        .focusSection()
                }

                if let banner = episodeErrorBanner {
                    HStack(spacing: 14) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text(banner)
                            .font(.callout.weight(.semibold))
                            .foregroundColor(.white)
                            .lineLimit(2)
                        Spacer()
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .tvGlassCard(cornerRadius: 14)
                }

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
                    if let note = searchStatusNote, !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                        HStack {
                            Text(note)
                                .font(.callout.weight(.semibold))
                                .foregroundColor(TvTheme.skyBlue)
                            Spacer()
                            if source.isMovie && !source.isHh3d && hasExecutedRemoteSearch {
                                Text("Trang \(searchPage)")
                                    .font(.callout.weight(.bold))
                                    .foregroundColor(TvTheme.textSecondary)
                            }
                        }
                        .padding(.horizontal, 8)
                    }

                    HStack(alignment: .top, spacing: 28) {
                        if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                            categorySidebar
                                .frame(width: 340)
                                .focusSection()
                        }
                        contentGrid
                            .focusSection()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(.horizontal, 54)
            .padding(.top, 30)
            .padding(.bottom, 30)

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

            if let toast = favToastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.headline.weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 30)
                        .padding(.vertical, 14)
                        .background(Color.black.opacity(0.84))
                        .overlay(Capsule().stroke(TvTheme.skyBlue, lineWidth: 2))
                        .clipShape(Capsule())
                        .padding(.bottom, 48)
                }
                .allowsHitTesting(false)
            }
        }
        .task(id: source.id) {
            await loadPlaylist(forceFresh: source.isSports, silent: false)
            guard source.isSports else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000_000)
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
            TvCustomSourceSheet(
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
            TvEpisodesSheetView(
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
            TvPlayerScreen(request: req)
        }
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
        if source.isYoutube { return "Tìm YouTube (\(source.name))..." }
        return "Lọc danh sách..."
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
            .focused($isHomeBtnFocused)
            .buttonStyle(TvFocusCardStyle(cornerRadius: 16))

            if source.isCustom {
                Button {
                    showManageCustomSheet = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "pencil")
                        Text("Quản lý")
                    }
                    .font(.headline)
                    .foregroundColor(TvTheme.accentCyan)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                }
                .buttonStyle(TvFocusCardStyle(cornerRadius: 16))
            }

            if source.isSports {
                Button {
                    Task { await manualSportsRefresh() }
                } label: {
                    HStack(spacing: 8) {
                        if isRefreshingSports {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text("Làm mới")
                    }
                    .font(.headline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                }
                .buttonStyle(TvFocusCardStyle(active: true, cornerRadius: 16))
                .disabled(isRefreshingSports)
            }

            HStack(spacing: 14) {
                BrandedSourceIconView(
                    source: source,
                    size: 44,
                    cornerRadius: 10,
                    fallbackSymbol: catalogFallbackSymbol,
                    fallbackSymbolSize: 20,
                    accentColor: TvTheme.accentCyan
                )
                Text(currentSource.name)
                    .font(.title2.weight(.bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
            }

            Spacer()

            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(isSearchFocused ? TvTheme.skyBlue : TvTheme.textSecondary)
                TextField(searchPlaceholder, text: $searchText)
                    .focused($isSearchFocused)
                    .frame(width: 380)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(isSearchFocused ? TvTheme.skyBlue : Color.clear, lineWidth: 3)
                    )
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
                        Text("Xóa")
                            .font(.callout.weight(.bold))
                            .foregroundColor(TvTheme.skyBlue)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(TvFocusCardStyle(cornerRadius: 12))
                }
                if supportsOnlineSearch && !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button {
                        Task { await runRemoteSearch(page: 1) }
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

            if !source.isSports {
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
            HStack(spacing: 14) {
                ForEach(authorizedCinemaOptions) { opt in
                    let active = (searchScope == opt.id)
                    Button {
                        searchScope = opt.id
                        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Task { await runRemoteSearch(page: 1) }
                        }
                    } label: {
                        Text(opt.shortLabel)
                            .font(.callout.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(TvFocusCardStyle(active: active, cornerRadius: 14, focusScale: 1.04))
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
        }
    }

    private var hh3dScopeBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                let allActive = (hh3dSiteScope == "all")
                Button {
                    hh3dSiteScope = "all"
                    if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Task { await runRemoteSearch(page: 1) }
                    }
                } label: {
                    Text("TẤT CẢ")
                        .font(.callout.weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                }
                .buttonStyle(TvFocusCardStyle(active: allActive, cornerRadius: 14, focusScale: 1.04))

                ForEach(hh3dSites) { site in
                    let active = (hh3dSiteScope == site.id)
                    Button {
                        hh3dSiteScope = site.id
                        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Task { await runRemoteSearch(page: 1) }
                        }
                    } label: {
                        Text(site.name)
                            .font(.callout.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(TvFocusCardStyle(active: active, cornerRadius: 14, focusScale: 1.04))
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
        }
    }

    private static func isLegacySystemGroup(_ grp: String) -> Bool {
        let up = grp.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if up.isEmpty { return true }
        return up.contains("LUXUBU TV")
            || up == "PHIM YÊU THÍCH"
            || up == "PHIM ĐÃ XEM"
            || up == "★ YÊU THÍCH"
            || up == "🕘 ĐÃ XEM"
            || up == "ℹ INFO"
            || up == "INFO"
            || up.contains("TÌM PHIM")
            || up.contains("TÌM VIDEO")
            || up.contains("TÌM KIẾM")
    }

    private var allCategories: [String] {
        let raw = parsed?.groups ?? []
        let regular = raw.filter { !Self.isLegacySystemGroup($0) }
        return [sidebarSearch, sidebarInfo, specialFav, specialWatched] + regular
    }

    private var categorySidebar: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 14) {
                    if allCategories.count > 1,
                       let first = allCategories.first,
                       let last = allCategories.last {
                        TvSidebarTopWrapSentinel(
                            enabled: true,
                            onWrapToBottom: {
                                withAnimation(.easeInOut(duration: 0.22)) {
                                    proxy.scrollTo(last, anchor: .bottom)
                                }
                                DispatchQueue.main.async {
                                    focusedCategory = last
                                }
                            },
                            onEnterTop: {
                                DispatchQueue.main.async {
                                    focusedCategory = first
                                }
                            }
                        )
                        .frame(maxWidth: .infinity)
                        .frame(height: 2)
                    }

                    ForEach(allCategories, id: \.self) { grp in
                        let isSelected = (grp == selectedGroup)
                        Button {
                            if grp == sidebarSearch {
                                isSearchFocused = true
                            } else {
                                selectedGroup = grp
                            }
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
                        .id(grp)
                        .focused($focusedCategory, equals: grp)
                        .buttonStyle(TvFocusCardStyle(active: isSelected, cornerRadius: 16, focusScale: 1.03))
                    }

                    if allCategories.count > 1,
                       let first = allCategories.first,
                       let last = allCategories.last {
                        TvSidebarBottomWrapSentinel(
                            enabled: true,
                            onWrapToTop: {
                                withAnimation(.easeInOut(duration: 0.22)) {
                                    proxy.scrollTo(first, anchor: .top)
                                }
                                DispatchQueue.main.async {
                                    focusedCategory = first
                                }
                            },
                            onEnterBottom: {
                                DispatchQueue.main.async {
                                    focusedCategory = last
                                }
                            }
                        )
                        .frame(maxWidth: .infinity)
                        .frame(height: 2)
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 10)
            }
            .onMoveCommand { direction in
                if direction == .up,
                   let first = allCategories.first,
                   let last = allCategories.last,
                   allCategories.count > 1,
                   focusedCategory == first {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        proxy.scrollTo(last, anchor: .bottom)
                    }
                    DispatchQueue.main.async {
                        focusedCategory = last
                    }
                } else if direction == .down,
                          let first = allCategories.first,
                          let last = allCategories.last,
                          allCategories.count > 1,
                          focusedCategory == last {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        proxy.scrollTo(first, anchor: .top)
                    }
                    DispatchQueue.main.async {
                        focusedCategory = first
                    }
                } else if direction == .left, focusedCategory != nil {
                    isHomeBtnFocused = true
                }
            }
        }
    }

    private var resolvedInfoCards: [ChannelItem] {
        let existing = (parsed?.channels ?? []).filter { $0.isInfoCard }
        if !existing.isEmpty { return existing }
        return [
            ChannelItem(
                id: "info-telegram-default",
                name: "Telegram @chiaseungdung",
                url: "https://t.me/chiaseungdung",
                logo: "",
                group: sidebarInfo,
                isInfoCard: true
            ),
            ChannelItem(
                id: "info-download-default",
                name: "TẢI APP MỚI NHẤT",
                url: "https://tvluxubu.pages.dev/",
                logo: "",
                group: sidebarInfo,
                isInfoCard: true
            )
        ]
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

        // Standardized system sections: INFO, Favorites, Recents
        if selectedGroup == sidebarInfo {
            return resolvedInfoCards
        }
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
                VStack(spacing: 18) {
                    ProgressView().scaleEffect(1.4)
                    Text(source.isHh3d ? "Đang tìm trên các kho Hoạt Hình 3D..." : (source.isMovie ? "Đang tìm kiếm trên các rạp phim..." : "Đang tìm kiếm YouTube..."))
                        .font(.title3)
                        .foregroundColor(TvTheme.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 120)
            } else if items.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: supportsOnlineSearch && !searchText.isEmpty ? "magnifyingglass" : "film")
                        .font(.system(size: 52))
                        .foregroundColor(TvTheme.textSecondary)
                    Text(searchText.isEmpty ? "Chưa có mục nào trong danh mục này" : "Không tìm thấy kết quả phù hợp")
                        .font(.title3)
                        .foregroundColor(TvTheme.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 120)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 28) {
                    ForEach(items) { ch in
                        let cleanBadge = SubtitleSanitizer.sanitizeCastSubtitle(ch.searchBadge)
                        let favNow = KeychainStore.shared.isFavorite(channel: ch)
                        Button {
                            handleChannelTap(ch)
                        } label: {
                            if ch.isInfoCard {
                                TvInfoCardView(channel: ch)
                            } else {
                                VStack(spacing: 10) {
                                    ZStack(alignment: .topLeading) {
                                        TvPosterImage(urlString: ch.logo, contentMode: .fit)
                                            .frame(maxWidth: .infinity)
                                            .aspectRatio(16/9, contentMode: .fit)
                                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                        if !cleanBadge.isEmpty {
                                            Text(cleanBadge)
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
                                        .foregroundColor(.white.opacity(0.96))
                                        .multilineTextAlignment(.center)
                                        .lineLimit(2)
                                        .frame(maxWidth: .infinity, minHeight: 58, alignment: .center)
                                        .padding(.horizontal, 12)
                                        .padding(.bottom, 12)
                                }
                            }
                        }
                        .buttonStyle(TvFocusCardStyle(cornerRadius: 18))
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
                .padding(.vertical, 16)
                .padding(.horizontal, 14)

                if source.isMovie && !source.isHh3d && hasExecutedRemoteSearch && (searchPage > 1 || searchHasMore) {
                    HStack(spacing: 24) {
                        Button {
                            Task { await runRemoteSearch(page: max(1, searchPage - 1)) }
                        } label: {
                            Text("← Trang trước")
                                .font(.headline)
                                .foregroundColor(.white)
                                .padding(.horizontal, 26)
                                .padding(.vertical, 14)
                        }
                        .buttonStyle(TvFocusCardStyle(cornerRadius: 14))
                        .disabled(searchPage <= 1 || isSearchingRemote)

                        Text("Trang \(searchPage)")
                            .font(.headline)
                            .foregroundColor(TvTheme.skyBlue)

                        Button {
                            Task { await runRemoteSearch(page: searchPage + 1) }
                        } label: {
                            Text("Trang sau →")
                                .font(.headline)
                                .foregroundColor(.white)
                                .padding(.horizontal, 26)
                                .padding(.vertical, 14)
                        }
                        .buttonStyle(TvFocusCardStyle(active: searchHasMore, cornerRadius: 14))
                        .disabled(!searchHasMore || isSearchingRemote)
                    }
                    .padding(.vertical, 24)
                }
            }
        }
    }

    private func flashFavToast(_ text: String) {
        favToastMessage = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if favToastMessage == text { favToastMessage = nil }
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
                if let firstContent = allCategories.first(where: { !Self.isLegacySystemGroup($0) }) {
                    selectedGroup = firstContent
                } else {
                    selectedGroup = allCategories.first ?? ""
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
            searchStatusNote = res.items.isEmpty
                ? "Không thấy phim \"\(q)\" trên \(scopeName)"
                : "Tìm thấy \(res.items.count) phim (\(scopeName))"
        } else if source.isYoutube {
            do {
                let rows = try await BackendClient.shared.searchYoutubeCatalog(source: source, query: q)
                remoteChannels = rows
                hasExecutedRemoteSearch = true
                searchHasMore = false
                searchStatusNote = rows.isEmpty
                    ? "Không thấy video YouTube cho \"\(q)\" — đang lọc danh sách có sẵn"
                    : "Tìm thấy \(rows.count) video YouTube trực tuyến"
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
    ) -> TvPlaybackRequest {
        TvPlaybackRequest(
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

        if !appState.isSourceAllowed(sourceId: source.id, movieProvider: ch.searchProvider) {
            episodeErrorBanner = "Nguồn phát này hiện không khả dụng cho gói hiện tại của bạn."
            return
        }

        let mKey = KeychainStore.shared.channelKey(ch)

        if !ch.searchProvider.isEmpty && !ch.searchSlug.isEmpty {
            loadingEpisodesFor = ch
            Task {
                do {
                    let detail = try await BackendClient.shared.prepareSearchedMovie(ch)
                    loadingEpisodesFor = nil
                    if detail.episodes.count > 1 {
                        activeWatchDetail = TvActiveWatchDetailItem(channel: ch, detail: detail, movieKey: mKey)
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

        if YoutubeResolver.extractVideoId(from: ch.url) == nil, let epUrl = ch.episodesUrl, !epUrl.isEmpty, !epUrl.contains("highlight-youtube.html") {
            loadingEpisodesFor = ch
            Task {
                do {
                    let detail = try await BackendClient.shared.fetchEpisodes(episodesUrl: epUrl)
                    loadingEpisodesFor = nil
                    if detail.episodes.count > 1 {
                        activeWatchDetail = TvActiveWatchDetailItem(channel: ch, detail: detail, movieKey: mKey)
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

        appState.recordWatched(ch, sourceId: source.id)
        activePlayback = makePlaybackRequest(
            channel: ch,
            episodes: [],
            currentEpisodeIndex: 0,
            movieKey: mKey
        )
    }
}
