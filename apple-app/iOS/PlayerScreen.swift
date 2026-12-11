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

    // Android-mobile style auto-hiding HUD & gesture states
    @State private var controlsVisible: Bool = true
    @State private var isLocked: Bool = false
    @State private var lockPromptVisible: Bool = false
    @State private var hideWorkItem: DispatchWorkItem? = nil
    @State private var lockHideWorkItem: DispatchWorkItem? = nil
    @State private var scaleMode: VideoScaleMode = .fit

    // Seekbar dragging & double-tap visual feedback
    @State private var isScrubbing: Bool = false
    @State private var scrubValue: Double = 0
    @State private var seekFlashText: String? = nil
    @State private var seekFlashOnRight: Bool = true
    @State private var seekFlashWorkItem: DispatchWorkItem? = nil
    @State private var toastMessage: String? = nil
    @State private var toastWorkItem: DispatchWorkItem? = nil

    private let autoHideDelay: TimeInterval = 3.0

    private let speedOptions: [(label: String, rate: Float)] = [
        ("0.5×", 0.5),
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

            // 1. Full-screen edge-to-edge video surface (ZERO double native controls, ZERO broken modal fullscreen)
            if let ytId = controller.youtubeVideoId {
                YoutubeEmbedWebView(
                    videoId: ytId,
                    reloadNonce: controller.youtubeReloadNonce,
                    bridge: controller.youtubeBridge,
                    onReady: {
                        controller.handleYoutubeReady()
                        scheduleAutoHide()
                    },
                    onEnded: {
                        controller.onEnded?()
                    },
                    onQualities: { levels, current in
                        controller.handleYoutubeQualities(levels: levels, current: current)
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

            // 6. Auto-hiding Android-style HUD overlay (keep in tree via opacity so open native Menus never drop mid-selection)
            hudOverlay
                .opacity((controlsVisible && !isLocked) ? 1 : 0)
                .allowsHitTesting(controlsVisible && !isLocked)
                .animation(.easeInOut(duration: 0.22), value: controlsVisible)
                .animation(.easeInOut(duration: 0.2), value: isLocked)

            // 7. Brief action toast (aspect mode, speed, audio/subtitle switch, auto-next)
            if let toast = toastMessage {
                VStack {
                    Text(toast)
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.75))
                        .overlay(
                            Capsule().stroke(LxbTheme.accentCyan.opacity(0.65), lineWidth: 1)
                        )
                        .clipShape(Capsule())
                        .padding(.top, 60)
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
            cancelAllTimers()
            controller.stopAndSave()
        }
        .onChange(of: controller.isPlaying) { playing in
            if playing {
                if controlsVisible && !isScrubbing && !showDrawer {
                    scheduleAutoHide()
                }
            } else if controller.youtubeVideoId == nil && !controller.isBuffering {
                // Keep HUD visible when user explicitly pauses (classic Android mobile behavior)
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

    // MARK: - Gesture Layer (Single tap toggle HUD, Double-tap left/right ±10s, center Play/Pause)

    private var gestureCatcherLayer: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                // Left 35% — Double-tap -10s
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: geo.size.width * 0.35, height: geo.size.height)
                    .onTapGesture(count: 2) {
                        handleDoubleTapSeek(seconds: -10, isRight: false)
                    }
                    .onTapGesture(count: 1) {
                        handleSingleTapSurface()
                    }

                // Center 30% — Double-tap Play/Pause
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

                // Right 35% — Double-tap +10s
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

    // MARK: - Full Android-style HUD Overlay

    private var hudOverlay: some View {
        ZStack {
            // Center play/pause & ±10s controls (native player only; YouTube uses its own center play/pause)
            if controller.youtubeVideoId == nil && !controller.isBuffering && controller.errorMessage == nil {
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
        HStack(spacing: 36) {
            if isSeekableContent {
                Button {
                    controller.seekRelative(seconds: -10)
                    flashSeekOverlay(text: "-10 giây", isRight: false)
                    showControlsAndResetTimer()
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 54, height: 54)
                        .background(Color.black.opacity(0.45))
                        .clipShape(Circle())
                }
            } else if canGoPrevious {
                Button {
                    goPrevious()
                    showControlsAndResetTimer()
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 50, height: 50)
                        .background(Color.black.opacity(0.45))
                        .clipShape(Circle())
                }
            }

            Button {
                controller.togglePlayPause()
                showControlsAndResetTimer()
            } label: {
                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 68, height: 68)
                    .background(Color.black.opacity(0.55))
                    .overlay(Circle().stroke(LxbTheme.accentCyan.opacity(0.65), lineWidth: 1.5))
                    .clipShape(Circle())
            }

            if isSeekableContent {
                Button {
                    controller.seekRelative(seconds: 10)
                    flashSeekOverlay(text: "+10 giây", isRight: true)
                    showControlsAndResetTimer()
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 54, height: 54)
                        .background(Color.black.opacity(0.45))
                        .clipShape(Circle())
                }
            } else if canGoNext {
                Button {
                    goNext()
                    showControlsAndResetTimer()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 50, height: 50)
                        .background(Color.black.opacity(0.45))
                        .clipShape(Circle())
                }
            }
        }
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
                    if controller.youtubeVideoId == nil && !isSeekableContent && controller.isPlaying {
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

            // Touch lock button (Android mobile parity)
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

            // Native Picture-in-Picture (when supported)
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

    private var bottomControlBar: some View {
        VStack(spacing: 8) {
            // Horizontal Seekbar for VOD / Movie / Highlight / Full Match
            if controller.youtubeVideoId == nil && isSeekableContent && controller.duration > 0 {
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

            // Action Controls Row (scroll-safe on narrow iPhone 8 portrait, full spread on landscape)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    if canGoPrevious {
                        Button {
                            goPrevious()
                            showControlsAndResetTimer()
                        } label: {
                            Image(systemName: "backward.end.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .lxbGlassCard(cornerRadius: 10)
                        }
                    }

                    if controller.youtubeVideoId != nil {
                        Button {
                            controller.seekRelative(seconds: -10)
                            showControlsAndResetTimer()
                        } label: {
                            Image(systemName: "gobackward.10")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .lxbGlassCard(cornerRadius: 10)
                        }

                        Button {
                            controller.seekRelative(seconds: 10)
                            showControlsAndResetTimer()
                        } label: {
                            Image(systemName: "goforward.10")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .lxbGlassCard(cornerRadius: 10)
                        }
                    }

                    if canGoNext {
                        Button {
                            goNext()
                            showControlsAndResetTimer()
                        } label: {
                            Image(systemName: "forward.end.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .lxbGlassCard(cornerRadius: 10)
                        }
                    }

                    // Audio Track Picker — placed BEFORE Speed (matching Android player spec!)
                    if controller.youtubeVideoId == nil && !controller.availableAudioTracks.isEmpty {
                        Menu {
                            ForEach(controller.availableAudioTracks) { track in
                                Button {
                                    controller.selectAudioTrack(track)
                                    showToast("Âm thanh: \(track.label)")
                                    showControlsAndResetTimer()
                                } label: {
                                    if track.id == controller.selectedAudioTrackId {
                                        Label(track.label, systemImage: "checkmark")
                                    } else {
                                        Text(track.label)
                                    }
                                }
                            }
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

                    // Subtitle Picker (Phụ đề VN)
                    if controller.youtubeVideoId == nil && controller.availableSubtitleTracks.count > 1 {
                        Menu {
                            ForEach(controller.availableSubtitleTracks) { sub in
                                Button {
                                    controller.selectSubtitleTrack(sub)
                                    showToast("Phụ đề: \(sub.label)")
                                    showControlsAndResetTimer()
                                } label: {
                                    if sub.id == controller.selectedSubtitleTrackId {
                                        Label(sub.label, systemImage: "checkmark")
                                    } else {
                                        Text(sub.label)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "captions.bubble")
                                    .font(.system(size: 12, weight: .bold))
                                Text(controller.selectedSubtitleTrackId == "off" ? "Phụ đề" : "Phụ đề VN")
                                    .font(.caption.weight(.bold))
                                    .lineLimit(1)
                            }
                            .foregroundColor(controller.selectedSubtitleTrackId == "off" ? .white : LxbTheme.accentCyan)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .lxbGlassCard(active: controller.selectedSubtitleTrackId != "off", cornerRadius: 10)
                        }
                    }

                    // Playback Speed Picker
                    Menu {
                        ForEach(speedOptions, id: \.rate) { item in
                            Button {
                                controller.setPlaybackSpeed(item.rate)
                                showToast("Tốc độ phát: \(item.label)")
                                showControlsAndResetTimer()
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
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .lxbGlassCard(active: abs(controller.playbackRate - 1.0) > 0.01, cornerRadius: 10)
                    }

                    // Quality / Resolution Picker
                    Menu {
                        ForEach(controller.availableQualities) { opt in
                            Button {
                                controller.selectQuality(opt)
                                showToast("Độ phân giải: \(opt.label)")
                                showControlsAndResetTimer()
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

                    // Fullscreen / Aspect Scale Mode toggle (Fit -> Full -> Stretch — zero modal crash!)
                    if controller.youtubeVideoId == nil {
                        Button {
                            scaleMode = scaleMode.next()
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
                    }

                    // Orientation Rotate button (Portrait <-> Landscape)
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

                    // Reload Stream button
                    Button {
                        loadCurrentStream()
                        showToast("Đang tải lại luồng phát...")
                        showControlsAndResetTimer()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .lxbGlassCard(cornerRadius: 10)
                    }
                }
                .padding(.horizontal, 12)
            }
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

    // MARK: - HUD Auto-Hide & Gesture Helpers

    private var isSeekableContent: Bool {
        if controller.duration.isFinite && controller.duration > 15 { return true }
        if episodes.count > 0 { return true }
        if currentChannel.isSportsSeekable { return true }
        return false
    }

    private func handleSingleTapSurface() {
        if isLocked {
            flashLockPrompt()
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
        showControlsAndResetTimer()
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
        guard !isLocked, !isScrubbing, !showDrawer, controller.errorMessage == nil else { return }
        if controller.youtubeVideoId == nil && !controller.isPlaying && !controller.isBuffering {
            return
        }
        let work = DispatchWorkItem {
            if !isLocked && !isScrubbing && !showDrawer && controller.errorMessage == nil {
                if controller.youtubeVideoId != nil || controller.isPlaying || controller.isBuffering {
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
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
            let nextName = episodes[currentEpIndex + 1].name
            showToast("Tự chuyển tập: \(nextName)")
            goNext()
        } else if (currentChannel.isSportsSeekable || controller.youtubeVideoId != nil) && canGoNext {
            if let idx = request.siblingChannels.firstIndex(where: { $0.id == currentChannel.id }),
               idx + 1 < request.siblingChannels.count {
                showToast("Tự chuyển tiếp: \(request.siblingChannels[idx + 1].name)")
            }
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
    @Published var youtubeReloadNonce: Int = 0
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
        isPlaying = true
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

    func togglePlayPause() {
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

    func selectQuality(_ option: StreamQualityOption) {
        selectedQuality = option

        if youtubeVideoId != nil {
            youtubeBridge.setQuality(option.id == "auto" ? "default" : option.id)
            return
        }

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
                    let dur = it.duration.seconds
                    self.duration = (dur.isFinite && dur > 0) ? dur : 0
                    self.loadMediaTracks(for: it, autoSelectVietnameseSub: true)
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

                // 2. Subtitle tracks (clean film4k.net -> Phụ đề VN)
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
                        let isVn = lang.hasPrefix("vi") || low.contains("việt") || low.contains("vietnamese") || low.contains("phụ đề vn") || low.contains("film4k")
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
                    if autoSelectVietnameseSub, let vn = vnCandidate, let vnOpt = vn.option {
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

// MARK: - YouTube WebView with Simultaneous Tap Detection for 3s Auto-Hide HUD

struct YoutubeEmbedWebView: UIViewRepresentable {
    let videoId: String
    let reloadNonce: Int
    let bridge: YoutubeWebBridge
    let onReady: () -> Void
    let onEnded: () -> Void
    let onQualities: ([String], String) -> Void
    let onUserTap: () -> Void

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

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSurfaceTap))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        web.addGestureRecognizer(tap)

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
