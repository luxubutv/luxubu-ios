import SwiftUI
import AVKit
import AVFoundation
import WebKit

struct PlayerScreen: View {
    let request: PlaybackRequest
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @StateObject private var controller = NativePlayerController()
    @State private var currentChannel: ChannelItem
    @State private var episodes: [EpisodeItem]
    @State private var currentEpIndex: Int
    @State private var isFav: Bool = false
    @State private var showDrawer: Bool = false
    @State private var showAudioSubHint: String? = nil

    init(request: PlaybackRequest) {
        self.request = request
        _currentChannel = State(initialValue: request.channel)
        _episodes = State(initialValue: request.episodes)
        _currentEpIndex = State(initialValue: request.currentEpisodeIndex)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topOverlayBar

                ZStack {
                    if let ytEmbed = controller.youtubeFallbackEmbedUrl {
                        YoutubeEmbedWebView(url: ytEmbed)
                    } else {
                        AVPlayerControllerRepresentable(player: controller.player)
                    }

                    if controller.isBuffering {
                        VStack(spacing: 10) {
                            ProgressView()
                                .tint(LxbTheme.accentCyan)
                                .scaleEffect(1.3)
                            Text("Đang kết nối luồng phát...")
                                .font(.caption.weight(.medium))
                                .foregroundColor(.white)
                        }
                        .padding(16)
                        .lxbGlassCard(cornerRadius: 12)
                    }

                    if let err = controller.errorMessage {
                        VStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 32))
                                .foregroundColor(.orange)
                            Text(err)
                                .font(.subheadline)
                                .foregroundColor(.white)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 20)
                            Button("Thử phát lại") {
                                loadCurrentStream()
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .lxbGlassCard(active: true, cornerRadius: 10)
                        }
                        .padding(20)
                        .lxbGlassCard(cornerRadius: 14)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                bottomQuickBar
            }
        }
        .statusBar(hidden: true)
        .onAppear {
            isFav = KeychainStore.shared.isFavorite(channel: currentChannel)
            controller.onEnded = {
                advanceNextIfPossible()
            }
            loadCurrentStream()
        }
        .onDisappear {
            controller.stopAndSave()
        }
        .sheet(isPresented: $showDrawer) {
            PlayerListSheet(
                title: episodes.count > 1 ? "Danh sách tập" : "Danh sách kênh / mục",
                episodes: episodes,
                currentEpIndex: currentEpIndex,
                channels: request.siblingChannels,
                currentChannelId: currentChannel.id,
                onPickEpisode: { idx in
                    currentEpIndex = idx
                    showDrawer = false
                    loadCurrentStream()
                },
                onPickChannel: { ch in
                    currentChannel = ch
                    episodes = []
                    currentEpIndex = 0
                    isFav = KeychainStore.shared.isFavorite(channel: ch)
                    appState.recordWatched(ch, sourceId: request.sourceId)
                    showDrawer = false
                    loadCurrentStream()
                }
            )
        }
    }

    private var displayTitle: String {
        if episodes.indices.contains(currentEpIndex) && episodes.count > 1 {
            return "\(currentChannel.name) · \(episodes[currentEpIndex].name)"
        }
        return currentChannel.name
    }

    private var topOverlayBar: some View {
        HStack(spacing: 10) {
            Button {
                controller.stopAndSave()
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .lxbGlassCard(cornerRadius: 10)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(displayTitle)
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(currentChannel.group)
                    .font(.caption2)
                    .foregroundColor(LxbTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                isFav = appState.toggleFavorite(currentChannel, sourceId: request.sourceId)
            } label: {
                Image(systemName: isFav ? "star.fill" : "star")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(isFav ? .yellow : .white)
                    .frame(width: 36, height: 36)
                    .lxbGlassCard(cornerRadius: 10)
            }

            if episodes.count > 1 || request.siblingChannels.count > 1 {
                Button {
                    showDrawer = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 36, height: 36)
                        .lxbGlassCard(cornerRadius: 10)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.85))
    }

    private var bottomQuickBar: some View {
        HStack(spacing: 10) {
            Button {
                goPrevious()
            } label: {
                Label("Trước", systemImage: "backward.end.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(canGoPrevious ? .white : .white.opacity(0.35))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .lxbGlassCard(cornerRadius: 10)
            }
            .disabled(!canGoPrevious)

            Button {
                controller.seekRelative(seconds: -10)
            } label: {
                Image(systemName: "gobackward.10")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .lxbGlassCard(cornerRadius: 10)
            }

            Button {
                controller.seekRelative(seconds: 10)
            } label: {
                Image(systemName: "goforward.10")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .lxbGlassCard(cornerRadius: 10)
            }

            Button {
                goNext()
            } label: {
                Label("Sau", systemImage: "forward.end.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(canGoNext ? .white : .white.opacity(0.35))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .lxbGlassCard(cornerRadius: 10)
            }
            .disabled(!canGoNext)

            Spacer()

            Button {
                loadCurrentStream()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .lxbGlassCard(cornerRadius: 10)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.85))
    }

    private var canGoPrevious: Bool {
        if episodes.count > 1 { return currentEpIndex > 0 }
        if let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }) {
            return idx > 0
        }
        return false
    }

    private var canGoNext: Bool {
        if episodes.count > 1 { return currentEpIndex + 1 < episodes.count }
        if let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }) {
            return idx + 1 < request.siblingChannels.count
        }
        return false
    }

    private func goPrevious() {
        if episodes.count > 1 && currentEpIndex > 0 {
            currentEpIndex -= 1
            loadCurrentStream()
        } else if let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }), idx > 0 {
            currentChannel = request.siblingChannels[idx - 1]
            isFav = KeychainStore.shared.isFavorite(channel: currentChannel)
            appState.recordWatched(currentChannel, sourceId: request.sourceId)
            loadCurrentStream()
        }
    }

    private func goNext() {
        if episodes.count > 1 && currentEpIndex + 1 < episodes.count {
            currentEpIndex += 1
            loadCurrentStream()
        } else if let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }),
                  idx + 1 < request.siblingChannels.count {
            currentChannel = request.siblingChannels[idx + 1]
            isFav = KeychainStore.shared.isFavorite(channel: currentChannel)
            appState.recordWatched(currentChannel, sourceId: request.sourceId)
            loadCurrentStream()
        }
    }

    private func advanceNextIfPossible() {
        if episodes.count > 1 && currentEpIndex + 1 < episodes.count {
            goNext()
        } else if currentChannel.isSportsSeekable && canGoNext {
            goNext()
        }
    }

    private func loadCurrentStream() {
        let targetUrl = episodes.indices.contains(currentEpIndex) ? episodes[currentEpIndex].url : currentChannel.url
        let epName = episodes.indices.contains(currentEpIndex) ? episodes[currentEpIndex].name : nil
        controller.play(
            rawUrl: targetUrl,
            title: currentChannel.name,
            poster: currentChannel.logo,
            episodeName: epName,
            referer: currentChannel.referer,
            origin: currentChannel.origin,
            userAgent: currentChannel.userAgent
        )
    }
}

