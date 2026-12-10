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

    private let speedOptions: [(label: String, rate: Float)] = [
        ("0.75×", 0.75),
        ("1×", 1.0),
        ("1.25×", 1.25),
        ("1.5×", 1.5),
        ("2×", 2.0)
    ]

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
                    if let ytId = controller.youtubeVideoId {
                        YoutubeEmbedWebView(
                            videoId: ytId,
                            reloadNonce: controller.youtubeReloadNonce,
                            bridge: controller.youtubeBridge,
                            onReady: {
                                controller.handleYoutubeReady()
                            },
                            onEnded: {
                                controller.onEnded?()
                            },
                            onQualities: { levels, current in
                                controller.handleYoutubeQualities(levels: levels, current: current)
                            }
                        )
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
                        .allowsHitTesting(false)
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

    private func qualityMenuTitle(for opt: StreamQualityOption) -> String {
        if opt.id == "auto", let det = controller.detectedResolutionLabel {
            return "Tự động (\(det))"
        }
        return opt.label
    }

    private var speedButtonLabel: String {
        if abs(controller.playbackRate - 1.0) < 0.01 { return "1×" }
        if abs(controller.playbackRate - 0.75) < 0.01 { return "0.75×" }
        if abs(controller.playbackRate - 1.25) < 0.01 { return "1.25×" }
        if abs(controller.playbackRate - 1.5) < 0.01 { return "1.5×" }
        if abs(controller.playbackRate - 2.0) < 0.01 { return "2×" }
        return String(format: "%.2g×", controller.playbackRate)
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
        HStack(spacing: 7) {
            Button {
                goPrevious()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(canGoPrevious ? .white : .white.opacity(0.35))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .lxbGlassCard(cornerRadius: 10)
            }
            .disabled(!canGoPrevious)

            Button {
                controller.seekRelative(seconds: -10)
            } label: {
                Image(systemName: "gobackward.10")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .lxbGlassCard(cornerRadius: 10)
            }

            Button {
                controller.seekRelative(seconds: 10)
            } label: {
                Image(systemName: "goforward.10")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .lxbGlassCard(cornerRadius: 10)
            }

            Button {
                goNext()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(canGoNext ? .white : .white.opacity(0.35))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .lxbGlassCard(cornerRadius: 10)
            }
            .disabled(!canGoNext)

            Spacer(minLength: 4)

            // Quality / Resolution picker (works on ALL players: 7 Cinemas, TV, Sports, Highlight, YouTube)
            Menu {
                ForEach(controller.availableQualities) { opt in
                    Button {
                        controller.selectQuality(opt)
                    } label: {
                        if opt.id == controller.selectedQuality.id {
                            Label(qualityMenuTitle(for: opt), systemImage: "checkmark")
                        } else {
                            Text(qualityMenuTitle(for: opt))
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .bold))
                    Text(controller.qualityButtonLabel)
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                }
                .foregroundColor(controller.selectedQuality.id == "auto" ? .white : LxbTheme.accentCyan)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .lxbGlassCard(active: controller.selectedQuality.id != "auto", cornerRadius: 10)
            }

            // Playback Speed picker
            Menu {
                ForEach(speedOptions, id: \.rate) { item in
                    Button {
                        controller.setPlaybackSpeed(item.rate)
                    } label: {
                        if abs(controller.playbackRate - item.rate) < 0.01 {
                            Label(item.label, systemImage: "checkmark")
                        } else {
                            Text(item.label)
                        }
                    }
                }
            } label: {
                Text(speedButtonLabel)
                    .font(.caption.weight(.bold))
                    .foregroundColor(abs(controller.playbackRate - 1.0) > 0.01 ? LxbTheme.accentCyan : .white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .lxbGlassCard(active: abs(controller.playbackRate - 1.0) > 0.01, cornerRadius: 10)
            }

            Button {
                loadCurrentStream()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .lxbGlassCard(cornerRadius: 10)
            }
        }
        .padding(.horizontal, 10)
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
        } else if (currentChannel.isSportsSeekable || controller.youtubeVideoId != nil) && canGoNext {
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
            userAgent: currentChannel.userAgent,
            manifestType: currentChannel.manifestType,
            clearKeyHex: currentChannel.clearKeyHex
        )
    }
}

