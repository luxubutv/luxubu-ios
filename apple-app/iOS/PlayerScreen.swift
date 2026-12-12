import SwiftUI
import AVKit
import AVFoundation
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
    case subtitles
    case audio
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
    @State private var activePicker: PlayerPickerKind? = nil

    // Android-mobile style auto-hiding HUD & gesture states
    @State private var controlsVisible: Bool = true
    @State private var isLocked: Bool = false
    @State private var lockPromptVisible: Bool = false
    @State private var hideWorkItem: DispatchWorkItem? = nil
    @State private var lockHideWorkItem: DispatchWorkItem? = nil
    @State private var scaleMode: VideoScaleMode = .fit

    // Seekbar dragging, double-tap & auto-next debounce
    @State private var isScrubbing: Bool = false
    @State private var scrubValue: Double = 0
    @State private var seekFlashText: String? = nil
    @State private var seekFlashOnRight: Bool = true
    @State private var seekFlashWorkItem: DispatchWorkItem? = nil
    @State private var toastMessage: String? = nil
    @State private var toastWorkItem: DispatchWorkItem? = nil
    @State private var lastAutoAdvanceAt: Date = .distantPast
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
        _episodes = State(initialValue: request.episodes)
        _currentEpIndex = State(initialValue: request.currentEpisodeIndex)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // 1. Full-screen edge-to-edge video surface (Native AVPlayer or Clean &controls=0 YouTube WKWebView)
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
            } else {
                VideoPlayerLayerView(
                    player: controller.player,
                    scaleMode: scaleMode,
                    pipBridge: controller.pipBridge
                )
                .ignoresSafeArea()

                // Interactive tap & double-tap gesture overlay (iOS 15+ safe 3-zone layout)
                gestureCatcherLayer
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
                    HStack(spacing: 12) {
                        Button("Thử phát lại") {
                            loadCurrentStream()
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .lxbGlassCard(active: true, cornerRadius: 10)

                        if canGoNext {
                            Button("Mục tiếp theo") {
                                goNext()
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .lxbGlassCard(cornerRadius: 10)
                        }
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
                .opacity((controlsVisible && !isLocked && activePicker == nil) ? 1 : 0)
                .allowsHitTesting(controlsVisible && !isLocked && activePicker == nil)
                .animation(.easeInOut(duration: 0.22), value: controlsVisible)
                .animation(.easeInOut(duration: 0.2), value: isLocked)
                .animation(.easeInOut(duration: 0.16), value: activePicker != nil)

            // 7. In-Player Glass Picker Modal (Resolution, Subtitles, Audio, Speed — immune to 3s auto-hide!)
            if let picker = activePicker {
                pickerOverlay(for: picker)
                    .transition(.opacity)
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
                advanceNextIfPossible()
            }
            loadCurrentStream()
            showControlsAndResetTimer()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            channelSwitchTask?.cancel()
            cancelAllTimers()
            controller.stopAndSave()
        }
        .onChange(of: controller.isPlaying) { playing in
            if playing {
                if controlsVisible && !isScrubbing && !showDrawer && activePicker == nil {
                    scheduleAutoHide()
                }
            } else if !controller.isBuffering && activePicker == nil {
                // Keep HUD visible when explicitly paused (classic Android mobile behavior)
                hideWorkItem?.cancel()
                withAnimation(.easeInOut(duration: 0.2)) {
                    controlsVisible = true
                }
            }
        }
        .onChange(of: showDrawer) { open in
            if open {
                hideWorkItem?.cancel()
            } else {
                scheduleAutoHide()
            }
        }
        .onChange(of: activePicker) { picker in
            if picker != nil {
                hideWorkItem?.cancel()
            } else {
                scheduleAutoHide()
            }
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
                    showDrawer = false
                    switchToChannel(ch)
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
        if controller.isYoutubeStream || controller.youtubeVideoId != nil || request.isYoutube { return true }
        if episodes.count > 0 || request.isMovie { return true }
        if currentChannel.isSportsSeekable { return true }
        if controller.duration.isFinite && controller.duration > 15 { return true }
        return false
    }

    // MARK: - Gesture Layer (Single tap toggle HUD, Double-tap left/right ±10s, center Play/Pause)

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
            }
        }
        .ignoresSafeArea()
    }

    // MARK: - Redesigned Android-Parity HUD Overlay

    private var hudOverlay: some View {
        ZStack {
            // Center Controls (ALL players: Sports, Live TV, YouTube, 7 Cinemas!)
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

    /// Centered Transport Controls matching Android APK player:
    /// - Seekable (Cinemas, YouTube, Sports Highlights/Full Match): [⏮] [↺10] [▶/⏸] [10↻] [⏭]
    /// - Live TV & Live Sports: [⏮] [▶/⏸] [⏭]
    private var centerControlsOverlay: some View {
        HStack(spacing: isSeekableContent ? 22 : 34) {
            // Previous Episode / Channel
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

            // Rewind 10s (hidden on Live TV & Live Sports)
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

            // Primary Center Play / Pause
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

            // Forward 10s (hidden on Live TV & Live Sports)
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

            // Next Episode / Channel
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

    // Top bar kept 100% unchanged per user requirement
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
                Text(currentChannel.group)
                    .font(.caption2)
                    .foregroundColor(LxbTheme.textSecondary)
                    .lineLimit(1)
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

            // Native AirPlay picker
            if controller.youtubeVideoId == nil {
                AirPlayButtonView()
                    .frame(width: 34, height: 34)
                    .lxbGlassCard(cornerRadius: 10)
            }

            // Native Picture-in-Picture
            if controller.youtubeVideoId == nil && controller.pipBridge.isSupported {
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
                isFav = appState.toggleFavorite(currentChannel, sourceId: request.sourceId)
                showToast(isFav ? "Đã thêm vào Yêu thích" : "Đã bỏ khỏi Yêu thích")
                showControlsAndResetTimer()
            } label: {
                Image(systemName: isFav ? "star.fill" : "star")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(isFav ? .yellow : .white)
                    .frame(width: 34, height: 34)
                    .lxbGlassCard(cornerRadius: 10)
            }

            if episodes.count > 1 || request.siblingChannels.count > 1 {
                Button {
                    showDrawer = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .lxbGlassCard(cornerRadius: 10)
                }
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

    /// Bottom Control Bar:
    /// - Seekbar ONLY on VOD / Cinemas / YouTube / Highlights / Full Match (NEVER on Live TV or Live Sports!)
    /// - Bottom-Left: Reload button
    /// - Bottom-Right exact order (left -> right):
    ///   1. Resolution (HD 1080p / 720p / 4K / Auto)
    ///   2. Subtitles (Phụ đề / Phụ đề VN)
    ///   3. Audio Track (Âm thanh)
    ///   4. Playback Speed (1×)
    ///   5. Aspect Ratio / Fit (Vừa / Full / Đầy)
    ///   6. Rotate / Landscape (iPhone & iPad)
    private var bottomControlBar: some View {
        VStack(spacing: 8) {
            if !isLiveStream && isSeekableContent && controller.duration > 0 {
                HStack(spacing: 10) {
                    Text(Self.formatTime(isScrubbing ? scrubValue : controller.currentTime))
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
                    .tint(LxbTheme.accentCyan)

                    Text(Self.formatTime(controller.duration))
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

                // Bottom-right controls in exact requested order (scroll-safe on narrow iPhone 8 portrait)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        // 1. Resolution Selector (FIRST on the left; displays active resolution directly!)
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

                        // 2. Subtitles (Phụ đề / Phụ đề VN)
                        if showSubtitlesButton {
                            Button {
                                if controller.youtubeVideoId != nil {
                                    let next = !controller.youtubeCaptionsEnabled
                                    controller.setYoutubeCaptions(enabled: next)
                                    showToast(next ? "Phụ đề YouTube: Bật" : "Phụ đề YouTube: Tắt")
                                    showControlsAndResetTimer()
                                } else {
                                    openPicker(.subtitles)
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "captions.bubble")
                                        .font(.system(size: 12, weight: .bold))
                                    Text(subtitleButtonLabel)
                                        .font(.caption.weight(.bold))
                                        .lineLimit(1)
                                }
                                .foregroundColor(isSubtitlesActive ? LxbTheme.accentCyan : .white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .lxbGlassCard(active: isSubtitlesActive, cornerRadius: 10)
                            }
                        }

                        // 3. Audio Track (Âm thanh)
                        if controller.youtubeVideoId == nil && !controller.availableAudioTracks.isEmpty {
                            Button {
                                openPicker(.audio)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .font(.system(size: 12, weight: .bold))
                                    Text("Âm thanh")
                                        .font(.caption.weight(.bold))
                                        .lineLimit(1)
                                }
                                .foregroundColor(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .lxbGlassCard(cornerRadius: 10)
                            }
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

    private var showSubtitlesButton: Bool {
        if controller.youtubeVideoId != nil { return true }
        return controller.availableSubtitleTracks.count > 1
    }

    private var isSubtitlesActive: Bool {
        if controller.youtubeVideoId != nil { return controller.youtubeCaptionsEnabled }
        return controller.selectedSubtitleTrackId != "off"
    }

    private var subtitleButtonLabel: String {
        if controller.youtubeVideoId != nil {
            return controller.youtubeCaptionsEnabled ? "Phụ đề: Bật" : "Phụ đề"
        }
        return controller.selectedSubtitleTrackId == "off" ? "Phụ đề" : "Phụ đề VN"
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
                                Text("Luồng phát này chỉ cung cấp 1 chất lượng gốc (\(controller.detectedResolutionLabel ?? "HD")).")
                                    .font(.caption2)
                                    .foregroundColor(LxbTheme.textSecondary)
                                    .multilineTextAlignment(.center)
                                    .padding(.top, 4)
                                    .padding(.horizontal, 8)
                            }

                        case .subtitles:
                            ForEach(controller.availableSubtitleTracks) { sub in
                                pickerRow(title: sub.label, selected: sub.id == controller.selectedSubtitleTrackId) {
                                    controller.selectSubtitleTrack(sub)
                                    closePicker()
                                    showToast("Phụ đề: \(sub.label)")
                                }
                            }

                        case .audio:
                            ForEach(controller.availableAudioTracks) { track in
                                pickerRow(title: track.label, selected: track.id == controller.selectedAudioTrackId) {
                                    controller.selectAudioTrack(track)
                                    closePicker()
                                    showToast("Âm thanh: \(track.label)")
                                }
                            }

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
        case .subtitles: return "Chọn phụ đề"
        case .audio: return "Chọn nguồn âm thanh"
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
        guard !isLocked, !isScrubbing, !showDrawer, activePicker == nil, controller.errorMessage == nil else { return }
        if !controller.isPlaying && !controller.isBuffering {
            return
        }
        let work = DispatchWorkItem {
            if !isLocked && !isScrubbing && !showDrawer && activePicker == nil && controller.errorMessage == nil {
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

    // MARK: - Formatting & Navigation Helpers

    private static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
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
        if episodes.count > 1 && currentEpIndex > 0 {
            currentEpIndex -= 1
            showToast("Đang phát: \(episodes[currentEpIndex].name)")
            loadCurrentStream()
        } else if let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }), idx > 0 {
            switchToChannel(request.siblingChannels[idx - 1])
        }
    }

    private func goNext() {
        if episodes.count > 1 && currentEpIndex + 1 < episodes.count {
            currentEpIndex += 1
            showToast("Đang phát: \(episodes[currentEpIndex].name)")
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
        isFav = KeychainStore.shared.isFavorite(channel: ch)
        appState.recordWatched(ch, sourceId: request.sourceId)

        // Resolve searched cinema item or multi-episode cinema URL automatically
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

    /// Auto-next upon video completion across:
    /// - All 7 Cinemas (next episode, or next movie in queue when single movie)
    /// - Sports (Highlights + Full Matches)
    /// - YouTube (Highlights, Phim AI, Karaoke, and Search Results — BOTH Native HLS and WKWebView!)
    private func advanceNextIfPossible() {
        let now = Date()
        guard now.timeIntervalSince(lastAutoAdvanceAt) >= 1.5 else { return }
        lastAutoAdvanceAt = now

        if episodes.count > 1 && currentEpIndex + 1 < episodes.count {
            let nextName = episodes[currentEpIndex + 1].name
            showToast("Tự chuyển tập: \(nextName)")
            currentEpIndex += 1
            loadCurrentStream()
            return
        }

        let isAutoNextCategory = currentChannel.isSportsSeekable
            || request.isYoutube
            || controller.isYoutubeStream
            || controller.youtubeVideoId != nil
            || YoutubeResolver.extractVideoId(from: currentChannel.url) != nil
            || request.isMovie

        if isAutoNextCategory,
           let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }),
           idx + 1 < request.siblingChannels.count {
            let nextCh = request.siblingChannels[idx + 1]
            showToast("Tự chuyển tiếp: \(nextCh.name)")
            switchToChannel(nextCh)
        }
    }

    private func loadCurrentStream() {
        let targetUrl = episodes.indices.contains(currentEpIndex) ? episodes[currentEpIndex].url : currentChannel.url
        let epName = episodes.indices.contains(currentEpIndex) ? episodes[currentEpIndex].name : nil

        // If a Cinema Search item was opened from Recents/Favorites with empty url, resolve it on demand
        if targetUrl.isEmpty && !currentChannel.searchProvider.isEmpty && !currentChannel.searchSlug.isEmpty {
            switchToChannel(currentChannel)
            return
        }

        controller.play(
            rawUrl: targetUrl,
            title: currentChannel.name,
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

// MARK: - Native Player Controller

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
    private var audioSelectionGroup: AVMediaSelectionGroup? = nil
    private var legibleSelectionGroup: AVMediaSelectionGroup? = nil

    private var currentSessionId: String = ""
    private var currentRawUrl: String = ""
    private var currentResolvedUrl: String = ""
    private var currentOriginalYoutubeId: String? = nil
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
    private var currentPreferNoAutoSub: Bool = false
    private var qualitySwitchNonce: Int = 0
    private var prepareTask: Task<Void, Never>? = nil
    private var hasRestoredResume: Bool = false
    private var pendingQualitySeekSeconds: Double? = nil
    private var lastResumeSaveAt: TimeInterval = 0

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
        clearKeyHex: String = "",
        preferNoAutoSubtitles: Bool = false
    ) {
        stopAndSave()
        let sid = UUID().uuidString
        currentSessionId = sid
        currentRawUrl = rawUrl
        currentResolvedUrl = rawUrl
        currentOriginalYoutubeId = nil
        currentTitle = title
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
        audioSelectionGroup = nil
        legibleSelectionGroup = nil
        currentTime = 0
        duration = 0
        isPlaying = false
        playbackRate = 1.0
        isBuffering = true
        youtubeVideoId = nil
        isYoutubeStream = false
        youtubeCaptionsEnabled = false
        youtubeReloadStartSeconds = 0

        if let ytId = YoutubeResolver.extractVideoId(from: rawUrl) {
            isYoutubeStream = true
            currentOriginalYoutubeId = ytId
            prepareTask = Task { @MainActor [weak self] in
                guard let self else { return }
                // Layer 1: Try verified native YouTube IOS HLS (gives full 4K/1080p/720p/480p/360p in AVPlayer!)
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
                // Layer 2: Clean &controls=0 WKWebView embed with native Safari UA (Desktop mode on iPad!)
                self.activateYoutubeWebViewFallback(videoId: ytId, startSeconds: 0)
            }
            return
        }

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
            self.currentResolvedUrl = prepared.resolvedTargetUrl
            self.currentIsDash = prepared.isDash
            self.currentIsHlsHint = prepared.isPlaylistHint
            self.startAVPlayer(url: prepared.url)
        }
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
        if youtubeVideoId != nil {
            youtubeBridge.togglePlay()
            isPlaying.toggle()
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
    }

    func seekTo(seconds: Double) {
        guard seconds.isFinite else { return }
        let clamped = max(0, duration > 0 ? min(seconds, duration) : seconds)
        currentTime = clamped
        if youtubeVideoId != nil {
            youtubeBridge.seekTo(seconds: clamped)
            return
        }
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func selectAudioTrack(_ track: MediaTrackOption) {
        guard let item = player.currentItem, let group = audioSelectionGroup, let opt = track.option else { return }
        item.select(opt, in: group)
        selectedAudioTrackId = track.id
    }

    func selectSubtitleTrack(_ track: MediaTrackOption) {
        guard let item = player.currentItem, let group = legibleSelectionGroup else { return }
        item.select(track.option, in: group)
        selectedSubtitleTrackId = track.id
    }

    /// Switches video resolution reliably for HLS, DASH, Ok.ru Highlights, Film4k 4K, and YouTube.
    /// Returns an optional user-facing toast message if no reload was needed.
    @discardableResult
    func selectQuality(_ option: StreamQualityOption) -> String? {
        if youtubeVideoId != nil {
            selectedQuality = option
            let target = (option.id == "auto") ? "default" : option.id
            youtubeBridge.setQuality(target)
            return "Độ phân giải: \(option.label)"
        }

        // Single-resolution progressive MP4 (e.g. Xoilac Full Match .mp4) — never break playback by reloading!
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
        let route = currentIsDash ? "/proxy/dash-master.m3u8" : "/proxy/master.m3u8"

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
        startAVPlayer(url: proxyUrl)
        return "Đang chuyển sang \(option.label)..."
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
        item.preferredPeakBitRate = 0
        item.preferredMaximumResolution = .zero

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

                    Task { @MainActor [weak self, weak it] in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        guard let self, let it, self.player.currentItem === it else { return }
                        self.updateDetectedResolution(from: it)
                        let d2 = it.duration.seconds
                        if d2.isFinite && d2 > 0 { self.duration = d2 }
                        if self.availableAudioTracks.isEmpty || self.availableSubtitleTracks.count <= 1 {
                            self.loadMediaTracks(for: it, autoSelectVietnameseSub: false)
                        }
                    }
                case .failed:
                    // If a native YouTube HLS stream failed mid-load, seamlessly fall back to WKWebView embed!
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
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self, let item = self.player.currentItem else { return }
                let dur = item.duration.seconds
                let pos = time.seconds
                if pos.isFinite && pos >= 0 {
                    self.currentTime = pos
                }
                if dur.isFinite && dur > 0 {
                    self.duration = dur
                }
                let now = Date().timeIntervalSince1970
                if pos.isFinite && dur.isFinite && dur > 60 && (now - self.lastResumeSaveAt) >= 10 {
                    self.lastResumeSaveAt = now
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

    private func loadMediaTracks(for item: AVPlayerItem, autoSelectVietnameseSub: Bool) {
        Task {
            let audible = try? await item.asset.loadMediaSelectionGroup(for: .audible)
            let legible = try? await item.asset.loadMediaSelectionGroup(for: .legible)

            await MainActor.run { [weak self, weak item] in
                guard let self, let item, self.player.currentItem === item else { return }

                // 1. Audio tracks
                self.audioSelectionGroup = audible
                if let audible, !audible.options.isEmpty {
                    let currentSelected = item.currentMediaSelection.selectedMediaOption(in: audible)
                    var list: [MediaTrackOption] = []
                    for (idx, opt) in audible.options.enumerated() {
                        let rawName = opt.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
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

                // 2. Subtitle tracks (clean branding; auto-OFF on YouTube, auto-VN on Cinemas!)
                self.legibleSelectionGroup = legible
                if let legible, !legible.options.isEmpty {
                    var subs: [MediaTrackOption] = [
                        MediaTrackOption(id: "off", label: "Tắt phụ đề", option: nil)
                    ]
                    var vnCandidate: MediaTrackOption? = nil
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
                        let cleanName: String
                        if isVn {
                            cleanName = "Phụ đề VN"
                        } else if rawName.isEmpty {
                            cleanName = "Phụ đề #\(idx + 1)"
                        } else {
                            cleanName = rawName
                        }
                        let subId = "sub:\(idx)"
                        let entry = MediaTrackOption(id: subId, label: cleanName, option: opt)
                        subs.append(entry)
                        if vnCandidate == nil && isVn {
                            vnCandidate = entry
                        }
                        if opt == currentSelected {
                            currentId = subId
                        }
                    }

                    self.availableSubtitleTracks = subs
                    if self.currentPreferNoAutoSub {
                        item.select(nil, in: legible)
                        self.selectedSubtitleTrackId = "off"
                    } else if autoSelectVietnameseSub, let vn = vnCandidate, let vnOpt = vn.option {
                        item.select(vnOpt, in: legible)
                        self.selectedSubtitleTrackId = vn.id
                    } else {
                        self.selectedSubtitleTrackId = currentId
                    }
                }
            }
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

    func seekRelative(seconds: Double) {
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
        pipBridge.detach()
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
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

// MARK: - YouTube WebView (Zero Native Bar Collision, Real Device Safari UA, Desktop Mode on iPad)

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
                case "ready":
                    self.parent.onReady()
                case "playing":
                    self.parent.onPlaying()
                case "paused":
                    self.parent.onPaused()
                case "time":
                    let cur = (dict["current"] as? Double) ?? (dict["current"] as? NSNumber)?.doubleValue ?? 0
                    let dur = (dict["duration"] as? Double) ?? (dict["duration"] as? NSNumber)?.doubleValue ?? 0
                    let playing = (dict["playing"] as? Bool) ?? false
                    self.parent.onTimeUpdate(cur, dur, playing)
                case "ended":
                    self.parent.onEnded()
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
                case "error":
                    self.parent.onReady()
                default:
                    break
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

// MARK: - Episode / Channel Picker Sheet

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
