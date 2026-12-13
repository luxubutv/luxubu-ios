import SwiftUI
import AVKit
import AVFoundation
import UIKit

struct TvPlayerScreen: View {
    let request: TvPlaybackRequest
    @EnvironmentObject var appState: TvAppState
    @Environment(\.dismiss) private var dismiss

    @StateObject private var controller = TvNativePlayerController()
    @State private var currentChannel: ChannelItem
    @State private var episodes: [EpisodeItem]
    @State private var currentEpIndex: Int
    @State private var showNextToast: String? = nil
    @State private var lastAutoAdvanceAt: Date = .distantPast
    @State private var channelSwitchTask: Task<Void, Never>? = nil

    init(request: TvPlaybackRequest) {
        self.request = request
        _currentChannel = State(initialValue: request.channel)
        _episodes = State(initialValue: request.episodes)
        _currentEpIndex = State(initialValue: request.currentEpisodeIndex)
    }

    private var isLiveStream: Bool {
        if request.isTivi { return true }
        if request.isSports && !currentChannel.isSportsSeekable { return true }
        return false
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TvAVPlayerRepresentable(
                player: controller.player,
                isLiveStream: isLiveStream,
                availableQualities: controller.availableQualities,
                selectedQuality: controller.selectedQuality,
                detectedResolutionLabel: controller.detectedResolutionLabel,
                playbackRate: controller.playbackRate,
                canGoPrevious: canGoPrevious,
                canGoNext: canGoNext,
                onSelectQuality: { opt in
                    let msg = controller.selectQuality(opt)
                    flashToast(msg ?? "Độ phân giải: \(opt.label)")
                },
                onSelectSpeed: { rate in
                    controller.setPlaybackSpeed(rate)
                    flashToast("Tốc độ phát: \(String(format: "%.2g×", rate))")
                },
                onPrevious: { goPrevious() },
                onNext: { goNext() }
            )
            .ignoresSafeArea()

            if controller.isBuffering && controller.errorMessage == nil {
                VStack(spacing: 16) {
                    ProgressView()
                        .scaleEffect(1.5)
                    Text("Đang kết nối: \(displayTitle)")
                        .font(.callout.weight(.semibold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 26)
                .tvGlassCard(cornerRadius: 20)
                .allowsHitTesting(false)
            }

            if let toast = showNextToast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.headline)
                        .foregroundColor(.white)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 14)
                        .tvGlassCard(active: true, cornerRadius: 16)
                        .padding(.bottom, 64)
                }
                .allowsHitTesting(false)
            }

            if let err = controller.errorMessage {
                ZStack {
                    Color.black.opacity(0.75).ignoresSafeArea()
                    VStack(spacing: 24) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 56))
                            .foregroundColor(.orange)
                        Text(displayTitle)
                            .font(.title3.weight(.bold))
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                        Text(err)
                            .font(.body)
                            .foregroundColor(TvTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 760)
                        HStack(spacing: 20) {
                            Button {
                                loadCurrentStream()
                            } label: {
                                Text("Thử phát lại")
                                    .font(.headline)
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 30)
                                    .padding(.vertical, 14)
                            }
                            .buttonStyle(TvFocusCardStyle(active: true, cornerRadius: 16))

                            if canGoNext {
                                Button {
                                    goNext()
                                } label: {
                                    Text("Tập / Kênh tiếp")
                                        .font(.headline)
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 30)
                                        .padding(.vertical, 14)
                                }
                                .buttonStyle(TvFocusCardStyle(cornerRadius: 16))
                            }

                            Button {
                                controller.stopAndSave()
                                dismiss()
                            } label: {
                                Text("Quay lại")
                                    .font(.headline)
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 30)
                                    .padding(.vertical, 14)
                            }
                            .buttonStyle(TvFocusCardStyle(cornerRadius: 16))
                        }
                    }
                    .padding(44)
                    .tvGlassCard(cornerRadius: 24)
                }
            }
        }
        .onAppear {
            controller.onEnded = {
                advanceNextIfPossible()
            }
            loadCurrentStream()
        }
        .onDisappear {
            channelSwitchTask?.cancel()
            controller.stopAndSave()
        }
        .onExitCommand {
            channelSwitchTask?.cancel()
            controller.stopAndSave()
            dismiss()
        }
    }

    private var displayTitle: String {
        if episodes.indices.contains(currentEpIndex) && episodes.count > 1 {
            return "\(currentChannel.name) · \(episodes[currentEpIndex].name)"
        }
        return currentChannel.name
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
            flashToast("Đang chuyển sang \(episodes[currentEpIndex].name)...")
            loadCurrentStream()
        } else if let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }), idx > 0 {
            switchToChannel(request.siblingChannels[idx - 1])
        }
    }

    private func goNext() {
        if episodes.count > 1 && currentEpIndex + 1 < episodes.count {
            currentEpIndex += 1
            flashToast("Đang chuyển sang \(episodes[currentEpIndex].name)...")
            loadCurrentStream()
        } else if let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }),
                  idx + 1 < request.siblingChannels.count {
            switchToChannel(request.siblingChannels[idx + 1])
        }
    }

    private func switchToChannel(_ ch: ChannelItem) {
        channelSwitchTask?.cancel()
        currentChannel = ch
        episodes = []
        currentEpIndex = 0
        appState.recordWatched(ch, sourceId: request.sourceId)
        flashToast("Đang chuyển sang: \(ch.name)")

        if !ch.searchProvider.isEmpty && !ch.searchSlug.isEmpty {
            controller.isBuffering = true
            controller.errorMessage = nil
            channelSwitchTask = Task {
                do {
                    let detail = try await BackendClient.shared.prepareSearchedMovie(ch)
                    guard !Task.isCancelled else { return }
                    episodes = detail.episodes
                    currentEpIndex = 0
                    loadCurrentStream()
                } catch {
                    guard !Task.isCancelled else { return }
                    controller.isBuffering = false
                    controller.errorMessage = "Không tải được tập phim cho \(ch.name)."
                }
            }
            return
        }

        if YoutubeResolver.extractVideoId(from: ch.url) == nil,
           let epUrl = ch.episodesUrl, !epUrl.isEmpty, !epUrl.contains("highlight-youtube.html") {
            controller.isBuffering = true
            controller.errorMessage = nil
            channelSwitchTask = Task {
                if let detail = try? await BackendClient.shared.fetchEpisodes(episodesUrl: epUrl), !detail.episodes.isEmpty {
                    guard !Task.isCancelled else { return }
                    episodes = detail.episodes
                    currentEpIndex = 0
                }
                guard !Task.isCancelled else { return }
                loadCurrentStream()
            }
            return
        }

        loadCurrentStream()
    }

    /// Auto-next upon video completion across All 7 Cinemas, Sports (Highlights & Full Matches), and YouTube!
    private func advanceNextIfPossible() {
        let now = Date()
        guard now.timeIntervalSince(lastAutoAdvanceAt) >= 1.5 else { return }
        lastAutoAdvanceAt = now

        if episodes.count > 1 && currentEpIndex + 1 < episodes.count {
            goNext()
            return
        }

        let isAutoNextCategory = currentChannel.isSportsSeekable
            || request.isYoutube
            || YoutubeResolver.extractVideoId(from: currentChannel.url) != nil
            || request.isMovie

        if isAutoNextCategory && canGoNext {
            goNext()
        }
    }

    private func flashToast(_ text: String) {
        showNextToast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            if showNextToast == text { showNextToast = nil }
        }
    }

    private func loadCurrentStream() {
        let targetUrl = episodes.indices.contains(currentEpIndex) ? episodes[currentEpIndex].url : currentChannel.url
        let epName = episodes.indices.contains(currentEpIndex) ? episodes[currentEpIndex].name : nil

        if targetUrl.isEmpty && !currentChannel.searchProvider.isEmpty && !currentChannel.searchSlug.isEmpty {
            switchToChannel(currentChannel)
            return
        }

        controller.play(
            rawUrl: targetUrl,
            title: displayTitle,
            subtitle: currentChannel.group,
            poster: currentChannel.logo,
            episodeName: epName,
            referer: currentChannel.referer,
            origin: currentChannel.origin,
            userAgent: currentChannel.userAgent,
            manifestType: currentChannel.manifestType,
            clearKeyHex: currentChannel.clearKeyHex,
            preferNoAutoSubtitles: request.isYoutube || YoutubeResolver.extractVideoId(from: targetUrl) != nil
        )
    }
}

