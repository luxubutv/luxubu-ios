import SwiftUI
import AVKit
import AVFoundation
import MediaPlayer
import WebKit
import UIKit

enum VideoScaleMode: Int, CaseIterable {
    case fit = 0
    case fill = 1
    case stretch = 2

    var videoGravity: AVLayerVideoGravity {
        switch self {
        case .fit: return .resizeAspect
        case .fill: return .resizeAspectFill
        case .stretch: return .resize
        }
    }

    var shortLabel: String {
        switch self {
        case .fit: return "Vừa"
        case .fill: return "Full"
        case .stretch: return "Đầy"
        }
    }

    var toastLabel: String {
        switch self {
        case .fit: return "Tỷ lệ: Vừa màn hình"
        case .fill: return "Tỷ lệ: Toàn màn hình (Lấp đầy)"
        case .stretch: return "Tỷ lệ: Kéo giãn đầy khung"
        }
    }

    var iconName: String {
        switch self {
        case .fit: return "arrow.up.left.and.arrow.down.right"
        case .fill: return "arrow.down.right.and.arrow.up.left"
        case .stretch: return "rectangle.arrowtriangle.2.outward"
        }
    }

    func next() -> VideoScaleMode {
        let all = Self.allCases
        return all[(self.rawValue + 1) % all.count]
    }
}

enum PlayerPickerKind: Equatable {
    case quality
    case audioSub
    case speed
}

struct MediaTrackOption: Identifiable, Hashable {
    let id: String
    let label: String
    let option: AVMediaSelectionOption?

    static func == (lhs: MediaTrackOption, rhs: MediaTrackOption) -> Bool {
        lhs.id == rhs.id && lhs.label == rhs.label
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(label)
    }
}

@MainActor
enum OrientationHelper {
    static func toggleOrientation() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            return
        }
        let isLandscape = scene.interfaceOrientation.isLandscape
        if #available(iOS 16.0, *) {
            let mask: UIInterfaceOrientationMask = isLandscape ? .portrait : .landscapeRight
            let prefs = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: mask)
            scene.requestGeometryUpdate(prefs) { _ in }
            if let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController {
                root.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
        } else {
            let target: UIInterfaceOrientation = isLandscape ? .portrait : .landscapeRight
            UIDevice.current.setValue(target.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }
}

/// Hidden MPVolumeView bridge for smooth vertical right-edge swipe volume adjustment on iOS.
@MainActor
final class SystemVolumeBridge {
    static let shared = SystemVolumeBridge()
    private let volumeView: MPVolumeView

    private init() {
        let v = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 1, height: 1))
        v.clipsToBounds = true
        self.volumeView = v
    }

    var currentVolume: Float {
        if let slider = volumeSlider {
            return slider.value
        }
        return AVAudioSession.sharedInstance().outputVolume
    }

    func setVolume(_ value: Float) {
        let clamped = max(0, min(1, value))
        if let slider = volumeSlider {
            slider.value = clamped
            slider.sendActions(for: .valueChanged)
        }
    }

    private var volumeSlider: UISlider? {
        for sub in volumeView.subviews {
            if let s = sub as? UISlider { return s }
        }
        return nil
    }
}

struct PlayerScreen: View {
    let request: PlaybackRequest
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @StateObject private var controller = NativePlayerController()
    @State private var currentChannel: ChannelItem
    @State private var currentSourceId: String
    @State private var currentMovieKey: String
    @State private var episodes: [EpisodeItem]
    @State private var currentEpIndex: Int
    @State private var isFav: Bool = false
    @State private var showDrawer: Bool = false
    @State private var showEpisodePicker: Bool = false
    @State private var showCinema1To6Fallback: Bool = false
    @State private var activePicker: PlayerPickerKind? = nil
    @State private var audioSubTab: AudioSubModalTab = .tracks
    @ObservedObject private var subStyleStore = SubtitleStyleStore.shared

    // Android-mobile style auto-hiding HUD & gesture states
    @State private var controlsVisible: Bool = true
    @State private var isLocked: Bool = false
    @State private var lockPromptVisible: Bool = false
    @State private var hideWorkItem: DispatchWorkItem? = nil
    @State private var lockHideWorkItem: DispatchWorkItem? = nil
    @State private var scaleMode: VideoScaleMode = .fit

    // Seekbar dragging, double-tap, edge-swipe brightness/volume & 5s cancelable Auto-Next
    @State private var isScrubbing: Bool = false
    @State private var scrubValue: Double = 0
    @State private var seekFlashText: String? = nil
    @State private var seekFlashOnRight: Bool = true
    @State private var seekFlashWorkItem: DispatchWorkItem? = nil
    @State private var swipeHudIcon: String? = nil
    @State private var swipeHudText: String? = nil
    @State private var swipeStartBrightness: CGFloat? = nil
    @State private var swipeStartVolume: Float? = nil
    @State private var toastMessage: String? = nil
    @State private var toastWorkItem: DispatchWorkItem? = nil
    @State private var lastAutoAdvanceAt: Date = .distantPast
    @State private var autoNextCountdown: Int? = nil
    @State private var autoNextLabel: String = ""
    @State private var autoNextTask: Task<Void, Never>? = nil
    @State private var channelSwitchTask: Task<Void, Never>? = nil

    private let autoHideDelay: TimeInterval = 3.0

    private let speedOptions: [(label: String, rate: Float)] = [
        ("0.5×", 0.5),
        ("0.75×", 0.75),
        ("1× (Chuẩn)", 1.0),
        ("1.25×", 1.25),
        ("1.5×", 1.5),
        ("2×", 2.0)
    ]

