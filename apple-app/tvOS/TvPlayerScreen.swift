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
    @State private var currentSourceId: String
    @State private var currentMovieKey: String
    @State private var episodes: [EpisodeItem]
    @State private var currentEpIndex: Int
    @State private var showEpisodePicker: Bool = false
    @State private var showDrawer: Bool = false
    @State private var showCinema1To6Fallback: Bool = false
    @State private var showAudioSubModal: Bool = false
    @State private var audioSubTab: AudioSubModalTab = .tracks
    @ObservedObject private var subStyleStore = SubtitleStyleStore.shared
    @State private var showNextToast: String? = nil
    @State private var suppressNativeControls: Bool = false
    @State private var lastAutoAdvanceAt: Date = .distantPast
    @State private var channelSwitchTask: Task<Void, Never>? = nil

    init(request: TvPlaybackRequest) {
        self.request = request
        _currentChannel = State(initialValue: request.channel)
        _currentSourceId = State(initialValue: request.sourceId)
        _currentMovieKey = State(initialValue: request.movieKey)
        _episodes = State(initialValue: request.episodes)
        _currentEpIndex = State(initialValue: request.currentEpisodeIndex)
    }

    private var isLiveStream: Bool {
        if request.isTivi { return true }
        if request.isSports && !currentChannel.isSportsSeekable { return true }
        return false
    }

    private var sanitizedSubtitle: String {
        SubtitleSanitizer.sanitizeCastSubtitle(currentChannel.group)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TvAVPlayerRepresentable(
                player: controller.player,
                isLiveStream: isLiveStream,
                isModalOpen: showAudioSubModal || showEpisodePicker || showDrawer || showCinema1To6Fallback || controller.errorMessage != nil,
                suppressNativeControls: suppressNativeControls,
                availableQualities: controller.availableQualities,
                selectedQuality: controller.selectedQuality,
                detectedResolutionLabel: controller.detectedResolutionLabel,
                availableSubtitles: controller.availableSubtitles,
                selectedSubtitleId: controller.selectedSubtitleId,
                availableAudios: controller.availableAudios,
                selectedAudioId: controller.selectedAudioId,
                playbackRate: controller.playbackRate,
                canGoPrevious: canGoPrevious,
                canGoNext: canGoNext,
                listMenuTitle: episodes.count >= 2 ? "Chọn tập" : (request.isMovie ? "Danh sách phim" : "Danh sách kênh"),
                suggestCinema1To6Fallback: controller.suggestCinema1To6Fallback && !isLiveStream,
                onSelectQuality: { opt in
                    let msg = controller.selectQuality(opt)
                    flashToast(msg ?? "Độ phân giải: \(opt.label)")
                },
                onSelectSubtitle: { subId in
                    if let msg = controller.selectSubtitle(id: subId) {
                        flashToast(msg)
                    }
                },
                onSelectAudio: { audioId in
                    if let msg = controller.selectAudio(id: audioId) {
                        flashToast(msg)
                    }
                },
                onSelectSpeed: { rate in
                    controller.setPlaybackSpeed(rate)
                    flashToast("Tốc độ phát: \(String(format: "%.2g×", rate))")
                },
                onOpenAudioSub: {
                    audioSubTab = .tracks
                    showAudioSubModal = true
                },
                onOpenList: {
                    if episodes.count >= 2 {
                        showEpisodePicker = true
                    } else {
                        showDrawer = true
                    }
                },
                onOpenCinema1To6Fallback: {
                    controller.player.pause()
                    showCinema1To6Fallback = true
                },
                onPrevious: {
                    suppressNativeControls = false
                    goPrevious()
                },
                onNext: {
                    suppressNativeControls = false
                    goNext()
                },
                onSilentSwitch: { delta in
                    performSilentRemoteSwitch(delta: delta)
                },
                onRestoreNativeControls: {
                    suppressNativeControls = false
                },
                onQuickSeek: { dir in
                    if !isLiveStream {
                        controller.nudgeSeek(direction: dir, stepSec: TvNativePlayerController.seekQuickStepSec)
                    }
                }
            )
            .ignoresSafeArea()

            // Full-Viewport Letterbox-Safe Custom Subtitle Overlay (decoupled from AVPlayerLayer.videoRect!)
            ViewportSubtitleOverlayView(
                lines: controller.activeSubtitleLines,
                showSamplePreview: (showAudioSubModal && audioSubTab == .customize),
                isTv: true,
                hudRaisedPadding: 0
            )

            // Unified Android-Parity 2-Tab Audio & Sub Glassmorphic Modal (100% Siri Remote Focus Navigable)
            if showAudioSubModal {
                AudioSubModalView(
                    isTv: true,
                    isEmbed3dServerPicker: controller.isEmbed3dServerAudioList,
                    audioTracks: controller.availableAudios.map { AudioSubTrackItem(id: $0.id, label: $0.label) },
                    selectedAudioId: controller.selectedAudioId,
                    subtitleTracks: controller.availableSubtitles.map { AudioSubTrackItem(id: $0.id, label: $0.label) },
                    selectedSubtitleId: controller.selectedSubtitleId,
                    initialTab: audioSubTab,
                    onSelectAudio: { audioId in
                        if let msg = controller.selectAudio(id: audioId) {
                            flashToast(msg)
                        }
                    },
                    onSelectSubtitle: { subId in
                        if let msg = controller.selectSubtitle(id: subId) {
                            flashToast(msg)
                        }
                    },
                    onTabChanged: { tab in
                        audioSubTab = tab
                    },
                    onClose: {
                        showAudioSubModal = false
                    }
                )
            }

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

            if let miniSeek = controller.miniSeekPreview {
                VStack {
                    Spacer()
                    VStack(spacing: 10) {
                        HStack {
                            Text(miniSeek.label)
                                .font(.headline.weight(.bold))
                                .foregroundColor(TvTheme.skyBlue)
                            Spacer()
                            Text("\(SubtitleSanitizer.formatClock(seconds: miniSeek.target)) / \(miniSeek.duration > 0 ? SubtitleSanitizer.formatClock(seconds: miniSeek.duration) : "LIVE")")
                                .font(.callout.weight(.semibold))
                                .foregroundColor(.white.opacity(0.92))
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.22))
                                Capsule()
                                    .fill(TvTheme.skyBlue)
                                    .frame(width: max(0, min(geo.size.width, geo.size.width * CGFloat(miniSeek.progress))))
                            }
                        }
                        .frame(height: 8)
                    }
                    .padding(.horizontal, 32)
                    .padding(.vertical, 18)
                    .frame(maxWidth: 780)
                    .background(Color.black.opacity(0.84))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(TvTheme.skyBlue.opacity(0.75), lineWidth: 2))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(.bottom, 54)
                }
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
                    Color.black.opacity(0.78).ignoresSafeArea()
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
                            .frame(maxWidth: 820)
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

                            if (controller.isFilm4kPlayback || controller.isEmbedFallbackSuggested) && !isLiveStream {
                                Button {
                                    controller.player.pause()
                                    showCinema1To6Fallback = true
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "arrow.triangle.swap")
                                        Text("Chuyển sang bản ở Rạp 1–6")
                                    }
                                    .font(.headline)
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 30)
                                    .padding(.vertical, 14)
                                }
                                .buttonStyle(TvFocusCardStyle(active: true, cornerRadius: 16, focusBorderColor: TvTheme.skyBlue))
                            }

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
        .onChange(of: subStyleStore.style.delayMs) { _ in
            controller.refreshActiveSubtitleLinesNow()
        }
        .onExitCommand {
            if showAudioSubModal {
                showAudioSubModal = false
                return
            }
            channelSwitchTask?.cancel()
            controller.stopAndSave()
            dismiss()
        }
        .onChange(of: appState.needsActivation) { revoked in
            if revoked {
                controller.stopAndSave()
                dismiss()
            }
        }
        .onChange(of: appState.sources) { _ in
            if !appState.isSourceAllowed(sourceId: currentSourceId, movieProvider: currentChannel.searchProvider) {
                controller.stopAndSave()
                dismiss()
            }
        }
        .fullScreenCover(isPresented: $showEpisodePicker) {
            TvEpisodesSheetView(
                channel: currentChannel,
                sourceId: currentSourceId,
                detail: WatchFilmDetail(
                    title: SubtitleSanitizer.cleanMovieTitle(currentChannel.name),
                    poster: currentChannel.logo,
                    episodes: episodes,
                    firstUrl: episodes.first?.url ?? currentChannel.url
                ),
                movieKey: currentMovieKey,
                activeEpisodeIndex: currentEpIndex,
                onSelectEpisode: { idx in
                    showEpisodePicker = false
                    currentEpIndex = idx
                    loadCurrentStream()
                }
            )
        }
        .fullScreenCover(isPresented: $showDrawer) {
            let windowed = SubtitleSanitizer.centeredChannelWindow(
                request.siblingChannels.isEmpty ? [currentChannel] : request.siblingChannels,
                currentId: currentChannel.id,
                maxCount: 160
            )
            TvPlayerListSheet(
                title: request.isMovie ? "Danh sách phim" : "Danh sách kênh / mục",
                channels: windowed,
                currentChannelId: currentChannel.id,
                onPickChannel: { ch in
                    showDrawer = false
                    switchToChannel(ch)
                }
            )
        }
        .fullScreenCover(isPresented: $showCinema1To6Fallback) {
            TvCinema1To6FallbackSheet(
                initialQuery: SubtitleSanitizer.extractFallbackSearchQuery(currentChannel.name),
                onSelectMovie: { ch, detail in
                    currentChannel = ch
                    currentMovieKey = KeychainStore.shared.channelKey(ch)
                    episodes = detail.episodes
                    currentEpIndex = 0
                    appState.recordWatched(ch, sourceId: currentSourceId)
                    loadCurrentStream()
                }
            )
        }
    }

    private var displayTitle: String {
        let cleanName = SubtitleSanitizer.cleanMovieTitle(currentChannel.name)
        if episodes.indices.contains(currentEpIndex) && episodes.count > 1 {
            let cleanEp = SubtitleSanitizer.sanitizeCastSubtitle(episodes[currentEpIndex].name)
            return cleanEp.isEmpty ? cleanName : "\(cleanName) · \(cleanEp)"
        }
        return cleanName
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

    private func performSilentRemoteSwitch(delta: Int) {
        let step = delta >= 0 ? 1 : -1
        suppressNativeControls = true
        controller.cancelMiniSeek()

        // 1. Multi-episode series (Movie Theaters 1–8 Phim bộ, HH 3D, etc.)
        if episodes.count > 1 {
            let nextIdx = currentEpIndex + step
            if nextIdx >= 0 && nextIdx < episodes.count {
                currentEpIndex = nextIdx
                let epLabel = SubtitleSanitizer.sanitizeCastSubtitle(episodes[nextIdx].name)
                flashToast("Đang chuyển: \(epLabel.isEmpty ? "Tập \(nextIdx + 1)" : epLabel)", duration: 2.0)
                loadCurrentStream()
            } else {
                flashToast(step < 0 ? "Đang ở tập đầu tiên" : "Đây là tập mới nhất", duration: 1.6)
            }
            return
        }

        // 2. Sibling channels / matches / highlights / karaoke / AI movies / single-episode movies (Phim lẻ)
        let pool = request.siblingChannels
        guard pool.count > 1,
              let idx = pool.firstIndex(where: { $0.id == currentChannel.id }) else {
            flashToast(step < 0 ? "Đang ở mục đầu danh sách" : "Đang ở mục cuối danh sách", duration: 1.6)
            return
        }

        let isLiveOrSports = request.isTivi || request.isSports
        let nextIdx: Int
        if isLiveOrSports {
            nextIdx = (idx + step + pool.count) % pool.count
        } else {
            let cand = idx + step
            guard cand >= 0 && cand < pool.count else {
                flashToast(step < 0 ? "Đang ở mục đầu danh sách" : "Đang ở mục cuối danh sách", duration: 1.6)
                return
            }
            nextIdx = cand
        }
        switchToChannel(pool[nextIdx], silent: true)
    }

    private func goPrevious() {
        if episodes.count > 1 && currentEpIndex > 0 {
            currentEpIndex -= 1
            flashToast("Đang chuyển sang \(SubtitleSanitizer.sanitizeCastSubtitle(episodes[currentEpIndex].name))...")
            loadCurrentStream()
        } else if let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }), idx > 0 {
            switchToChannel(request.siblingChannels[idx - 1])
        }
    }

    private func goNext() {
        if episodes.count > 1 && currentEpIndex + 1 < episodes.count {
            currentEpIndex += 1
            flashToast("Đang chuyển sang \(SubtitleSanitizer.sanitizeCastSubtitle(episodes[currentEpIndex].name))...")
            loadCurrentStream()
        } else if let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }),
                  idx + 1 < request.siblingChannels.count {
            switchToChannel(request.siblingChannels[idx + 1])
        }
    }

    private func switchToChannel(_ ch: ChannelItem, silent: Bool = false) {
        channelSwitchTask?.cancel()
        currentChannel = ch
        currentMovieKey = KeychainStore.shared.channelKey(ch)
        episodes = []
        currentEpIndex = 0
        appState.recordWatched(ch, sourceId: currentSourceId)
        flashToast(
            silent
                ? "Đang chuyển: \(SubtitleSanitizer.cleanMovieTitle(ch.name))"
                : "Đang chuyển sang: \(SubtitleSanitizer.cleanMovieTitle(ch.name))",
            duration: silent ? 2.0 : 3.0
        )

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
                    controller.errorMessage = "Không tải được tập phim cho \(SubtitleSanitizer.cleanMovieTitle(ch.name))."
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

    private func flashToast(_ text: String, duration: Double = 3.0) {
        showNextToast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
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

        if episodes.count > 1, let epName {
            KeychainStore.shared.saveSeriesResume(
                movieKey: currentMovieKey,
                episodeIndex: currentEpIndex,
                episodeUrl: targetUrl,
                episodeName: epName,
                positionSec: KeychainStore.shared.loadResumePosition(url: targetUrl),
                durationSec: 0
            )
        }

        controller.play(
            rawUrl: targetUrl,
            title: displayTitle,
            subtitle: sanitizedSubtitle,
            poster: currentChannel.logo,
            movieKey: currentMovieKey,
            episodeIndex: currentEpIndex,
            episodeName: epName,
            sourceId: currentSourceId,
            isLiveStream: isLiveStream,
            referer: currentChannel.referer,
            origin: currentChannel.origin,
            userAgent: currentChannel.userAgent,
            manifestType: currentChannel.manifestType,
            clearKeyHex: currentChannel.clearKeyHex,
            preferNoAutoSubtitles: request.isYoutube || YoutubeResolver.extractVideoId(from: targetUrl) != nil
        )
    }
}