@MainActor
final class TvNativePlayerController: ObservableObject {
    let player = AVPlayer()
    @Published var isBuffering: Bool = true
    @Published var errorMessage: String? = nil
    @Published var availableQualities: [StreamQualityOption] = [.auto]
    @Published var selectedQuality: StreamQualityOption = .auto
    @Published var detectedResolutionLabel: String? = nil
    @Published var playbackRate: Float = 1.0

    var onEnded: (() -> Void)? = nil

    private var statusObs: NSKeyValueObservation?
    private var timeControlObs: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var qualitiesObserver: NSObjectProtocol?
    private var periodicObserver: Any?

    private var currentSessionId: String = ""
    private var currentRawUrl: String = ""
    private var currentResolvedUrl: String = ""
    private var currentTitle: String = ""
    private var currentSubtitle: String = ""
    private var currentPoster: String = ""
    private var currentEpName: String? = nil
    private var currentReferer: String = ""
    private var currentOrigin: String = ""
    private var currentUserAgent: String = ""
    private var currentManifestType: String = ""
    private var currentClearKeyHex: String = ""
    private var currentIsDash: Bool = false
    private var currentIsHlsHint: Bool = false
    private var currentPreferNoAutoSub: Bool = false
    private var currentYoutubeAdaptiveKey: String? = nil
    private var fallbackYoutubeProgressive: (url: URL, userAgent: String)? = nil
    private var qualitySwitchNonce: Int = 0
    private var prepareTask: Task<Void, Never>? = nil
    private var hasRestoredResume: Bool = false
    private var pendingQualitySeekSeconds: Double? = nil

