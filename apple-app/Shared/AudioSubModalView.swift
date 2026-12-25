import SwiftUI

// MARK: - Unified 2-Tab Android-Parity Glassmorphic Modal ("Âm thanh & Sub" | "Tùy chỉnh Sub")
// Shared cleanly by BOTH iPhone/iPad (touch) AND Apple TV (100% Siri Remote Focus Engine navigable).

public struct AudioSubTrackItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let badge: String

    public init(id: String, label: String, badge: String = "") {
        self.id = id
        self.label = label
        self.badge = badge
    }
}

public enum AudioSubModalTab: Int, Equatable {
    case tracks = 0
    case customize = 1
}

public struct AudioSubModalView: View {
    public let isTv: Bool
    public let isEmbed3dServerPicker: Bool
    public let audioTracks: [AudioSubTrackItem]
    public let selectedAudioId: String
    public let subtitleTracks: [AudioSubTrackItem]
    public let selectedSubtitleId: String
    public let onSelectAudio: (String) -> Void
    public let onSelectSubtitle: (String) -> Void
    public let onTabChanged: (AudioSubModalTab) -> Void
    public let onClose: () -> Void

    @State private var activeTab: AudioSubModalTab = .tracks
    @ObservedObject private var styleStore = SubtitleStyleStore.shared

    public init(
        isTv: Bool,
        isEmbed3dServerPicker: Bool = false,
        audioTracks: [AudioSubTrackItem],
        selectedAudioId: String,
        subtitleTracks: [AudioSubTrackItem],
        selectedSubtitleId: String,
        initialTab: AudioSubModalTab = .tracks,
        onSelectAudio: @escaping (String) -> Void,
        onSelectSubtitle: @escaping (String) -> Void,
        onTabChanged: @escaping (AudioSubModalTab) -> Void = { _ in },
        onClose: @escaping () -> Void
    ) {
        self.isTv = isTv
        self.isEmbed3dServerPicker = isEmbed3dServerPicker
        self.audioTracks = audioTracks
        self.selectedAudioId = selectedAudioId
        self.subtitleTracks = subtitleTracks
        self.selectedSubtitleId = selectedSubtitleId
        self._activeTab = State(initialValue: initialTab)
        self.onSelectAudio = onSelectAudio
        self.onSelectSubtitle = onSelectSubtitle
        self.onTabChanged = onTabChanged
        self.onClose = onClose
    }

    private let cyanActiveStart = Color(red: 22/255, green: 196/255, blue: 244/255)
    private let cyanActiveEnd = Color(red: 72/255, green: 230/255, blue: 248/255)
    private let cardBg = Color(red: 11/255, green: 25/255, blue: 48/255).opacity(0.88)
    private let pillBg = Color(red: 22/255, green: 45/255, blue: 78/255).opacity(0.78)
    private let borderColor = Color(red: 79/255, green: 195/255, blue: 247/255).opacity(0.55)
    private let yellowAccent = Color(red: 255/255, green: 224/255, blue: 75/255)