struct TvSubtitleTrackOption: Identifiable, Equatable {
    let id: String
    let label: String
    let isOff: Bool
}

struct TvAudioTrackOption: Identifiable, Equatable {
    let id: String
    let label: String
}

@MainActor
final class TvNativePlayerController: ObservableObject {
    let player = AVPlayer()
    @Published var isBuffering: Bool = true
    @Published var errorMessage: String? = nil
    @Published var availableQualities: [StreamQualityOption] = [.auto]
    struct TvMiniSeekPreview: Equatable {
        let label: String
        let target: Double
        let duration: Double
        var progress: Double {
            guard duration > 0 else { return 0 }
            return max(0, min(1, target / duration))
        }
    }

    static let seekQuickStepSec: Double = 15.0
    static let seekTimelineStepSec: Double = 60.0

    @Published var selectedQuality: StreamQualityOption = .auto
    @Published var detectedResolutionLabel: String? = nil
    @Published var availableSubtitles: [TvSubtitleTrackOption] = []
    @Published var selectedSubtitleId: String = "off"
    @Published var availableAudios: [TvAudioTrackOption] = []
    @Published var selectedAudioId: String = ""
    @Published var activeSubtitleLines: [String] = []
    @Published var isEmbed3dServerAudioList: Bool = false
    @Published var playbackRate: Float = 1.0
    @Published var suggestCinema1To6Fallback: Bool = false
    @Published var isEmbedFallbackSuggested: Bool = false
    @Published var miniSeekPreview: TvMiniSeekPreview? = nil

