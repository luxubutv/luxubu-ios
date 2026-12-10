import SwiftUI
import AVKit
import AVFoundation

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

            TvAVPlayerRepresentable(player: controller.player)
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
            userAgent: currentChannel.userAgent
        )
    }
}

@MainActor
final class TvNativePlayerController: ObservableObject {
    let player = AVPlayer()
    @Published var isBuffering: Bool = true
    @Published var errorMessage: String? = nil

    var onEnded: (() -> Void)? = nil

    private var statusObs: NSKeyValueObservation?
    private var timeControlObs: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var periodicObserver: Any?

    private var currentRawUrl: String = ""
    private var currentTitle: String = ""
    private var currentSubtitle: String = ""
    private var currentPoster: String = ""
    private var currentEpName: String? = nil
    private var hasRestoredResume: Bool = false

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
    }

    func play(
        rawUrl: String,
        title: String,
        subtitle: String,
        poster: String,
        episodeName: String?,
        referer: String,
        origin: String,
        userAgent: String
    ) {
        stopAndSave()
        currentRawUrl = rawUrl
        currentTitle = title
        currentSubtitle = subtitle
        currentPoster = poster
        currentEpName = episodeName
        hasRestoredResume = false
        errorMessage = nil
        isBuffering = true

        Task {
            // Resolve YouTube direct stream for Apple TV native AVPlayer (tvOS has no WKWebView)
            if let ytId = YoutubeResolver.extractVideoId(from: rawUrl) {
                if let directStream = await YoutubeResolver.shared.resolveStreamUrl(videoId: ytId) {
                    startAVPlayer(url: directStream)
                } else {
                    isBuffering = false
                    errorMessage = "Không lấy được luồng phát trực tiếp từ YouTube cho video này trên Apple TV. Vui lòng thử lại hoặc chọn mục khác."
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
            descItem.value = "LuXuBu TV · \(subtitle) — Vuốt xuống trên Siri Remote để chọn Âm thanh & Phụ đề VN." as NSString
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

struct TvAVPlayerRepresentable: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = true
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }
}