@MainActor
final class NativePlayerController: ObservableObject {
    let player = AVPlayer()
    @Published var isBuffering: Bool = true
    @Published var errorMessage: String? = nil
    @Published var youtubeFallbackEmbedUrl: URL? = nil

    var onEnded: (() -> Void)? = nil

    private var statusObs: NSKeyValueObservation?
    private var timeControlObs: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var periodicObserver: Any?

    private var currentRawUrl: String = ""
    private var currentTitle: String = ""
    private var currentPoster: String = ""
    private var currentEpName: String? = nil
    private var hasRestoredResume: Bool = false

    init() {
        player.allowsExternalPlayback = true
        player.usesExternalPlaybackWhileExternalScreenIsActive = true
        player.automaticallyWaitsToMinimizeStalling = true
    }

    func play(
        rawUrl: String,
        title: String,
        poster: String,
        episodeName: String?,
        referer: String,
        origin: String,
        userAgent: String
    ) {
        stopAndSave()
        currentRawUrl = rawUrl
        currentTitle = title
        currentPoster = poster
        currentEpName = episodeName
        hasRestoredResume = false
        errorMessage = nil
        youtubeFallbackEmbedUrl = nil
        isBuffering = true

        Task {
            // Check YouTube video first (Karaoke / Phim AI / YouTube Highlights)
            if let ytId = YoutubeResolver.extractVideoId(from: rawUrl) {
                if let directStream = await YoutubeResolver.shared.resolveStreamUrl(videoId: ytId) {
                    startAVPlayer(url: directStream)
                } else if let embed = URL(string: "https://www.youtube.com/embed/\(ytId)?autoplay=1&playsinline=1") {
                    youtubeFallbackEmbedUrl = embed
                    isBuffering = false
                }
                return
            }

            let isHlsHint = rawUrl.lowercased().contains(".m3u8")
                || rawUrl.contains("/getlink/extra-play")
                || rawUrl.contains("/getlink/vsmov-play")
                || rawUrl.contains("/getlink/sport-play")
                || rawUrl.contains("/hl?id=")

            guard let proxyUrl = LocalProxyServer.shared.buildProxyURL(
                targetUrl: rawUrl,
                referer: referer,
                userAgent: userAgent,
                origin: origin,
                isPlaylistHint: isHlsHint
            ) else {
                isBuffering = false
                errorMessage = "Link phát không hợp lệ."
                return
            }

            startAVPlayer(url: proxyUrl)
        }
    }