    init(request: PlaybackRequest) {
        self.request = request
        _currentChannel = State(initialValue: request.channel)
        _currentSourceId = State(initialValue: request.sourceId)
        _currentMovieKey = State(initialValue: request.movieKey)
        _episodes = State(initialValue: request.episodes)
        _currentEpIndex = State(initialValue: request.currentEpisodeIndex)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // 1. Full-screen edge-to-edge video surface
            if let ytId = controller.youtubeVideoId {
                YoutubeEmbedWebView(
                    videoId: ytId,
                    reloadNonce: controller.youtubeReloadNonce,
                    initialQuality: controller.selectedQuality.id == "auto" ? nil : controller.selectedQuality.id,
                    initialStartSeconds: Int(controller.youtubeReloadStartSeconds),
                    scaleMode: scaleMode,
                    bridge: controller.youtubeBridge,
                    onReady: {
                        controller.handleYoutubeReady()
                        scheduleAutoHide()
                    },
                    onPlaying: {
                        controller.handleYoutubeState(playing: true)
                        scheduleAutoHide()
                    },
                    onPaused: {
                        controller.handleYoutubeState(playing: false)
                    },
                    onTimeUpdate: { cur, dur, playing in
                        controller.handleYoutubeTime(current: cur, duration: dur, playing: playing)
                    },
                    onEnded: {
                        controller.handleYoutubeState(playing: false)
                        controller.onEnded?()
                    },
                    onQualities: { levels, current in
                        controller.handleYoutubeQualities(levels: levels, current: current)
                    },
                    onCaptionsState: { enabled in
                        controller.youtubeCaptionsEnabled = enabled
                    },
                    onUserTap: {
                        handleYoutubeSurfaceTap()
                    }
                )
                .ignoresSafeArea()
            } else if let embedUrl = controller.embed3dUrl {
                ZStack {
                    Embed3dWebView(
                        embedUrl: embedUrl,
                        referer: controller.embed3dReferer,
                        isNguonc: controller.embed3dIsNguonc,
                        reloadNonce: controller.embed3dReloadNonce,
                        scaleMode: scaleMode,
                        bridge: controller.embed3dBridge,
                        onState: { t, d, paused, buffering, ended, hasFrame, vw, vh, levels, curLvl in
                            controller.handleEmbed3dState(
                                current: t,
                                duration: d,
                                paused: paused,
                                buffering: buffering,
                                ended: ended,
                                hasFrame: hasFrame,
                                videoWidth: vw,
                                videoHeight: vh,
                                levels: levels,
                                currentLevel: curLvl
                            )
                            if !paused && !buffering && hasFrame { scheduleAutoHide() }
                        }
                    )
                    .ignoresSafeArea()

                    // Black videoCurtain hiding WebView poster/chrome flash until the first video frame paints
                    if !controller.embed3dHasFrame && controller.errorMessage == nil {
                        Color.black.ignoresSafeArea()
                            .allowsHitTesting(false)
                    }

                    // Native single-tap, double-tap ±10s, and edge-swipe brightness/volume layer
                    gestureCatcherLayer
                }
            } else {
                VideoPlayerLayerView(
                    player: controller.player,
                    scaleMode: scaleMode,
                    pipBridge: controller.pipBridge
                )
                .ignoresSafeArea()

                gestureCatcherLayer
            }

            // 1b. Full-Viewport Letterbox-Safe Custom Subtitle Overlay (decoupled from AVPlayerLayer.videoRect!)
            if !controller.isAirPlayCasting && controller.youtubeVideoId == nil && controller.embed3dUrl == nil {
                ViewportSubtitleOverlayView(
                    lines: controller.activeSubtitleLines,
                    showSamplePreview: (activePicker == .audioSub && audioSubTab == .customize),
                    isTv: false,
                    hudRaisedPadding: (controlsVisible && !isLocked && activePicker == nil) ? 84 : 0
                )
            } else if activePicker == .audioSub && audioSubTab == .customize {
                ViewportSubtitleOverlayView(
                    lines: [],
                    showSamplePreview: true,
                    isTv: false,
                    hudRaisedPadding: 0
                )
            }

            // 2. Double-tap ±10s seek visual ripple feedback
            if let flash = seekFlashText {
                HStack {
                    if seekFlashOnRight { Spacer() }
                    VStack(spacing: 6) {
                        Image(systemName: seekFlashOnRight ? "goforward.10" : "gobackward.10")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundColor(.white)
                        Text(flash)
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .background(Color.black.opacity(0.62))
                    .clipShape(Capsule())
                    .padding(.horizontal, 36)
                    if !seekFlashOnRight { Spacer() }
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // 2b. Vertical edge-swipe Brightness / Volume indicator
            if let sIcon = swipeHudIcon, let sText = swipeHudText {
                VStack(spacing: 6) {
                    Image(systemName: sIcon)
                        .font(.system(size: 26, weight: .bold))
                        .foregroundColor(LxbTheme.skyBlue)
                    Text(sText)
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .background(Color.black.opacity(0.72))
                .overlay(Capsule().stroke(LxbTheme.skyBlue.opacity(0.7), lineWidth: 1.2))
                .clipShape(Capsule())
                .allowsHitTesting(false)
            }

            // 3. Buffering indicator
            if controller.isBuffering && controller.errorMessage == nil {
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

            // 4. Playback error card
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
                    HStack(spacing: 10) {
                        Button("Thử phát lại") {
                            loadCurrentStream()
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .lxbGlassCard(active: true, cornerRadius: 10)

                        if canGoNext {
                            Button("Mục tiếp theo") {
                                goNext()
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .lxbGlassCard(cornerRadius: 10)
                        }
                    }

                    if controller.isFilm4kPlayback && !isLiveStream {
                        Button {
                            openCinema1To6Fallback()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.triangle.swap")
                                Text("Chuyển sang bản ở Rạp 1–6")
                            }
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(LxbTheme.pickerResumeBg)
                            .overlay(Capsule().stroke(LxbTheme.skyBlue, lineWidth: 1.4))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(20)
                .lxbGlassCard(cornerRadius: 14)
                .padding(.horizontal, 24)
            }

            // 5. Locked-screen minimal unlock pill
            if isLocked && lockPromptVisible {
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isLocked = false
                                lockPromptVisible = false
                                controlsVisible = true
                            }
                            showToast("Đã mở khóa cảm ứng")
                            scheduleAutoHide()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 14, weight: .bold))
                                Text("Mở khóa")
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .lxbGlassCard(active: true, cornerRadius: 20)
                        }
                        .padding(.top, 16)
                        .padding(.trailing, 16)
                    }
                    Spacer()
                }
                .transition(.opacity)
            }

            // 6. Auto-hiding Android-style HUD overlay
            hudOverlay
                .opacity((controlsVisible && !isLocked && activePicker == nil && autoNextCountdown == nil) ? 1 : 0)
                .allowsHitTesting(controlsVisible && !isLocked && activePicker == nil && autoNextCountdown == nil)
                .animation(.easeInOut(duration: 0.22), value: controlsVisible)
                .animation(.easeInOut(duration: 0.2), value: isLocked)
                .animation(.easeInOut(duration: 0.16), value: activePicker != nil)

            // 6b. Floating Cinema 1-6 Smart Fallback pill when Film4k source is severely broken (zero technical toasts!)
            if controller.suggestCinema1To6Fallback && !isLiveStream && !isLocked && activePicker == nil && autoNextCountdown == nil && controller.errorMessage == nil {
                VStack {
                    Spacer()
                    HStack {
                        Button {
                            openCinema1To6Fallback()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.triangle.swap")
                                    .font(.system(size: 12, weight: .bold))
                                Text("Chuyển sang bản ở Rạp 1–6")
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(LxbTheme.pickerResumeBg.opacity(0.95))
                            .overlay(Capsule().stroke(LxbTheme.skyBlue, lineWidth: 1.4))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, controlsVisible ? 98 : 24)
                }
                .transition(.opacity)
            }

            // 6c. 5-Second Cancelable Auto-Next Overlay
            if let sec = autoNextCountdown {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Phát tiếp sau \(sec) giây")
                                .font(.caption.weight(.bold))
                                .foregroundColor(LxbTheme.skyBlue)
                            Text(autoNextLabel)
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.white)
                                .lineLimit(2)
                            HStack(spacing: 10) {
                                Button {
                                    executeAutoNextNow()
                                } label: {
                                    Label("Phát ngay", systemImage: "play.fill")
                                        .font(.caption.weight(.bold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(LxbTheme.pickerResumeBg)
                                        .overlay(Capsule().stroke(LxbTheme.skyBlue, lineWidth: 1.2))
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    cancelAutoNext()
                                } label: {
                                    Text("Hủy")
                                        .font(.caption.weight(.bold))
                                        .foregroundColor(.white.opacity(0.85))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(Color.white.opacity(0.14))
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: 300, alignment: .leading)
                        .lxbGlassCard(active: true, cornerRadius: 16)
                        .padding(.trailing, 18)
                        .padding(.bottom, 26)
                    }
                }
                .transition(.opacity)
            }

            // 7. In-Player Glass Picker Modal (Resolution, Unified 2-Tab Audio & Sub, Speed)
            if let picker = activePicker {
                if picker == .audioSub {
                    AudioSubModalView(
                        isTv: false,
                        isEmbed3dServerPicker: controller.embed3dUrl != nil,
                        audioTracks: controller.unifiedAudioTrackItems,
                        selectedAudioId: controller.selectedAudioTrackId,
                        subtitleTracks: controller.unifiedSubtitleTrackItems,
                        selectedSubtitleId: controller.selectedSubtitleTrackId,
                        initialTab: audioSubTab,
                        onSelectAudio: { trackId in
                            if let track = controller.availableAudioTracks.first(where: { $0.id == trackId }) {
                                controller.selectAudioTrack(track)
                                showToast(controller.embed3dUrl != nil ? "Đang chuyển: \(track.label)" : "Âm thanh: \(track.label)")
                            }
                        },
                        onSelectSubtitle: { subId in
                            if controller.youtubeVideoId != nil {
                                let enable = (subId != "off")
                                controller.setYoutubeCaptions(enabled: enable)
                                showToast(enable ? "Phụ đề YouTube: Bật" : "Phụ đề YouTube: Tắt")
                            } else {
                                let label = controller.selectSubtitleById(subId)
                                showToast("Phụ đề: \(label)")
                            }
                        },
                        onTabChanged: { tab in
                            audioSubTab = tab
                        },
                        onClose: {
                            closePicker()
                        }
                    )
                    .transition(.opacity)
                } else {
                    pickerOverlay(for: picker)
                        .transition(.opacity)
                }
            }

            // 8. Brief action toast
            if let toast = toastMessage {
                VStack {
                    Text(toast)
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.78))
                        .overlay(
                            Capsule().stroke(LxbTheme.accentCyan.opacity(0.65), lineWidth: 1)
                        )
                        .clipShape(Capsule())
                        .padding(.top, 58)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .statusBar(hidden: true)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            isFav = KeychainStore.shared.isFavorite(channel: currentChannel)
            controller.onEnded = {
                startAutoNextCountdownIfPossible()
            }
            loadCurrentStream()
            showControlsAndResetTimer()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            cancelAutoNext()
            channelSwitchTask?.cancel()
            cancelAllTimers()
            controller.stopAndSave()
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
        .onChange(of: controller.isPlaying) { playing in
            if playing {
                if controlsVisible && !isScrubbing && !showDrawer && !showEpisodePicker && activePicker == nil {
                    scheduleAutoHide()
                }
            } else if !controller.isBuffering && activePicker == nil && autoNextCountdown == nil {
                hideWorkItem?.cancel()
                withAnimation(.easeInOut(duration: 0.2)) {
                    controlsVisible = true
                }
            }
        }
        .onChange(of: showDrawer) { open in
            if open { hideWorkItem?.cancel() } else { scheduleAutoHide() }
        }
        .onChange(of: showEpisodePicker) { open in
            if open { hideWorkItem?.cancel() } else { scheduleAutoHide() }
        }
        .onChange(of: controller.airPlayStatusToast) { msg in
            if let msg, !msg.isEmpty {
                showToast(msg)
                controller.airPlayStatusToast = nil
            }
        }
        .onChange(of: subStyleStore.style.delayMs) { _ in
            controller.refreshActiveSubtitleLinesNow()
        }
        .onChange(of: activePicker) { picker in
            if picker != nil { hideWorkItem?.cancel() } else { scheduleAutoHide() }
        }
        .fullScreenCover(isPresented: $showEpisodePicker) {
            EpisodesSheetView(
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
                    cancelAutoNext()
                    currentEpIndex = idx
                    loadCurrentStream()
                }
            )
        }
        .sheet(isPresented: $showDrawer) {
            let windowed = SubtitleSanitizer.centeredChannelWindow(
                request.siblingChannels.isEmpty ? [currentChannel] : request.siblingChannels,
                currentId: currentChannel.id,
                maxCount: 160
            )
            PlayerListSheet(
                title: request.isMovie ? "Danh sách phim" : "Danh sách kênh / mục",
                channels: windowed,
                currentChannelId: currentChannel.id,
                onPickChannel: { ch in
                    showDrawer = false
                    cancelAutoNext()
                    switchToChannel(ch)
                }
            )
        }
        .sheet(isPresented: $showCinema1To6Fallback) {
            Cinema1To6FallbackSheet(
                initialQuery: SubtitleSanitizer.extractFallbackSearchQuery(currentChannel.name),
                onSelectMovie: { ch, detail in
                    cancelAutoNext()
                    currentChannel = ch
                    currentMovieKey = KeychainStore.shared.channelKey(ch)
                    episodes = detail.episodes
                    currentEpIndex = 0
                    isFav = KeychainStore.shared.isFavorite(channel: ch)
                    controller.resetEmbed3dServerSelection()
                    appState.recordWatched(ch, sourceId: currentSourceId)
                    loadCurrentStream()
                }
            )
        }
    }

    // MARK: - Stream Classification

    private var isLiveStream: Bool {
        if request.isTivi { return true }
        if request.isSports && !currentChannel.isSportsSeekable { return true }
        return false
    }

    private var isSeekableContent: Bool {
        if isLiveStream { return false }
        if controller.isYoutubeStream || controller.youtubeVideoId != nil || controller.embed3dUrl != nil || request.isYoutube { return true }
        if episodes.count > 0 || request.isMovie { return true }
        if currentChannel.isSportsSeekable { return true }
        if controller.duration.isFinite && controller.duration > 15 { return true }
        return false
    }

    // MARK: - Gesture Layer (Tap toggle HUD, Double-tap ±10s, Vertical edge-swipe Brightness/Volume)

    private var gestureCatcherLayer: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: geo.size.width * 0.35, height: geo.size.height)
                    .onTapGesture(count: 2) {
                        handleDoubleTapSeek(seconds: -10, isRight: false)
                    }
                    .onTapGesture(count: 1) {
                        handleSingleTapSurface()
                    }
                    .gesture(
                        DragGesture(minimumDistance: 22)
                            .onChanged { value in
                                guard !isLocked, abs(value.translation.height) > abs(value.translation.width) * 1.2 else { return }
                                if swipeStartBrightness == nil {
                                    swipeStartBrightness = UIScreen.main.brightness
                                }
                                let delta = -value.translation.height / max(220, geo.size.height * 0.7)
                                let next = max(0.02, min(1.0, (swipeStartBrightness ?? UIScreen.main.brightness) + delta))
                                UIScreen.main.brightness = next
                                swipeHudIcon = "sun.max.fill"
                                swipeHudText = "Độ sáng \(Int((next * 100).rounded()))%"
                            }
                            .onEnded { _ in
                                swipeStartBrightness = nil
                                swipeHudIcon = nil
                                swipeHudText = nil
                            }
                    )

                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: geo.size.width * 0.30, height: geo.size.height)
                    .onTapGesture(count: 2) {
                        guard !isLocked else { flashLockPrompt(); return }
                        controller.togglePlayPause()
                        showControlsAndResetTimer()
                    }
                    .onTapGesture(count: 1) {
                        handleSingleTapSurface()
                    }

                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: geo.size.width * 0.35, height: geo.size.height)
                    .onTapGesture(count: 2) {
                        handleDoubleTapSeek(seconds: 10, isRight: true)
                    }
                    .onTapGesture(count: 1) {
                        handleSingleTapSurface()
                    }
                    .gesture(
                        DragGesture(minimumDistance: 22)
                            .onChanged { value in
                                guard !isLocked, abs(value.translation.height) > abs(value.translation.width) * 1.2 else { return }
                                if swipeStartVolume == nil {
                                    swipeStartVolume = SystemVolumeBridge.shared.currentVolume
                                }
                                let delta = Float(-value.translation.height / max(220, geo.size.height * 0.7))
                                let next = max(0.0, min(1.0, (swipeStartVolume ?? SystemVolumeBridge.shared.currentVolume) + delta))
                                SystemVolumeBridge.shared.setVolume(next)
                                swipeHudIcon = next <= 0.01 ? "speaker.slash.fill" : "speaker.wave.2.fill"
                                swipeHudText = "Âm lượng \(Int((next * 100).rounded()))%"
                            }
                            .onEnded { _ in
                                swipeStartVolume = nil
                                swipeHudIcon = nil
                                swipeHudText = nil
                            }
                    )
            }
        }
        .ignoresSafeArea()
    }

    // MARK: - HUD Overlay

    private var hudOverlay: some View {
        ZStack {
            if !controller.isBuffering && controller.errorMessage == nil {
                centerControlsOverlay
            }

            VStack(spacing: 0) {
                topOverlayBar
                Spacer(minLength: 0)
                bottomControlBar
            }
        }
    }

    private var centerControlsOverlay: some View {
        HStack(spacing: isSeekableContent ? 22 : 34) {
            Button {
                goPrevious()
                showControlsAndResetTimer()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(canGoPrevious ? .white : .white.opacity(0.32))
                    .frame(width: 46, height: 46)
                    .background(Color.black.opacity(0.48))
                    .clipShape(Circle())
            }
            .disabled(!canGoPrevious)

            if isSeekableContent {
                Button {
                    controller.seekRelative(seconds: -10)
                    flashSeekOverlay(text: "-10 giây", isRight: false)
                    showControlsAndResetTimer()
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 50, height: 50)
                        .background(Color.black.opacity(0.48))
                        .clipShape(Circle())
                }
            }

            Button {
                controller.togglePlayPause()
                showControlsAndResetTimer()
            } label: {
                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 66, height: 66)
                    .background(Color.black.opacity(0.58))
                    .overlay(Circle().stroke(LxbTheme.accentCyan.opacity(0.75), lineWidth: 1.6))
                    .clipShape(Circle())
            }

            if isSeekableContent {
                Button {
                    controller.seekRelative(seconds: 10)
                    flashSeekOverlay(text: "+10 giây", isRight: true)
                    showControlsAndResetTimer()
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 50, height: 50)
                        .background(Color.black.opacity(0.48))
                        .clipShape(Circle())
                }
            }

            Button {
                goNext()
                showControlsAndResetTimer()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(canGoNext ? .white : .white.opacity(0.32))
                    .frame(width: 46, height: 46)
                    .background(Color.black.opacity(0.48))
                    .clipShape(Circle())
            }
            .disabled(!canGoNext)
        }
        .padding(.horizontal, 12)
    }

    private var sanitizedSubtitle: String {
        SubtitleSanitizer.sanitizeCastSubtitle(currentChannel.group)
    }

    private var topOverlayBar: some View {
        HStack(spacing: 8) {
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
                HStack(spacing: 6) {
                    Text(displayTitle)
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if isLiveStream && controller.isPlaying {
                        HStack(spacing: 4) {
                            Circle().fill(Color.green).frame(width: 6, height: 6)
                            Text("TRỰC TIẾP")
                                .font(.system(size: 9.5, weight: .heavy))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.28))
                        .overlay(Capsule().stroke(Color.green.opacity(0.75), lineWidth: 1))
                        .clipShape(Capsule())
                    }
                }
                if !sanitizedSubtitle.isEmpty {
                    Text(sanitizedSubtitle)
                        .font(.caption2)
                        .foregroundColor(LxbTheme.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            // Touch lock button
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isLocked = true
                    controlsVisible = false
                }
                hideWorkItem?.cancel()
                flashLockPrompt()
            } label: {
                Image(systemName: "lock.open")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .lxbGlassCard(cornerRadius: 10)
            }

            // Native AirPlay picker (native AVPlayer only)
            if controller.youtubeVideoId == nil && controller.embed3dUrl == nil {
                AirPlayButtonView()
                    .frame(width: 34, height: 34)
                    .lxbGlassCard(cornerRadius: 10)
            }

            // Native Picture-in-Picture (hidden on WebView / Embed3D / YouTube WebView!)
            if controller.youtubeVideoId == nil && controller.embed3dUrl == nil && controller.pipBridge.isSupported {
                Button {
                    controller.pipBridge.togglePiP()
                    showControlsAndResetTimer()
                } label: {
                    Image(systemName: "pip.enter")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .lxbGlassCard(cornerRadius: 10)
                }
            }

            Button {
                isFav = appState.toggleFavorite(currentChannel, sourceId: currentSourceId)
                showToast(isFav ? "Đã thêm vào Yêu thích" : "Đã bỏ khỏi Yêu thích")
                showControlsAndResetTimer()
            } label: {
                Image(systemName: isFav ? "star.fill" : "star")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(isFav ? .yellow : .white)
                    .frame(width: 34, height: 34)
                    .lxbGlassCard(cornerRadius: 10)
            }

            // Always-visible ≡ button: routes to "Chọn tập" (>=2 eps) or "Danh sách phim" (single-ep <= 160 window)
            Button {
                if episodes.count >= 2 {
                    showEpisodePicker = true
                } else {
                    showDrawer = true
                }
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .lxbGlassCard(cornerRadius: 10)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 16)
        .background(
            LinearGradient(
                gradient: Gradient(colors: [Color.black.opacity(0.84), Color.black.opacity(0.35), Color.clear]),
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        )
    }

    private var bottomControlBar: some View {
        VStack(spacing: 8) {
            // Seekbar ONLY on VOD / Cinemas / YouTube / Highlights / Full Match — NEVER on Live TV or Live Sports!
            if !isLiveStream && isSeekableContent && controller.duration > 0 {
                HStack(spacing: 10) {
                    Text(SubtitleSanitizer.formatClock(seconds: isScrubbing ? scrubValue : controller.currentTime))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white)
                        .frame(minWidth: 46, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { isScrubbing ? scrubValue : min(controller.currentTime, controller.duration) },
                            set: { val in
                                scrubValue = val
                            }
                        ),
                        in: 0...max(1, controller.duration),
                        onEditingChanged: { editing in
                            if editing {
                                isScrubbing = true
                                scrubValue = controller.currentTime
                                hideWorkItem?.cancel()
                            } else {
                                controller.seekTo(seconds: scrubValue)
                                isScrubbing = false
                                scheduleAutoHide()
                            }
                        }
                    )
                    .tint(LxbTheme.skyBlue)

                    Text(SubtitleSanitizer.formatClock(seconds: controller.duration))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(LxbTheme.textSecondary)
                        .frame(minWidth: 46, alignment: .trailing)
                }
                .padding(.horizontal, 14)
            }

            HStack(spacing: 8) {
                // Far-left utility: Reload stream
                Button {
                    loadCurrentStream()
                    showToast("Đang tải lại luồng phát...")
                    showControlsAndResetTimer()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .lxbGlassCard(cornerRadius: 10)
                }

                Spacer(minLength: 4)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        // 1. Standardized Resolution Badge (UHD 4K / QHD 2K / FHD 1080p / HD 720p / SD 480p / Auto)
                        Button {
                            openPicker(.quality)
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

                        // 2. Unified Android-Parity "Âm thanh & Sub" Button (merges Phụ đề + Âm thanh into ONE compact control)
                        Button {
                            audioSubTab = .tracks
                            openPicker(.audioSub)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: controller.embed3dUrl != nil ? "server.rack" : "captions.bubble.fill")
                                    .font(.system(size: 12, weight: .bold))
                                Text("Âm thanh & Sub")
                                    .font(.caption.weight(.bold))
                                    .lineLimit(1)
                            }
                            .foregroundColor(isAudioSubHighlighted ? LxbTheme.accentCyan : .white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .lxbGlassCard(active: isAudioSubHighlighted, cornerRadius: 10)
                        }

                        // 4. Playback Speed (1×)
                        Button {
                            openPicker(.speed)
                        } label: {
                            Text(speedButtonLabel)
                                .font(.caption.weight(.bold))
                                .foregroundColor(abs(controller.playbackRate - 1.0) > 0.01 ? LxbTheme.accentCyan : .white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .lxbGlassCard(active: abs(controller.playbackRate - 1.0) > 0.01, cornerRadius: 10)
                        }

                        // 5. Aspect Ratio / Fit (Vừa / Full / Đầy)
                        Button {
                            scaleMode = scaleMode.next()
                            if controller.youtubeVideoId != nil {
                                controller.youtubeBridge.setScale(scaleMode.rawValue)
                            }
                            showToast(scaleMode.toastLabel)
                            showControlsAndResetTimer()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: scaleMode.iconName)
                                    .font(.system(size: 12, weight: .bold))
                                Text(scaleMode.shortLabel)
                                    .font(.caption.weight(.bold))
                                    .lineLimit(1)
                            }
                            .foregroundColor(scaleMode == .fit ? .white : LxbTheme.accentCyan)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .lxbGlassCard(active: scaleMode != .fit, cornerRadius: 10)
                        }

                        // 6. Rotate / Landscape (iPhone & iPad)
                        Button {
                            OrientationHelper.toggleOrientation()
                            showControlsAndResetTimer()
                        } label: {
                            Image(systemName: "rotate.right")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .lxbGlassCard(cornerRadius: 10)
                        }
                    }
                    .padding(.vertical, 1)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
        }
        .padding(.top, 16)
        .padding(.bottom, 12)
        .background(
            LinearGradient(
                gradient: Gradient(colors: [Color.clear, Color.black.opacity(0.45), Color.black.opacity(0.88)]),
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private var isAudioSubHighlighted: Bool {
        if controller.youtubeVideoId != nil { return controller.youtubeCaptionsEnabled }
        return controller.selectedSubtitleTrackId != "off"
    }

    // MARK: - In-Player Glass Picker Modal

    private func openPicker(_ kind: PlayerPickerKind) {
        hideWorkItem?.cancel()
        withAnimation(.easeInOut(duration: 0.16)) {
            activePicker = kind
        }
    }

    private func closePicker() {
        withAnimation(.easeInOut(duration: 0.16)) {
            activePicker = nil
        }
        showControlsAndResetTimer()
    }

    @ViewBuilder
    private func pickerOverlay(for kind: PlayerPickerKind) -> some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture { closePicker() }

            VStack(spacing: 0) {
                HStack {
                    Text(pickerTitle(for: kind))
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                    Spacer()
                    Button {
                        closePicker()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundColor(LxbTheme.textSecondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().background(Color.white.opacity(0.14))

                ScrollView {
                    VStack(spacing: 6) {
                        switch kind {
                        case .quality:
                            ForEach(controller.availableQualities) { opt in
                                let selected = (opt.id == controller.selectedQuality.id)
                                pickerRow(title: qualityMenuTitle(for: opt), selected: selected) {
                                    let res = controller.selectQuality(opt)
                                    closePicker()
                                    if let msg = res {
                                        showToast(msg)
                                    } else {
                                        showToast("Độ phân giải: \(opt.label)")
                                    }
                                }
                            }
                            if controller.youtubeVideoId == nil && controller.availableQualities.count <= 1 {
                                Text("Luồng phát này chỉ cung cấp 1 chất lượng gốc (\(controller.detectedResolutionLabel ?? "Gốc")).")
                                    .font(.caption2)
                                    .foregroundColor(LxbTheme.textSecondary)
                                    .multilineTextAlignment(.center)
                                    .padding(.top, 4)
                                    .padding(.horizontal, 8)
                            }

                        case .audioSub:
                            EmptyView()

                        case .speed:
                            ForEach(speedOptions, id: \.rate) { item in
                                pickerRow(title: item.label, selected: abs(controller.playbackRate - item.rate) < 0.01) {
                                    controller.setPlaybackSpeed(item.rate)
                                    closePicker()
                                    showToast("Tốc độ phát: \(item.label)")
                                }
                            }
                        }
                    }
                    .padding(12)
                }
                .frame(maxHeight: 260)
            }
            .frame(maxWidth: 320)
            .lxbGlassCard(active: true, cornerRadius: 16)
            .padding(.horizontal, 24)
        }
    }

    private func pickerTitle(for kind: PlayerPickerKind) -> String {
        switch kind {
        case .quality: return "Chọn độ phân giải"
        case .audioSub: return "Âm thanh & Sub"
        case .speed: return "Tốc độ phát"
        }
    }

    private func pickerRow(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(selected ? .bold : .medium))
                    .foregroundColor(selected ? LxbTheme.accentCyan : .white)
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(LxbTheme.accentCyan)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .lxbGlassCard(active: selected, cornerRadius: 10)
        }
        .buttonStyle(.plain)
    }

    // MARK: - HUD Auto-Hide & Gesture Helpers

    private func handleSingleTapSurface() {
        if isLocked {
            flashLockPrompt()
            return
        }
        if activePicker != nil {
            closePicker()
            return
        }
        if controlsVisible {
            hideWorkItem?.cancel()
            withAnimation(.easeInOut(duration: 0.22)) {
                controlsVisible = false
            }
        } else {
            showControlsAndResetTimer()
        }
    }

    private func handleYoutubeSurfaceTap() {
        handleSingleTapSurface()
    }

    private func handleDoubleTapSeek(seconds: Double, isRight: Bool) {
        guard !isLocked else { flashLockPrompt(); return }
        guard isSeekableContent else {
            handleSingleTapSurface()
            return
        }
        controller.seekRelative(seconds: seconds)
        flashSeekOverlay(text: seconds > 0 ? "+10 giây" : "-10 giây", isRight: isRight)
        if controlsVisible {
            scheduleAutoHide()
        }
    }

    private func showControlsAndResetTimer() {
        withAnimation(.easeInOut(duration: 0.22)) {
            controlsVisible = true
        }
        scheduleAutoHide()
    }

    private func scheduleAutoHide() {
        hideWorkItem?.cancel()
        guard !isLocked, !isScrubbing, !showDrawer, !showEpisodePicker, activePicker == nil, autoNextCountdown == nil, controller.errorMessage == nil else { return }
        if !controller.isPlaying && !controller.isBuffering {
            return
        }
        let work = DispatchWorkItem {
            if !isLocked && !isScrubbing && !showDrawer && !showEpisodePicker && activePicker == nil && autoNextCountdown == nil && controller.errorMessage == nil {
                if controller.isPlaying || controller.isBuffering {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        controlsVisible = false
                    }
                }
            }
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + autoHideDelay, execute: work)
    }

    private func flashLockPrompt() {
        lockHideWorkItem?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) {
            lockPromptVisible = true
        }
        let work = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.22)) {
                lockPromptVisible = false
            }
        }
        lockHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + autoHideDelay, execute: work)
    }

    private func flashSeekOverlay(text: String, isRight: Bool) {
        seekFlashWorkItem?.cancel()
        seekFlashOnRight = isRight
        withAnimation(.easeOut(duration: 0.14)) {
            seekFlashText = text
        }
        let work = DispatchWorkItem {
            withAnimation(.easeIn(duration: 0.22)) {
                seekFlashText = nil
            }
        }
        seekFlashWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85, execute: work)
    }

    private func showToast(_ msg: String) {
        toastWorkItem?.cancel()
        withAnimation(.easeOut(duration: 0.15)) {
            toastMessage = msg
        }
        let work = DispatchWorkItem {
            withAnimation(.easeIn(duration: 0.22)) {
                toastMessage = nil
            }
        }
        toastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    private func cancelAllTimers() {
        hideWorkItem?.cancel(); hideWorkItem = nil
        lockHideWorkItem?.cancel(); lockHideWorkItem = nil
        seekFlashWorkItem?.cancel(); seekFlashWorkItem = nil
        toastWorkItem?.cancel(); toastWorkItem = nil
    }

    private func openCinema1To6Fallback() {
        if controller.isPlaying {
            controller.togglePlayPause()
        }
        showCinema1To6Fallback = true
    }

    // MARK: - Formatting & Navigation Helpers

    private var displayTitle: String {
        let cleanName = SubtitleSanitizer.cleanMovieTitle(currentChannel.name)
        if episodes.indices.contains(currentEpIndex) && episodes.count > 1 {
            let cleanEp = SubtitleSanitizer.sanitizeCastSubtitle(episodes[currentEpIndex].name)
            return cleanEp.isEmpty ? cleanName : "\(cleanName) · \(cleanEp)"
        }
        return cleanName
    }

    private func qualityMenuTitle(for opt: StreamQualityOption) -> String {
        if opt.id == "auto", let det = controller.detectedResolutionLabel, !det.isEmpty {
            return "Tự động (\(det))"
        }
        return opt.label
    }

    private var speedButtonLabel: String {
        if abs(controller.playbackRate - 1.0) < 0.01 { return "1×" }
        if abs(controller.playbackRate - 0.5) < 0.01 { return "0.5×" }
        if abs(controller.playbackRate - 0.75) < 0.01 { return "0.75×" }
        if abs(controller.playbackRate - 1.25) < 0.01 { return "1.25×" }
        if abs(controller.playbackRate - 1.5) < 0.01 { return "1.5×" }
        if abs(controller.playbackRate - 2.0) < 0.01 { return "2×" }
        return String(format: "%.2g×", controller.playbackRate)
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
        cancelAutoNext()
        if episodes.count > 1 && currentEpIndex > 0 {
            currentEpIndex -= 1
            showToast("Đang phát: \(SubtitleSanitizer.sanitizeCastSubtitle(episodes[currentEpIndex].name))")
            loadCurrentStream()
        } else if let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }), idx > 0 {
            switchToChannel(request.siblingChannels[idx - 1])
        }
    }

    private func goNext() {
        cancelAutoNext()
        if episodes.count > 1 && currentEpIndex + 1 < episodes.count {
            currentEpIndex += 1
            showToast("Đang phát: \(SubtitleSanitizer.sanitizeCastSubtitle(episodes[currentEpIndex].name))")
            loadCurrentStream()
        } else if let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }),
                  idx + 1 < request.siblingChannels.count {
            switchToChannel(request.siblingChannels[idx + 1])
        }
    }

    private func switchToChannel(_ ch: ChannelItem) {
        cancelAutoNext()
        channelSwitchTask?.cancel()
        currentChannel = ch
        currentMovieKey = KeychainStore.shared.channelKey(ch)
        episodes = []
        currentEpIndex = 0
        controller.resetEmbed3dServerSelection() // Clear sticky Embed3D server on movie change!
        isFav = KeychainStore.shared.isFavorite(channel: ch)
        appState.recordWatched(ch, sourceId: currentSourceId)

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

    // MARK: - 5-Second Cancelable Auto-Next

    private func startAutoNextCountdownIfPossible() {
        let now = Date()
        guard now.timeIntervalSince(lastAutoAdvanceAt) >= 1.5 else { return }
        lastAutoAdvanceAt = now

        var label = ""
        if episodes.count > 1 && currentEpIndex + 1 < episodes.count {
            label = SubtitleSanitizer.sanitizeCastSubtitle(episodes[currentEpIndex + 1].name)
        } else {
            let isAutoNextCategory = currentChannel.isSportsSeekable
                || request.isYoutube
                || controller.isYoutubeStream
                || controller.youtubeVideoId != nil
                || YoutubeResolver.extractVideoId(from: currentChannel.url) != nil
                || request.isMovie
            if isAutoNextCategory,
               let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }),
               idx + 1 < request.siblingChannels.count {
                label = SubtitleSanitizer.cleanMovieTitle(request.siblingChannels[idx + 1].name)
            }
        }
        guard !label.isEmpty else { return }

        cancelAutoNext()
        autoNextLabel = label
        autoNextCountdown = 5
        autoNextTask = Task { @MainActor in
            for remaining in stride(from: 5, through: 1, by: -1) {
                if Task.isCancelled { return }
                autoNextCountdown = remaining
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            if Task.isCancelled { return }
            executeAutoNextNow()
        }
    }

    private func executeAutoNextNow() {
        cancelAutoNext()
        if episodes.count > 1 && currentEpIndex + 1 < episodes.count {
            currentEpIndex += 1
            loadCurrentStream()
            return
        }
        if let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }),
           idx + 1 < request.siblingChannels.count {
            switchToChannel(request.siblingChannels[idx + 1])
        }
    }

    private func cancelAutoNext() {
        autoNextTask?.cancel()
        autoNextTask = nil
        autoNextCountdown = nil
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
            title: SubtitleSanitizer.cleanMovieTitle(currentChannel.name),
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

// MARK: - PiP Bridge

@MainActor
final class PiPBridge: NSObject, AVPictureInPictureControllerDelegate {
    private var pipController: AVPictureInPictureController?
    var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    func attach(layer: AVPlayerLayer) {
        guard isSupported else { return }
        if pipController?.playerLayer === layer { return }
        let ctrl = AVPictureInPictureController(playerLayer: layer)
        ctrl?.delegate = self
        if #available(iOS 14.2, *) {
            ctrl?.canStartPictureInPictureAutomaticallyFromInline = true
        }
        self.pipController = ctrl
    }

    func togglePiP() {
        guard let ctrl = pipController else { return }
        if ctrl.isPictureInPictureActive {
            ctrl.stopPictureInPicture()
        } else if ctrl.isPictureInPicturePossible {
            ctrl.startPictureInPicture()
        }
    }

    func detach() {
        if pipController?.isPictureInPictureActive == true {
            pipController?.stopPictureInPicture()
        }
        pipController = nil
    }
}