    private var legibleGroup: AVMediaSelectionGroup? = nil
    private var legibleOptions: [String: AVMediaSelectionOption] = [:]
    private var audibleGroup: AVMediaSelectionGroup? = nil
    private var audibleOptions: [String: AVMediaSelectionOption] = [:]
    private var legibleOutput: AVPlayerItemLegibleOutput? = nil
    private var legibleDelegate: SuppressingLegibleOutputDelegate? = nil
    private var externalSubTracks: [ExternalSubtitleTrack] = []
    private var activeExternalCues: [SubtitleCue] = []
    private var legibleFallbackLines: [String] = []
    private var subtitleLoadTask: Task<Void, Never>? = nil
    private var lastWatchdogTickAt: TimeInterval = 0
    private var embed3dServerOptions: [Hh3dServerOption] = []
    private var hasAppliedInitialSubtitleSelection: Bool = false
    private var userSubtitleChoiceMade: Bool = false
    private var pendingSeekBase: Double? = nil
    private var pendingSeekDelta: Double = 0
    private var seekCommitTask: Task<Void, Never>? = nil
    private var seekHideTask: Task<Void, Never>? = nil

    var onEnded: (() -> Void)? = nil

    var isFilm4kPlayback: Bool {
        if Film4kResolver.isActiveFilm4kStream() { return true }
        let lo = currentRawUrl.lowercased()
        let srcLo = currentSourceId.lowercased()
        return lo.contains("provider=film4k") || lo.contains("id=movie-film4k-test") || srcLo.contains("film4k")
    }

    private var statusObs: NSKeyValueObservation?
    private var timeControlObs: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var qualitiesObserver: NSObjectProtocol?
    private var subtitlesObserver: NSObjectProtocol?
    private var periodicObserver: Any?

    private var currentSessionId: String = ""
    private var currentRawUrl: String = ""
    private var currentResolvedUrl: String = ""
    private var currentTitle: String = ""
    private var currentSubtitle: String = ""
    private var currentPoster: String = ""
    private var currentMovieKey: String = ""
    private var currentEpIndex: Int = 0
    private var currentEpName: String? = nil
    private var currentSourceId: String = ""
    private var currentIsLive: Bool = false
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
    private var lastResumeSaveAt: TimeInterval = 0

    // Silent Film4K video freeze watchdog state (zero technical toasts!)
    private var lastGapSkipTargetMs: Int64 = -1
    private var lastGapSkipAt: TimeInterval = 0
    private var gapSkipWindowStart: TimeInterval = 0
    private var gapSkipsInWindow: Int = 0
    private var lastProgressSamplePos: Double = -1
    private var freezeStartedAt: TimeInterval = 0
    private var lastFreezeNudgeAt: TimeInterval = 0
    private var freezeWindowStart: TimeInterval = 0
    private var freezeNudgesInWindow: Int = 0
    private var consecutiveFreezeNudges: Int = 0
    private var droppedSegTimestamps: [TimeInterval] = []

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

