import SwiftUI

struct HomeView: View {
    @EnvironmentObject var appState: AppState
    @State private var showSettings = false
    @State private var showAddCustomSource = false
    @State private var editingCustomSource: SourceItem? = nil
    @State private var selectedSource: SourceItem? = nil
    @State private var quickPlaySession: PlaybackRequest? = nil
    @State private var allowanceWarning: String? = nil

    private let columns = [
        GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 14)
    ]

    var body: some View {
        NavigationView {
            ZStack {
                LxbTheme.backgroundGradient

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        headerBar

                        if let msg = appState.announcementMessage {
                            announcementCard(title: appState.announcementTitle, message: msg)
                        }

                        if let err = appState.errorMessage {
                            errorBanner(err)
                        }

                        if let warn = allowanceWarning ?? appState.accessRevokedBanner {
                            HStack(spacing: 8) {
                                Image(systemName: "lock.shield.fill")
                                    .foregroundColor(.orange)
                                Text(warn)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundColor(.white)
                                Spacer()
                                Button {
                                    allowanceWarning = nil
                                    appState.accessRevokedBanner = nil
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption.weight(.bold))
                                        .foregroundColor(LxbTheme.textSecondary)
                                }
                            }
                            .padding(12)
                            .lxbGlassCard(cornerRadius: 12)
                        }

                        if !authorizedRecents.isEmpty {
                            recentStrip
                        }

                        sourcesGrid
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                }
                .refreshable {
                    await appState.bootstrap()
                }

                NavigationLink(
                    destination: Group {
                        if let src = selectedSource {
                            CatalogView(source: src)
                        }
                    },
                    isActive: Binding(
                        get: { selectedSource != nil },
                        set: { if !$0 { selectedSource = nil } }
                    )
                ) {
                    EmptyView()
                }
                .hidden()
            }
            .navigationBarHidden(true)
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showAddCustomSource) {
                CustomSourceSheet(editingSource: nil)
            }
            .sheet(item: $editingCustomSource) { src in
                CustomSourceSheet(editingSource: src)
            }
            .fullScreenCover(item: $quickPlaySession) { req in
                PlayerScreen(request: req)
            }
            .onChange(of: appState.sources) { latest in
                if let active = selectedSource, !active.isCustom, !latest.contains(where: { $0.id == active.id }) {
                    selectedSource = nil
                    appState.accessRevokedBanner = "Nguồn \"\(active.name)\" hiện không còn khả dụng cho gói của bạn."
                }
                if let qp = quickPlaySession, !appState.isSourceAllowed(sourceId: qp.sourceId, movieProvider: qp.channel.searchProvider) {
                    quickPlaySession = nil
                    appState.accessRevokedBanner = "Nguồn đang xem đã bị thu hồi hoặc tạm ẩn."
                }
            }
            .onChange(of: appState.customSources) { latestCustom in
                if let active = selectedSource, active.isCustom, !latestCustom.contains(where: { $0.id == active.id }) {
                    selectedSource = nil
                }
            }
            .onChange(of: appState.needsActivation) { revoked in
                if revoked {
                    selectedSource = nil
                    quickPlaySession = nil
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            BrandedLogoView(height: 38)

            Spacer()

            HStack(spacing: 6) {
                Circle()
                    .fill(appState.activeHost == BackendClient.primaryHost ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(appState.tierLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .lxbGlassCard(cornerRadius: 10)

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .lxbGlassCard(cornerRadius: 11)
            }
        }
    }

    private func announcementCard(title: String?, message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let t = title, !t.isEmpty {
                Text(t)
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(LxbTheme.accentCyan)
            }
            Text(message)
                .font(.footnote)
                .foregroundColor(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .lxbGlassCard(active: false, cornerRadius: 12)
    }

    private func errorBanner(_ err: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            Text(err)
                .font(.footnote)
                .foregroundColor(.white)
            Spacer()
            Button("Thử lại") {
                Task { await appState.bootstrap() }
            }
            .font(.footnote.weight(.bold))
            .foregroundColor(LxbTheme.accentCyan)
        }
        .padding(12)
        .lxbGlassCard(cornerRadius: 12)
    }

    private var authorizedRecents: [FavoriteRecord] {
        appState.recents.filter { rec in
            appState.isSourceAllowed(sourceId: rec.sourceId, movieProvider: rec.searchProvider)
        }
    }

    private var recentStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Xem gần đây")
                .font(.headline)
                .foregroundColor(.white)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(authorizedRecents.prefix(12)) { rec in
                        Button {
                            guard appState.isSourceAllowed(sourceId: rec.sourceId, movieProvider: rec.searchProvider) else {
                                allowanceWarning = "Nguồn phát này hiện không khả dụng với gói hiện tại."
                                return
                            }
                            allowanceWarning = nil
                            let ch = rec.toChannelItem()
                            let lid = rec.sourceId.lowercased()
                            let isYt = lid == "highlight-test" || lid == "karaoke-test" || lid == "phimai-test" || lid.contains("youtube") || YoutubeResolver.extractVideoId(from: ch.url) != nil
                            let isTv = lid.contains("tivi")
                            let isSp = !isYt && lid.contains("sport")
                            let isMv = !isYt && (lid.contains("movie") || !ch.searchProvider.isEmpty)
                            quickPlaySession = PlaybackRequest(
                                channel: ch,
                                sourceId: rec.sourceId,
                                siblingChannels: [ch],
                                episodes: [],
                                currentEpisodeIndex: 0,
                                isTivi: isTv,
                                isSports: isSp,
                                isMovie: isMv,
                                isYoutube: isYt,
                                movieKey: KeychainStore.shared.channelKey(ch)
                            )
                        } label: {
                            VStack(spacing: 6) {
                                RemotePosterImage(urlString: rec.logo, contentMode: .fit)
                                    .frame(width: 116, height: 68)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                Text(SubtitleSanitizer.cleanMovieTitle(rec.name))
                                    .font(.caption.weight(.medium))
                                    .foregroundColor(.white)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                                    .frame(width: 116, height: 32, alignment: .top)
                            }
                            .padding(8)
                            .lxbGlassCard(cornerRadius: 12)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var sourcesGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Danh sách nguồn")
                .font(.headline)
                .foregroundColor(.white)

            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(appState.allSources) { src in
                    Button {
                        selectedSource = src
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            VStack(spacing: 12) {
                                BrandedSourceIconView(
                                    source: src,
                                    size: 60,
                                    cornerRadius: 14,
                                    fallbackSymbol: iconForSource(src),
                                    fallbackSymbolSize: 25,
                                    accentColor: LxbTheme.accentCyan
                                )
                                Text(src.name)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundColor(.white)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .frame(minHeight: 34)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 18)
                            .padding(.horizontal, 10)

                            if src.isCustom {
                                Text("M3U RIÊNG")
                                    .font(.system(size: 9, weight: .heavy))
                                    .foregroundColor(LxbTheme.accentCyan)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(LxbTheme.accentCyan.opacity(0.18))
                                    .clipShape(Capsule())
                                    .padding(8)
                            }
                        }
                        .lxbGlassCard(cornerRadius: 14)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if src.isCustom {
                            Button {
                                editingCustomSource = src
                            } label: {
                                Label("Sửa nguồn", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                appState.removeCustomSource(id: src.id)
                            } label: {
                                Label("Xóa nguồn", systemImage: "trash")
                            }
                        }
                    }
                }

                // "+ Thêm nguồn" tile at the end of Home grid (100% Android/Tizen/webOS parity)
                Button {
                    showAddCustomSource = true
                } label: {
                    VStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(LxbTheme.accentCyan.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5]))
                                .frame(width: 60, height: 60)
                            Image(systemName: "plus")
                                .font(.system(size: 30, weight: .bold))
                                .foregroundColor(.white)
                        }
                        Text("Thêm nguồn")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .frame(minHeight: 34)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .padding(.horizontal, 10)
                    .lxbGlassCard(cornerRadius: 14)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func iconForSource(_ src: SourceItem) -> String {
        if src.isCustom { return "antenna.radiowaves.left.and.right" }
        if src.isSports { return "sportscourt" }
        if src.isTivi { return "tv.fill" }
        if src.isYoutube { return "music.mic" }
        if src.isFilm4k { return "4k.tv.fill" }
        if src.isMovie { return "film.fill" }
        return "play.rectangle.fill"
    }
}