    init() {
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
        subtitle: String,
        poster: String,
        episodeName: String?,
        referer: String,
        origin: String,
        userAgent: String,
        manifestType: String = "",
        clearKeyHex: String = "",
        preferNoAutoSubtitles: Bool = false
    ) {
        stopAndSave()
        let sid = UUID().uuidString
        currentSessionId = sid
        currentRawUrl = rawUrl
        currentResolvedUrl = rawUrl
        currentTitle = title
        currentSubtitle = subtitle
        currentPoster = poster
        currentEpName = episodeName
        currentReferer = referer
        currentOrigin = origin
        currentUserAgent = userAgent
        currentManifestType = manifestType
        currentClearKeyHex = clearKeyHex
        currentIsDash = false
        currentIsHlsHint = false
        currentPreferNoAutoSub = preferNoAutoSubtitles
        currentYoutubeAdaptiveKey = nil
        fallbackYoutubeProgressive = nil
        hasRestoredResume = false
        pendingQualitySeekSeconds = nil
        errorMessage = nil
        availableQualities = [.auto]
        selectedQuality = .auto
        detectedResolutionLabel = nil
        playbackRate = 1.0
        isBuffering = true

        prepareTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Resolve YouTube stream for Apple TV native AVPlayer:
            // Layer 1: IOS native HLS -> Layer 2: IOS HD adaptive fMP4 (HLS v7 BYTERANGE) -> Layer 3: ANDROID_VR progressive /proxy/video.mp4
            if let ytId = YoutubeResolver.extractVideoId(from: rawUrl) {
                if let resolved = await YoutubeResolver.shared.resolveForTv(videoId: ytId) {
                    guard !Task.isCancelled, self.currentSessionId == sid else { return }
                    if let progUrl = resolved.progressiveUrl {
                        self.fallbackYoutubeProgressive = (url: progUrl, userAgent: resolved.progressiveUserAgent)
                    }
                    if let hlsUrl = resolved.hlsUrl {
                        self.currentResolvedUrl = hlsUrl.absoluteString
                        self.currentUserAgent = resolved.hlsUserAgent
                        self.currentIsHlsHint = true
                        if let proxied = LocalProxyServer.shared.buildProxyURL(
                            route: "/proxy/master.m3u8",
                            targetUrl: hlsUrl.absoluteString,
                            userAgent: resolved.hlsUserAgent,
                            isPlaylistHint: true,
                            sessionId: sid,
                            qualityIndex: nil
                        ) {
                            self.startAVPlayer(url: proxied)
                            return
                        }
                    }
                    if let bundle = resolved.adaptive {
                        let bKey = LocalProxyServer.shared.registerYoutubeAdaptive(bundle)
                        self.currentYoutubeAdaptiveKey = bKey
                        self.currentUserAgent = bundle.userAgent
                        self.currentIsHlsHint = true
                        if let proxied = LocalProxyServer.shared.buildYoutubeAdaptiveURL(
                            bundleKey: bKey,
                            sessionId: sid,
                            qualityIndex: nil
                        ) {
                            self.startAVPlayer(url: proxied)
                            return
                        }
                    }
                    if let progUrl = resolved.progressiveUrl {
                        self.fallbackYoutubeProgressive = nil
                        self.currentResolvedUrl = progUrl.absoluteString
                        self.currentUserAgent = resolved.progressiveUserAgent
                        self.currentIsHlsHint = false
                        if let proxied = LocalProxyServer.shared.buildProxyURL(
                            route: "/proxy/video.mp4",
                            targetUrl: progUrl.absoluteString,
                            userAgent: resolved.progressiveUserAgent
                        ) {
                            self.startAVPlayer(url: proxied)
                        } else {
                            self.startAVPlayer(url: progUrl)
                        }
                        return
                    }
                }
                guard self.currentSessionId == sid else { return }
                self.isBuffering = false
                self.errorMessage = "YouTube tạm giới hạn phát trực tiếp cho video này trên Apple TV. Hãy chọn video khác hoặc dùng AirPlay từ iPhone/iPad."
                return
            }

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
            self.currentResolvedUrl = prepared.resolvedTargetUrl
            self.currentIsDash = prepared.isDash
            self.currentIsHlsHint = prepared.isPlaylistHint
            self.startAVPlayer(url: prepared.url)
        }
    }

    @discardableResult
    func selectQuality(_ option: StreamQualityOption) -> String? {
        if availableQualities.count <= 1 {
            selectedQuality = option
            return "Nguồn này chỉ có 1 chất lượng gốc (\(detectedResolutionLabel ?? "HD"))"
        }
        if option.id == selectedQuality.id {
            return "Đang phát ở \(option.label)"
        }

        selectedQuality = option
        if option.id != "auto" {
            detectedResolutionLabel = option.shortLabel
        } else {
            detectedResolutionLabel = nil
        }

        let streamUrl = currentResolvedUrl.isEmpty ? currentRawUrl : currentResolvedUrl
        guard !streamUrl.isEmpty else { return nil }

        if let item = player.currentItem {
            let cur = player.currentTime().seconds
            let dur = item.duration.seconds
            if cur.isFinite && dur.isFinite && dur > 20 && cur > 0.5 && cur < dur - 3 {
                pendingQualitySeekSeconds = cur
            } else {
                pendingQualitySeekSeconds = nil
            }
        }

        qualitySwitchNonce += 1
        let qi: Int? = option.variantIndex >= 0 ? option.variantIndex : nil
        let qh: Int? = option.minDimension > 0 ? option.minDimension : nil
        let proxyUrl: URL?
        if let ytKey = currentYoutubeAdaptiveKey {
            proxyUrl = LocalProxyServer.shared.buildYoutubeAdaptiveURL(
                bundleKey: ytKey,
                sessionId: currentSessionId,
                qualityIndex: qi,
                targetHeight: qh,
                nonce: qualitySwitchNonce
            )
        } else {
            let route = currentIsDash ? "/proxy/dash-master.m3u8" : "/proxy/master.m3u8"
            proxyUrl = LocalProxyServer.shared.buildProxyURL(
                route: route,
                targetUrl: streamUrl,
                referer: currentReferer,
                userAgent: currentUserAgent,
                origin: currentOrigin,
                clearKeyHex: currentClearKeyHex,
                isPlaylistHint: true,
                sessionId: currentSessionId,
                qualityIndex: qi,
                targetHeight: qh,
                nonce: qualitySwitchNonce
            )
        }
        guard let proxyUrl else { return nil }

        isBuffering = true
        cleanupPlayerObserversOnly()
        startAVPlayer(url: proxyUrl)
        return "Đang chuyển sang \(option.label)..."
    }

    func setPlaybackSpeed(_ rate: Float) {
        playbackRate = rate
        if player.timeControlStatus == .playing || player.rate > 0 {
            player.rate = rate
        }
    }

    private func startAVPlayer(url: URL) {
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 14
        item.preferredPeakBitRate = 0
        item.preferredMaximumResolution = .zero
        item.externalMetadata = buildMetadata(title: currentTitle, subtitle: currentSubtitle)

        statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            Task { @MainActor in
                guard let self else { return }
                switch it.status {
                case .readyToPlay:
                    self.isBuffering = false
                    self.errorMessage = nil
                    self.configureSubtitles(item: it)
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

                    Task { @MainActor [weak self, weak it] in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        guard let self, let it, self.player.currentItem === it else { return }
                        self.updateDetectedResolution(from: it)
                    }
                case .failed:
                    // Automatic seamless fallback to verified progressive MP4 if HLS/adaptive YouTube track fails
                    if let fb = self.fallbackYoutubeProgressive {
                        self.fallbackYoutubeProgressive = nil
                        self.currentYoutubeAdaptiveKey = nil
                        self.currentResolvedUrl = fb.url.absoluteString
                        self.currentUserAgent = fb.userAgent
                        self.currentIsHlsHint = false
                        self.availableQualities = [.auto]
                        self.selectedQuality = .auto
                        self.cleanupPlayerObserversOnly()
                        if let proxied = LocalProxyServer.shared.buildProxyURL(
                            route: "/proxy/video.mp4",
                            targetUrl: fb.url.absoluteString,
                            userAgent: fb.userAgent
                        ) {
                            self.startAVPlayer(url: proxied)
                        } else {
                            self.startAVPlayer(url: fb.url)
                        }
                        return
                    }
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

    private func buildMetadata(title: String, subtitle: String) -> [AVMetadataItem] {
        var list: [AVMetadataItem] = []
        let titleItem = AVMutableMetadataItem()
        titleItem.identifier = .commonIdentifierTitle
        titleItem.value = title as NSString
        titleItem.extendedLanguageTag = "und"
        list.append(titleItem)

        if !subtitle.isEmpty {
            let descItem = AVMutableMetadataItem()
            descItem.identifier = .commonIdentifierDescription
            descItem.value = "LuXuBu TV · \(subtitle) — Nhấn xuống trên Siri Remote để chọn Độ phân giải, Phụ đề VN, Âm thanh, Tốc độ & Tập tiếp." as NSString
            descItem.extendedLanguageTag = "und"
            list.append(descItem)
        }
        return list
    }

    private func configureSubtitles(item: AVPlayerItem) {
        let disableAuto = currentPreferNoAutoSub
        Task {
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
            if disableAuto {
                await MainActor.run { item.select(nil, in: group) }
                return
            }
            for opt in group.options {
                let name = opt.displayName.lowercased()
                let lang = opt.extendedLanguageTag?.lowercased() ?? ""
                if lang.hasPrefix("vi") || name.contains("việt") || name.contains("vietnamese") || name.contains("phụ đề vn") || name == "vi" || name == "vie" {
                    await MainActor.run {
                        item.select(opt, in: group)
                    }
                    break
                }
            }
        }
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

struct TvAVPlayerRepresentable: UIViewControllerRepresentable {
    let player: AVPlayer
    let isLiveStream: Bool
    let availableQualities: [StreamQualityOption]
    let selectedQuality: StreamQualityOption
    let detectedResolutionLabel: String?
    let playbackRate: Float
    let canGoPrevious: Bool
    let canGoNext: Bool
    let onSelectQuality: (StreamQualityOption) -> Void
    let onSelectSpeed: (Float) -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = true
        vc.requiresLinearPlayback = isLiveStream
        applyCustomMenus(to: vc, coordinator: context.coordinator)
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
        if uiViewController.requiresLinearPlayback != isLiveStream {
            uiViewController.requiresLinearPlayback = isLiveStream
        }
        applyCustomMenus(to: uiViewController, coordinator: context.coordinator)
    }

    private func applyCustomMenus(to vc: AVPlayerViewController, coordinator: Coordinator) {
        let sig = availableQualities.map(\.id).joined(separator: ",")
            + "|" + selectedQuality.id
            + "|" + (detectedResolutionLabel ?? "")
            + "|" + String(format: "%.2f", playbackRate)
            + "|\(canGoPrevious)|\(canGoNext)"
        guard coordinator.lastMenuSignature != sig else { return }
        coordinator.lastMenuSignature = sig

        let activeQualityLabel: String = {
            if selectedQuality.id == "auto" {
                if let det = detectedResolutionLabel { return "HD \(det)" }
                return "Độ phân giải"
            }
            return "HD \(selectedQuality.shortLabel)"
        }()

        let qualityActions: [UIAction] = availableQualities.map { opt in
            let title: String
            if opt.id == "auto", let det = detectedResolutionLabel {
                title = "Tự động (\(det))"
            } else {
                title = opt.label
            }
            return UIAction(
                title: title,
                state: opt.id == selectedQuality.id ? .on : .off
            ) { _ in
                onSelectQuality(opt)
            }
        }
        let qualityMenu = UIMenu(
            title: activeQualityLabel,
            image: UIImage(systemName: "slider.horizontal.3"),
            children: qualityActions
        )

        let speeds: [(String, Float)] = [
            ("0.5×", 0.5),
            ("0.75×", 0.75),
            ("1× (Chuẩn)", 1.0),
            ("1.25×", 1.25),
            ("1.5×", 1.5),
            ("2×", 2.0)
        ]
        let speedActions: [UIAction] = speeds.map { (label, rate) in
            UIAction(
                title: label,
                state: abs(playbackRate - rate) < 0.01 ? .on : .off
            ) { _ in
                onSelectSpeed(rate)
            }
        }
        let speedMenu = UIMenu(
            title: "Tốc độ phát",
            image: UIImage(systemName: "speedometer"),
            children: speedActions
        )

        var items: [UIMenuElement] = [qualityMenu, speedMenu]
        if canGoPrevious || canGoNext {
            var navActions: [UIAction] = []
            if canGoPrevious {
                navActions.append(UIAction(title: "Tập / Kênh trước", image: UIImage(systemName: "backward.end.fill")) { _ in
                    onPrevious()
                })
            }
            if canGoNext {
                navActions.append(UIAction(title: "Tập / Kênh tiếp theo", image: UIImage(systemName: "forward.end.fill")) { _ in
                    onNext()
                })
            }
            items.append(UIMenu(
                title: "Chuyển tập / kênh",
                image: UIImage(systemName: "list.bullet"),
                children: navActions
            ))
        }

        vc.transportBarCustomMenuItems = items
    }

    final class Coordinator {
        var lastMenuSignature: String = ""
    }
}
