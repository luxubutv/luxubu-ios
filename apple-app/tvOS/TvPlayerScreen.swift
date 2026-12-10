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

    init(request: TvPlaybackRequest) {
        self.request = request
        _currentChannel = State(initialValue: request.channel)
        _episodes = State(initialValue: request.episodes)
        _currentEpIndex = State(initialValue: request.currentEpisodeIndex)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TvAVPlayerRepresentable(
                player: controller.player,
                availableQualities: controller.availableQualities,
                selectedQuality: controller.selectedQuality,
                detectedResolutionLabel: controller.detectedResolutionLabel,
                playbackRate: controller.playbackRate,
                onSelectQuality: { opt in
                    controller.selectQuality(opt)
                    flashToast("Độ phân giải: \(opt.label)")
                },
                onSelectSpeed: { rate in
                    controller.setPlaybackSpeed(rate)
                    flashToast("Tốc độ phát: \(String(format: "%.2g×", rate))")
                }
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
            controller.stopAndSave()
        }
        .onExitCommand {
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

    private var canGoNext: Bool {
        if episodes.count > 1 { return currentEpIndex + 1 < episodes.count }
        if let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }) {
            return idx + 1 < request.siblingChannels.count
        }
        return false
    }

    private func goNext() {
        if episodes.count > 1 && currentEpIndex + 1 < episodes.count {
            currentEpIndex += 1
            flashToast("Đang chuyển sang \(episodes[currentEpIndex].name)...")
            loadCurrentStream()
        } else if let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }),
                  idx + 1 < request.siblingChannels.count {
            currentChannel = request.siblingChannels[idx + 1]
            appState.recordWatched(currentChannel, sourceId: request.sourceId)
            flashToast("Đang chuyển sang: \(currentChannel.name)")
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

    private func flashToast(_ text: String) {
        showNextToast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            if showNextToast == text { showNextToast = nil }
        }
    }

    private func loadCurrentStream() {
        let targetUrl = episodes.indices.contains(currentEpIndex) ? episodes[currentEpIndex].url : currentChannel.url
        let epName = episodes.indices.contains(currentEpIndex) ? episodes[currentEpIndex].name : nil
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
            clearKeyHex: currentChannel.clearKeyHex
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
        clearKeyHex: String = ""
    ) {
        stopAndSave()
        let sid = UUID().uuidString
        currentSessionId = sid
        currentRawUrl = rawUrl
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
            // Resolve YouTube direct stream for Apple TV native AVPlayer (tvOS has no WKWebView)
            if let ytId = YoutubeResolver.extractVideoId(from: rawUrl) {
                if let directStream = await YoutubeResolver.shared.resolveStreamUrl(videoId: ytId) {
                    guard !Task.isCancelled, self.currentSessionId == sid else { return }
                    let isHls = directStream.absoluteString.lowercased().contains(".m3u8")
                    if isHls, let proxied = LocalProxyServer.shared.buildProxyURL(
                        route: "/proxy/master.m3u8",
                        targetUrl: directStream.absoluteString,
                        isPlaylistHint: true,
                        sessionId: sid,
                        qualityIndex: nil
                    ) {
                        self.currentRawUrl = directStream.absoluteString
                        self.currentIsHlsHint = true
                        self.startAVPlayer(url: proxied)
                    } else {
                        self.startAVPlayer(url: directStream)
                    }
                } else {
                    guard self.currentSessionId == sid else { return }
                    self.isBuffering = false
                    self.errorMessage = "YouTube đang giới hạn phát trực tiếp không qua trình duyệt cho video này trên Apple TV. Vui lòng xem mục này trên iPhone/iPad (có thể AirPlay lên Apple TV) hoặc chọn nguồn khác."
                }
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
            self.currentIsDash = prepared.isDash
            self.currentIsHlsHint = prepared.isPlaylistHint
            self.startAVPlayer(url: prepared.url)
        }
    }

    func selectQuality(_ option: StreamQualityOption) {
        selectedQuality = option
        guard !currentRawUrl.isEmpty else { return }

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
        if player.timeControlStatus == .playing || player.rate > 0 {
            player.rate = rate
        }
    }

    private func startAVPlayer(url: URL) {
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 14
        item.externalMetadata = buildMetadata(title: currentTitle, subtitle: currentSubtitle)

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
            descItem.value = "LuXuBu TV · \(subtitle) — Nhấn xuống trên Siri Remote để chọn Độ phân giải, Tốc độ, Âm thanh & Phụ đề VN." as NSString
            descItem.extendedLanguageTag = "und"
            list.append(descItem)
        }
        return list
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
    let availableQualities: [StreamQualityOption]
    let selectedQuality: StreamQualityOption
    let detectedResolutionLabel: String?
    let playbackRate: Float
    let onSelectQuality: (StreamQualityOption) -> Void
    let onSelectSpeed: (Float) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = true
        applyCustomMenus(to: vc, coordinator: context.coordinator)
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
        applyCustomMenus(to: uiViewController, coordinator: context.coordinator)
    }

    private func applyCustomMenus(to vc: AVPlayerViewController, coordinator: Coordinator) {
        let sig = availableQualities.map(\.id).joined(separator: ",")
            + "|" + selectedQuality.id
            + "|" + (detectedResolutionLabel ?? "")
            + "|" + String(format: "%.2f", playbackRate)
        guard coordinator.lastMenuSignature != sig else { return }
        coordinator.lastMenuSignature = sig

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
            title: "Độ phân giải",
            image: UIImage(systemName: "slider.horizontal.3"),
            children: qualityActions
        )

        let speeds: [(String, Float)] = [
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

        vc.transportBarCustomMenuItems = [qualityMenu, speedMenu]
    }

    final class Coordinator {
        var lastMenuSignature: String = ""
    }
}