    public var body: some View {
        GeometryReader { geo in
            let isCompactPortrait = !isTv && geo.size.width < 560
            let modalMaxW: CGFloat = isTv ? min(geo.size.width * 0.84, 1340) : min(geo.size.width - 28, 760)
            let modalMaxH: CGFloat = isTv
                ? geo.size.height * (activeTab == .customize ? 0.72 : 0.78)
                : geo.size.height * (activeTab == .customize ? 0.74 : 0.80)

            ZStack {
                Color.black.opacity(isTv ? 0.42 : 0.48)
                    .ignoresSafeArea()
                    #if !os(tvOS)
                    .onTapGesture { onClose() }
                    #endif

                VStack(spacing: 0) {
                    VStack(spacing: isTv ? 18 : 10) {
                        headerRow(isCompact: isCompactPortrait)

                        if activeTab == .tracks {
                            tracksTabBody(isCompact: isCompactPortrait, maxHeight: modalMaxH - (isTv ? 110 : 74))
                        } else {
                            customizeTabBody(isCompact: isCompactPortrait, maxHeight: modalMaxH - (isTv ? 110 : 74))
                        }
                    }
                    .padding(.horizontal, isTv ? 28 : 14)
                    .padding(.vertical, isTv ? 22 : 12)
                    .frame(maxWidth: modalMaxW)
                    .background(
                        RoundedRectangle(cornerRadius: isTv ? 26 : 18, style: .continuous)
                            .fill(cardBg)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: isTv ? 26 : 18, style: .continuous)
                            .stroke(borderColor, lineWidth: isTv ? 2 : 1.2)
                    )
                    .shadow(color: Color.black.opacity(0.55), radius: 24, x: 0, y: 12)
                    .padding(.top, isTv ? 26 : 12)

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            onTabChanged(activeTab)
        }
        .onChange(of: activeTab) { newVal in
            onTabChanged(newVal)
        }
        #if os(tvOS)
        .onExitCommand { onClose() }
        #endif
    }

    // MARK: - Header Bar (≡ Âm thanh & Sub | ≡ Tùy chỉnh Sub   ...   ↻ Mặc định | ✕)

    @ViewBuilder
    private func headerRow(isCompact: Bool) -> some View {
        HStack(spacing: isTv ? 16 : 8) {
            tabPill(
                title: "Âm thanh & Sub",
                icon: "line.3.horizontal",
                active: activeTab == .tracks,
                compact: isCompact
            ) {
                activeTab = .tracks
            }

            tabPill(
                title: "Tùy chỉnh Sub",
                icon: "line.3.horizontal",
                active: activeTab == .customize,
                compact: isCompact
            ) {
                activeTab = .customize
            }

            Spacer(minLength: 4)

            actionPill(
                title: isCompact ? "" : "Mặc định",
                icon: "arrow.counterclockwise",
                compact: isCompact
            ) {
                styleStore.resetToDefaults()
            }

            closeCircleButton
        }
    }

    private func tabPill(title: String, icon: String, active: Bool, compact: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: isTv ? 10 : 5) {
                Image(systemName: icon)
                    .font(.system(size: isTv ? 20 : (compact ? 11 : 12.5), weight: .bold))
                Text(title)
                    .font(.system(size: isTv ? 22 : (compact ? 11.5 : 13), weight: .bold))
                    .lineLimit(1)
            }
            .foregroundColor(.white)
            .padding(.horizontal, isTv ? 26 : (compact ? 10 : 14))
            .padding(.vertical, isTv ? 14 : 8)
            .background(
                Capsule()
                    .fill(
                        active
                        ? AnyShapeStyle(LinearGradient(colors: [cyanActiveStart, cyanActiveEnd], startPoint: .leading, endPoint: .trailing))
                        : AnyShapeStyle(pillBg)
                    )
            )
            .overlay(
                Capsule()
                    .stroke(active ? Color.white.opacity(0.5) : borderColor.opacity(0.65), lineWidth: isTv ? 2 : 1)
            )
        }
        .buttonStyle(AudioSubAdaptiveButtonStyle(isTv: isTv, isCapsule: true, isSelected: active))
    }

    private func actionPill(title: String, icon: String, compact: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: isTv ? 8 : 5) {
                Image(systemName: icon)
                    .font(.system(size: isTv ? 20 : 12, weight: .bold))
                if !title.isEmpty {
                    Text(title)
                        .font(.system(size: isTv ? 20 : 12.5, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .foregroundColor(.white)
            .padding(.horizontal, isTv ? 22 : (compact ? 10 : 13))
            .padding(.vertical, isTv ? 14 : 8)
            .background(Capsule().fill(pillBg))
            .overlay(Capsule().stroke(borderColor.opacity(0.6), lineWidth: isTv ? 2 : 1))
        }
        .buttonStyle(AudioSubAdaptiveButtonStyle(isTv: isTv, isCapsule: true, isSelected: false))
    }

    private var closeCircleButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: isTv ? 22 : 13, weight: .bold))
                .foregroundColor(.white)
                .frame(width: isTv ? 54 : 32, height: isTv ? 54 : 32)
                .background(Circle().fill(pillBg))
                .overlay(Circle().stroke(borderColor.opacity(0.6), lineWidth: isTv ? 2 : 1))
        }
        .buttonStyle(AudioSubAdaptiveButtonStyle(isTv: isTv, isCapsule: true, isSelected: false))
    }

    // MARK: - Tab 1: Âm thanh & Sub (Audio / HH 3D Server + Subtitle Tracks)

    @ViewBuilder
    private func tracksTabBody(isCompact: Bool, maxHeight: CGFloat) -> some View {
        let audioTitle = isEmbed3dServerPicker ? "Máy chủ / Bản âm thanh" : "Âm thanh"
        let subTitle = "Phụ đề"

        if isCompact {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    trackSection(
                        title: audioTitle,
                        icon: isEmbed3dServerPicker ? "server.rack" : "speaker.wave.2.fill",
                        items: audioTracks,
                        selectedId: selectedAudioId,
                        emptyText: "Âm thanh mặc định (1 luồng)",
                        onSelect: onSelectAudio
                    )

                    Divider().background(Color.white.opacity(0.14))

                    trackSection(
                        title: subTitle,
                        icon: "captions.bubble.fill",
                        items: subtitleTracks,
                        selectedId: selectedSubtitleId,
                        emptyText: "Không có phụ đề rời",
                        onSelect: onSelectSubtitle
                    )
                }
                .padding(.vertical, 4)
            }
            .frame(maxHeight: max(180, maxHeight))
        } else {
            HStack(alignment: .top, spacing: isTv ? 24 : 14) {
                ScrollView {
                    trackSection(
                        title: audioTitle,
                        icon: isEmbed3dServerPicker ? "server.rack" : "speaker.wave.2.fill",
                        items: audioTracks,
                        selectedId: selectedAudioId,
                        emptyText: "Âm thanh mặc định (1 luồng)",
                        onSelect: onSelectAudio
                    )
                    .padding(isTv ? 8 : 2)
                }
                .frame(maxWidth: .infinity, maxHeight: max(180, maxHeight))

                Rectangle()
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 1)
                    .frame(maxHeight: max(160, maxHeight))

                ScrollView {
                    trackSection(
                        title: subTitle,
                        icon: "captions.bubble.fill",
                        items: subtitleTracks,
                        selectedId: selectedSubtitleId,
                        emptyText: "Không có phụ đề rời",
                        onSelect: onSelectSubtitle
                    )
                    .padding(isTv ? 8 : 2)
                }
                .frame(maxWidth: .infinity, maxHeight: max(180, maxHeight))
            }
        }
    }

    private func trackSection(
        title: String,
        icon: String,
        items: [AudioSubTrackItem],
        selectedId: String,
        emptyText: String,
        onSelect: @escaping (String) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: isTv ? 12 : 7) {
            HStack(spacing: isTv ? 10 : 6) {
                Image(systemName: icon)
                    .font(.system(size: isTv ? 20 : 12.5, weight: .bold))
                    .foregroundColor(cyanActiveEnd)
                Text(title)
                    .font(.system(size: isTv ? 22 : 13, weight: .bold))
                    .foregroundColor(.white.opacity(0.92))
            }
            .padding(.bottom, isTv ? 4 : 2)

            if items.isEmpty {
                Text(emptyText)
                    .font(.system(size: isTv ? 19 : 12))
                    .foregroundColor(.white.opacity(0.62))
                    .padding(.vertical, isTv ? 12 : 8)
                    .padding(.horizontal, isTv ? 16 : 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: isTv ? 14 : 10).fill(pillBg.opacity(0.55)))
            } else {
                ForEach(items) { item in
                    let active = (item.id == selectedId)
                    Button {
                        onSelect(item.id)
                    } label: {
                        HStack(spacing: isTv ? 12 : 8) {
                            Text(item.label)
                                .font(.system(size: isTv ? 20 : 13, weight: active ? .bold : .medium))
                                .foregroundColor(active ? cyanActiveEnd : .white)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if !item.badge.isEmpty {
                                Text(item.badge)
                                    .font(.system(size: isTv ? 15 : 10, weight: .bold))
                                    .foregroundColor(.white.opacity(0.85))
                                    .padding(.horizontal, isTv ? 10 : 6)
                                    .padding(.vertical, isTv ? 4 : 2)
                                    .background(Capsule().fill(Color.white.opacity(0.14)))
                            }
                            if active {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: isTv ? 24 : 15))
                                    .foregroundColor(cyanActiveEnd)
                            }
                        }
                        .padding(.horizontal, isTv ? 18 : 11)
                        .padding(.vertical, isTv ? 14 : 9)
                        .background(
                            RoundedRectangle(cornerRadius: isTv ? 14 : 10, style: .continuous)
                                .fill(active ? cyanActiveStart.opacity(0.24) : pillBg)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: isTv ? 14 : 10, style: .continuous)
                                .stroke(active ? cyanActiveEnd : borderColor.opacity(0.42), lineWidth: active ? (isTv ? 2.5 : 1.5) : 1)
                        )
                    }
                    .buttonStyle(AudioSubAdaptiveButtonStyle(isTv: isTv, isCapsule: false, isSelected: active))
                }
            }
        }
    }

    // MARK: - Tab 2: Tùy chỉnh Sub (100% Android Reference Parity)

    @ViewBuilder
    private func customizeTabBody(isCompact: Bool, maxHeight: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: isTv ? 18 : 10) {
                // Row 1: Cỡ chữ phụ đề & Vị trí cách đáy
                if isCompact {
                    VStack(spacing: 10) {
                        fontSizeSliderBlock
                        bottomOffsetSliderBlock
                    }
                } else {
                    HStack(spacing: isTv ? 28 : 16) {
                        fontSizeSliderBlock
                        bottomOffsetSliderBlock
                    }
                }

                // Row 2: Màu chữ phụ đề (6 color pills)
                VStack(alignment: .leading, spacing: isTv ? 10 : 5) {
                    sectionLabel("Màu chữ phụ đề")
                    let cols = Array(repeating: GridItem(.flexible(), spacing: isTv ? 14 : 6), count: isCompact ? 3 : 6)
                    LazyVGrid(columns: cols, spacing: isTv ? 12 : 6) {
                        ForEach(SubtitleStyleConfig.textColorPresets) { opt in
                            let active = styleStore.style.textColorHex.caseInsensitiveCompare(opt.hex) == .orderedSame
                            colorDotPill(
                                label: opt.label,
                                dotColor: SubtitleStyleConfig.color(fromHex: opt.hex),
                                active: active
                            ) {
                                styleStore.style.textColorHex = opt.hex
                            }
                        }
                    }
                }

                // Row 3: Nền & độ mờ nền (4 pills)
                VStack(alignment: .leading, spacing: isTv ? 10 : 5) {
                    sectionLabel("Nền & độ mờ nền")
                    let cols = Array(repeating: GridItem(.flexible(), spacing: isTv ? 14 : 6), count: isCompact ? 2 : 4)
                    LazyVGrid(columns: cols, spacing: isTv ? 12 : 6) {
                        ForEach(SubtitleStyleConfig.bgOpacityPresets) { opt in
                            let active = styleStore.style.bgOpacityPct == opt.value
                            choicePill(label: opt.label, active: active) {
                                styleStore.style.bgOpacityPct = opt.value
                            }
                        }
                    }
                }

                // Row 4: Hiệu ứng viền chữ (5 pills)
                VStack(alignment: .leading, spacing: isTv ? 10 : 5) {
                    sectionLabel("Hiệu ứng viền chữ")
                    let cols = Array(repeating: GridItem(.flexible(), spacing: isTv ? 14 : 6), count: isCompact ? 3 : 5)
                    LazyVGrid(columns: cols, spacing: isTv ? 12 : 6) {
                        ForEach(SubtitleStyleConfig.edgeTypePresets) { opt in
                            let active = styleStore.style.edgeType == opt.value
                            choicePill(label: opt.label, active: active) {
                                styleStore.style.edgeType = opt.value
                            }
                        }
                    }
                }

                // Row 5: Màu viền (5 color pills) + Độ trễ phụ đề (±0.5s)
                if isCompact {
                    VStack(alignment: .leading, spacing: 10) {
                        edgeColorsBlock(isCompact: true)
                        delayControlBlock
                    }
                } else {
                    HStack(alignment: .top, spacing: isTv ? 24 : 14) {
                        edgeColorsBlock(isCompact: false)
                            .frame(maxWidth: .infinity)
                        delayControlBlock
                            .frame(width: isTv ? 400 : 210)
                    }
                }
            }
            .padding(.vertical, isTv ? 6 : 2)
            .padding(.horizontal, isTv ? 6 : 2)
        }
        .frame(maxHeight: max(180, maxHeight))
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: isTv ? 20 : 12, weight: .semibold))
            .foregroundColor(.white.opacity(0.88))
    }

    private var fontSizeSliderBlock: some View {
        VStack(alignment: .leading, spacing: isTv ? 10 : 5) {
            HStack {
                sectionLabel("Cỡ chữ phụ đề")
                Spacer()
                Text(styleStore.style.fontSpReadout)
                    .font(.system(size: isTv ? 21 : 12.5, weight: .bold))
                    .foregroundColor(cyanActiveEnd)
            }
            #if os(tvOS)
            tvStepSlider(
                progress: Double(styleStore.style.fontScalePct - 60) / 140.0,
                accentColor: cyanActiveEnd,
                onMinus: { styleStore.style.fontScalePct = max(60, styleStore.style.fontScalePct - 5) },
                onPlus: { styleStore.style.fontScalePct = min(200, styleStore.style.fontScalePct + 5) }
            )
            #else
            Slider(
                value: Binding(
                    get: { Double(styleStore.style.fontScalePct) },
                    set: { styleStore.style.fontScalePct = Int(($0 / 5.0).rounded()) * 5 }
                ),
                in: 60...200,
                step: 5
            )
            .tint(cyanActiveEnd)
            #endif
        }
        .frame(maxWidth: .infinity)
    }

    private var bottomOffsetSliderBlock: some View {
        VStack(alignment: .leading, spacing: isTv ? 10 : 5) {
            HStack {
                sectionLabel("Vị trí cách đáy")
                Spacer()
                Text(styleStore.style.bottomOffsetReadout)
                    .font(.system(size: isTv ? 21 : 12.5, weight: .bold))
                    .foregroundColor(yellowAccent)
            }
            #if os(tvOS)
            tvStepSlider(
                progress: Double(styleStore.style.bottomOffsetPct) / 40.0,
                accentColor: yellowAccent,
                onMinus: { styleStore.style.bottomOffsetPct = max(0, styleStore.style.bottomOffsetPct - 2) },
                onPlus: { styleStore.style.bottomOffsetPct = min(40, styleStore.style.bottomOffsetPct + 2) }
            )
            #else
            Slider(
                value: Binding(
                    get: { Double(styleStore.style.bottomOffsetPct) },
                    set: { styleStore.style.bottomOffsetPct = Int($0.rounded()) }
                ),
                in: 0...40,
                step: 1
            )
            .tint(yellowAccent)
            #endif
        }
        .frame(maxWidth: .infinity)
    }

    #if os(tvOS)
    private func tvStepSlider(
        progress: Double,
        accentColor: Color,
        onMinus: @escaping () -> Void,
        onPlus: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 14) {
            Button(action: onMinus) {
                Image(systemName: "minus")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 48, height: 42)
                    .background(RoundedRectangle(cornerRadius: 12).fill(pillBg))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(borderColor.opacity(0.65), lineWidth: 1.5))
            }
            .buttonStyle(AudioSubAdaptiveButtonStyle(isTv: true, isCapsule: false, isSelected: false))

            GeometryReader { barGeo in
                let p = max(0, min(1, progress))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.24))
                        .frame(height: 12)
                    Capsule()
                        .fill(accentColor)
                        .frame(width: max(12, barGeo.size.width * CGFloat(p)), height: 12)
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 36)

            Button(action: onPlus) {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 48, height: 42)
                    .background(RoundedRectangle(cornerRadius: 12).fill(pillBg))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(borderColor.opacity(0.65), lineWidth: 1.5))
            }
            .buttonStyle(AudioSubAdaptiveButtonStyle(isTv: true, isCapsule: false, isSelected: false))
        }
    }
    #endif

    private func edgeColorsBlock(isCompact: Bool) -> some View {
        VStack(alignment: .leading, spacing: isTv ? 10 : 5) {
            sectionLabel("Màu viền")
            let cols = Array(repeating: GridItem(.flexible(), spacing: isTv ? 10 : 5), count: isCompact ? 3 : 5)
            LazyVGrid(columns: cols, spacing: isTv ? 10 : 5) {
                ForEach(SubtitleStyleConfig.edgeColorPresets) { opt in
                    let active = styleStore.style.edgeColorHex.caseInsensitiveCompare(opt.hex) == .orderedSame
                    colorDotPill(
                        label: opt.label,
                        dotColor: SubtitleStyleConfig.color(fromHex: opt.hex),
                        active: active
                    ) {
                        styleStore.style.edgeColorHex = opt.hex
                    }
                }
            }
        }
    }

    private var delayControlBlock: some View {
        VStack(alignment: .leading, spacing: isTv ? 10 : 5) {
            sectionLabel("Độ trễ phụ đề (±0.5s)")
            HStack(spacing: isTv ? 12 : 6) {
                choicePill(label: "− 0.5s", active: false) {
                    styleStore.adjustDelay(deltaMs: -500)
                }
                Text(styleStore.style.delayReadout)
                    .font(.system(size: isTv ? 21 : 12.5, weight: .bold, design: .monospaced))
                    .foregroundColor(styleStore.style.delayMs == 0 ? .white : cyanActiveEnd)
                    .frame(minWidth: isTv ? 86 : 48)
                    .multilineTextAlignment(.center)
                choicePill(label: "+ 0.5s", active: false) {
                    styleStore.adjustDelay(deltaMs: 500)
                }
            }
        }
    }

    private func colorDotPill(label: String, dotColor: Color, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: isTv ? 8 : 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: isTv ? 16 : 9, height: isTv ? 16 : 9)
                    .overlay(Circle().stroke(Color.white.opacity(0.65), lineWidth: 1))
                Text(label)
                    .font(.system(size: isTv ? 18 : 11, weight: active ? .bold : .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, isTv ? 12 : 6)
            .padding(.vertical, isTv ? 13 : 8)
            .background(
                RoundedRectangle(cornerRadius: isTv ? 14 : 10, style: .continuous)
                    .fill(active ? cyanActiveStart.opacity(0.32) : pillBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: isTv ? 14 : 10, style: .continuous)
                    .stroke(active ? cyanActiveEnd : borderColor.opacity(0.45), lineWidth: active ? (isTv ? 2.5 : 1.5) : 1)
            )
        }
        .buttonStyle(AudioSubAdaptiveButtonStyle(isTv: isTv, isCapsule: false, isSelected: active))
    }

    private func choicePill(label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: isTv ? 19 : 11.5, weight: active ? .bold : .semibold))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, isTv ? 12 : 6)
                .padding(.vertical, isTv ? 13 : 8)
                .background(
                    RoundedRectangle(cornerRadius: isTv ? 14 : 10, style: .continuous)
                        .fill(
                            active
                            ? AnyShapeStyle(LinearGradient(colors: [cyanActiveStart, cyanActiveEnd], startPoint: .leading, endPoint: .trailing))
                            : AnyShapeStyle(pillBg)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: isTv ? 14 : 10, style: .continuous)
                        .stroke(active ? Color.white.opacity(0.55) : borderColor.opacity(0.45), lineWidth: active ? (isTv ? 2.5 : 1.5) : 1)
                )
        }
        .buttonStyle(AudioSubAdaptiveButtonStyle(isTv: isTv, isCapsule: false, isSelected: active))
    }
}

private struct AudioSubAdaptiveButtonStyle: ButtonStyle {
    let isTv: Bool
    let isCapsule: Bool
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        #if os(tvOS)
        TvFocusBody(configuration: configuration, isCapsule: isCapsule, isSelected: isSelected)
        #else
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        #endif
    }

    #if os(tvOS)
    private struct TvFocusBody: View {
        let configuration: Configuration
        let isCapsule: Bool
        let isSelected: Bool
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .overlay(
                    Group {
                        if isCapsule {
                            Capsule().stroke(isFocused ? Color.white : Color.clear, lineWidth: 3.5)
                        } else {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(isFocused ? Color.white : Color.clear, lineWidth: 3.5)
                        }
                    }
                )
                .shadow(color: isFocused ? Color(red: 79/255, green: 195/255, blue: 247/255).opacity(0.6) : .clear, radius: isFocused ? 14 : 0)
                .scaleEffect(configuration.isPressed ? 0.96 : (isFocused ? 1.06 : 1.0))
                .animation(.easeOut(duration: 0.14), value: isFocused)
        }
    }
    #endif
}