        subtitlesObserver = NotificationCenter.default.addObserver(
            forName: LocalProxyServer.subtitlesDetectedNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let sid = note.userInfo?["sid"] as? String,
                  let tracks = note.userInfo?["subtitles"] as? [ExternalSubtitleTrack] else { return }
            Task { @MainActor in
                guard let self, sid == self.currentSessionId, !tracks.isEmpty else { return }
                self.applyDetectedExternalSubtitles(tracks)
            }
        }
    }

    deinit {
        if let qObs = qualitiesObserver {
            NotificationCenter.default.removeObserver(qObs)
        }
        if let sObs = subtitlesObserver {
            NotificationCenter.default.removeObserver(sObs)
        }
    }

    func play(
        rawUrl: String,
        title: String,
        subtitle: String,
        poster: String,
        movieKey: String,
        episodeIndex: Int,
        episodeName: String?,
        sourceId: String,
        isLiveStream: Bool,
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
        currentTitle = SubtitleSanitizer.cleanMovieTitle(title)
        currentSubtitle = SubtitleSanitizer.sanitizeCastSubtitle(subtitle)
        currentPoster = poster
        currentMovieKey = movieKey
        currentEpIndex = episodeIndex
        currentEpName = episodeName
        currentSourceId = sourceId
        currentIsLive = isLiveStream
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
        lastResumeSaveAt = 0
        errorMessage = nil
        availableQualities = [.auto]
        selectedQuality = .auto
        detectedResolutionLabel = nil
        availableSubtitles = []
        selectedSubtitleId = "off"
        availableAudios = []
        selectedAudioId = ""
        activeSubtitleLines = []
        isEmbed3dServerAudioList = false
        embed3dServerOptions = []
        externalSubTracks = []
        activeExternalCues = []
        legibleFallbackLines = []
        subtitleLoadTask?.cancel()
        subtitleLoadTask = nil
        legibleGroup = nil
        legibleOptions = [:]
        audibleGroup = nil
        audibleOptions = [:]
        hasAppliedInitialSubtitleSelection = false
        userSubtitleChoiceMade = false
        cancelMiniSeek()
        playbackRate = 1.0
        isBuffering = true
        suggestCinema1To6Fallback = false
        isEmbedFallbackSuggested = false
        resetWatchdogState()

        prepareTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // Cinema 8 (NguonC) & HH 3D direct HLS extraction on tvOS (native AVPlayer when m3u8 exists!)
            if Hh3dResolver.isEpisodeUrl(rawUrl) {
                let isNguonc = Hh3dResolver.isNguoncEpisodeUrl(rawUrl)
                Task(priority: .utility) {
                    if isNguonc {
                        await BackendClient.shared.sendNguoncStatsPing(bytes: 4096)
                    } else {
                        await BackendClient.shared.sendHh3dStatsPing(bytes: 4096)
                    }
                }
                do {
                    let res = try await Hh3dResolver.shared.resolveEmbed(rawItemUrl: rawUrl, preferredType: "")
                    guard !Task.isCancelled, self.currentSessionId == sid else { return }
                    let directServers = res.servers.filter { !$0.directHlsUrl.isEmpty }
                    if !directServers.isEmpty {
                        self.embed3dServerOptions = directServers
                        self.isEmbed3dServerAudioList = true
                        self.availableAudios = directServers.map { sv in
                            let cleanLbl = SubtitleSanitizer.sanitizeCastSubtitle(sv.label)
                            return TvAudioTrackOption(id: sv.type, label: cleanLbl.isEmpty ? sv.label : cleanLbl)
                        }
                        self.selectedAudioId = res.selectedType
                    }
                    let directHls = res.directHlsUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !directHls.isEmpty {
                        let ref = res.epUrl.isEmpty ? referer : res.epUrl
                        if let prepared = await LocalProxyServer.shared.preparePlayableURL(
                            rawUrl: directHls,
                            referer: ref,
                            userAgent: Hh3dResolver.userAgent,
                            origin: origin,
                            sessionId: sid,
                            qualityIndex: nil
                        ) {
                            guard !Task.isCancelled, self.currentSessionId == sid else { return }
                            self.currentReferer = ref
                            self.currentUserAgent = Hh3dResolver.userAgent
                            self.currentResolvedUrl = prepared.resolvedTargetUrl
                            self.currentIsDash = prepared.isDash
                            self.currentIsHlsHint = prepared.isPlaylistHint
                            self.startAVPlayer(url: prepared.url)
                            return
                        }
                    }
                    // Tier 2 (Apple TV Native HLS via Backend Gateway):
                    // - Cinema 8 (NguonC): decrypts StreamC R25 AES-GCM & streams via /getlink/nguonc-fallback.php?mode=hls&proxy=1
                    // - PHIM TU TIÊN (HH3D): resolves direct HLS via /getlink/hh3d-fallback.php?mode=direct
                    let preferDub = (episodeName ?? "").lowercased().contains("thuyết minh")
                        || (episodeName ?? "").lowercased().contains("lồng tiếng")
                    let gatewayNativeHls: String?
                    if isNguonc && !res.embedUrl.isEmpty {
                        let activeHost = await BackendClient.shared.currentActiveHost()
                        gatewayNativeHls = Hh3dResolver.shared.buildNguoncHlsFallbackUrl(
                            embedUrl: res.embedUrl,
                            activeHost: activeHost,
                            proxy: true
                        )
                    } else if !isNguonc {
                        gatewayNativeHls = await Hh3dResolver.shared.resolveHh3dNativeHlsUrl(
                            title: title,
                            epName: episodeName,
                            rawItemUrl: rawUrl,
                            preferDub: preferDub
                        )
                    } else {
                        gatewayNativeHls = nil
                    }
                    if let gwHls = gatewayNativeHls, !gwHls.isEmpty {
                        guard !Task.isCancelled, self.currentSessionId == sid else { return }
                        if let prepared = await LocalProxyServer.shared.preparePlayableURL(
                            rawUrl: gwHls,
                            referer: "",
                            userAgent: Hh3dResolver.userAgent,
                            origin: "",
                            sessionId: sid,
                            qualityIndex: nil
                        ) {
                            guard !Task.isCancelled, self.currentSessionId == sid else { return }
                            self.currentReferer = ""
                            self.currentUserAgent = Hh3dResolver.userAgent
                            self.currentResolvedUrl = prepared.resolvedTargetUrl
                            self.currentIsDash = prepared.isDash
                            self.currentIsHlsHint = true
                            self.startAVPlayer(url: prepared.url)
                            return
                        }
                    }

                    // Tier 3: Direct-HLS Cross-Resolver fallback (phimapi.com / ophim1.com)
                    if let crossHls = await Hh3dResolver.shared.resolveDirectHlsCrossFallback(
                        title: title,
                        epName: episodeName,
                        rawItemUrl: rawUrl,
                        preferDub: preferDub
                    ) {
                        guard !Task.isCancelled, self.currentSessionId == sid else { return }
                        if let prepared = await LocalProxyServer.shared.preparePlayableURL(
                            rawUrl: crossHls,
                            referer: "",
                            userAgent: Hh3dResolver.userAgent,
                            origin: "",
                            sessionId: sid,
                            qualityIndex: nil
                        ) {
                            guard !Task.isCancelled, self.currentSessionId == sid else { return }
                            self.currentReferer = ""
                            self.currentUserAgent = Hh3dResolver.userAgent
                            self.currentResolvedUrl = prepared.resolvedTargetUrl
                            self.currentIsDash = prepared.isDash
                            self.currentIsHlsHint = prepared.isPlaylistHint
                            self.startAVPlayer(url: prepared.url)
                            return
                        }
                    }
                    // Clean Vietnamese fallback notice when this specific embed uses browser-only JS decryption
                    self.isBuffering = false
                    self.isEmbedFallbackSuggested = true
                    self.errorMessage = "Tập phim này chỉ hỗ trợ trình phát web mã hóa (chưa có luồng HLS trực tiếp cho Apple TV). Hãy chọn bản ở Rạp 1–6 hoặc dùng AirPlay từ iPhone/iPad."
                    return
                } catch {
                    guard !Task.isCancelled, self.currentSessionId == sid else { return }
                    self.isBuffering = false
                    self.isEmbedFallbackSuggested = true
                    self.errorMessage = "Không lấy được luồng phát trực tiếp cho Apple TV. Hãy thử bản ở Rạp 1–6."
                    return
                }
            }

            // YouTube multi-tier native tvOS resolver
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

    private func resetWatchdogState() {
        lastGapSkipTargetMs = -1
        lastGapSkipAt = 0
        gapSkipWindowStart = 0
        gapSkipsInWindow = 0
        lastProgressSamplePos = -1
        freezeStartedAt = 0
        lastFreezeNudgeAt = 0
        freezeWindowStart = 0
        freezeNudgesInWindow = 0
        consecutiveFreezeNudges = 0
        droppedSegTimestamps = []
    }

    @discardableResult
    func selectQuality(_ option: StreamQualityOption) -> String? {
        if availableQualities.count <= 1 {
            selectedQuality = option
            return "Nguồn này chỉ có 1 chất lượng gốc (\(detectedResolutionLabel ?? "Gốc"))"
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
        // Adaptive low-RAM buffer cap
        item.preferredForwardBufferDuration = SubtitleSanitizer.adaptiveForwardBufferDuration()
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = !SubtitleSanitizer.isLowRamDevice()
        item.preferredPeakBitRate = 0
        item.preferredMaximumResolution = .zero
        item.externalMetadata = buildMetadata(title: currentTitle, subtitle: currentSubtitle)

        // Suppress native tvOS AVPlayer caption painting inside videoRect so custom full-viewport subtitles
        // sit cleanly inside the lower black letterbox bar (0%) on widescreen Cinema 3 & Cinema 7 movies!
        let lOut = AVPlayerItemLegibleOutput()
        lOut.suppressesPlayerRendering = true
        let lDel = SuppressingLegibleOutputDelegate { [weak self] lines in
            Task { @MainActor in
                guard let self, self.activeExternalCues.isEmpty, self.selectedSubtitleId != "off" else { return }
                self.legibleFallbackLines = lines
                self.activeSubtitleLines = lines
            }
        }
        lOut.setDelegate(lDel, queue: DispatchQueue.main)
        item.add(lOut)
        self.legibleOutput = lOut
        self.legibleDelegate = lDel

        statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            Task { @MainActor in
                guard let self else { return }
                switch it.status {
                case .readyToPlay:
                    self.isBuffering = false
                    self.errorMessage = nil
                    self.configureMediaSelectionTracks(item: it)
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
                        self.configureMediaSelectionTracks(item: it)
                    }
                case .failed:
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
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self, let item = self.player.currentItem else { return }
                let dur = item.duration.seconds
                let pos = time.seconds
                let now = Date().timeIntervalSince1970
                if self.isBuffering && pos.isFinite && pos > 0.25 && self.player.timeControlStatus == .playing {
                    self.isBuffering = false
                }
                if pos.isFinite && pos >= 0 {
                    if self.selectedSubtitleId != "off" && !self.activeExternalCues.isEmpty {
                        let lines = SubtitleCueLoader.activeLines(
                            in: self.activeExternalCues,
                            at: pos,
                            delayMs: SubtitleStyleStore.shared.style.delayMs
                        )
                        if lines != self.activeSubtitleLines {
                            self.activeSubtitleLines = lines
                        }
                    } else if self.selectedSubtitleId == "off" && !self.activeSubtitleLines.isEmpty {
                        self.activeSubtitleLines = []
                    }
                }
                if pos.isFinite && dur.isFinite && dur > 60 && (now - self.lastResumeSaveAt) >= 10 {
                    self.lastResumeSaveAt = now
                    self.persistResume(pos: pos, dur: dur)
                }
                if (now - self.lastWatchdogTickAt) >= 0.45 {
                    self.lastWatchdogTickAt = now
                    self.runFilm4kSilentWatchdog(pos: pos, dur: dur, now: now)
                }
            }
        }

        player.replaceCurrentItem(with: item)
        player.play()
        if abs(playbackRate - 1.0) > 0.01 {
            player.rate = playbackRate
        }
    }

    // MARK: - Silent Film4K 2-Stage Video Freeze Watchdog (ZERO technical toasts!)

    private func runFilm4kSilentWatchdog(pos: Double, dur: Double, now: TimeInterval) {
        guard !currentIsLive, isFilm4kPlayback, pos.isFinite, pos >= 0 else { return }
        let posMs = Int64((pos * 1000.0).rounded())
        let durMs = (dur.isFinite && dur > 0) ? Int64((dur * 1000.0).rounded()) : 0

        if player.rate > 0 || player.timeControlStatus != .paused {
            if let skip = Film4kResolver.findSkipTargetForVideoGap(posMs: posMs, durationMs: durMs),
               allowAutoGapSkip(targetMs: skip.targetMs, now: now) {
                let targetSec = Double(skip.targetMs) / 1000.0
                player.seek(to: CMTime(seconds: targetSec, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                lastProgressSamplePos = targetSec
                freezeStartedAt = 0
                recordDroppedSegments(now: now, count: skip.segCount)
                evaluateCinema1To6Fallback(now: now)
                return
            }
        }

        if (player.timeControlStatus == .waitingToPlayAtSpecifiedRate || player.timeControlStatus == .playing), pos > 1.0 {
            let advanced = (lastProgressSamplePos >= 0 && pos >= lastProgressSamplePos + 0.35)
            if lastProgressSamplePos < 0 || pos + 0.5 < lastProgressSamplePos || advanced {
                lastProgressSamplePos = pos
                freezeStartedAt = 0
                if advanced {
                    consecutiveFreezeNudges = 0
                }
            } else {
                if freezeStartedAt == 0 {
                    freezeStartedAt = now
                } else if now - freezeStartedAt >= 4.5 && now - lastFreezeNudgeAt >= 10.0 {
                    if now - freezeWindowStart > 120.0 {
                        freezeWindowStart = now
                        freezeNudgesInWindow = 0
                    }
                    if freezeNudgesInWindow < 3 {
                        let nextBoundaryMs = Film4kResolver.findNextSegmentBoundaryMs(posMs: posMs, durationMs: durMs)
                        let stepSec = (consecutiveFreezeNudges == 0) ? 4.0 : 8.0
                        let fallbackTargetSec = (dur > 0) ? min(dur - 1.5, pos + stepSec) : (pos + stepSec)
                        let targetSec = nextBoundaryMs > posMs ? (Double(nextBoundaryMs) / 1000.0) : fallbackTargetSec
                        if targetSec > pos + 0.5 {
                            player.seek(to: CMTime(seconds: targetSec, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                            lastFreezeNudgeAt = now
                            freezeNudgesInWindow += 1
                            consecutiveFreezeNudges += 1
                            freezeStartedAt = 0
                            lastProgressSamplePos = targetSec
                            recordDroppedSegments(now: now, count: 1)
                        }
                    }
                }
            }
        }

        evaluateCinema1To6Fallback(now: now)
    }

    private func allowAutoGapSkip(targetMs: Int64, now: TimeInterval) -> Bool {
        if lastGapSkipTargetMs >= 0 && abs(targetMs - lastGapSkipTargetMs) <= 2_500 && (now - lastGapSkipAt) < 15.0 {
            return false
        }
        if now - gapSkipWindowStart > 60.0 {
            gapSkipWindowStart = now
            gapSkipsInWindow = 0
        }
        if gapSkipsInWindow >= 6 { return false }
        lastGapSkipTargetMs = targetMs
        lastGapSkipAt = now
        gapSkipsInWindow += 1
        return true
    }

    private func recordDroppedSegments(now: TimeInterval, count: Int) {
        let n = max(1, min(count, 10))
        for _ in 0..<n { droppedSegTimestamps.append(now) }
        let cutoff = now - 300.0
        droppedSegTimestamps.removeAll { $0 < cutoff }
    }

    private func evaluateCinema1To6Fallback(now: TimeInterval) {
        guard !currentIsLive, isFilm4kPlayback, !suggestCinema1To6Fallback else { return }
        let cutoff = now - 300.0
        droppedSegTimestamps.removeAll { $0 < cutoff }
        if Film4kResolver.isActiveSourceSeverelyBroken() || droppedSegTimestamps.count > 2 {
            suggestCinema1To6Fallback = true
        }
    }

    private func persistResume(pos: Double, dur: Double) {
        guard !currentRawUrl.isEmpty, pos.isFinite, dur.isFinite, dur > 60 else { return }
        KeychainStore.shared.saveResume(
            url: currentRawUrl,
            title: currentTitle,
            poster: currentPoster,
            episodeName: currentEpName,
            position: pos,
            duration: dur
        )
        if !currentMovieKey.isEmpty, let epName = currentEpName, !epName.isEmpty {
            KeychainStore.shared.saveSeriesResume(
                movieKey: currentMovieKey,
                episodeIndex: currentEpIndex,
                episodeUrl: currentRawUrl,
                episodeName: epName,
                positionSec: pos,
                durationSec: dur
            )
        }
    }

    private func updateDetectedResolution(from item: AVPlayerItem) {
        let size = item.presentationSize
        let w = Int(size.width.rounded())
        let h = Int(size.height.rounded())
        guard w > 0 || h > 0 else { return }
        let badge = SubtitleSanitizer.formatResolutionBadge(width: w, height: h)
        if !badge.isEmpty {
            detectedResolutionLabel = badge
        }
    }

    private func buildMetadata(title: String, subtitle: String) -> [AVMetadataItem] {
        var list: [AVMetadataItem] = []
        let cleanTitle = SubtitleSanitizer.cleanMovieTitle(title)
        let titleItem = AVMutableMetadataItem()
        titleItem.identifier = .commonIdentifierTitle
        titleItem.value = cleanTitle as NSString
        titleItem.extendedLanguageTag = "und"
        list.append(titleItem)

        let cleanSub = SubtitleSanitizer.sanitizeCastSubtitle(subtitle)
        let descStr: String
        if cleanSub.isEmpty {
            descStr = "LuXuBu TV — Nhấn xuống trên Siri Remote để chọn Độ phân giải, Phụ đề VN, Âm thanh, Tốc độ & Danh sách tập."
        } else {
            descStr = "LuXuBu TV · \(cleanSub) — Nhấn xuống trên Siri Remote để chọn Độ phân giải, Phụ đề VN, Âm thanh, Tốc độ & Danh sách tập."
        }
        let descItem = AVMutableMetadataItem()
        descItem.identifier = .commonIdentifierDescription
        descItem.value = descStr as NSString
        descItem.extendedLanguageTag = "und"
        list.append(descItem)
        return list
    }

    private func friendlyTrackName(_ opt: AVMediaSelectionOption, isSubtitle: Bool, index: Int) -> String {
        let rawName = opt.displayName(with: Locale(identifier: "vi_VN")).trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackRaw = opt.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lang = (opt.extendedLanguageTag ?? "").lowercased()
        let picked = SubtitleSanitizer.sanitizeCastSubtitle(rawName.isEmpty ? fallbackRaw : rawName)
        let low = picked.lowercased()
        if isSubtitle {
            if lang.hasPrefix("vi") || low.contains("việt") || low.contains("vietnamese") || low == "vi" || low == "vie" || low.contains("film4k") {
                return "Phụ đề VN"
            }
            if picked.isEmpty { return "Phụ đề #\(index + 1)" }
            return picked
        } else {
            if picked.isEmpty || low == "und" {
                if lang.hasPrefix("vi") { return "Tiếng Việt" }
                if lang.hasPrefix("en") { return "English" }
                return "Âm thanh #\(index + 1)"
            }
            return picked
        }
    }

    private func configureMediaSelectionTracks(item: AVPlayerItem) {
        let disableAuto = currentPreferNoAutoSub
        Task { [weak self, weak item] in
            guard let self, let item else { return }
            let legGroup = try? await item.asset.loadMediaSelectionGroup(for: .legible)
            let audGroup = try? await item.asset.loadMediaSelectionGroup(for: .audible)
            await MainActor.run {
                guard self.player.currentItem === item else { return }

                // 1. Subtitles (.legible)
                if let legGroup {
                    self.legibleGroup = legGroup
                    if !self.externalSubTracks.isEmpty {
                        // External VTT engine is authoritative: keep AVPlayer native caption unselected!
                        item.select(nil, in: legGroup)
                    } else {
                        let selectable = legGroup.options.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
                        let opts = selectable.isEmpty ? legGroup.options : selectable
                        var subList: [TvSubtitleTrackOption] = [
                            TvSubtitleTrackOption(id: "off", label: "Tắt phụ đề", isOff: true)
                        ]
                        var subMap: [String: AVMediaSelectionOption] = [:]
                        var viOptionId: String? = nil
                        var enOptionId: String? = nil
                        var labelCounts: [String: Int] = [:]
                        for (idx, opt) in opts.enumerated() {
                            let id = "sub_\(idx)"
                            let baseLabel = self.friendlyTrackName(opt, isSubtitle: true, index: idx)
                            let seen = (labelCounts[baseLabel] ?? 0) + 1
                            labelCounts[baseLabel] = seen
                            let label = seen > 1 ? "\(baseLabel) #\(seen)" : baseLabel
                            subList.append(TvSubtitleTrackOption(id: id, label: label, isOff: false))
                            subMap[id] = opt
                            let lang = (opt.extendedLanguageTag ?? "").lowercased()
                            let low = opt.displayName.lowercased()
                            if viOptionId == nil && (lang.hasPrefix("vi") || low.contains("việt") || low.contains("vietnamese") || low.contains("phụ đề vn") || low == "vi" || low == "vie") {
                                viOptionId = id
                            } else if enOptionId == nil && (lang.hasPrefix("en") || low.contains("english") || low.contains("tiếng anh")) {
                                enOptionId = id
                            }
                        }
                        self.legibleOptions = subMap
                        self.availableSubtitles = subList

                        if !self.hasAppliedInitialSubtitleSelection && !self.userSubtitleChoiceMade {
                            self.hasAppliedInitialSubtitleSelection = true
                            let savedPref = UserDefaults.standard.string(forKey: "lxb_tvos_sub_pref") ?? "auto"
                            if disableAuto || savedPref == "off" {
                                item.select(nil, in: legGroup)
                                self.selectedSubtitleId = "off"
                            } else if savedPref == "en", let enId = enOptionId, let enOpt = subMap[enId] {
                                item.select(enOpt, in: legGroup)
                                self.selectedSubtitleId = enId
                            } else if let viId = viOptionId, let viOpt = subMap[viId] {
                                item.select(viOpt, in: legGroup)
                                self.selectedSubtitleId = viId
                            } else if let cur = item.currentMediaSelection.selectedMediaOption(in: legGroup),
                                      let matchedId = subMap.first(where: { $0.value == cur })?.key {
                                self.selectedSubtitleId = matchedId
                            } else {
                                self.selectedSubtitleId = "off"
                            }
                        } else if let cur = item.currentMediaSelection.selectedMediaOption(in: legGroup),
                                  let matchedId = subMap.first(where: { $0.value == cur })?.key {
                            self.selectedSubtitleId = matchedId
                        } else if !self.userSubtitleChoiceMade {
                            self.selectedSubtitleId = "off"
                        }
                    }
                } else if self.externalSubTracks.isEmpty {
                    self.legibleGroup = nil
                    self.legibleOptions = [:]
                    self.availableSubtitles = []
                    self.selectedSubtitleId = "off"
                }

                // 2. Audio tracks (.audible) — preserve HH 3D server list if active
                if !self.isEmbed3dServerAudioList {
                    if let audGroup, !audGroup.options.isEmpty {
                        var audList: [TvAudioTrackOption] = []
                        var audMap: [String: AVMediaSelectionOption] = [:]
                        for (idx, opt) in audGroup.options.enumerated() {
                            let id = "aud_\(idx)"
                            let label = self.friendlyTrackName(opt, isSubtitle: false, index: idx)
                            audList.append(TvAudioTrackOption(id: id, label: label))
                            audMap[id] = opt
                        }
                        self.audibleGroup = audGroup
                        self.audibleOptions = audMap
                        self.availableAudios = audList
                        if let cur = item.currentMediaSelection.selectedMediaOption(in: audGroup),
                           let matchedId = audMap.first(where: { $0.value == cur })?.key {
                            self.selectedAudioId = matchedId
                        } else {
                            self.selectedAudioId = audList.first?.id ?? ""
                        }
                    } else {
                        self.audibleGroup = nil
                        self.audibleOptions = [:]
                        self.availableAudios = []
                        self.selectedAudioId = ""
                    }
                }
            }
        }
    }

    private func applyDetectedExternalSubtitles(_ tracks: [ExternalSubtitleTrack]) {
        self.externalSubTracks = tracks
        var subList: [TvSubtitleTrackOption] = [
            TvSubtitleTrackOption(id: "off", label: "Tắt phụ đề", isOff: true)
        ]
        for t in tracks {
            subList.append(TvSubtitleTrackOption(id: t.id, label: t.label, isOff: false))
        }
        self.availableSubtitles = subList

        if !hasAppliedInitialSubtitleSelection && !userSubtitleChoiceMade {
            hasAppliedInitialSubtitleSelection = true
            let savedPref = UserDefaults.standard.string(forKey: "lxb_tvos_sub_pref") ?? "auto"
            if currentPreferNoAutoSub || savedPref == "off" {
                selectedSubtitleId = "off"
                activeExternalCues = []
                activeSubtitleLines = []
                if let item = player.currentItem, let group = legibleGroup { item.select(nil, in: group) }
            } else if savedPref == "en", let en = tracks.first(where: { $0.isEnglish }) {
                selectedSubtitleId = en.id
                if let item = player.currentItem, let group = legibleGroup { item.select(nil, in: group) }
                loadExternalCuesAsync(for: en)
            } else if let vi = tracks.first(where: { $0.isVietnamese }) ?? tracks.first(where: { $0.isDefault }) {
                selectedSubtitleId = vi.id
                if let item = player.currentItem, let group = legibleGroup { item.select(nil, in: group) }
                loadExternalCuesAsync(for: vi)
            }
        } else if selectedSubtitleId != "off",
                  let cur = tracks.first(where: { $0.id == selectedSubtitleId }),
                  activeExternalCues.isEmpty {
            loadExternalCuesAsync(for: cur)
        }
    }

    private func loadExternalCuesAsync(for track: ExternalSubtitleTrack) {
        let sid = currentSessionId
        let wantedId = track.id
        subtitleLoadTask?.cancel()
        subtitleLoadTask = Task { [weak self] in
            let cues = await SubtitleCueLoader.shared.loadCues(for: track)
            await MainActor.run {
                guard let self, self.currentSessionId == sid, self.selectedSubtitleId == wantedId else { return }
                self.activeExternalCues = cues
                self.refreshActiveSubtitleLinesNow()
            }
        }
    }

    func refreshActiveSubtitleLinesNow() {
        guard selectedSubtitleId != "off" else {
            activeSubtitleLines = []
            return
        }
        if !activeExternalCues.isEmpty {
            let pos = player.currentTime().seconds
            if pos.isFinite && pos >= 0 {
                let lines = SubtitleCueLoader.activeLines(
                    in: activeExternalCues,
                    at: pos,
                    delayMs: SubtitleStyleStore.shared.style.delayMs
                )
                if lines != activeSubtitleLines {
                    activeSubtitleLines = lines
                }
            }
        } else if !legibleFallbackLines.isEmpty {
            activeSubtitleLines = legibleFallbackLines
        }
    }

    func selectSubtitle(id: String) -> String? {
        userSubtitleChoiceMade = true
        subtitleLoadTask?.cancel()
        subtitleLoadTask = nil
        activeExternalCues = []
        legibleFallbackLines = []
        activeSubtitleLines = []

        if id == "off" {
            if let item = player.currentItem, let group = legibleGroup {
                item.select(nil, in: group)
            }
            selectedSubtitleId = "off"
            UserDefaults.standard.set("off", forKey: "lxb_tvos_sub_pref")
            return "Phụ đề: Đã tắt"
        }

        if let ext = externalSubTracks.first(where: { $0.id == id }) {
            if let item = player.currentItem, let group = legibleGroup {
                item.select(nil, in: group)
            }
            selectedSubtitleId = id
            let prefVal = ext.isEnglish ? "en" : "vi"
            UserDefaults.standard.set(prefVal, forKey: "lxb_tvos_sub_pref")
            loadExternalCuesAsync(for: ext)
            return "Phụ đề: \(ext.label)"
        }

        guard let item = player.currentItem, let group = legibleGroup, let opt = legibleOptions[id] else {
            return "Phim / kênh này không có phụ đề rời."
        }
        item.select(opt, in: group)
        selectedSubtitleId = id
        let label = availableSubtitles.first(where: { $0.id == id })?.label ?? "Phụ đề"
        let lang = (opt.extendedLanguageTag ?? "").lowercased()
        let prefVal = (lang.hasPrefix("en") || label.lowercased().contains("english")) ? "en" : "vi"
        UserDefaults.standard.set(prefVal, forKey: "lxb_tvos_sub_pref")
        return "Phụ đề: \(label)"
    }

    func selectAudio(id: String) -> String? {
        if isEmbed3dServerAudioList, let sv = embed3dServerOptions.first(where: { $0.type == id }), !sv.directHlsUrl.isEmpty {
            selectedAudioId = id
            let curPos = player.currentTime().seconds
            if curPos.isFinite && curPos > 1 {
                pendingQualitySeekSeconds = curPos
            }
            let sid = currentSessionId
            let ref = currentReferer
            let ori = currentOrigin
            isBuffering = true
            cleanupPlayerObserversOnly()
            prepareTask?.cancel()
            prepareTask = Task { @MainActor [weak self] in
                guard let self else { return }
                if let prepared = await LocalProxyServer.shared.preparePlayableURL(
                    rawUrl: sv.directHlsUrl,
                    referer: ref,
                    userAgent: Hh3dResolver.userAgent,
                    origin: ori,
                    sessionId: sid,
                    qualityIndex: nil
                ) {
                    guard !Task.isCancelled, self.currentSessionId == sid else { return }
                    self.currentResolvedUrl = prepared.resolvedTargetUrl
                    self.startAVPlayer(url: prepared.url)
                }
            }
            let cleanLbl = SubtitleSanitizer.sanitizeCastSubtitle(sv.label)
            return "Đang chuyển: \(cleanLbl.isEmpty ? sv.label : cleanLbl)"
        }
        guard let item = player.currentItem, let group = audibleGroup, let opt = audibleOptions[id] else {
            return "Luồng phát chỉ có 1 kênh âm thanh mặc định."
        }
        item.select(opt, in: group)
        selectedAudioId = id
        let label = availableAudios.first(where: { $0.id == id })?.label ?? "Âm thanh"
        return "Âm thanh: \(label)"
    }

    private func cleanupPlayerObserversOnly() {
        statusObs?.invalidate(); statusObs = nil
        timeControlObs?.invalidate(); timeControlObs = nil
        if let obs = endObserver { NotificationCenter.default.removeObserver(obs); endObserver = nil }
        if let pObs = periodicObserver { player.removeTimeObserver(pObs); periodicObserver = nil }
        if let lo = legibleOutput, let item = player.currentItem {
            item.remove(lo)
        }
        legibleOutput = nil
        legibleDelegate = nil
    }

    func nudgeSeek(direction: Int, stepSec: Double = seekQuickStepSec) {
        guard !currentIsLive, let item = player.currentItem else { return }
        let dur = item.duration.seconds
        guard dur.isFinite && dur > 5 else { return }
        let cur = player.currentTime().seconds
        let base = pendingSeekBase ?? (cur.isFinite ? cur : 0)
        pendingSeekBase = base
        pendingSeekDelta += Double(direction >= 0 ? 1 : -1) * stepSec
        let maxPos = max(0, dur - 1.0)
        let target = max(0, min(maxPos, base + pendingSeekDelta))
        let appliedDelta = Int((target - base).rounded())
        let label = appliedDelta >= 0 ? "+\(appliedDelta)s ↻" : "↺ \(appliedDelta)s"
        miniSeekPreview = TvMiniSeekPreview(label: label, target: target, duration: dur)

        seekCommitTask?.cancel()
        seekCommitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled, let self else { return }
            let cm = CMTime(seconds: target, preferredTimescale: 600)
            _ = await self.player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
            self.pendingSeekBase = nil
            self.pendingSeekDelta = 0
        }

        seekHideTask?.cancel()
        seekHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, let self else { return }
            self.miniSeekPreview = nil
        }
    }

    func cancelMiniSeek() {
        seekCommitTask?.cancel(); seekCommitTask = nil
        seekHideTask?.cancel(); seekHideTask = nil
        pendingSeekBase = nil
        pendingSeekDelta = 0
        miniSeekPreview = nil
    }

    func stopAndSave() {
        cancelMiniSeek()
        prepareTask?.cancel()
        prepareTask = nil
        subtitleLoadTask?.cancel()
        subtitleLoadTask = nil
        activeSubtitleLines = []
        activeExternalCues = []
        legibleFallbackLines = []
        if let item = player.currentItem {
            let pos = player.currentTime().seconds
            let dur = item.duration.seconds
            persistResume(pos: pos, dur: dur)
        }
        cleanupPlayerObserversOnly()
        legibleGroup = nil
        legibleOptions = [:]
        audibleGroup = nil
        audibleOptions = [:]
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}

/// Custom AVPlayerViewController subclass that handles:
/// 1. Silent Siri Remote Up/Down click, PageUp/PageDown (ChannelUp/ChannelDown), and Swipe Up/Down
///    switching across ALL content sections without waking or popping up the native playback controls HUD.
/// 2. Siri Remote LEFT/RIGHT quick seek (±15s) when playback controls are hidden.
/// 3. Full explicit HUD access on Select (OK/Enter) or Play/Pause while preserving normal D-pad navigation
///    whenever the native transport bar is intentionally visible.
final class TvSeekableAVPlayerViewController: AVPlayerViewController, UIGestureRecognizerDelegate {
    var onQuickSeek: ((Int) -> Void)?
    var onSilentSwitch: ((Int) -> Void)?
    var onRestoreNativeControls: (() -> Void)?
    var isModalOpen: Bool = false
    var suppressNativeControls: Bool = false {
        didSet {
            let wantControls = !suppressNativeControls
            if showsPlaybackControls != wantControls {
                showsPlaybackControls = wantControls
            }
        }
    }

    private var swallowedSilentPressTypes: Set<UIPress.PressType> = []
    private var swipeUpRecognizer: UISwipeGestureRecognizer?
    private var swipeDownRecognizer: UISwipeGestureRecognizer?

    override func viewDidLoad() {
        super.viewDidLoad()

        let upSwipe = UISwipeGestureRecognizer(target: self, action: #selector(handleSilentSwipeUp))
        upSwipe.direction = .up
        upSwipe.delegate = self
        view.addGestureRecognizer(upSwipe)
        swipeUpRecognizer = upSwipe

        let downSwipe = UISwipeGestureRecognizer(target: self, action: #selector(handleSilentSwipeDown))
        downSwipe.direction = .down
        downSwipe.delegate = self
        view.addGestureRecognizer(downSwipe)
        swipeDownRecognizer = downSwipe
    }

    @objc private func handleSilentSwipeUp() {
        guard !isModalOpen, !isControlFocused || suppressNativeControls else { return }
        triggerSilentSwitch(delta: 1)
    }

    @objc private func handleSilentSwipeDown() {
        guard !isModalOpen, !isControlFocused || suppressNativeControls else { return }
        triggerSilentSwitch(delta: -1)
    }

    private func triggerSilentSwitch(delta: Int) {
        suppressNativeControls = true
        if showsPlaybackControls {
            showsPlaybackControls = false
        }
        onSilentSwitch?(delta)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === swipeUpRecognizer || gestureRecognizer === swipeDownRecognizer {
            return !isModalOpen && (!isControlFocused || suppressNativeControls)
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === swipeUpRecognizer || gestureRecognizer === swipeDownRecognizer {
            return false
        }
        return false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if (gestureRecognizer === swipeUpRecognizer || gestureRecognizer === swipeDownRecognizer),
           otherGestureRecognizer !== swipeUpRecognizer,
           otherGestureRecognizer !== swipeDownRecognizer,
           !isModalOpen,
           (!isControlFocused || suppressNativeControls) {
            if otherGestureRecognizer is UISwipeGestureRecognizer {
                return true
            }
            let clsName = NSStringFromClass(type(of: otherGestureRecognizer))
            if clsName.contains("Swipe") || clsName.contains("InfoPanel") {
                return true
            }
        }
        return false
    }

    private var isControlFocused: Bool {
        if suppressNativeControls || !showsPlaybackControls { return false }
        guard let focused = UIScreen.main.focusedView else { return false }
        if focused is UIControl { return true }
        let clsName = NSStringFromClass(type(of: focused))
        if clsName.contains("Transport") || clsName.contains("Button") || clsName.contains("Bar") || clsName.contains("Menu") || clsName.contains("Scrub") || clsName.contains("InfoPanel") {
            return true
        }
        return false
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !isModalOpen, let press = presses.first {
            let isChannelKey = (press.type == .pageUp || press.type == .pageDown)
            let isUpDownArrow = (press.type == .upArrow || press.type == .downArrow)
            if isChannelKey || (isUpDownArrow && (!isControlFocused || suppressNativeControls)) {
                let delta = (press.type == .upArrow || press.type == .pageUp) ? 1 : -1
                swallowedSilentPressTypes.insert(press.type)
                triggerSilentSwitch(delta: delta)
                return
            }

            if suppressNativeControls && (press.type == .select || press.type == .playPause) {
                suppressNativeControls = false
                showsPlaybackControls = true
                onRestoreNativeControls?()
                super.pressesBegan(presses, with: event)
                return
            }

            if !requiresLinearPlayback && (!isControlFocused || suppressNativeControls) {
                if press.type == .leftArrow {
                    onQuickSeek?(-1)
                    return
                } else if press.type == .rightArrow {
                    onQuickSeek?(1)
                    return
                }
            }
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let press = presses.first, swallowedSilentPressTypes.contains(press.type) {
            swallowedSilentPressTypes.remove(press.type)
            return
        }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let press = presses.first, swallowedSilentPressTypes.contains(press.type) {
            swallowedSilentPressTypes.remove(press.type)
            return
        }
        super.pressesCancelled(presses, with: event)
    }
}

struct TvAVPlayerRepresentable: UIViewControllerRepresentable {
    let player: AVPlayer
    let isLiveStream: Bool
    let isModalOpen: Bool
    let suppressNativeControls: Bool
    let availableQualities: [StreamQualityOption]
    let selectedQuality: StreamQualityOption
    let detectedResolutionLabel: String?
    let availableSubtitles: [TvSubtitleTrackOption]
    let selectedSubtitleId: String
    let availableAudios: [TvAudioTrackOption]
    let selectedAudioId: String
    let playbackRate: Float
    let canGoPrevious: Bool
    let canGoNext: Bool
    let listMenuTitle: String
    let suggestCinema1To6Fallback: Bool
    let onSelectQuality: (StreamQualityOption) -> Void
    let onSelectSubtitle: (String) -> Void
    let onSelectAudio: (String) -> Void
    let onSelectSpeed: (Float) -> Void
    let onOpenAudioSub: () -> Void
    let onOpenList: () -> Void
    let onOpenCinema1To6Fallback: () -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onSilentSwitch: (Int) -> Void
    let onRestoreNativeControls: () -> Void
    let onQuickSeek: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> TvSeekableAVPlayerViewController {
        let vc = TvSeekableAVPlayerViewController()
        vc.player = player
        vc.suppressNativeControls = suppressNativeControls
        vc.showsPlaybackControls = !suppressNativeControls
        vc.requiresLinearPlayback = isLiveStream
        vc.isModalOpen = isModalOpen
        vc.onSilentSwitch = onSilentSwitch
        vc.onRestoreNativeControls = onRestoreNativeControls
        vc.onQuickSeek = onQuickSeek
        applyCustomMenus(to: vc, coordinator: context.coordinator)
        return vc
    }

    func updateUIViewController(_ uiViewController: TvSeekableAVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
        if uiViewController.requiresLinearPlayback != isLiveStream {
            uiViewController.requiresLinearPlayback = isLiveStream
        }
        uiViewController.isModalOpen = isModalOpen
        if uiViewController.suppressNativeControls != suppressNativeControls {
            uiViewController.suppressNativeControls = suppressNativeControls
        }
        let wantControls = !suppressNativeControls
        if uiViewController.showsPlaybackControls != wantControls {
            uiViewController.showsPlaybackControls = wantControls
        }
        uiViewController.onSilentSwitch = onSilentSwitch
        uiViewController.onRestoreNativeControls = onRestoreNativeControls
        uiViewController.onQuickSeek = onQuickSeek
        applyCustomMenus(to: uiViewController, coordinator: context.coordinator)
    }

    private func applyCustomMenus(to vc: AVPlayerViewController, coordinator: Coordinator) {
        let qIds = availableQualities.map(\.id).joined(separator: ",")
        let subSig = availableSubtitles.map { "\($0.id):\($0.label)" }.joined(separator: ",")
        let audSig = availableAudios.map { "\($0.id):\($0.label)" }.joined(separator: ",")
        let rateSig = String(format: "%.2f", playbackRate)
        let sigParts: [String] = [
            qIds,
            selectedQuality.id,
            detectedResolutionLabel ?? "",
            subSig,
            selectedSubtitleId,
            audSig,
            selectedAudioId,
            rateSig,
            String(canGoPrevious),
            String(canGoNext),
            listMenuTitle,
            String(suggestCinema1To6Fallback)
        ]
        let sig = sigParts.joined(separator: "|")
        guard coordinator.lastMenuSignature != sig else { return }
        coordinator.lastMenuSignature = sig

        // Standardized Resolution Badge (UHD 4K / QHD 2K / FHD 1080p / HD 720p / SD 480p — never "HD 4K"!)
        let activeQualityLabel: String = {
            if selectedQuality.id == "auto" {
                if let det = detectedResolutionLabel, !det.isEmpty { return det }
                return "Độ phân giải"
            }
            return SubtitleSanitizer.formatResolutionBadge(fromLabel: selectedQuality.shortLabel)
        }()

        let qualityActions: [UIAction] = availableQualities.map { opt in
            let title: String
            if opt.id == "auto", let det = detectedResolutionLabel, !det.isEmpty {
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

        // Unified Android-Parity "Âm thanh & Sub" Transport Bar Action (opens 2-tab glassmorphic modal)
        let audioSubAction = UIAction(
            title: "Âm thanh & Sub",
            image: UIImage(systemName: "captions.bubble.fill")
        ) { _ in
            onOpenAudioSub()
        }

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

        // Always-accessible ≡ transport bar button for "Chọn tập" (series) / "Danh sách phim" (single-ep <= 160 window)
        let listAction = UIAction(
            title: listMenuTitle,
            image: UIImage(systemName: "list.bullet")
        ) { _ in
            onOpenList()
        }

        var items: [UIMenuElement] = [listAction, qualityMenu, audioSubAction, speedMenu]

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
                image: UIImage(systemName: "arrow.left.arrow.right"),
                children: navActions
            ))
        }

        if suggestCinema1To6Fallback {
            items.append(UIAction(
                title: "Chuyển sang bản ở Rạp 1–6",
                image: UIImage(systemName: "arrow.triangle.swap")
            ) { _ in
                onOpenCinema1To6Fallback()
            })
        }

        vc.transportBarCustomMenuItems = items
    }

    final class Coordinator {
        var lastMenuSignature: String = ""
    }
}

/// Siri-Remote-accessible single-episode / channel list sheet (<= 160 centered window).
struct TvPlayerListSheet: View {
    let title: String
    let channels: [ChannelItem]
    let currentChannelId: String
    let onPickChannel: (ChannelItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedChId: String?

    var body: some View {
        ZStack {
            TvTheme.pickerBg.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 20) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 60, height: 60)
                    }
                    .buttonStyle(TvFocusCardStyle(cornerRadius: 30))

                    Text(title)
                        .font(.title2.weight(.bold))
                        .foregroundColor(.white)

                    Spacer()
                }
                .focusSection()

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            ForEach(channels) { ch in
                                let active = (ch.id == currentChannelId)
                                Button {
                                    onPickChannel(ch)
                                } label: {
                                    HStack(spacing: 16) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(SubtitleSanitizer.cleanMovieTitle(ch.name))
                                                .font(.headline.weight(.semibold))
                                                .foregroundColor(.white)
                                                .lineLimit(2)
                                            let sub = SubtitleSanitizer.sanitizeCastSubtitle(ch.group)
                                            if !sub.isEmpty {
                                                Text(sub)
                                                    .font(.caption)
                                                    .foregroundColor(TvTheme.textSecondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                        if active {
                                            Image(systemName: "play.fill")
                                                .foregroundColor(TvTheme.skyBlue)
                                        }
                                    }
                                    .padding(.horizontal, 24)
                                    .padding(.vertical, 18)
                                }
                                .buttonStyle(TvFocusCardStyle(active: active, cornerRadius: 16, focusScale: 1.02))
                                .focused($focusedChId, equals: ch.id)
                                .id(ch.id)
                            }
                        }
                        .padding(.vertical, 12)
                        .padding(.horizontal, 12)
                    }
                    .focusSection()
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                            proxy.scrollTo(currentChannelId, anchor: .center)
                            focusedChId = currentChannelId
                        }
                    }
                }
            }
            .padding(.horizontal, 60)
            .padding(.vertical, 38)
        }
        .onExitCommand { dismiss() }
        .preferredColorScheme(.dark)
    }
}