@MainActor
final class YoutubeWebBridge {
    weak var webView: WKWebView?

    func seek(delta: Double) {
        webView?.evaluateJavaScript("window.__lxbSeek && window.__lxbSeek(\(delta));", completionHandler: nil)
    }

    func setQuality(_ id: String) {
        let safe = id.replacingOccurrences(of: "'", with: "")
        webView?.evaluateJavaScript("window.__lxbSetQuality && window.__lxbSetQuality('\(safe)');", completionHandler: nil)
    }

    func setRate(_ rate: Float) {
        webView?.evaluateJavaScript("window.__lxbSetRate && window.__lxbSetRate(\(rate));", completionHandler: nil)
    }

    func loadVideo(id: String) {
        let safe = id.replacingOccurrences(of: "'", with: "")
        webView?.evaluateJavaScript("window.__lxbLoadVideo && window.__lxbLoadVideo('\(safe)');", completionHandler: nil)
    }
}

@MainActor
final class NativePlayerController: ObservableObject {
    let player = AVPlayer()
    let youtubeBridge = YoutubeWebBridge()

    @Published var isBuffering: Bool = true
    @Published var errorMessage: String? = nil
    @Published var youtubeVideoId: String? = nil
    @Published var youtubeReloadNonce: Int = 0
    @Published var availableQualities: [StreamQualityOption] = [.auto]
    @Published var selectedQuality: StreamQualityOption = .auto
    @Published var detectedResolutionLabel: String? = nil
    @Published var playbackRate: Float = 1.0

    var onEnded: (() -> Void)? = nil

    var qualityButtonLabel: String {
        if selectedQuality.id == "auto" {
            if let det = detectedResolutionLabel { return "HD \(det)" }
            return "HD Auto"
        }
        return "HD \(selectedQuality.shortLabel)"
    }

    private var statusObs: NSKeyValueObservation?
    private var timeControlObs: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var qualitiesObserver: NSObjectProtocol?
    private var periodicObserver: Any?

    private var currentSessionId: String = ""
    private var currentRawUrl: String = ""
    private var currentTitle: String = ""
    private var currentPoster: String = ""
    private var currentEpName: String? = nil
    private var currentReferer: String = ""
    private var currentOrigin: String = ""
    private var currentUserAgent: String = ""
    private var currentManifestType: String = ""
    private var currentClearKeyHex: String = ""
    private var currentIsDash: Bool = false
    private var currentIsHlsHint: Bool = false
    private var prepareTask: Task<Void, Never>? = nil
    private var hasRestoredResume: Bool = false
    private var pendingQualitySeekSeconds: Double? = nil

    init() {
        player.allowsExternalPlayback = true
        player.usesExternalPlaybackWhileExternalScreenIsActive = true
        player.automaticallyWaitsToMinimizeStalling = true

        qualitiesObserver = NotificationCenter.default.addObserver(
            forName: LocalProxyServer.qualitiesDetectedNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let sid = note.userInfo?["sid"] as? String,
                  let list = note.userInfo?["qualities"] as? [StreamQualityOption] else { return }
            Task { @MainActor in
                guard let self, sid == self.currentSessionId, !list.isEmpty else { return }
                self.availableQualities = list
            }
        }
    }

    deinit {
        if let qObs = qualitiesObserver {
            NotificationCenter.default.removeObserver(qObs)
        }
    }