// MARK: - YouTube Bridge

@MainActor
final class YoutubeWebBridge {
    weak var webView: WKWebView?

    func togglePlay() {
        webView?.evaluateJavaScript("window.__lxbTogglePlay && window.__lxbTogglePlay();", completionHandler: nil)
    }

    func seek(delta: Double) {
        webView?.evaluateJavaScript("window.__lxbSeek && window.__lxbSeek(\(delta));", completionHandler: nil)
    }

    func seekTo(seconds: Double) {
        webView?.evaluateJavaScript("window.__lxbSeekTo && window.__lxbSeekTo(\(seconds));", completionHandler: nil)
    }

    func setQuality(_ id: String) {
        let safe = id.replacingOccurrences(of: "'", with: "")
        webView?.evaluateJavaScript("window.__lxbSetQuality && window.__lxbSetQuality('\(safe)');", completionHandler: nil)
    }

    func setRate(_ rate: Float) {
        webView?.evaluateJavaScript("window.__lxbSetRate && window.__lxbSetRate(\(rate));", completionHandler: nil)
    }

    func setCaptions(_ enabled: Bool) {
        webView?.evaluateJavaScript("window.__lxbSetCaptions && window.__lxbSetCaptions(\(enabled ? "true" : "false"));", completionHandler: nil)
    }