    private func startAVPlayer(url: URL) {
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 12

        statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            Task { @MainActor in
                guard let self else { return }
                switch it.status {
                case .readyToPlay:
                    self.isBuffering = false
                    self.errorMessage = nil
                    self.selectVietnameseSubtitleIfAvailable(item: it)
                    if !self.hasRestoredResume {
                        self.hasRestoredResume = true
                        let saved = KeychainStore.shared.loadResumePosition(url: self.currentRawUrl)
                        let dur = it.duration.seconds
                        if saved >= 10 && dur.isFinite && dur > 60 && saved < dur - 20 {
                            let target = CMTime(seconds: saved, preferredTimescale: 600)
                            self.player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                        }
                    }
                case .failed:
                    self.isBuffering = false
                    self.errorMessage = it.error?.localizedDescription ?? "Không phát được luồng này."
                default:
                    break
                }
            }
        }

        timeControlObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            Task { @MainActor in
                guard let self else { return }
                self.isBuffering = (p.timeControlStatus == .waitingToPlayAtSpecifiedRate)
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onEnded?()
            }
        }

        periodicObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 10, preferredTimescale: 1),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self, let item = self.player.currentItem else { return }
                let dur = item.duration.seconds
                let pos = time.seconds
                if pos.isFinite && dur.isFinite && dur > 60 {
                    KeychainStore.shared.saveResume(
                        url: self.currentRawUrl,
                        title: self.currentTitle,
                        poster: self.currentPoster,
                        episodeName: self.currentEpName,
                        position: pos,
                        duration: dur
                    )
                }
            }
        }

        player.replaceCurrentItem(with: item)
        player.play()
    }

    private func selectVietnameseSubtitleIfAvailable(item: AVPlayerItem) {
        Task {
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
            for opt in group.options {
                let name = opt.displayName.lowercased()
                let lang = opt.extendedLanguageTag?.lowercased() ?? ""
                if lang.hasPrefix("vi") || name.contains("việt") || name.contains("vietnamese") || name.contains("phụ đề vn") {
                    await MainActor.run {
                        item.select(opt, in: group)
                    }
                    break
                }
            }
        }
    }

    func seekRelative(seconds: Double) {
        let cur = player.currentTime().seconds
        guard cur.isFinite else { return }
        let target = max(0, cur + seconds)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }

    func stopAndSave() {
        if let item = player.currentItem {
            let pos = player.currentTime().seconds
            let dur = item.duration.seconds
            if !currentRawUrl.isEmpty && pos.isFinite && dur.isFinite && dur > 60 {
                KeychainStore.shared.saveResume(
                    url: currentRawUrl,
                    title: currentTitle,
                    poster: currentPoster,
                    episodeName: currentEpName,
                    position: pos,
                    duration: dur
                )
            }
        }
        statusObs?.invalidate(); statusObs = nil
        timeControlObs?.invalidate(); timeControlObs = nil
        if let obs = endObserver { NotificationCenter.default.removeObserver(obs); endObserver = nil }
        if let pObs = periodicObserver { player.removeTimeObserver(pObs); periodicObserver = nil }
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}

struct AVPlayerControllerRepresentable: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = true
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        vc.updatesNowPlayingInfoCenter = true
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }
}

struct YoutubeEmbedWebView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        web.backgroundColor = .black
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct PlayerListSheet: View {
    let title: String
    let episodes: [EpisodeItem]
    let currentEpIndex: Int
    let channels: [ChannelItem]
    let currentChannelId: String
    let onPickEpisode: (Int) -> Void
    let onPickChannel: (ChannelItem) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ZStack {
                LxbTheme.backgroundGradient
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if episodes.count > 1 {
                            ForEach(Array(episodes.enumerated()), id: \.offset) { idx, ep in
                                Button {
                                    onPickEpisode(idx)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(ep.name)
                                                .font(.subheadline.weight(.bold))
                                                .foregroundColor(.white)
                                            if !ep.server.isEmpty {
                                                Text(ep.server)
                                                    .font(.caption2)
                                                    .foregroundColor(LxbTheme.textSecondary)
                                            }
                                        }
                                        Spacer()
                                        if idx == currentEpIndex {
                                            Image(systemName: "play.fill")
                                                .foregroundColor(LxbTheme.accentCyan)
                                        }
                                    }
                                    .padding(12)
                                    .lxbGlassCard(active: idx == currentEpIndex, cornerRadius: 12)
                                }
                                .buttonStyle(.plain)
                            }
                        } else {
                            ForEach(channels) { ch in
                                Button {
                                    onPickChannel(ch)
                                } label: {
                                    HStack {
                                        Text(ch.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.white)
                                            .lineLimit(2)
                                        Spacer()
                                        if ch.id == currentChannelId {
                                            Image(systemName: "play.fill")
                                                .foregroundColor(LxbTheme.accentCyan)
                                        }
                                    }
                                    .padding(12)
                                    .lxbGlassCard(active: ch.id == currentChannelId, cornerRadius: 12)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(14)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Đóng") { dismiss() }.foregroundColor(LxbTheme.accentCyan)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