    func play(
        rawUrl: String,
        title: String,
        poster: String,
        episodeName: String?,
        referer: String,
        origin: String,
        userAgent: String,
        manifestType: String = "",
        clearKeyHex: String = ""
    ) {
        stopAndSave()
        let sid = UUID().uuidString
        currentSessionId = sid
        currentRawUrl = rawUrl
        currentTitle = title
        currentPoster = poster
        currentEpName = episodeName
        currentReferer = referer
        currentOrigin = origin
        currentUserAgent = userAgent
        currentManifestType = manifestType
        currentClearKeyHex = clearKeyHex
        currentIsDash = false
        hasRestoredResume = false
        pendingQualitySeekSeconds = nil
        errorMessage = nil
        availableQualities = [.auto]
        selectedQuality = .auto
        detectedResolutionLabel = nil
        playbackRate = 1.0
        isBuffering = true

        // 1. YouTube playback (Phim AI / Karaoke / YouTube Highlights):
        // Use dedicated HTTPS player wrapper (https://tvluxubu.pages.dev/yt-player.html?v=<id>)
        // so WKWebView always sends a valid Referer header -> eliminates YouTube Error 153 completely!
        if let ytId = YoutubeResolver.extractVideoId(from: rawUrl) {
            availableQualities = YoutubeResolver.qualityOptions(fromYouTubeLevels: [])
            youtubeVideoId = ytId
            youtubeReloadNonce += 1
            return
        }

        youtubeVideoId = nil

        prepareTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let prepared = await LocalProxyServer.shared.preparePlayableURL(
                rawUrl: rawUrl,
                referer: referer,
                userAgent: userAgent,
                origin: origin,
                manifestType: manifestType,
                clearKeyHex: clearKeyHex,
                sessionId: sid,
                qualityIndex: nil
            ) else {
                guard self.currentSessionId == sid else { return }
                self.isBuffering = false
                self.errorMessage = "Link phát không hợp lệ."
                return
            }
            guard !Task.isCancelled, self.currentSessionId == sid else { return }
            self.currentIsDash = prepared.isDash
            self.currentIsHlsHint = prepared.isPlaylistHint
            self.startAVPlayer(url: prepared.url)
        }
    }

    func handleYoutubeReady() {
        isBuffering = false
        if selectedQuality.id != "auto" {
            youtubeBridge.setQuality(selectedQuality.id)
        }
        if abs(playbackRate - 1.0) > 0.01 {
            youtubeBridge.setRate(playbackRate)
        }
    }

    func handleYoutubeQualities(levels: [String], current: String) {
        if !levels.isEmpty {
            availableQualities = YoutubeResolver.qualityOptions(fromYouTubeLevels: levels)
        }
        let lower = current.lowercased()
        if let match = availableQualities.first(where: { $0.id == lower }) {
            detectedResolutionLabel = match.shortLabel
        }
    }

    func selectQuality(_ option: StreamQualityOption) {
        selectedQuality = option

        if youtubeVideoId != nil {
            youtubeBridge.setQuality(option.id == "auto" ? "default" : option.id)
            return
        }

        guard !currentRawUrl.isEmpty else { return }

        // Preserve exact playback position for VOD when switching resolution
        if let item = player.currentItem {
            let cur = player.currentTime().seconds
            let dur = item.duration.seconds
            if cur.isFinite && dur.isFinite && dur > 30 && cur > 1 && cur < dur - 5 {
                pendingQualitySeekSeconds = cur
            } else {
                pendingQualitySeekSeconds = nil
            }
        }

        let qi: Int? = option.variantIndex >= 0 ? option.variantIndex : nil
        let route = currentIsDash ? "/proxy/dash-master.m3u8" : (currentIsHlsHint ? "/proxy/master.m3u8" : nil)
        guard let proxyUrl = LocalProxyServer.shared.buildProxyURL(
            route: route,
            targetUrl: currentRawUrl,
            referer: currentReferer,
            userAgent: currentUserAgent,
            origin: currentOrigin,
            clearKeyHex: currentClearKeyHex,
            isPlaylistHint: currentIsHlsHint,
            sessionId: currentSessionId,
            qualityIndex: qi
        ) else { return }

        isBuffering = true
        cleanupPlayerObserversOnly()
        startAVPlayer(url: proxyUrl)
    }

    func setPlaybackSpeed(_ rate: Float) {
        playbackRate = rate
        if youtubeVideoId != nil {
            youtubeBridge.setRate(rate)
            return
        }
        if player.timeControlStatus == .playing || player.rate > 0 {
            player.rate = rate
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
                    self.updateDetectedResolution(from: it)

                    if let seekPos = self.pendingQualitySeekSeconds {
                        self.pendingQualitySeekSeconds = nil
                        let target = CMTime(seconds: seekPos, preferredTimescale: 600)
                        self.player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                    } else if !self.hasRestoredResume {
                        self.hasRestoredResume = true
                        let saved = KeychainStore.shared.loadResumePosition(url: self.currentRawUrl)
                        let dur = it.duration.seconds
                        if saved >= 10 && dur.isFinite && dur > 60 && saved < dur - 20 {
                            let target = CMTime(seconds: saved, preferredTimescale: 600)
                            self.player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                        }
                    }

                    if abs(self.playbackRate - 1.0) > 0.01 {
                        self.player.rate = self.playbackRate
                    }

                    // Re-check presentationSize once initial video frame decodes
                    Task { @MainActor [weak self, weak it] in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        guard let self, let it, self.player.currentItem === it else { return }
                        self.updateDetectedResolution(from: it)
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
                if p.timeControlStatus == .playing, let it = p.currentItem {
                    self.updateDetectedResolution(from: it)
                }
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
        if abs(playbackRate - 1.0) > 0.01 {
            player.rate = playbackRate
        }
    }

    private func updateDetectedResolution(from item: AVPlayerItem) {
        let size = item.presentationSize
        let minDim = Int(min(size.width, size.height).rounded())
        guard minDim > 0 else { return }
        if minDim >= 2100 { detectedResolutionLabel = "4K" }
        else if minDim >= 1400 { detectedResolutionLabel = "2K" }
        else if minDim >= 1000 { detectedResolutionLabel = "1080p" }
        else if minDim >= 700 { detectedResolutionLabel = "720p" }
        else if minDim >= 450 { detectedResolutionLabel = "480p" }
        else if minDim >= 320 { detectedResolutionLabel = "360p" }
        else { detectedResolutionLabel = "\(minDim)p" }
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
        if youtubeVideoId != nil {
            youtubeBridge.seek(delta: seconds)
            return
        }
        let cur = player.currentTime().seconds
        guard cur.isFinite else { return }
        let target = max(0, cur + seconds)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }

    private func cleanupPlayerObserversOnly() {
        statusObs?.invalidate(); statusObs = nil
        timeControlObs?.invalidate(); timeControlObs = nil
        if let obs = endObserver { NotificationCenter.default.removeObserver(obs); endObserver = nil }
        if let pObs = periodicObserver { player.removeTimeObserver(pObs); periodicObserver = nil }
    }

    func stopAndSave() {
        prepareTask?.cancel()
        prepareTask = nil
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
        cleanupPlayerObserversOnly()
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
    let videoId: String
    let reloadNonce: Int
    let bridge: YoutubeWebBridge
    let onReady: () -> Void
    let onEnded: () -> Void
    let onQualities: ([String], String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let ucc = WKUserContentController()
        ucc.add(context.coordinator, name: "lxbYt")
        cfg.userContentController = ucc

        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.customUserAgent = YoutubeResolver.safariMobileUA
        web.navigationDelegate = context.coordinator

        bridge.webView = web
        context.coordinator.loadedVideoId = videoId
        context.coordinator.loadedNonce = reloadNonce
        if let url = YoutubeResolver.iosPlayerURL(videoId: videoId) {
            web.load(URLRequest(url: url))
        }
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.parent = self
        bridge.webView = uiView
        if context.coordinator.loadedNonce != reloadNonce {
            context.coordinator.loadedNonce = reloadNonce
            context.coordinator.loadedVideoId = videoId
            if let url = YoutubeResolver.iosPlayerURL(videoId: videoId) {
                uiView.load(URLRequest(url: url))
            }
        } else if context.coordinator.loadedVideoId != videoId {
            context.coordinator.loadedVideoId = videoId
            bridge.loadVideo(id: videoId)
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "lxbYt")
        uiView.stopLoading()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: YoutubeEmbedWebView
        var loadedVideoId: String = ""
        var loadedNonce: Int = 0

        init(parent: YoutubeEmbedWebView) {
            self.parent = parent
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "lxbYt", let dict = message.body as? [String: Any] else { return }
            let type = (dict["type"] as? String) ?? ""
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                switch type {
                case "ready", "playing":
                    self.parent.onReady()
                case "ended":
                    self.parent.onEnded()
                case "qualities":
                    let lvls = (dict["levels"] as? [String]) ?? []
                    let cur = (dict["current"] as? String) ?? "auto"
                    self.parent.onQualities(lvls, cur)
                case "qualityChanged":
                    let cur = (dict["current"] as? String) ?? "auto"
                    self.parent.onQualities([], cur)
                case "error":
                    self.parent.onReady()
                default:
                    break
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // Ensure buffering overlay clears cleanly once player page finishes loading
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.parent.onReady()
            }
        }
    }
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