    func setScale(_ modeRaw: Int) {
        webView?.evaluateJavaScript("window.__lxbSetScale && window.__lxbSetScale(\(modeRaw));", completionHandler: nil)
    }

    func loadVideo(id: String) {
        let safe = id.replacingOccurrences(of: "'", with: "")
        webView?.evaluateJavaScript("window.__lxbLoadVideo && window.__lxbLoadVideo('\(safe)');", completionHandler: nil)
    }
}

// MARK: - Native Player Controller (with Film4k Silent Watchdog, NowPlaying & Embed3D Parity)

@MainActor
final class NativePlayerController: ObservableObject {
    let player = AVPlayer()
    let youtubeBridge = YoutubeWebBridge()
    let pipBridge = PiPBridge()

    @Published var isBuffering: Bool = true
    @Published var isPlaying: Bool = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var errorMessage: String? = nil
    @Published var youtubeVideoId: String? = nil
    @Published var isYoutubeStream: Bool = false
    @Published var embed3dUrl: String? = nil
    @Published var embed3dReferer: String = ""
    @Published var embed3dIsNguonc: Bool = false
    @Published var embed3dHasFrame: Bool = false
    @Published var embed3dReloadNonce: Int = 0
    @Published var embed3dServers: [Hh3dServerOption] = []
    @Published var embed3dSelectedServer: String = ""
    @Published var suggestCinema1To6Fallback: Bool = false
    let embed3dBridge = Embed3dWebBridge()
    private var embed3dRawItemUrl: String = ""
    private var embed3dEndedFired: Bool = false
    @Published var youtubeReloadNonce: Int = 0
    @Published var youtubeReloadStartSeconds: Double = 0
    @Published var youtubeCaptionsEnabled: Bool = false
    @Published var availableQualities: [StreamQualityOption] = [.auto]
    @Published var selectedQuality: StreamQualityOption = .auto
    @Published var detectedResolutionLabel: String? = nil
    @Published var playbackRate: Float = 1.0
    @Published var availableAudioTracks: [MediaTrackOption] = []
    @Published var selectedAudioTrackId: String = ""
    @Published var availableSubtitleTracks: [MediaTrackOption] = []
    @Published var selectedSubtitleTrackId: String = "off"
    @Published var activeSubtitleLines: [String] = []
    @Published var isAirPlayCasting: Bool = false
    @Published var airPlayStatusToast: String? = nil

    var unifiedAudioTrackItems: [AudioSubTrackItem] {
        availableAudioTracks.map { AudioSubTrackItem(id: $0.id, label: $0.label) }
    }

    var unifiedSubtitleTrackItems: [AudioSubTrackItem] {
        if youtubeVideoId != nil {
            return [
                AudioSubTrackItem(id: "off", label: "Tắt phụ đề"),
                AudioSubTrackItem(id: "yt_on", label: "Bật phụ đề YouTube")
            ]
        }
        return availableSubtitleTracks.map { AudioSubTrackItem(id: $0.id, label: $0.label) }
    }

    var onEnded: (() -> Void)? = nil

    var isFilm4kPlayback: Bool {
        if Film4kResolver.isActiveFilm4kStream() { return true }
        let lo = currentRawUrl.lowercased()
        let srcLo = currentSourceId.lowercased()
        return lo.contains("provider=film4k") || lo.contains("id=movie-film4k-test") || srcLo.contains("film4k")
    }

    var qualityButtonLabel: String {
        if selectedQuality.id == "auto" {
            if let det = detectedResolutionLabel, !det.isEmpty { return det }
            return "Auto"
        }
        return SubtitleSanitizer.formatResolutionBadge(fromLabel: selectedQuality.shortLabel)
    }

    private var statusObs: NSKeyValueObservation?
    private var timeControlObs: NSKeyValueObservation?
    private var externalPlaybackObs: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var qualitiesObserver: NSObjectProtocol?
    private var subtitlesObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var periodicObserver: Any?
    private var audioSelectionGroup: AVMediaSelectionGroup? = nil
    private var legibleSelectionGroup: AVMediaSelectionGroup? = nil
    private var legibleOutput: AVPlayerItemLegibleOutput? = nil
    private var legibleDelegate: SuppressingLegibleOutputDelegate? = nil

    // Custom viewport-anchored external subtitle state (Cinema 3 & Cinema 7 letterbox fix + ±0.5s delay)
    private var externalSubTracks: [ExternalSubtitleTrack] = []
    private var activeExternalCues: [SubtitleCue] = []
    private var legibleFallbackLines: [String] = []
    private var subtitleLoadTask: Task<Void, Never>? = nil
    private var userSubtitleChoiceMade: Bool = false
    private var hasAppliedInitialSubtitleSelection: Bool = false
    private var lastWatchdogTickAt: TimeInterval = 0

    // AirPlay Video + Audio Casting State
    private var isUsingAirPlayUrl: Bool = false
    private var airPlaySwitchTask: Task<Void, Never>? = nil
    private var lastAirPlayDeviceName: String = ""
    private var airPlaySwitchNonce: Int = 0

    private var currentSessionId: String = ""
    private var currentRawUrl: String = ""
    private var currentResolvedUrl: String = ""
    private var currentOriginalYoutubeId: String? = nil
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
    private var qualitySwitchNonce: Int = 0
    private var prepareTask: Task<Void, Never>? = nil
    private var hasRestoredResume: Bool = false
    private var pendingQualitySeekSeconds: Double? = nil
    private var lastResumeSaveAt: TimeInterval = 0

    // Silent Film4K video freeze watchdog state (2-stage silent recovery, ZERO technical toasts!)
    private var lastUserSeekAt: TimeInterval = 0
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
    private var embed3dFailoverTask: Task<Void, Never>?
    private var embed3dNativeHlsWatchdogTask: Task<Void, Never>?
    private var embed3dFailoverRawUrl: String = ""
    private var embed3dTriedServers: Set<String> = []
    private var embed3dFailoverCount: Int = 0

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

