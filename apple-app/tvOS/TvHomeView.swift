import SwiftUI

struct TvHomeView: View {
    @EnvironmentObject var appState: TvAppState
    @State private var showSettings = false
    @State private var selectedSource: SourceItem? = nil
    @State private var quickPlaySession: TvPlaybackRequest? = nil

    private let sourceColumns = [
        GridItem(.adaptive(minimum: 270, maximum: 340), spacing: 30)
    ]

    var body: some View {
        ZStack {
            TvTheme.backgroundGradient

            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    headerBar

                    if let msg = appState.announcementMessage {
                        announcementCard(title: appState.announcementTitle, message: msg)
                    }

                    if let err = appState.errorMessage {
                        errorBanner(err)
                    }

                    if !appState.recents.isEmpty {
                        recentStrip
                    }

                    sourcesGrid
                }
                .padding(.horizontal, 64)
                .padding(.top, 42)
                .padding(.bottom, 70)
            }
        }
        .fullScreenCover(item: $selectedSource) { src in
            TvCatalogView(source: src)
        }
        .sheet(isPresented: $showSettings) {
            TvSettingsView()
        }
        .fullScreenCover(item: $quickPlaySession) { req in
            TvPlayerScreen(request: req)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 24) {
            Image("LuXuBuLogo")
                .resizable()
                .scaledToFit()
                .frame(height: 60)

            Spacer()

            HStack(spacing: 10) {
                Circle()
                    .fill(appState.activeHost == BackendClient.primaryHost ? Color.green : Color.orange)
                    .frame(width: 12, height: 12)
                Text(appState.tierLabel)
                    .font(.headline)
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .tvGlassCard(cornerRadius: 16)

            Button {
                Task { await appState.bootstrap() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.clockwise")
                    Text("Làm mới")
                }
                .font(.headline)
                .foregroundColor(.white)
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
            }
            .buttonStyle(TvFocusCardStyle(cornerRadius: 16))

            Button {
                showSettings = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "gearshape.fill")
                    Text("Cài đặt")
                }
                .font(.headline)
                .foregroundColor(.white)
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
            }
            .buttonStyle(TvFocusCardStyle(cornerRadius: 16))
        }
    }

    private func announcementCard(title: String?, message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let t = title, !t.isEmpty {
                Text(t)
                    .font(.headline)
                    .foregroundColor(TvTheme.accentCyan)
            }
            Text(message)
                .font(.body)
                .foregroundColor(.white.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
        .tvGlassCard(active: false, cornerRadius: 18)
    }

    private func errorBanner(_ err: String) -> some View {
        HStack(spacing: 18) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundColor(.orange)
            Text(err)
                .font(.body)
                .foregroundColor(.white)
            Spacer()
            Button {
                Task { await appState.bootstrap() }
            } label: {
                Text("Thử lại")
                    .font(.headline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
            }
            .buttonStyle(TvFocusCardStyle(active: true, cornerRadius: 14))
        }
        .padding(22)
        .tvGlassCard(cornerRadius: 18)
    }

    private var recentStrip: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Xem gần đây")
                .font(.title3.weight(.bold))
                .foregroundColor(.white)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 24) {
                    ForEach(appState.recents.prefix(12)) { rec in
                        Button {
                            let ch = rec.toChannelItem()
                            let lid = rec.sourceId.lowercased()
                            let isYt = lid == "highlight-test" || lid == "karaoke-test" || lid == "phimai-test" || lid.contains("youtube") || YoutubeResolver.extractVideoId(from: ch.url) != nil
                            let isTv = lid.contains("tivi")
                            let isSp = !isYt && lid.contains("sport")
                            let isMv = !isYt && (lid.contains("movie") || !ch.searchProvider.isEmpty)
                            quickPlaySession = TvPlaybackRequest(
                                channel: ch,
                                sourceId: rec.sourceId,
                                siblingChannels: [ch],
                                episodes: [],
                                currentEpisodeIndex: 0,
                                isTivi: isTv,
                                isSports: isSp,
                                isMovie: isMv,
                                isYoutube: isYt
                            )
                        } label: {
                            VStack(spacing: 12) {
                                TvPosterImage(urlString: rec.logo, contentMode: .fit)
                                    .frame(width: 240, height: 136)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                Text(rec.name)
                                    .font(.callout.weight(.semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                                    .frame(width: 240, height: 54, alignment: .top)
                            }
                            .padding(14)
                        }
                        .buttonStyle(TvFocusCardStyle(cornerRadius: 18))
                    }
                }
                .padding(.vertical, 18)
                .padding(.horizontal, 8)
            }
        }
    }

    private var sourcesGrid: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Danh sách nguồn")
                .font(.title3.weight(.bold))
                .foregroundColor(.white)

            LazyVGrid(columns: sourceColumns, spacing: 30) {
                ForEach(appState.sources) { src in
                    Button {
                        selectedSource = src
                    } label: {
                        VStack(spacing: 18) {
                            ZStack {
                                Circle()
                                    .fill(TvTheme.accentCyan.opacity(0.16))
                                    .frame(width: 86, height: 86)
                                Image(systemName: iconForSource(src))
                                    .font(.system(size: 38, weight: .semibold))
                                    .foregroundColor(TvTheme.accentCyan)
                            }
                            Text(src.name)
                                .font(.headline.weight(.bold))
                                .foregroundColor(.white)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .frame(minHeight: 58)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .padding(.horizontal, 18)
                    }
                    .buttonStyle(TvFocusCardStyle(cornerRadius: 20))
                }
            }
            .padding(.vertical, 14)
        }
    }

    private func iconForSource(_ src: SourceItem) -> String {
        if src.isSports { return "sportscourt" }
        if src.isTivi { return "tv.fill" }
        if src.isYoutube { return "music.mic" }
        if src.isFilm4k { return "4k.tv.fill" }
        if src.isMovie { return "film.fill" }
        return "play.rectangle.fill"
    }
}