        externalPlaybackObs = player.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                self?.evaluateAirPlayRouteState()
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.evaluateAirPlayRouteState()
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
        if let rObs = routeChangeObserver {
            NotificationCenter.default.removeObserver(rObs)
        }
        externalPlaybackObs?.invalidate()
    }

    func resetEmbed3dServerSelection() {
        embed3dSelectedServer = ""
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
        currentOriginalYoutubeId = nil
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
        hasRestoredResume = false
        pendingQualitySeekSeconds = nil
        lastResumeSaveAt = 0
        errorMessage = nil
        availableQualities = [.auto]
        selectedQuality = .auto
        detectedResolutionLabel = nil
        availableAudioTracks = []
        selectedAudioTrackId = ""
        availableSubtitleTracks = []
        selectedSubtitleTrackId = "off"
        activeSubtitleLines = []
        externalSubTracks = []
        activeExternalCues = []
        legibleFallbackLines = []
        subtitleLoadTask?.cancel()
        subtitleLoadTask = nil
        userSubtitleChoiceMade = false
        hasAppliedInitialSubtitleSelection = false
        audioSelectionGroup = nil
        legibleSelectionGroup = nil
        isUsingAirPlayUrl = false
        airPlaySwitchTask?.cancel()
        airPlaySwitchTask = nil
        ensureLongFormVideoAudioSession()
        currentTime = 0
        duration = 0
        isPlaying = false
        playbackRate = 1.0
        isBuffering = true
        youtubeVideoId = nil
        isYoutubeStream = false
        embed3dUrl = nil
        embed3dReferer = ""
        embed3dIsNguonc = false
        embed3dHasFrame = false
        embed3dServers = []
        embed3dRawItemUrl = ""
        embed3dEndedFired = false
        youtubeCaptionsEnabled = false
        youtubeReloadStartSeconds = 0
        resetWatchdogState()
        updateNowPlayingInfo()

        if Hh3dResolver.isEpisodeUrl(rawUrl) {
            embed3dRawItemUrl = rawUrl
            embed3dIsNguonc = Hh3dResolver.isNguoncEpisodeUrl(rawUrl)
            prepareTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.loadEmbed3d(rawItemUrl: rawUrl, serverType: self.embed3dSelectedServer, sid: sid)
            }
            return
        }

        if let ytId = YoutubeResolver.extractVideoId(from: rawUrl) {
            isYoutubeStream = true
            currentOriginalYoutubeId = ytId
            prepareTask = Task { @MainActor [weak self] in
                guard let self else { return }
                if let hlsUrl = await YoutubeResolver.shared.resolveVerifiedHlsUrl(videoId: ytId) {
                    guard !Task.isCancelled, self.currentSessionId == sid else { return }
                    let iosYtUA = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
                    self.currentResolvedUrl = hlsUrl.absoluteString
                    self.currentUserAgent = iosYtUA
                    self.currentIsDash = false
                    self.currentIsHlsHint = true
                    if let proxied = LocalProxyServer.shared.buildProxyURL(
                        route: "/proxy/master.m3u8",
                        targetUrl: hlsUrl.absoluteString,
                        userAgent: iosYtUA,
                        isPlaylistHint: true,
                        sessionId: sid,
                        qualityIndex: nil
                    ) {
                        self.startAVPlayer(url: proxied)
                        return
                    }
                }
                guard !Task.isCancelled, self.currentSessionId == sid else { return }
                self.activateYoutubeWebViewFallback(videoId: ytId, startSeconds: 0)
            }
            return
        }

        prepareTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // If AirPlay route is already active when starting a new episode/movie, start directly on AirPlay-reachable URL!
            if self.currentAirPlayOutputName() != nil {
                let apRoute = await LocalProxyServer.shared.prepareAirPlayPlayableURL(
                    rawUrl: rawUrl,
                    resolvedUrl: rawUrl,
                    referer: referer,
                    userAgent: userAgent,
                    origin: origin,
                    manifestType: manifestType,
                    clearKeyHex: clearKeyHex,
                    isDash: manifestType.lowercased() == "mpd" || manifestType.lowercased() == "dash" || !clearKeyHex.isEmpty,
                    sessionId: sid,
                    qualityIndex: nil
                )
                guard !Task.isCancelled, self.currentSessionId == sid else { return }
                switch apRoute {
                case .directHttps(let u):
                    self.currentResolvedUrl = rawUrl
                    self.isUsingAirPlayUrl = true
                    self.isAirPlayCasting = true
                    self.startAVPlayer(url: u, forAirPlay: true)
                    return
                case .lanBridge(let u):
                    self.currentResolvedUrl = rawUrl
                    self.isUsingAirPlayUrl = true
                    self.isAirPlayCasting = true
                    self.startAVPlayer(url: u, forAirPlay: true)
                    return
                case .needsWifi:
                    self.airPlayStatusToast = "Kết nối cùng Wi-Fi với TV để phát AirPlay nguồn này."
                }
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
            self.isUsingAirPlayUrl = false
            self.startAVPlayer(url: prepared.url, forAirPlay: false)
        }
    }

    private func resetWatchdogState() {
        suggestCinema1To6Fallback = false
        lastUserSeekAt = 0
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

    private func activateYoutubeWebViewFallback(videoId: String, startSeconds: Double) {
        cleanupPlayerObserversOnly()
        player.pause()
        player.replaceCurrentItem(with: nil)
        errorMessage = nil
        availableQualities = YoutubeResolver.qualityOptions(fromYouTubeLevels: [])
        youtubeReloadStartSeconds = startSeconds
        youtubeVideoId = videoId
        youtubeReloadNonce += 1
    }

    func handleYoutubeReady() {
        isBuffering = false
        isPlaying = true
        youtubeBridge.setCaptions(youtubeCaptionsEnabled)
        if selectedQuality.id != "auto" {
            youtubeBridge.setQuality(selectedQuality.id)
        }
        if abs(playbackRate - 1.0) > 0.01 {
            youtubeBridge.setRate(playbackRate)
        }
    }

    func handleYoutubeState(playing: Bool) {
        isBuffering = false
        isPlaying = playing
        updateNowPlayingInfo()
    }

    func handleYoutubeTime(current: Double, duration: Double, playing: Bool) {
        if current.isFinite && current >= 0 { self.currentTime = current }
        if duration.isFinite && duration > 0 { self.duration = duration }
        self.isPlaying = playing
        if playing { self.isBuffering = false }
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

    func setYoutubeCaptions(enabled: Bool) {
        youtubeCaptionsEnabled = enabled
        youtubeBridge.setCaptions(enabled)
    }

    func togglePlayPause() {
        if embed3dUrl != nil {
            embed3dBridge.send(cmd: "toggle", val: 0)
            isPlaying.toggle()
            updateNowPlayingInfo()
            return
        }
        if youtubeVideoId != nil {
            youtubeBridge.togglePlay()
            isPlaying.toggle()
            updateNowPlayingInfo()
            return
        }
        if isPlaying || player.timeControlStatus == .playing || player.rate > 0 {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            if abs(playbackRate - 1.0) > 0.01 {
                player.rate = playbackRate
            }
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    func seekTo(seconds: Double) {
        guard seconds.isFinite else { return }
        lastUserSeekAt = Date().timeIntervalSince1970
        let clamped = max(0, duration > 0 ? min(seconds, duration) : seconds)
        currentTime = clamped
        if embed3dUrl != nil {
            embed3dBridge.send(cmd: "seek", val: clamped)
            updateNowPlayingInfo()
            return
        }
        if youtubeVideoId != nil {
            youtubeBridge.seekTo(seconds: clamped)
            updateNowPlayingInfo()
            return
        }
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        updateNowPlayingInfo()
    }

    func selectAudioTrack(_ track: MediaTrackOption) {
        if embed3dUrl != nil && !embed3dRawItemUrl.isEmpty {
            embed3dSelectedServer = track.id
            selectedAudioTrackId = track.id
            embed3dHasFrame = false
            let sid = currentSessionId
            let raw = embed3dRawItemUrl
            isBuffering = true
            prepareTask?.cancel()
            prepareTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.loadEmbed3d(rawItemUrl: raw, serverType: track.id, sid: sid)
            }
            return
        }
        guard let item = player.currentItem, let group = audioSelectionGroup, let opt = track.option else { return }
        item.select(opt, in: group)
        selectedAudioTrackId = track.id
    }

    func selectSubtitleTrack(_ track: MediaTrackOption) {
        _ = selectSubtitleById(track.id)
    }

    @discardableResult
    func selectSubtitleById(_ subId: String) -> String {
        userSubtitleChoiceMade = true
        selectedSubtitleTrackId = subId
        subtitleLoadTask?.cancel()
        subtitleLoadTask = nil
        activeExternalCues = []
        legibleFallbackLines = []
        activeSubtitleLines = []

        if subId == "off" {
            UserDefaults.standard.set("off", forKey: "lxb_ios_sub_pref")
            if let item = player.currentItem, let group = legibleSelectionGroup {
                item.select(nil, in: group)
            }
            return "Đã tắt"
        }

        // Case 1: External parsed HLS WebVTT/SRT track (Cinema 3, Cinema 7, all HLS subtitles)
        if let ext = externalSubTracks.first(where: { $0.id == subId }) {
            let pref = ext.isEnglish ? "en" : "vi"
            UserDefaults.standard.set(pref, forKey: "lxb_ios_sub_pref")

            if isAirPlayCasting {
                // During AirPlay casting: hand off matching native HLS subtitle option to the AirPlay receiver TV!
                syncNativeAirPlaySubtitleSelection(matchingLabel: ext.label, isVietnamese: ext.isVietnamese, isEnglish: ext.isEnglish)
            } else {
                // On-device playback: ALWAYS suppress native AVPlayer painting inside videoRect and render in full-viewport overlay!
                if let item = player.currentItem, let group = legibleSelectionGroup {
                    item.select(nil, in: group)
                }
                loadExternalCuesAsync(for: ext)
            }
            return ext.label
        }

        // Case 2: Embedded/in-band AVMediaSelectionOption (CEA-608 / tx3g) — still routed through suppressing legibleOutput on-device!
        if let match = availableSubtitleTracks.first(where: { $0.id == subId }) {
            let low = match.label.lowercased()
            let pref = (low.contains("english") || low.contains("tiếng anh")) ? "en" : "vi"
            UserDefaults.standard.set(pref, forKey: "lxb_ios_sub_pref")
            if let item = player.currentItem, let group = legibleSelectionGroup {
                item.select(match.option, in: group)
            }
            return match.label
        }
        return "Phụ đề"
    }

    func refreshActiveSubtitleLinesNow() {
        guard selectedSubtitleTrackId != "off", !isAirPlayCasting else {
            activeSubtitleLines = []
            return
        }
        if !activeExternalCues.isEmpty {
            let pos = player.currentTime().seconds
            let t = (pos.isFinite && pos >= 0) ? pos : currentTime
            let lines = SubtitleCueLoader.activeLines(in: activeExternalCues, at: t, delayMs: SubtitleStyleStore.shared.style.delayMs)
            if lines != activeSubtitleLines {
                activeSubtitleLines = lines
            }
        } else if !legibleFallbackLines.isEmpty {
            if legibleFallbackLines != activeSubtitleLines {
                activeSubtitleLines = legibleFallbackLines
            }
        }
    }

    private func applyDetectedExternalSubtitles(_ tracks: [ExternalSubtitleTrack]) {
        self.externalSubTracks = tracks
        var list: [MediaTrackOption] = [
            MediaTrackOption(id: "off", label: "Tắt phụ đề", option: nil)
        ]
        for t in tracks {
            list.append(MediaTrackOption(id: t.id, label: t.label, option: nil))
        }
        self.availableSubtitleTracks = list

        if !hasAppliedInitialSubtitleSelection && !userSubtitleChoiceMade {
            hasAppliedInitialSubtitleSelection = true
            let savedPref = UserDefaults.standard.string(forKey: "lxb_ios_sub_pref") ?? "auto"
            if currentPreferNoAutoSub || savedPref == "off" {
                selectedSubtitleTrackId = "off"
                activeExternalCues = []
                activeSubtitleLines = []
                if let item = player.currentItem, let group = legibleSelectionGroup {
                    item.select(nil, in: group)
                }
            } else if savedPref == "en", let en = tracks.first(where: { $0.isEnglish }) {
                selectedSubtitleTrackId = en.id
                if isAirPlayCasting {
                    syncNativeAirPlaySubtitleSelection(matchingLabel: en.label, isVietnamese: false, isEnglish: true)
                } else {
                    if let item = player.currentItem, let group = legibleSelectionGroup { item.select(nil, in: group) }
                    loadExternalCuesAsync(for: en)
                }
            } else if let vi = tracks.first(where: { $0.isVietnamese }) ?? tracks.first(where: { $0.isDefault }) {
                selectedSubtitleTrackId = vi.id
                if isAirPlayCasting {
                    syncNativeAirPlaySubtitleSelection(matchingLabel: vi.label, isVietnamese: vi.isVietnamese, isEnglish: vi.isEnglish)
                } else {
                    if let item = player.currentItem, let group = legibleSelectionGroup { item.select(nil, in: group) }
                    loadExternalCuesAsync(for: vi)
                }
            }
        } else if selectedSubtitleTrackId != "off",
                  let cur = tracks.first(where: { $0.id == selectedSubtitleTrackId }),
                  activeExternalCues.isEmpty && !isAirPlayCasting {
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
                guard let self, self.currentSessionId == sid, self.selectedSubtitleTrackId == wantedId else { return }
                self.activeExternalCues = cues
                self.refreshActiveSubtitleLinesNow()
            }
        }
    }

    private func syncNativeAirPlaySubtitleSelection(matchingLabel: String, isVietnamese: Bool, isEnglish: Bool) {
        guard let item = player.currentItem, let group = legibleSelectionGroup else { return }
        if selectedSubtitleTrackId == "off" {
            item.select(nil, in: group)
            return
        }
        let targetLow = matchingLabel.lowercased()
        let match = group.options.first { opt in
            let lang = (opt.extendedLanguageTag ?? "").lowercased()
            let name = opt.displayName.lowercased()
            if isVietnamese && (lang.hasPrefix("vi") || name.contains("việt") || name.contains("vietnamese") || name.contains("phụ đề vn")) {
                return true
            }
            if isEnglish && (lang.hasPrefix("en") || name.contains("english")) {
                return true
            }
            return !targetLow.isEmpty && name.contains(targetLow)
        }
        item.select(match, in: group)
    }

    // MARK: - AirPlay Video + Audio Casting Engine

    private func ensureLongFormVideoAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo, options: [])
            try session.setActive(true)
        } catch {
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .moviePlayback, options: [])
                try session.setActive(true)
            } catch {}
        }
    }

    private func currentAirPlayOutputName() -> String? {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        if let ap = outputs.first(where: { $0.portType == .airPlay }) {
            return ap.portName.isEmpty ? "AirPlay TV" : ap.portName
        }
        return nil
    }

    private func evaluateAirPlayRouteState() {
        guard youtubeVideoId == nil && embed3dUrl == nil, !currentRawUrl.isEmpty else { return }
        let routeName = currentAirPlayOutputName()
        let wantAirPlay = (routeName != nil) || player.isExternalPlaybackActive

        if wantAirPlay {
            isAirPlayCasting = true
            activeSubtitleLines = []
            if let rn = routeName { lastAirPlayDeviceName = rn }
            if !isUsingAirPlayUrl {
                switchPlaybackForAirPlay(enableAirPlay: true, deviceLabel: routeName ?? "AirPlay TV")
            } else if let ext = externalSubTracks.first(where: { $0.id == selectedSubtitleTrackId }) {
                syncNativeAirPlaySubtitleSelection(matchingLabel: ext.label, isVietnamese: ext.isVietnamese, isEnglish: ext.isEnglish)
            }
        } else {
            isAirPlayCasting = false
            if isUsingAirPlayUrl {
                LocalProxyServer.shared.stopAirPlayLan()
                switchPlaybackForAirPlay(enableAirPlay: false, deviceLabel: "iPhone")
            } else {
                refreshActiveSubtitleLinesNow()
            }
        }
    }

    private func switchPlaybackForAirPlay(enableAirPlay: Bool, deviceLabel: String) {
        let sid = currentSessionId
        let streamUrl = currentResolvedUrl.isEmpty ? currentRawUrl : currentResolvedUrl
        guard !streamUrl.isEmpty else { return }

        let curPos: Double = {
            let p = player.currentTime().seconds
            if p.isFinite && p > 0.5 { return p }
            return currentTime > 0.5 ? currentTime : 0
        }()
        if !currentIsLive && curPos > 0.5 {
            pendingQualitySeekSeconds = curPos
        }

        airPlaySwitchNonce += 1
        let nonce = airPlaySwitchNonce
        let qi: Int? = selectedQuality.variantIndex >= 0 ? selectedQuality.variantIndex : nil
        let qh: Int? = selectedQuality.minDimension > 0 ? selectedQuality.minDimension : nil

        airPlaySwitchTask?.cancel()
        airPlaySwitchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if enableAirPlay {
                let route = await LocalProxyServer.shared.prepareAirPlayPlayableURL(
                    rawUrl: self.currentRawUrl,
                    resolvedUrl: streamUrl,
                    referer: self.currentReferer,
                    userAgent: self.currentUserAgent,
                    origin: self.currentOrigin,
                    manifestType: self.currentManifestType,
                    clearKeyHex: self.currentClearKeyHex,
                    isDash: self.currentIsDash,
                    sessionId: sid,
                    qualityIndex: qi,
                    targetHeight: qh,
                    nonce: nonce
                )
                guard !Task.isCancelled, self.currentSessionId == sid else { return }
                switch route {
                case .directHttps(let u):
                    self.isUsingAirPlayUrl = true
                    self.isBuffering = true
                    self.cleanupPlayerObserversOnly()
                    self.startAVPlayer(url: u, forAirPlay: true)
                    self.airPlayStatusToast = "Đang phát qua AirPlay (\(deviceLabel))"
                case .lanBridge(let u):
                    self.isUsingAirPlayUrl = true
                    self.isBuffering = true
                    self.cleanupPlayerObserversOnly()
                    self.startAVPlayer(url: u, forAirPlay: true)
                    self.airPlayStatusToast = "Đang phát qua AirPlay (\(deviceLabel))"
                case .needsWifi:
                    self.airPlayStatusToast = "Kết nối cùng Wi-Fi với TV để phát AirPlay nguồn này."
                }
            } else {
                guard !Task.isCancelled, self.currentSessionId == sid else { return }
                let routePath = self.currentIsDash ? "/proxy/dash-master.m3u8" : "/proxy/master.m3u8"
                let localUrl: URL?
                if self.currentIsHlsHint || self.currentIsDash {
                    localUrl = LocalProxyServer.shared.buildProxyURL(
                        route: routePath,
                        targetUrl: streamUrl,
                        referer: self.currentReferer,
                        userAgent: self.currentUserAgent,
                        origin: self.currentOrigin,
                        clearKeyHex: self.currentClearKeyHex,
                        isPlaylistHint: true,
                        sessionId: sid,
                        qualityIndex: qi,
                        targetHeight: qh,
                        nonce: nonce
                    )
                } else {
                    localUrl = await LocalProxyServer.shared.preparePlayableURL(
                        rawUrl: self.currentRawUrl,
                        referer: self.currentReferer,
                        userAgent: self.currentUserAgent,
                        origin: self.currentOrigin,
                        manifestType: self.currentManifestType,
                        clearKeyHex: self.currentClearKeyHex,
                        sessionId: sid,
                        qualityIndex: qi,
                        targetHeight: qh
                    )?.url
                }
                guard !Task.isCancelled, self.currentSessionId == sid, let localUrl else { return }
                self.isUsingAirPlayUrl = false
                self.isBuffering = true
                self.cleanupPlayerObserversOnly()
                self.startAVPlayer(url: localUrl, forAirPlay: false)
                self.airPlayStatusToast = "Đã chuyển phát lại về thiết bị"
            }
        }
    }

    @discardableResult
    func selectQuality(_ option: StreamQualityOption) -> String? {
        if embed3dUrl != nil {
            selectedQuality = option
            if let idx = Int(option.id) {
                embed3dBridge.send(cmd: "quality", val: idx)
            }
            return "Độ phân giải: \(option.label)"
        }
        if youtubeVideoId != nil {
            selectedQuality = option
            let target = (option.id == "auto") ? "default" : option.id
            youtubeBridge.setQuality(target)
            return "Độ phân giải: \(option.label)"
        }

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
        let route = currentIsDash ? "/proxy/dash-master.m3u8" : "/proxy/master.m3u8"

        if isUsingAirPlayUrl, let lan = LocalProxyServer.shared.ensureAirPlayLanRunning() {
            let lanOrigin = "http://\(lan.host):\(lan.port)"
            guard let lanUrl = LocalProxyServer.shared.buildProxyURL(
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
                nonce: qualitySwitchNonce,
                proxyOrigin: lanOrigin
            ) else { return nil }
            isBuffering = true
            cleanupPlayerObserversOnly()
            startAVPlayer(url: lanUrl, forAirPlay: true)
            return "Đang chuyển sang \(option.label)..."
        }

        guard let proxyUrl = LocalProxyServer.shared.buildProxyURL(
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
        ) else { return nil }

        isBuffering = true
        cleanupPlayerObserversOnly()
        startAVPlayer(url: proxyUrl, forAirPlay: false)
        return "Đang chuyển sang \(option.label)..."
    }

    func setPlaybackSpeed(_ rate: Float) {
        playbackRate = rate
        if embed3dUrl != nil {
            embed3dBridge.send(cmd: "rate", val: Double(rate))
            return
        }
        if youtubeVideoId != nil {
            youtubeBridge.setRate(rate)
            return
        }
        if player.timeControlStatus == .playing || player.rate > 0 {
            player.rate = rate
        }
        updateNowPlayingInfo()
    }

    func loadEmbed3d(rawItemUrl: String, serverType: String, sid: String) async {
        embed3dFailoverTask?.cancel()
        embed3dFailoverTask = nil
        embed3dNativeHlsWatchdogTask?.cancel()
        embed3dNativeHlsWatchdogTask = nil
        if embed3dFailoverRawUrl != rawItemUrl {
            embed3dFailoverRawUrl = rawItemUrl
            embed3dTriedServers.removeAll()
            embed3dFailoverCount = 0
        }
        let isNguonc = Hh3dResolver.isNguoncEpisodeUrl(rawItemUrl)
        Task(priority: .utility) {
            if isNguonc {
                await BackendClient.shared.sendNguoncStatsPing(bytes: 4096)
            } else {
                await BackendClient.shared.sendHh3dStatsPing(bytes: 4096)
            }
        }
        do {
            let res = try await Hh3dResolver.shared.resolveEmbed(rawItemUrl: rawItemUrl, preferredType: serverType)
            guard !Task.isCancelled, self.currentSessionId == sid else { return }
            self.embed3dServers = res.servers
            self.embed3dSelectedServer = res.selectedType
            if !res.selectedType.isEmpty {
                self.embed3dTriedServers.insert(res.selectedType.lowercased())
            }
            self.embed3dReferer = res.epUrl
            self.embed3dIsNguonc = isNguonc
            self.embed3dHasFrame = false
            self.availableAudioTracks = res.servers.map { sv in
                let cleanLabel = SubtitleSanitizer.sanitizeCastSubtitle(sv.label)
                return MediaTrackOption(id: sv.type, label: cleanLabel.isEmpty ? sv.label : cleanLabel, option: nil)
            }
            self.selectedAudioTrackId = res.selectedType
            let targetUrl = res.embedUrl.isEmpty ? res.epUrl : res.embedUrl
            let policy = Hh3dResolver.shared.effectivePlayerPolicy(isNguonc: isNguonc)

            // Layer 1 Remote Override: native_hls jumps straight into AVPlayer via Backend gateway!
            if policy.embedMode == "native_hls" {
                let switched = await self.launchEmbedNativeHlsFallback(
                    isNguonc: isNguonc,
                    embedUrl: targetUrl,
                    rawItemUrl: rawItemUrl,
                    sid: sid
                )
                if switched { return }
            }

            self.embed3dUrl = targetUrl
            self.embed3dReloadNonce += 1
            self.errorMessage = nil

            // Layer 3 Automatic Native HLS Watchdog (Cinema 8 NguonC + PHIM TU TIÊN HH3D):
            // If WebView embed yields no decoded video frame within policy.fallbackTimeoutSec, promote to native AVPlayer!
            if policy.autoFallbackHls && !targetUrl.isEmpty {
                let timeoutNs = UInt64(max(5, min(45, policy.fallbackTimeoutSec))) * 1_000_000_000
                self.embed3dNativeHlsWatchdogTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: timeoutNs)
                    guard let self, !Task.isCancelled, self.currentSessionId == sid, !self.embed3dHasFrame else { return }
                    _ = await self.launchEmbedNativeHlsFallback(
                        isNguonc: isNguonc,
                        embedUrl: targetUrl,
                        rawItemUrl: rawItemUrl,
                        sid: sid
                    )
                }
            }

            // Auto-failover watchdog: if embed produces no decoded frame within 8.5s, switch to next healthy server
            if !res.embedUrl.isEmpty && res.servers.count >= 2 && self.embed3dFailoverCount < 2 {
                let currentSel = res.selectedType
                let serverList = res.servers
                self.embed3dFailoverTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 8_500_000_000)
                    guard let self, !Task.isCancelled, self.currentSessionId == sid, !self.embed3dHasFrame else { return }
                    let curDub = serverList.first(where: { $0.type.caseInsensitiveCompare(currentSel) == .orderedSame })
                        .map { Hh3dResolver.isVietnameseVoiceoverOrDubbed($0.label) || Hh3dResolver.isVietnameseVoiceoverOrDubbed($0.type) } ?? true
                    var bestSameHealthy: Hh3dServerOption?
                    var bestSameHealthyRank = Int.max
                    var bestAnyHealthy: Hh3dServerOption?
                    var bestAnyHealthyRank = Int.max
                    var bestDeadFallback: Hh3dServerOption?
                    for sv in serverList where !sv.type.isEmpty && !self.embed3dTriedServers.contains(sv.type.lowercased()) {
                        let rank = Hh3dResolver.serverHealthRank(type: sv.type, label: sv.label)
                        let isDub = Hh3dResolver.isVietnameseVoiceoverOrDubbed(sv.label) || Hh3dResolver.isVietnameseVoiceoverOrDubbed(sv.type)
                        if rank < 2 {
                            if isDub == curDub && rank < bestSameHealthyRank {
                                bestSameHealthyRank = rank
                                bestSameHealthy = sv
                            }
                            if rank < bestAnyHealthyRank {
                                bestAnyHealthyRank = rank
                                bestAnyHealthy = sv
                            }
                        } else if bestDeadFallback == nil {
                            bestDeadFallback = sv
                        }
                    }
                    guard let next = bestSameHealthy ?? bestAnyHealthy ?? bestDeadFallback else { return }
                    self.embed3dFailoverCount += 1
                    self.embed3dTriedServers.insert(next.type.lowercased())
                    await self.loadEmbed3d(rawItemUrl: rawItemUrl, serverType: next.type, sid: sid)
                }
            }
        } catch {
            guard !Task.isCancelled, self.currentSessionId == sid else { return }
            self.isBuffering = false
            self.errorMessage = "Không mở được trình phát: \(error.localizedDescription)"
        }
    }

    private func launchEmbedNativeHlsFallback(isNguonc: Bool, embedUrl: String, rawItemUrl: String, sid: String) async -> Bool {
        guard self.currentSessionId == sid else { return false }
        let nativeUrl: String?
        if isNguonc {
            let activeHost = await BackendClient.shared.currentActiveHost()
            nativeUrl = Hh3dResolver.shared.buildNguoncHlsFallbackUrl(embedUrl: embedUrl, activeHost: activeHost, proxy: true)
        } else {
            let preferDub = (self.currentEpName ?? "").lowercased().contains("thuyết minh")
                || (self.currentEpName ?? "").lowercased().contains("lồng tiếng")
            nativeUrl = await Hh3dResolver.shared.resolveHh3dNativeHlsUrl(
                title: self.currentTitle,
                epName: self.currentEpName,
                rawItemUrl: rawItemUrl,
                preferDub: preferDub
            )
        }
        guard !Task.isCancelled, self.currentSessionId == sid, let target = nativeUrl, !target.isEmpty else {
            return false
        }
        guard let prepared = await LocalProxyServer.shared.preparePlayableURL(
            rawUrl: target,
            referer: "",
            userAgent: Hh3dResolver.userAgent,
            origin: "",
            manifestType: "",
            clearKeyHex: "",
            sessionId: sid,
            qualityIndex: nil
        ) else {
            return false
        }
        guard !Task.isCancelled, self.currentSessionId == sid else { return false }
        self.embed3dFailoverTask?.cancel()
        self.embed3dFailoverTask = nil
        self.embed3dNativeHlsWatchdogTask?.cancel()
        self.embed3dNativeHlsWatchdogTask = nil
        self.embed3dUrl = nil
        self.currentResolvedUrl = prepared.resolvedTargetUrl
        self.currentIsDash = prepared.isDash
        self.currentIsHlsHint = true
        self.isUsingAirPlayUrl = false
        self.errorMessage = nil
        self.startAVPlayer(url: prepared.url, forAirPlay: false)
        return true
    }

    func handleEmbed3dState(
        current: Double,
        duration: Double,
        paused: Bool,
        buffering: Bool,
        ended: Bool,
        hasFrame: Bool,
        videoWidth: Int,
        videoHeight: Int,
        levels: [String],
        currentLevel: Int
    ) {
        if current.isFinite && current >= 0 { self.currentTime = current }
        if duration.isFinite && duration > 0 { self.duration = duration }
        self.isPlaying = !paused
        self.isBuffering = buffering || !hasFrame
        if hasFrame && !self.embed3dHasFrame {
            self.embed3dHasFrame = true
            self.embed3dFailoverTask?.cancel()
            self.embed3dFailoverTask = nil
            self.embed3dNativeHlsWatchdogTask?.cancel()
            self.embed3dNativeHlsWatchdogTask = nil
        }
        if videoWidth > 0 || videoHeight > 0 {
            let badge = SubtitleSanitizer.formatResolutionBadge(width: videoWidth, height: videoHeight)
            if !badge.isEmpty { self.detectedResolutionLabel = badge }
        }
        if !levels.isEmpty {
            let mapped = levels.enumerated().map { (idx, lbl) -> StreamQualityOption in
                let cleanLbl = (lbl.lowercased() == "auto" || lbl.lowercased().contains("tự động"))
                    ? "Tự động"
                    : SubtitleSanitizer.formatResolutionBadge(fromLabel: lbl)
                let shortLbl = cleanLbl == "Tự động" ? "Auto" : cleanLbl
                return StreamQualityOption(id: "\(idx)", label: cleanLbl, shortLabel: shortLbl, minDimension: 0, bandwidth: 0, variantIndex: idx)
            }
            if mapped.map(\.id) != self.availableQualities.map(\.id) {
                self.availableQualities = mapped
            }
            if currentLevel >= 0 && currentLevel < mapped.count {
                self.selectedQuality = mapped[currentLevel]
            }
        }

        // Restore saved resume for Embed3D once timeline is ready
        if !hasRestoredResume && duration > 60 && hasFrame {
            hasRestoredResume = true
            let saved = KeychainStore.shared.loadResumePosition(url: currentRawUrl)
            if saved >= 10 && saved < duration - 20 && current < 5 {
                embed3dBridge.send(cmd: "seek", val: saved)
            }
        }

        // Periodic resume save for Embed3D
        let now = Date().timeIntervalSince1970
        if current.isFinite && duration.isFinite && duration > 60 && current >= 10 && (now - lastResumeSaveAt) >= 10 {
            lastResumeSaveAt = now
            persistResume(pos: current, dur: duration)
            updateNowPlayingInfo()
        }

        if ended && !embed3dEndedFired {
            embed3dEndedFired = true
            onEnded?()
        }
    }

    private func startAVPlayer(url: URL, forAirPlay: Bool = false) {
        ensureLongFormVideoAudioSession()
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        // Adaptive low-RAM buffer cap: <= 3 GB -> 12s & disable paused live buffering; >= 4 GB -> 24s
        item.preferredForwardBufferDuration = SubtitleSanitizer.adaptiveForwardBufferDuration()
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = !SubtitleSanitizer.isLowRamDevice()
        item.preferredPeakBitRate = 0
        item.preferredMaximumResolution = .zero
        item.externalMetadata = buildExternalMetadata()

        // Suppress native AVPlayer caption painting inside videoRect during on-device playback
        // so custom full-viewport subtitles can sit cleanly in the lower black letterbox bar (0%)!
        // During AirPlay casting, allow native HLS captions to paint on the AirPlay TV receiver.
        if !forAirPlay {
            let lOut = AVPlayerItemLegibleOutput()
            lOut.suppressesPlayerRendering = true
            let lDel = SuppressingLegibleOutputDelegate { [weak self] lines in
                Task { @MainActor in
                    guard let self, self.activeExternalCues.isEmpty, self.selectedSubtitleTrackId != "off", !self.isAirPlayCasting else { return }
                    self.legibleFallbackLines = lines
                    self.activeSubtitleLines = lines
                }
            }
            lOut.setDelegate(lDel, queue: DispatchQueue.main)
            item.add(lOut)
            self.legibleOutput = lOut
            self.legibleDelegate = lDel
        } else {
            self.legibleOutput = nil
            self.legibleDelegate = nil
        }

        statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            Task { @MainActor in
                guard let self else { return }
                switch it.status {
                case .readyToPlay:
                    self.isBuffering = false
                    self.errorMessage = nil
                    let dur = it.duration.seconds
                    self.duration = (dur.isFinite && dur > 0) ? dur : 0
                    self.loadMediaTracks(for: it, autoSelectVietnameseSub: !self.currentPreferNoAutoSub)
                    self.updateDetectedResolution(from: it)

                    if let seekPos = self.pendingQualitySeekSeconds {
                        self.pendingQualitySeekSeconds = nil
                        let target = CMTime(seconds: seekPos, preferredTimescale: 600)
                        self.player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                    } else if !self.hasRestoredResume {
                        self.hasRestoredResume = true
                        let saved = KeychainStore.shared.loadResumePosition(url: self.currentRawUrl)
                        if saved >= 10 && dur.isFinite && dur > 60 && saved < dur - 20 {
                            let target = CMTime(seconds: saved, preferredTimescale: 600)
                            self.player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                        }
                    }

                    if abs(self.playbackRate - 1.0) > 0.01 {
                        self.player.rate = self.playbackRate
                    }
                    self.updateNowPlayingInfo()

                    Task { @MainActor [weak self, weak it] in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        guard let self, let it, self.player.currentItem === it else { return }
                        self.updateDetectedResolution(from: it)
                        let d2 = it.duration.seconds
                        if d2.isFinite && d2 > 0 { self.duration = d2 }
                        if self.availableAudioTracks.isEmpty || self.availableSubtitleTracks.count <= 1 {
                            self.loadMediaTracks(for: it, autoSelectVietnameseSub: false)
                        }
                        self.updateNowPlayingInfo()
                    }
                case .failed:
                    if let ytId = self.currentOriginalYoutubeId, self.youtubeVideoId == nil {
                        self.activateYoutubeWebViewFallback(videoId: ytId, startSeconds: self.currentTime)
                        return
                    }
                    self.isBuffering = false
                    self.isPlaying = false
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
                self.isPlaying = (p.timeControlStatus == .playing)
                if p.timeControlStatus == .playing, let it = p.currentItem {
                    self.updateDetectedResolution(from: it)
                }
                self.updateNowPlayingInfo()
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isPlaying = false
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
                if pos.isFinite && pos >= 0 {
                    self.currentTime = pos
                    if !self.isAirPlayCasting && self.selectedSubtitleTrackId != "off" && !self.activeExternalCues.isEmpty {
                        let lines = SubtitleCueLoader.activeLines(
                            in: self.activeExternalCues,
                            at: pos,
                            delayMs: SubtitleStyleStore.shared.style.delayMs
                        )
                        if lines != self.activeSubtitleLines {
                            self.activeSubtitleLines = lines
                        }
                    } else if (self.isAirPlayCasting || self.selectedSubtitleTrackId == "off") && !self.activeSubtitleLines.isEmpty {
                        self.activeSubtitleLines = []
                    }
                }
                if dur.isFinite && dur > 0 {
                    self.duration = dur
                }
                let now = Date().timeIntervalSince1970
                if pos.isFinite && dur.isFinite && dur > 60 && (now - self.lastResumeSaveAt) >= 10 {
                    self.lastResumeSaveAt = now
                    self.persistResume(pos: pos, dur: dur)
                    self.updateNowPlayingInfo()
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

        // Stage 1: Confirmed 67B PNG video stub auto-skip (silent, zero toast)
        if player.rate > 0 || player.timeControlStatus != .paused {
            if now - lastUserSeekAt >= 1.2,
               let skip = Film4kResolver.findSkipTargetForVideoGap(posMs: posMs, durationMs: durMs),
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

        // Stage 2: Secondary silent freeze watchdog (progress stuck >= 4.5s while playing/waiting on Film4K)
        if (player.timeControlStatus == .waitingToPlayAtSpecifiedRate || player.timeControlStatus == .playing),
           now - lastUserSeekAt >= 2.0,
           pos > 1.0 {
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

    // MARK: - Clean AirPlay / LockScreen Metadata & NowPlayingInfoCenter

    private func buildExternalMetadata() -> [AVMetadataItem] {
        var list: [AVMetadataItem] = []
        let displayTitle: String
        if let ep = currentEpName, !ep.isEmpty {
            let cleanEp = SubtitleSanitizer.sanitizeCastSubtitle(ep)
            displayTitle = cleanEp.isEmpty ? currentTitle : "\(currentTitle) · \(cleanEp)"
        } else {
            displayTitle = currentTitle
        }
        let titleItem = AVMutableMetadataItem()
        titleItem.identifier = .commonIdentifierTitle
        titleItem.value = displayTitle as NSString
        titleItem.extendedLanguageTag = "und"
        list.append(titleItem)

        if !currentSubtitle.isEmpty {
            let descItem = AVMutableMetadataItem()
            descItem.identifier = .commonIdentifierDescription
            descItem.value = currentSubtitle as NSString
            descItem.extendedLanguageTag = "und"
            list.append(descItem)
        }
        return list
    }

    private func updateNowPlayingInfo() {
        var info: [String: Any] = [:]
        let displayTitle: String
        if let ep = currentEpName, !ep.isEmpty {
            let cleanEp = SubtitleSanitizer.sanitizeCastSubtitle(ep)
            displayTitle = cleanEp.isEmpty ? currentTitle : "\(currentTitle) · \(cleanEp)"
        } else {
            displayTitle = currentTitle
        }
        info[MPMediaItemPropertyTitle] = displayTitle
        info[MPMediaItemPropertyArtist] = currentSubtitle.isEmpty ? "LuXuBu TV" : currentSubtitle
        if duration.isFinite && duration > 0 && !currentIsLive {
            info[MPMediaItemPropertyPlaybackDuration] = duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        }
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? playbackRate : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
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

    private func loadMediaTracks(for item: AVPlayerItem, autoSelectVietnameseSub: Bool) {
        Task {
            let audible = try? await item.asset.loadMediaSelectionGroup(for: .audible)
            let legible = try? await item.asset.loadMediaSelectionGroup(for: .legible)

            await MainActor.run { [weak self, weak item] in
                guard let self, let item, self.player.currentItem === item else { return }

                self.audioSelectionGroup = audible
                if let audible, !audible.options.isEmpty {
                    let currentSelected = item.currentMediaSelection.selectedMediaOption(in: audible)
                    var list: [MediaTrackOption] = []
                    for (idx, opt) in audible.options.enumerated() {
                        let rawName = SubtitleSanitizer.sanitizeCastSubtitle(opt.displayName)
                        let cleanName = rawName.isEmpty ? "Âm thanh #\(idx + 1)" : rawName
                        let trackId = "aud:\(idx)"
                        list.append(MediaTrackOption(id: trackId, label: cleanName, option: opt))
                        if opt == currentSelected {
                            self.selectedAudioTrackId = trackId
                        }
                    }
                    if self.selectedAudioTrackId.isEmpty, let first = list.first {
                        self.selectedAudioTrackId = first.id
                    }
                    self.availableAudioTracks = list
                }

                self.legibleSelectionGroup = legible
                if let legible, !legible.options.isEmpty {
                    // When external HLS VTT tracks are already active from LocalProxyServer, keep them authoritative!
                    if !self.externalSubTracks.isEmpty {
                        if self.isAirPlayCasting {
                            if let cur = self.externalSubTracks.first(where: { $0.id == self.selectedSubtitleTrackId }) {
                                self.syncNativeAirPlaySubtitleSelection(matchingLabel: cur.label, isVietnamese: cur.isVietnamese, isEnglish: cur.isEnglish)
                            } else {
                                item.select(nil, in: legible)
                            }
                        } else {
                            // Suppress native AVPlayer captions strictly inside videoRect when custom overlay is rendering!
                            item.select(nil, in: legible)
                        }
                    } else {
                        var subs: [MediaTrackOption] = [
                            MediaTrackOption(id: "off", label: "Tắt phụ đề", option: nil)
                        ]
                        var vnCandidate: MediaTrackOption? = nil
                        var enCandidate: MediaTrackOption? = nil
                        var labelCounts: [String: Int] = [:]
                        let currentSelected = item.currentMediaSelection.selectedMediaOption(in: legible)
                        var currentId = "off"

                        for (idx, opt) in legible.options.enumerated() {
                            let rawName = opt.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                            let lang = (opt.extendedLanguageTag ?? "").lowercased()
                            let low = rawName.lowercased()
                            let isVn = lang.hasPrefix("vi")
                                || low.contains("việt")
                                || low.contains("vietnamese")
                                || low.contains("phụ đề vn")
                                || low == "vi"
                                || low == "vie"
                            let isEn = !isVn && (lang.hasPrefix("en") || low.contains("english"))
                            let baseName: String
                            if isVn {
                                baseName = "Phụ đề VN"
                            } else if rawName.isEmpty {
                                baseName = "Phụ đề #\(idx + 1)"
                            } else {
                                baseName = SubtitleSanitizer.sanitizeCastSubtitle(rawName).isEmpty ? rawName : SubtitleSanitizer.sanitizeCastSubtitle(rawName)
                            }
                            let cnt = (labelCounts[baseName] ?? 0) + 1
                            labelCounts[baseName] = cnt
                            let cleanName = cnt > 1 ? "\(baseName) #\(cnt)" : baseName
                            let subId = "sub:\(idx)"
                            let entry = MediaTrackOption(id: subId, label: cleanName, option: opt)
                            subs.append(entry)
                            if vnCandidate == nil && isVn { vnCandidate = entry }
                            if enCandidate == nil && isEn { enCandidate = entry }
                            if opt == currentSelected { currentId = subId }
                        }

                        self.availableSubtitleTracks = subs
                        let savedPref = UserDefaults.standard.string(forKey: "lxb_ios_sub_pref") ?? "auto"
                        if self.currentPreferNoAutoSub || (!self.userSubtitleChoiceMade && savedPref == "off") {
                            item.select(nil, in: legible)
                            self.selectedSubtitleTrackId = "off"
                        } else if !self.userSubtitleChoiceMade && savedPref == "en", let en = enCandidate, let enOpt = en.option {
                            item.select(enOpt, in: legible)
                            self.selectedSubtitleTrackId = en.id
                        } else if !self.userSubtitleChoiceMade && autoSelectVietnameseSub, let vn = vnCandidate, let vnOpt = vn.option {
                            item.select(vnOpt, in: legible)
                            self.selectedSubtitleTrackId = vn.id
                        } else {
                            self.selectedSubtitleTrackId = currentId
                        }
                    }
                }
            }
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

    func seekRelative(seconds: Double) {
        lastUserSeekAt = Date().timeIntervalSince1970
        if embed3dUrl != nil {
            let target = max(0, duration > 0 ? min(currentTime + seconds, duration) : (currentTime + seconds))
            currentTime = target
            embed3dBridge.send(cmd: "seek", val: target)
            return
        }
        if youtubeVideoId != nil {
            youtubeBridge.seek(delta: seconds)
            return
        }
        let cur = player.currentTime().seconds
        guard cur.isFinite else { return }
        let target = max(0, duration > 0 ? min(cur + seconds, duration) : (cur + seconds))
        currentTime = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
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

    func stopAndSave() {
        prepareTask?.cancel()
        prepareTask = nil
        airPlaySwitchTask?.cancel()
        airPlaySwitchTask = nil
        subtitleLoadTask?.cancel()
        subtitleLoadTask = nil
        embed3dFailoverTask?.cancel()
        embed3dFailoverTask = nil
        embed3dNativeHlsWatchdogTask?.cancel()
        embed3dNativeHlsWatchdogTask = nil
        if isUsingAirPlayUrl {
            LocalProxyServer.shared.stopAirPlayLan()
            isUsingAirPlayUrl = false
        }
        isAirPlayCasting = false
        activeSubtitleLines = []
        activeExternalCues = []
        legibleFallbackLines = []
        if embed3dUrl != nil {
            persistResume(pos: currentTime, dur: duration)
        } else if let item = player.currentItem {
            let pos = player.currentTime().seconds
            let dur = item.duration.seconds
            persistResume(pos: pos, dur: dur)
        }
        cleanupPlayerObserversOnly()
        pipBridge.detach()
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}

// MARK: - Full-Screen Hardware AVPlayerLayer Surface

final class PlayerLayerUIView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.backgroundColor = UIColor.black.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

struct VideoPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let scaleMode: VideoScaleMode
    let pipBridge: PiPBridge

    func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = scaleMode.videoGravity
        pipBridge.attach(layer: view.playerLayer)
        return view
    }

    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        if uiView.playerLayer.videoGravity != scaleMode.videoGravity {
            uiView.playerLayer.videoGravity = scaleMode.videoGravity
        }
        pipBridge.attach(layer: uiView.playerLayer)
    }
}

struct AirPlayButtonView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .white
        picker.activeTintColor = UIColor(red: 79/255, green: 195/255, blue: 247/255, alpha: 1.0)
        picker.prioritizesVideoDevices = true
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - YouTube WebView

struct YoutubeEmbedWebView: UIViewRepresentable {
    let videoId: String
    let reloadNonce: Int
    let initialQuality: String?
    let initialStartSeconds: Int
    let scaleMode: VideoScaleMode
    let bridge: YoutubeWebBridge
    let onReady: () -> Void
    let onPlaying: () -> Void
    let onPaused: () -> Void
    let onTimeUpdate: (Double, Double, Bool) -> Void
    let onEnded: () -> Void
    let onQualities: ([String], String) -> Void
    let onCaptionsState: (Bool) -> Void
    let onUserTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        if UIDevice.current.userInterfaceIdiom == .pad {
            cfg.defaultWebpagePreferences.preferredContentMode = .desktop
        }
        let ucc = WKUserContentController()
        ucc.add(context.coordinator, name: "lxbYt")
        cfg.userContentController = ucc

        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.customUserAgent = YoutubeResolver.preferredWebViewUserAgent()
        web.navigationDelegate = context.coordinator

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSurfaceTap))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        web.addGestureRecognizer(tap)

        bridge.webView = web
        context.coordinator.loadedVideoId = videoId
        context.coordinator.loadedNonce = reloadNonce
        if let url = YoutubeResolver.iosPlayerURL(
            videoId: videoId,
            hideControls: true,
            quality: initialQuality,
            startSeconds: initialStartSeconds
        ) {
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
            if let url = YoutubeResolver.iosPlayerURL(
                videoId: videoId,
                hideControls: true,
                quality: initialQuality,
                startSeconds: initialStartSeconds
            ) {
                uiView.load(URLRequest(url: url))
            }
        } else if context.coordinator.loadedVideoId != videoId {
            context.coordinator.loadedVideoId = videoId
            bridge.loadVideo(id: videoId)
        }
        bridge.setScale(scaleMode.rawValue)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "lxbYt")
        uiView.stopLoading()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, UIGestureRecognizerDelegate {
        var parent: YoutubeEmbedWebView
        var loadedVideoId: String = ""
        var loadedNonce: Int = 0

        init(parent: YoutubeEmbedWebView) {
            self.parent = parent
        }

        @objc func handleSurfaceTap() {
            DispatchQueue.main.async { [weak self] in
                self?.parent.onUserTap()
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "lxbYt", let dict = message.body as? [String: Any] else { return }
            let type = (dict["type"] as? String) ?? ""
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                switch type {
                case "ready": self.parent.onReady()
                case "playing": self.parent.onPlaying()
                case "paused": self.parent.onPaused()
                case "time":
                    let cur = (dict["current"] as? Double) ?? (dict["current"] as? NSNumber)?.doubleValue ?? 0
                    let dur = (dict["duration"] as? Double) ?? (dict["duration"] as? NSNumber)?.doubleValue ?? 0
                    let playing = (dict["playing"] as? Bool) ?? false
                    self.parent.onTimeUpdate(cur, dur, playing)
                case "ended": self.parent.onEnded()
                case "qualities":
                    let lvls = (dict["levels"] as? [String]) ?? []
                    let cur = (dict["current"] as? String) ?? "auto"
                    self.parent.onQualities(lvls, cur)
                case "qualityChanged":
                    let cur = (dict["current"] as? String) ?? "auto"
                    self.parent.onQualities([], cur)
                case "captionsState":
                    let en = (dict["enabled"] as? Bool) ?? false
                    self.parent.onCaptionsState(en)
                case "error": self.parent.onReady()
                default: break
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.parent.onReady()
            }
        }
    }
}

// MARK: - Single-Episode / Channel Picker Sheet (<= 160 centered window)

struct PlayerListSheet: View {
    let title: String
    let channels: [ChannelItem]
    let currentChannelId: String
    let onPickChannel: (ChannelItem) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ZStack {
                LxbTheme.backgroundGradient
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(channels) { ch in
                                let active = (ch.id == currentChannelId)
                                Button {
                                    onPickChannel(ch)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(SubtitleSanitizer.cleanMovieTitle(ch.name))
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundColor(.white)
                                                .lineLimit(2)
                                            let sub = SubtitleSanitizer.sanitizeCastSubtitle(ch.group)
                                            if !sub.isEmpty {
                                                Text(sub)
                                                    .font(.caption2)
                                                    .foregroundColor(LxbTheme.textSecondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                        if active {
                                            Image(systemName: "play.fill")
                                                .foregroundColor(LxbTheme.accentCyan)
                                        }
                                    }
                                    .padding(12)
                                    .lxbGlassCard(active: active, cornerRadius: 12)
                                }
                                .buttonStyle(.plain)
                                .id(ch.id)
                            }
                        }
                        .padding(14)
                    }
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            proxy.scrollTo(currentChannelId, anchor: .center)
                        }
                    }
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

// MARK: - 3D / NguonC WebView Embed Bridge & View (Android v1.0.15 Parity)

final class Embed3dWebBridge {
    weak var webView: WKWebView?

    func send(cmd: String, val: Any) {
        guard let webView else { return }
        let valJs: String
        if let n = val as? NSNumber {
            valJs = "\(n)"
        } else {
            let escaped = String(describing: val).replacingOccurrences(of: "'", with: "\\'")
            valJs = "'\(escaped)'"
        }
        let js = "(function(){var f=document.getElementById('f');if(f&&f.contentWindow){f.contentWindow.postMessage({luxubu3d:'cmd',cmd:'\(cmd)',val:\(valJs)},'*');}else if(window.__luxubu3dCmd){window.__luxubu3dCmd('\(cmd)',\(valJs));}})();"
        DispatchQueue.main.async {
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }
}

struct Embed3dWebView: UIViewRepresentable {
    let embedUrl: String
    let referer: String
    let isNguonc: Bool
    let reloadNonce: Int
    let scaleMode: VideoScaleMode
    let bridge: Embed3dWebBridge
    let onState: (Double, Double, Bool, Bool, Bool, Bool, Int, Int, [String], Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.allowsPictureInPictureMediaPlayback = false
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let ucc = WKUserContentController()
        ucc.add(context.coordinator, name: "luxubu3d")
        let userScript = WKUserScript(
            source: Hh3dResolver.playerAgentJs,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        ucc.addUserScript(userScript)
        // Layer 2 Remote Hot-Patch JS (SHA-256 verified from Backend mode=agent, safely isolated)
        let hotPatch = Hh3dResolver.shared.effectiveAgentPatchJs(isNguonc: isNguonc)
        if !hotPatch.isEmpty {
            let wrappedPatch = "try{\n\(hotPatch)\n}catch(_lxbErr){}"
            ucc.addUserScript(WKUserScript(source: wrappedPatch, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        cfg.userContentController = ucc

        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.customUserAgent = Hh3dResolver.userAgent
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        bridge.webView = web
        context.coordinator.loadWrapper(into: web, embedUrl: embedUrl, referer: referer, isNguonc: isNguonc, nonce: reloadNonce)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        bridge.webView = web
        let fitCss: String = (scaleMode == .fill) ? "cover" : (scaleMode == .stretch ? "fill" : "contain")
        if context.coordinator.lastFit != fitCss {
            context.coordinator.lastFit = fitCss
            bridge.send(cmd: "fit", val: fitCss)
        }
        if context.coordinator.lastUrl != embedUrl || context.coordinator.lastNonce != reloadNonce {
            context.coordinator.loadWrapper(into: web, embedUrl: embedUrl, referer: referer, isNguonc: isNguonc, nonce: reloadNonce)
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "luxubu3d")
        uiView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var parent: Embed3dWebView
        var lastUrl: String = ""
        var lastReferer: String = ""
        var lastDirectTopLevel: Bool = false
        var lastNonce: Int = -1
        var lastFit: String = "contain"

        init(parent: Embed3dWebView) { self.parent = parent }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            // Block ad/popup window.open and target="_blank" redirects (e.g. streamc.xyz ads.js)
            return nil
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let targetFrame = navigationAction.targetFrame, targetFrame.isMainFrame else {
                decisionHandler(.allow)
                return
            }
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let scheme = (url.scheme ?? "").lowercased()
            if scheme == "about" || scheme == "data" || scheme == "blob" {
                decisionHandler(.allow)
                return
            }
            guard scheme == "http" || scheme == "https" else {
                decisionHandler(.cancel)
                return
            }
            let lowerUrl = url.absoluteString.lowercased()
            let targetHost = (url.host ?? "").lowercased()
            let expectedHost = (URL(string: lastUrl)?.host ?? "").lowercased()
            let refererHost = (URL(string: lastReferer)?.host ?? "").lowercased()

            let isExpectedHost = !expectedHost.isEmpty && (targetHost == expectedHost || targetHost.hasSuffix("." + expectedHost))
            let isRefererHost = !refererHost.isEmpty && (targetHost == refererHost || targetHost.hasSuffix("." + refererHost))
            let isTrustedEmbed = lowerUrl.contains(".streamc.xyz/embed.php")
                || targetHost.hasSuffix("streamc.xyz")
                || targetHost.hasSuffix("streamfree.vip")
                || targetHost.hasSuffix("nguonc.com")
                || Hh3dResolver.shared.matchesTrustedEmbedHost(url: url, isNguonc: parent.isNguonc)

            if isExpectedHost || isRefererHost || isTrustedEmbed {
                decisionHandler(.allow)
            } else {
                // Block third-party ad redirects hijacking the main frame!
                decisionHandler(.cancel)
            }
        }

        func loadWrapper(into web: WKWebView, embedUrl: String, referer: String, isNguonc: Bool, nonce: Int) {
            lastUrl = embedUrl
            lastReferer = referer
            lastNonce = nonce
            lastDirectTopLevel = Hh3dResolver.isDirectTopLevelEmbed(embedUrl: embedUrl, isNguonc: isNguonc)

            let baseUrl = URL(string: referer)
            if lastDirectTopLevel {
                // Direct top-level anchor click navigation with referrerpolicy="origin" (exact streamc.xyz / NguonC parity!)
                let html = Hh3dResolver.buildDirectAnchorHostHtml(embedUrl: embedUrl)
                web.loadHTMLString(html, baseURL: baseUrl)
                return
            }

            let safeSrc = embedUrl
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            let refPolicy = Hh3dResolver.shared.effectiveReferrerPolicy(embedUrl: embedUrl, isNguonc: isNguonc)
            let html = """
            <!doctype html><html><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,viewport-fit=cover">
            <style>html,body,iframe{margin:0;padding:0;width:100%;height:100%;background:#000;border:0;overflow:hidden}</style>
            </head><body>
            <iframe id="f" src="\(safeSrc)" referrerpolicy="\(refPolicy)" allowfullscreen allow="autoplay;fullscreen;encrypted-media" playsinline></iframe>
            </body></html>
            """
            web.loadHTMLString(html, baseURL: baseUrl)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "luxubu3d", let dict = message.body as? [String: Any],
                  let type = dict["type"] as? String, type == "state" else { return }
            DispatchQueue.main.async {
                let t = (dict["t"] as? Double) ?? (dict["t"] as? NSNumber)?.doubleValue ?? 0
                let d = (dict["d"] as? Double) ?? (dict["d"] as? NSNumber)?.doubleValue ?? 0
                let paused = (dict["paused"] as? Bool) ?? false
                let buffering = (dict["buffering"] as? Bool) ?? false
                let ended = (dict["ended"] as? Bool) ?? false
                let hasFrame = (dict["hasFrame"] as? Bool) ?? false
                let vw = (dict["vw"] as? Int) ?? (dict["vw"] as? NSNumber)?.intValue ?? 0
                let vh = (dict["vh"] as? Int) ?? (dict["vh"] as? NSNumber)?.intValue ?? 0
                let levels = (dict["levels"] as? [String]) ?? []
                let curLvl = (dict["currentLevel"] as? Int) ?? (dict["currentLevel"] as? NSNumber)?.intValue ?? -1
                self.parent.onState(t, d, paused, buffering, ended, hasFrame, vw, vh, levels, curLvl)
            }
        }
    }
}
