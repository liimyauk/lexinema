import AppKit
import LexinemaCore
import LexinemaDanmaku
import LexinemaPlayback
import LexinemaState
import SwiftUI

/// Full native cinema Player window combining:
/// - `MPVVideoView` (`CAOpenGLLayer` + VideoToolbox + EDR)
/// - 60/120fps `DanmakuOverlayView`
/// - Dual-line interactive `LearningSubtitleOverlayView` + `WordHoverCardView` + dictionary sheet
/// - Segment skip capsule (ask / 3s countdown / cancel)
/// - Top dual dark liquid glass capsules & frameless bottom cinema gradient curtain
/// - Custom expandable scrubber bar with buffer rail, chapter ticks, segment bands & hover seek preview
/// - Symmetrical 3-column bottom controls with centered play/pause hero button & capsule volume slider
/// - Popovers anchored directly above their trigger buttons with right drawer avoidance
/// - Three mutually exclusive right drawers (Playlist / Chapters / Learning Subtitles)
/// - Transient OSD feedback pill
public struct PlayerWindowView: View {
    @State private var viewModel: PlayerViewModel
    @State private var buttonAnchors: [PlayerPopoverAnchor: CGRect] = [:]
    @State private var measuredPopoverWidths: [PlayerPopoverKind: CGFloat] = [:]
    @State private var showRemainingTime: Bool = true
    private let appState: AppState
    private let onViewModelReady: (@MainActor (PlayerViewModel) -> Void)?

    public init(
        appState: AppState,
        viewModel: PlayerViewModel? = nil,
        onViewModelReady: (@MainActor (PlayerViewModel) -> Void)? = nil
    ) {
        self.appState = appState
        self._viewModel = State(initialValue: viewModel ?? PlayerViewModel(appState: appState))
        self.onViewModelReady = onViewModelReady
    }

    public var body: some View {
        let darkTheme = LexTheme(
            isLight: false,
            accentColor: appState.settings.accentColor,
            interfaceStyle: appState.settings.interfaceStyle
        )

        ZStack {
            // 1. Pure black cinema backdrop
            Color.black.ignoresSafeArea()

            // 2. Hardware-accelerated libmpv video surface (isolated from timeline ticks)
            PlayerVideoSurfaceContainer(viewModel: viewModel)
                .ignoresSafeArea()

            // 3. Pointer / double-click / drag / scroll-wheel / window-edge hover layer below overlays
            PlayerPointerInteractionOverlay(
                dragToMoveWindow: appState.settings.dragToMoveWindow,
                onSingleClick: {
                    if !viewModel.dismissAllOverlays() {
                        viewModel.togglePlayPause()
                    }
                    viewModel.revealBothBars()
                },
                onDoubleClick: {
                    viewModel.toggleFullscreen()
                },
                onStartDrag: {
                    appState.windowHost.startPlayerWindowDragging()
                },
                onScrollDeltaY: { delta in
                    viewModel.adjustVolume(delta: delta > 0 ? 5 : -5)
                },
                onPointerLocation: { inTop, inBottom in
                    viewModel.onPointerActivity(inTopZone: inTop, inBottomZone: inBottom)
                },
                onPointerExited: {
                    viewModel.onPointerExitedWindow()
                }
            )
            .ignoresSafeArea()

            // 4. 60/120fps non-hit-testing danmaku canvas
            DanmakuOverlayView(
                controller: viewModel.danmakuController,
                timeline: viewModel.timeline,
                settings: appState.settings.danmakuSettings,
                isPaused: viewModel.isPaused
            )
            .ignoresSafeArea()

            // 5. Buffering / Error status badge
            if let err = viewModel.errorMessage {
                errorBadge(err)
            } else if viewModel.isBuffering {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .padding(18)
                    .background(
                        Circle().fill(Color.black.opacity(0.45))
                    )
            }

            // 6. Dual-line interactive learning subtitles & hover dictionary card
            if viewModel.shouldRenderLearningOverlay {
                VStack {
                    Spacer()
                    LearningSubtitleOverlayView(viewModel: viewModel)
                }
            }

            // 7. Segment skip capsule (bottom-right above controls, avoids right drawer)
            if viewModel.activeSegmentAction != .none {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        segmentSkipCapsule
                            .padding(.trailing, viewModel.activeDrawer != nil ? 324 : 24)
                            .padding(.bottom, viewModel.bottomBarVisible ? 108 : 28)
                    }
                }
                .animation(.easeOut(duration: 0.18), value: viewModel.bottomBarVisible)
                .animation(.easeOut(duration: 0.22), value: viewModel.activeDrawer != nil)
            }

            // 8. Transient OSD feedback pill
            if let osd = viewModel.osdMessage {
                VStack {
                    HStack {
                        osdPill(osd)
                            .padding(.top, 64)
                            .padding(.leading, 24)
                        Spacer()
                    }
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            // 9. Right mutually-exclusive drawer (Playlist / Chapters / Subtitles)
            if let drawer = viewModel.activeDrawer {
                HStack {
                    Spacer()
                    drawerContent(drawer)
                        .padding(.top, 60)
                        .padding(.bottom, 16)
                        .padding(.trailing, 14)
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            // 10. Playback details inspector overlay
            if viewModel.showDetailsPanel {
                VStack {
                    HStack {
                        Spacer()
                        PlaybackDetailsPanelView(snapshot: viewModel.detailsSnapshot) {
                            viewModel.showDetailsPanel = false
                        }
                        .padding(.top, 60)
                        .padding(.trailing, viewModel.activeDrawer != nil ? 324 : 16)
                    }
                    Spacer()
                }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
                .animation(.easeOut(duration: 0.22), value: viewModel.activeDrawer != nil)
            }

            // 11. Independent top dual-capsule bar & bottom frameless gradient curtain
            VStack(spacing: 0) {
                topBar
                    .opacity(viewModel.topBarVisible ? 1 : 0)
                    .allowsHitTesting(viewModel.topBarVisible)
                    .animation(.easeInOut(duration: 0.2), value: viewModel.topBarVisible)

                Spacer()

                bottomDock
                    .opacity(viewModel.bottomBarVisible ? 1 : 0)
                    .allowsHitTesting(viewModel.bottomBarVisible)
                    .animation(.easeInOut(duration: 0.2), value: viewModel.bottomBarVisible)
            }
            .ignoresSafeArea(edges: .top)

            // 12. Popover anchored directly above its trigger button (above controls, clamped safely)
            if let popover = viewModel.activePopover {
                GeometryReader { geo in
                    let estimatedWidth = Self.estimatedPopoverWidth(for: popover)
                    let effectiveWidth = measuredPopoverWidths[popover] ?? estimatedWidth
                    let minX: CGFloat = 16
                    let trailingReserve: CGFloat = viewModel.activeDrawer != nil ? 324 : 16
                    let maxLeadingX = max(minX, geo.size.width - trailingReserve - effectiveWidth)
                    let anchor = Self.anchorKind(for: popover)
                    let idealCenterX = buttonAnchors[anchor]?.midX ?? (maxLeadingX + effectiveWidth / 2)
                    let leadingX = min(max(idealCenterX - effectiveWidth / 2, minX), maxLeadingX)

                    VStack {
                        Spacer()
                        HStack(spacing: 0) {
                            popoverContent(popover)
                                .background(
                                    GeometryReader { pGeo in
                                        Color.clear.preference(
                                            key: PlayerPopoverWidthPreferenceKey.self,
                                            value: [popover: pGeo.size.width]
                                        )
                                    }
                                )
                                .padding(.leading, leadingX)
                            Spacer(minLength: 0)
                        }
                        .padding(.bottom, 92)
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottom)))
                .animation(.easeOut(duration: 0.16), value: viewModel.activePopover)
                .animation(.easeOut(duration: 0.22), value: viewModel.activeDrawer != nil)
            }

            // 13. Hidden NSWindow accessor for AppKit keyboard monitor + safe teardown
            PlayerWindowAccessor { window in
                viewModel.updateKeyboardWindow(window)
            }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        }
        .coordinateSpace(name: "playerWindow")
        .onPreferenceChange(PlayerAnchorPreferenceKey.self) { updated in
            buttonAnchors = updated
        }
        .onPreferenceChange(PlayerPopoverWidthPreferenceKey.self) { updated in
            measuredPopoverWidths.merge(updated) { _, new in new }
        }
        .animation(.easeOut(duration: 0.22), value: viewModel.activeDrawer != nil)
        .environment(\.lexTheme, darkTheme)
        .sheet(isPresented: $viewModel.dictionarySheetPresented, onDismiss: {
            viewModel.dismissHoverCard(resumeIfPausedByHover: true)
        }) {
            if let word = viewModel.selectedDictionaryWord {
                DictionaryDetailSheetView(
                    word: word,
                    entry: viewModel.selectedDictionaryEntry,
                    contextSentence: viewModel.selectedDictionaryContext,
                    onSpeak: { audioUrl in
                        viewModel.speakWord(word, audioUrlString: audioUrl)
                    },
                    onClose: {
                        viewModel.dictionarySheetPresented = false
                    }
                )
            }
        }
        .onAppear {
            onViewModelReady?(viewModel)
            viewModel.start(window: nil)
        }
        .onDisappear {
            viewModel.teardownSync()
        }
    }

    // MARK: - Top Bar (Title + Dual Dark Liquid Glass Capsules)

    private var topBar: some View {
        let zh = S.currentLanguage == .simplifiedChinese

        return HStack(alignment: .center, spacing: 12) {
            // Leave room for macOS window traffic lights when not fullscreen.
            Color.clear
                .frame(width: viewModel.isFullscreen ? 16 : 76, height: 1)

            VStack(alignment: .leading, spacing: 1) {
                Text(viewModel.currentItem?.title ?? "Lexinema")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(LexTheme.overlayTextPrimary)
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                    .lineLimit(1)
                if !viewModel.displaySubtitleMeta.isEmpty {
                    Text(viewModel.displaySubtitleMeta)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LexTheme.overlayTextSecondary)
                        .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                        .lineLimit(1)
                }
            }

            if appState.settings.showNetworkSpeed && viewModel.currentItem?.target.url != nil {
                PlayerNetworkSpeedPillView(timeline: viewModel.timeline)
            }

            Spacer(minLength: 16)

            // Single compact dark liquid glass capsule (Pin + Playback Details)
            GlassSurface(
                role: .popover,
                cornerRadius: 999,
                padding: EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4),
                darkOverlay: true
            ) {
                HStack(spacing: 2) {
                    PlayerHoverCircleButton(
                        systemImage: viewModel.isPinned ? "pin.fill" : "pin",
                        active: viewModel.isPinned,
                        help: zh ? "窗口置顶 (T)" : "Always on Top (T)"
                    ) {
                        viewModel.toggleAlwaysOnTop()
                    }
                    PlayerHoverCircleButton(
                        systemImage: "info.circle",
                        active: viewModel.showDetailsPanel,
                        help: zh ? "播放详情 (⇧V)" : "Playback Details (⇧V)"
                    ) {
                        viewModel.showDetailsPanel.toggle()
                        if viewModel.showDetailsPanel { viewModel.activePopover = nil }
                    }
                }
            }
            .padding(.trailing, 14)
        }
        .frame(height: 68)
        .background(
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.62), location: 0.0),
                    .init(color: Color.black.opacity(0.22), location: 0.55),
                    .init(color: .clear, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    // MARK: - Bottom Frameless Cinema Gradient Curtain

    private var bottomDock: some View {
        let zh = S.currentLanguage == .simplifiedChinese

        return VStack(spacing: 10) {
            // Row 1: Current time | Full-width precision scrubber | Clickable remaining/total time
            HStack(spacing: 12) {
                PlayerCurrentTimeLabelView(timeline: viewModel.timeline)
                PlayerScrubberBarView(viewModel: viewModel)
                PlayerDurationOrRemainingLabelView(
                    timeline: viewModel.timeline,
                    showRemaining: $showRemainingTime
                )
            }

            // Row 2: Symmetrical 3-column controls keeping Play/Pause dead center
            HStack(spacing: 0) {
                // Left column: Volume cluster
                HStack(spacing: 6) {
                    dockGlyphButton(
                        viewModel.isMuted || viewModel.baseVolume <= 0.1 ? .volumeMute : .volumeHigh,
                        size: 14,
                        help: zh ? "静音 (M)" : "Mute (M)"
                    ) {
                        viewModel.toggleMute()
                    }

                    PlayerCapsuleVolumeSlider(
                        value: Binding(
                            get: { viewModel.isMuted ? 0 : viewModel.baseVolume },
                            set: { viewModel.setBaseVolume($0) }
                        ),
                        isMuted: viewModel.isMuted
                    )
                    .frame(width: 84)

                    if viewModel.volumeBoostPercent > 0 {
                        Text("\(Int(viewModel.effectiveVolume.rounded()))%")
                            .font(LexType.tabularCaption)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(LexTheme.overlayAccent.opacity(0.82)))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Center column: Transport focal cluster (Play/Pause dead center)
                HStack(spacing: 8) {
                    dockGlyphButton(.skipPrevious, size: 14, help: zh ? "上一集" : "Previous") {
                        viewModel.playPreviousEpisode()
                    }
                    .opacity(EpisodeNeighbour.previousIndex(in: viewModel.queue, from: viewModel.currentIndex) != nil ? 1 : 0.35)

                    dockGlyphButton(.rewind, size: 16, help: zh ? "快退 10 秒" : "Back 10s") {
                        viewModel.seekRelative(seconds: -10)
                    }

                    PlayerHeroPlayButton(
                        isPaused: viewModel.isPaused,
                        help: zh ? "播放/暂停 (Space)" : "Play/Pause (Space)"
                    ) {
                        viewModel.togglePlayPause()
                    }

                    dockGlyphButton(.fastForward, size: 16, help: zh ? "快进 10 秒" : "Forward 10s") {
                        viewModel.seekRelative(seconds: 10)
                    }

                    dockGlyphButton(.skipNext, size: 14, help: zh ? "下一集" : "Next") {
                        viewModel.playNextEpisode()
                    }
                    .opacity(EpisodeNeighbour.nextIndex(in: viewModel.queue, from: viewModel.currentIndex) != nil ? 1 : 0.35)
                }

                // Right column: Tool cluster (reporting anchors for centered popovers)
                HStack(spacing: 5) {
                    Button {
                        viewModel.togglePopover(.speed)
                    } label: {
                        Text(String(format: "%.2gx", viewModel.speed))
                            .font(LexType.tabularCaption)
                            .foregroundStyle(viewModel.activePopover == .speed ? .white : LexTheme.overlayTextPrimary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(
                                    viewModel.activePopover == .speed
                                        ? LexTheme.overlayAccent.opacity(0.88)
                                        : Color.white.opacity(0.14)
                                )
                            )
                    }
                    .buttonStyle(.plain)
                    .reportPlayerAnchor(.speed)
                    .help(zh ? "倍速 ([ / ] / \\)" : "Speed ([ / ] / \\)")

                    dockGlyphButton(
                        .subtitles,
                        size: 14,
                        active: viewModel.activePopover == .tracks || viewModel.activePopover == .subtitleStyle,
                        help: zh ? "音轨与字幕" : "Audio & Subtitles"
                    ) {
                        viewModel.togglePopover(.tracks)
                    }
                    .reportPlayerAnchor(.tracks)

                    dockGlyphButton(
                        .danmaku,
                        size: 14,
                        active: viewModel.activePopover == .danmaku || appState.settings.danmakuEnabled,
                        help: zh ? "弹幕" : "Danmaku"
                    ) {
                        viewModel.togglePopover(.danmaku)
                    }
                    .reportPlayerAnchor(.danmaku)

                    PlayerHoverCircleButton(
                        systemImage: "sidebar.right",
                        active: viewModel.activePopover == .drawers || viewModel.activeDrawer != nil,
                        size: 14,
                        help: zh ? "播放列表、章节与字幕列表" : "Playlist, Chapters & Subtitles"
                    ) {
                        viewModel.togglePopover(.drawers)
                    }
                    .reportPlayerAnchor(.drawers)

                    PlayerHoverCircleButton(
                        systemImage: "pip.enter",
                        active: viewModel.isPiP,
                        size: 14,
                        help: zh ? "画中画" : "Picture in Picture"
                    ) {
                        viewModel.togglePiP()
                    }

                    PlayerHoverCircleButton(
                        systemImage: "gearshape.fill",
                        active: viewModel.activePopover == .settings,
                        size: 14,
                        help: S.settings
                    ) {
                        viewModel.togglePopover(.settings)
                    }
                    .reportPlayerAnchor(.settings)

                    dockGlyphButton(
                        viewModel.isFullscreen ? .exitFullscreen : .fullscreen,
                        size: 14,
                        help: zh ? "全屏 (F)" : "Fullscreen (F)"
                    ) {
                        viewModel.toggleFullscreen()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.top, 36)
        .padding(.leading, 24)
        .padding(.trailing, viewModel.activeDrawer != nil ? 324 : 24)
        .padding(.bottom, 14)
        .background(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: Color.black.opacity(0.46), location: 0.38),
                    .init(color: Color.black.opacity(0.84), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        )
        .animation(.easeOut(duration: 0.22), value: viewModel.activeDrawer != nil)
    }

    private func dockGlyphButton(
        _ glyph: PlayerControlGlyph,
        size: CGFloat,
        active: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        PlayerHoverCircleButton(
            systemImage: glyph.systemName,
            active: active,
            size: size,
            help: help,
            action: action
        )
    }

    private static func anchorKind(for popover: PlayerPopoverKind) -> PlayerPopoverAnchor {
        switch popover {
        case .speed: return .speed
        case .tracks, .subtitleStyle: return .tracks
        case .danmaku: return .danmaku
        case .drawers: return .drawers
        case .settings: return .settings
        }
    }

    private static func estimatedPopoverWidth(for popover: PlayerPopoverKind) -> CGFloat {
        switch popover {
        case .speed: return 240
        case .tracks: return 344
        case .subtitleStyle: return 328
        case .danmaku: return 334
        case .drawers: return 226
        case .settings: return 304
        }
    }

    // MARK: - Segment Skip Capsule

    @ViewBuilder
    private var segmentSkipCapsule: some View {
        let zh = S.currentLanguage == .simplifiedChinese
        switch viewModel.activeSegmentAction {
        case .none:
            EmptyView()
        case .showButton(let segment), .skipNow(let segment):
            let label = segment.isIntro
                ? (zh ? "跳过片头" : "Skip Intro")
                : (zh ? "跳过片尾" : "Skip Outro")
            GlassSurface(
                role: .popover,
                cornerRadius: 20,
                padding: EdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 14),
                darkOverlay: true
            ) {
                Button {
                    viewModel.skipActiveSegment()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text(label)
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
        case .countdown(let segment, let remaining):
            let label = segment.isIntro
                ? (zh ? "跳过片头" : "Skip Intro")
                : (zh ? "跳过片尾" : "Skip Outro")
            GlassSurface(
                role: .popover,
                cornerRadius: 20,
                padding: EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 8),
                darkOverlay: true
            ) {
                HStack(spacing: 8) {
                    Button {
                        viewModel.skipActiveSegment()
                    } label: {
                        HStack(spacing: 6) {
                            Text("\(remaining)")
                                .font(LexType.tabularCaption)
                                .foregroundStyle(.white)
                                .frame(width: 20, height: 20)
                                .background(Circle().stroke(LexTheme.overlayAccent, lineWidth: 2))
                            Text(label)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                    .buttonStyle(.plain)

                    Button {
                        viewModel.cancelActiveSegmentCountdown()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(LexTheme.overlayTextSecondary)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(LexTheme.overlayChip))
                    }
                    .buttonStyle(.plain)
                    .help(zh ? "取消自动跳过" : "Cancel auto-skip")
                }
            }
        }
    }

    // MARK: - Drawers & Popovers Routing

    @ViewBuilder
    private func drawerContent(_ drawer: PlayerDrawerKind) -> some View {
        switch drawer {
        case .subtitles:
            LearningSubtitleListDrawerView(viewModel: viewModel)
        case .playlist:
            playlistDrawer
        case .chapters:
            chaptersDrawer
        }
    }

    private var playlistDrawer: some View {
        let zh = S.currentLanguage == .simplifiedChinese
        return GlassSurface(
            role: .sidebar,
            cornerRadius: 16,
            padding: EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0),
            darkOverlay: true
        ) {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "list.bullet")
                        .foregroundStyle(LexTheme.overlayTextSecondary)
                    Text(zh ? "播放列表" : "Playlist")
                        .font(LexType.headline)
                        .foregroundStyle(LexTheme.overlayTextPrimary)
                    Spacer()
                    Text("\(viewModel.queue.count)")
                        .font(LexType.tabularCaption)
                        .foregroundStyle(LexTheme.overlayTextSecondary)
                    Button { viewModel.activeDrawer = nil } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LexTheme.overlayTextSecondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .frame(height: 46)

                Rectangle().fill(LexTheme.overlayDivider).frame(height: 0.5)

                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(viewModel.queue.enumerated()), id: \.offset) { idx, item in
                            let active = idx == viewModel.currentIndex
                            Button {
                                viewModel.jumpToQueueIndex(idx)
                            } label: {
                                HStack(spacing: 10) {
                                    Text("\(idx + 1)")
                                        .font(LexType.tabularCaption)
                                        .foregroundStyle(active ? LexTheme.overlayAccent : LexTheme.overlayTextSecondary)
                                        .frame(width: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                                            .foregroundStyle(LexTheme.overlayTextPrimary)
                                            .lineLimit(1)
                                        if let s = item.seasonNumber, let e = item.episodeNumber {
                                            Text(String(format: "S%02dE%02d", s, e))
                                                .font(LexType.caption)
                                                .foregroundStyle(LexTheme.overlayTextSecondary)
                                        }
                                    }
                                    Spacer()
                                    if active {
                                        Image(systemName: "waveform")
                                            .font(.system(size: 11))
                                            .foregroundStyle(LexTheme.overlayAccent)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(active ? LexTheme.overlaySelected : Color.clear)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(6)
                }
            }
            .frame(width: 296)
        }
    }

    private var chaptersDrawer: some View {
        let zh = S.currentLanguage == .simplifiedChinese
        return GlassSurface(
            role: .sidebar,
            cornerRadius: 16,
            padding: EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0),
            darkOverlay: true
        ) {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "bookmark.square")
                        .foregroundStyle(LexTheme.overlayTextSecondary)
                    Text(zh ? "章节" : "Chapters")
                        .font(LexType.headline)
                        .foregroundStyle(LexTheme.overlayTextPrimary)
                    Spacer()
                    Button { viewModel.activeDrawer = nil } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LexTheme.overlayTextSecondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .frame(height: 46)

                Rectangle().fill(LexTheme.overlayDivider).frame(height: 0.5)

                if viewModel.chapters.isEmpty {
                    Spacer()
                    Text(zh ? "暂无章节信息" : "No chapters available")
                        .font(LexType.footnote)
                        .foregroundStyle(LexTheme.overlayTextSecondary)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(Array(viewModel.chapters.enumerated()), id: \.offset) { _, ch in
                                chapterRow(ch)
                            }
                        }
                        .padding(6)
                    }
                }
            }
            .frame(width: 296)
        }
    }

    private func chapterRow(_ ch: MpvChapter) -> some View {
        Button {
            viewModel.seek(to: ch.start, exact: true)
        } label: {
            HStack {
                Text(ch.title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(LexTheme.overlayTextPrimary)
                    .lineLimit(1)
                Spacer()
                Text(PlayerTimelineState.formatTime(ch.start))
                    .font(LexType.tabularCaption)
                    .foregroundStyle(LexTheme.overlayTextSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(0.04))
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func popoverContent(_ kind: PlayerPopoverKind) -> some View {
        switch kind {
        case .settings:
            PlayerSettingsPopoverView(viewModel: viewModel)
        case .speed:
            PlayerSpeedPopoverView(viewModel: viewModel)
        case .tracks:
            PlayerTracksPopoverView(viewModel: viewModel)
        case .subtitleStyle:
            PlaybackSubtitleStylePanel(viewModel: viewModel)
        case .danmaku:
            PlayerDanmakuPopoverView(viewModel: viewModel)
        case .drawers:
            PlayerDrawersPopoverView(viewModel: viewModel)
        }
    }

    private func osdPill(_ osd: PlayerOSDMessage) -> some View {
        GlassSurface(
            role: .popover,
            cornerRadius: 12,
            padding: EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12),
            darkOverlay: true
        ) {
            HStack(spacing: 7) {
                Image(systemName: osd.systemImage)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                Text(osd.text)
                    .font(LexType.tabularCaption)
                    .foregroundStyle(.white)
            }
        }
    }

    private func errorBadge(_ message: String) -> some View {
        GlassSurface(
            role: .popover,
            cornerRadius: 12,
            padding: EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16),
            darkOverlay: true
        ) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color(rgb: 0xFF9F0A))
                Text(message)
                    .font(LexType.footnote)
                    .foregroundStyle(.white)
                    .lineLimit(2)
            }
        }
    }
}

// MARK: - Isolated Performance Leaves

/// Never reads `PlayerTimelineState`, so 10–30Hz ticks never re-render or relayout the GL layer.
private struct PlayerVideoSurfaceContainer: View {
    let viewModel: PlayerViewModel

    var body: some View {
        if let engine = viewModel.engine {
            MPVVideoView(
                engine: engine,
                videoFit: viewModel.videoFit,
                videoAspectRatio: viewModel.videoParams.displayAspectRatio
            )
            .onAppear {
                viewModel.detachVideoLayer = {
                    // `MPVVideoView.dismantleNSView` detaches automatically when view leaves;
                    // `engine.freeRenderContext()` triggers the registered `MPVVideoLayer` teardown hook
                    // under its CGL lock right before `engine.shutdown()`.
                    engine.freeRenderContext()
                }
            }
        } else {
            Color.black
        }
    }
}

// MARK: - Anchor Preference Keys & Reusable Controls

private enum PlayerPopoverAnchor: Hashable {
    case speed
    case tracks
    case danmaku
    case drawers
    case settings
}

private struct PlayerAnchorPreferenceKey: PreferenceKey {
    static let defaultValue: [PlayerPopoverAnchor: CGRect] = [:]
    static func reduce(value: inout [PlayerPopoverAnchor: CGRect], nextValue: () -> [PlayerPopoverAnchor: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct PlayerPopoverWidthPreferenceKey: PreferenceKey {
    static let defaultValue: [PlayerPopoverKind: CGFloat] = [:]
    static func reduce(value: inout [PlayerPopoverKind: CGFloat], nextValue: () -> [PlayerPopoverKind: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private extension View {
    func reportPlayerAnchor(_ anchor: PlayerPopoverAnchor) -> some View {
        background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: PlayerAnchorPreferenceKey.self,
                    value: [anchor: geo.frame(in: .named("playerWindow"))]
                )
            }
        )
    }
}

/// 30×30pt circular control button with silky hover highlight and blue active tint.
private struct PlayerHoverCircleButton: View {
    let systemImage: String
    var active: Bool = false
    var size: CGFloat = 13
    let help: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(active ? LexTheme.overlayAccent : LexTheme.overlayTextPrimary)
                .symbolRenderingMode(.hierarchical)
                .frame(width: 30, height: 30)
                .background(
                    Circle().fill(
                        active
                            ? LexTheme.overlayAccent.opacity(0.28)
                            : (isHovered ? Color.white.opacity(0.14) : Color.clear)
                    )
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .animation(.easeOut(duration: 0.14), value: active)
        .help(help)
    }
}

/// Solid pure white circular 40×40pt Play/Pause focal button with subtle hover lift.
private struct PlayerHeroPlayButton: View {
    let isPaused: Bool
    let help: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isPaused ? "play.fill" : "pause.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Color(rgb: 0x121215))
                .offset(x: isPaused ? 1 : 0)
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.white))
                .shadow(color: .black.opacity(0.40), radius: 8, y: 2)
                .scaleEffect(isHovered ? 1.06 : 1.0)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .help(help)
    }
}

/// Custom expandable capsule volume slider replacing the native macOS `Slider`.
private struct PlayerCapsuleVolumeSlider: View {
    @Binding var value: Double
    let isMuted: Bool
    @State private var isHovering = false
    @State private var isDragging = false

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let height: CGFloat = (isHovering || isDragging) ? 6 : 4
            let fraction = min(max(value / 100.0, 0), 1)
            let thumbDiameter: CGFloat = (isHovering || isDragging) ? 11 : 0

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.24))
                    .frame(height: height)

                Capsule()
                    .fill(Color.white.opacity(isMuted ? 0.45 : 0.96))
                    .frame(width: width * fraction, height: height)

                if thumbDiameter > 0 {
                    Circle()
                        .fill(Color.white)
                        .frame(width: thumbDiameter, height: thumbDiameter)
                        .shadow(color: .black.opacity(0.42), radius: 3)
                        .offset(x: width * fraction - thumbDiameter / 2)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        isDragging = true
                        let frac = min(max(Double(gesture.location.x / width), 0), 1)
                        value = frac * 100.0
                    }
                    .onEnded { gesture in
                        isDragging = false
                        let frac = min(max(Double(gesture.location.x / width), 0), 1)
                        value = frac * 100.0
                    }
            )
            .animation(.easeOut(duration: 0.12), value: isHovering || isDragging)
        }
        .frame(height: 18)
    }
}

/// Current playback timecode isolated to `PlayerTimelineState`.
private struct PlayerCurrentTimeLabelView: View {
    let timeline: PlayerTimelineState

    var body: some View {
        Text(PlayerTimelineState.formatTime(timeline.displayPositionSec))
            .font(LexType.tabularCaption)
            .foregroundStyle(LexTheme.overlayTextPrimary)
            .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            .frame(minWidth: 42, alignment: .leading)
    }
}

/// Clickable duration / remaining timecode isolated to `PlayerTimelineState`.
private struct PlayerDurationOrRemainingLabelView: View {
    let timeline: PlayerTimelineState
    @Binding var showRemaining: Bool
    @State private var isHovered = false

    var body: some View {
        let zh = S.currentLanguage == .simplifiedChinese
        let text = showRemaining
            ? PlayerViewModel.formatRemainingTime(positionSec: timeline.displayPositionSec, durationSec: timeline.durationSec)
            : PlayerTimelineState.formatTime(timeline.durationSec)

        Button {
            withAnimation(.easeOut(duration: 0.14)) {
                showRemaining.toggle()
            }
        } label: {
            Text(text)
                .font(LexType.tabularCaption)
                .foregroundStyle(LexTheme.overlayTextSecondary)
                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isHovered ? Color.white.opacity(0.12) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .frame(minWidth: 50, alignment: .trailing)
        .help(zh ? "点击切换剩余时长 / 总时长" : "Click to toggle remaining / total time")
    }
}

/// Real-time remote stream speed capsule isolated to `PlayerTimelineState`.
private struct PlayerNetworkSpeedPillView: View {
    let timeline: PlayerTimelineState

    var body: some View {
        if timeline.networkSpeedBytesPerSec > 0 {
            Text(NetworkSpeed.formatBytesPerSecond(timeline.networkSpeedBytesPerSec))
                .font(LexType.tabularCaption)
                .foregroundStyle(LexTheme.overlayTextPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(Color.white.opacity(0.12))
                )
        }
    }
}

/// Custom expandable scrubber bar with buffered rail, chapter ticks, intro/outro
/// highlight bands, white played rail, hover chapter/timecode pill, and `SeekPreview` thumbnail card.
private struct PlayerScrubberBarView: View {
    let viewModel: PlayerViewModel
    @State private var isHovering = false
    @State private var hoverFraction: Double = 0
    @State private var isDragging = false

    var body: some View {
        let timeline = viewModel.timeline
        let duration = max(0, timeline.durationSec)

        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let trackHeight: CGFloat = (isHovering || isDragging) ? 6 : 4
            let progress = timeline.progress
            let buffered = timeline.bufferedProgress
            let thumbSize: CGFloat = (isHovering || isDragging) ? 14 : 10

            ZStack(alignment: .leading) {
                // Track base
                Capsule()
                    .fill(Color.white.opacity(0.22))
                    .frame(height: trackHeight)

                // Buffered progress
                Capsule()
                    .fill(Color.white.opacity(0.38))
                    .frame(width: width * buffered, height: trackHeight)

                // Intro / Outro segment highlight bands
                if duration > 0 {
                    ForEach(Array(viewModel.segmentResult.segments.enumerated()), id: \.offset) { _, seg in
                        if seg.isSkippable {
                            let startFrac = min(max(Double(seg.startMs) / 1000.0 / duration, 0), 1)
                            let endFrac = min(max(Double(seg.endMs) / 1000.0 / duration, startFrac), 1)
                            Capsule()
                                .fill(seg.isIntro ? Color(rgb: 0x0A84FF).opacity(0.80) : Color(rgb: 0xFF9F0A).opacity(0.80))
                                .frame(width: max(2, width * (endFrac - startFrac)), height: trackHeight)
                                .offset(x: width * startFrac)
                        }
                    }
                }

                // Pure white played progress rail
                Capsule()
                    .fill(Color.white)
                    .frame(width: width * progress, height: trackHeight)

                // Subtle dark chapter break ticks
                if duration > 0 {
                    ForEach(Array(viewModel.chapters.enumerated()), id: \.offset) { _, ch in
                        let frac = min(max(ch.start / duration, 0), 1)
                        Rectangle()
                            .fill(Color.black.opacity(0.65))
                            .frame(width: 1.5, height: trackHeight)
                            .offset(x: width * frac - 0.75)
                    }
                }

                // Pure white thumb
                Circle()
                    .fill(Color.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: .black.opacity(0.45), radius: 3)
                    .offset(x: width * progress - thumbSize / 2)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let pt):
                    isHovering = true
                    let frac = min(max(Double(pt.x / width), 0), 1)
                    hoverFraction = frac
                    if duration > 0 {
                        viewModel.requestSeekPreview(at: frac * duration)
                    }
                case .ended:
                    isHovering = false
                    if !isDragging {
                        viewModel.requestSeekPreview(at: nil)
                    }
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDragging = true
                        let frac = min(max(Double(value.location.x / width), 0), 1)
                        hoverFraction = frac
                        let target = frac * duration
                        timeline.scrubbingPositionSec = target
                        if duration > 0 {
                            viewModel.requestSeekPreview(at: target)
                        }
                    }
                    .onEnded { value in
                        isDragging = false
                        let frac = min(max(Double(value.location.x / width), 0), 1)
                        let target = frac * duration
                        viewModel.seek(to: target)
                        if !isHovering {
                            viewModel.requestSeekPreview(at: nil)
                        }
                    }
            )
            .overlay(alignment: .topLeading) {
                if (isHovering || isDragging) && duration > 0 {
                    let hoverSeconds = hoverFraction * duration
                    let timeText = PlayerTimelineState.formatTime(hoverSeconds)
                    let chapterTitle = PlayerViewModel.chapterTitle(at: hoverSeconds, in: viewModel.chapters)
                    let hasThumb = viewModel.seekPreviewImage != nil
                    let halfClamp: CGFloat = hasThumb ? 82 : 68
                    let centerX = min(max(width * hoverFraction, halfClamp), max(halfClamp, width - halfClamp))

                    Group {
                        if let cg = viewModel.seekPreviewImage {
                            Image(decorative: cg, scale: 1.0)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 164, height: 94)
                                .overlay(alignment: .bottom) {
                                    HStack(spacing: 6) {
                                        if let chapterTitle {
                                            Text(chapterTitle)
                                                .font(.system(size: 10.5, weight: .medium))
                                                .foregroundStyle(.white.opacity(0.95))
                                                .lineLimit(1)
                                            Spacer(minLength: 4)
                                        }
                                        Text(timeText)
                                            .font(LexType.tabularCaption)
                                            .foregroundStyle(.white)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .frame(maxWidth: .infinity, alignment: chapterTitle == nil ? .center : .leading)
                                    .background(
                                        LinearGradient(
                                            colors: [.clear, Color.black.opacity(0.78)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(Color.white.opacity(0.26), lineWidth: 0.6)
                                )
                                .shadow(color: .black.opacity(0.50), radius: 10, y: 4)
                        } else {
                            HStack(spacing: 6) {
                                if let chapterTitle {
                                    Text(chapterTitle)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.92))
                                        .lineLimit(1)
                                    Text("·")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.45))
                                }
                                Text(timeText)
                                    .font(LexType.tabularCaption)
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(Color.black.opacity(0.80))
                                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5))
                            )
                            .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                        }
                    }
                    .fixedSize()
                    .position(x: centerX, y: hasThumb ? -58 : -20)
                    .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.12), value: isHovering || isDragging)
        }
        .frame(height: 18)
    }
}

// MARK: - AppKit Pointer Interaction & Window Accessor

/// Pure edge-zone detector accounting for both flipped (`NSHostingView`) and
/// unflipped (standard `NSView`) coordinate systems.
public enum PlayerPointerEdgeDetector {
    public static let topZoneHeight: CGFloat = 86
    public static let bottomZoneHeight: CGFloat = 130

    public struct Zones: Equatable, Sendable {
        public let inTopZone: Bool
        public let inBottomZone: Bool

        public init(inTopZone: Bool, inBottomZone: Bool) {
            self.inTopZone = inTopZone
            self.inBottomZone = inBottomZone
        }
    }

    public static func zones(point: CGPoint, in bounds: CGRect, isFlipped: Bool) -> Zones? {
        guard bounds.contains(point) else { return nil }
        let fromTop = isFlipped ? (point.y - bounds.minY) : (bounds.maxY - point.y)
        let fromBottom = isFlipped ? (bounds.maxY - point.y) : (point.y - bounds.minY)
        return Zones(
            inTopZone: fromTop <= topZoneHeight,
            inBottomZone: fromBottom <= bottomZoneHeight
        )
    }
}

/// Captures single click (play/pause), double click (fullscreen), pointer drag-to-move,
/// scroll wheel volume adjustments, and window-level pointer motion for reliable edge-hover
/// reveal even when SwiftUI overlays are hidden.
private struct PlayerPointerInteractionOverlay: NSViewRepresentable {
    let dragToMoveWindow: Bool
    let onSingleClick: @MainActor () -> Void
    let onDoubleClick: @MainActor () -> Void
    let onStartDrag: @MainActor () -> Void
    let onScrollDeltaY: @MainActor (CGFloat) -> Void
    let onPointerLocation: @MainActor (_ inTopZone: Bool, _ inBottomZone: Bool) -> Void
    let onPointerExited: @MainActor () -> Void

    func makeNSView(context: Context) -> PlayerPointerNSView {
        let view = PlayerPointerNSView()
        view.dragToMoveWindow = dragToMoveWindow
        view.onSingleClick = onSingleClick
        view.onDoubleClick = onDoubleClick
        view.onStartDrag = onStartDrag
        view.onScrollDeltaY = onScrollDeltaY
        view.onPointerLocation = onPointerLocation
        view.onPointerExited = onPointerExited
        return view
    }

    func updateNSView(_ nsView: PlayerPointerNSView, context: Context) {
        nsView.dragToMoveWindow = dragToMoveWindow
        nsView.onSingleClick = onSingleClick
        nsView.onDoubleClick = onDoubleClick
        nsView.onStartDrag = onStartDrag
        nsView.onScrollDeltaY = onScrollDeltaY
        nsView.onPointerLocation = onPointerLocation
        nsView.onPointerExited = onPointerExited
    }
}

private final class PlayerPointerNSView: NSView {
    var dragToMoveWindow = true
    var onSingleClick: (@MainActor () -> Void)?
    var onDoubleClick: (@MainActor () -> Void)?
    var onStartDrag: (@MainActor () -> Void)?
    var onScrollDeltaY: (@MainActor (CGFloat) -> Void)?
    var onPointerLocation: (@MainActor (_ inTopZone: Bool, _ inBottomZone: Bool) -> Void)?
    var onPointerExited: (@MainActor () -> Void)?

    private var pendingClickWorkItem: DispatchWorkItem?
    private var lastScrollTime: TimeInterval = 0
    private var lastPointerReportTime: TimeInterval = 0
    private var lastInTopZone: Bool?
    private var lastInBottomZone: Bool?
    private var trackingArea: NSTrackingArea?
    private weak var monitoredWindow: NSWindow?
    private nonisolated(unsafe) var localEventMonitor: Any?

    override var acceptsFirstResponder: Bool { false }

    deinit {
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window !== monitoredWindow else { return }
        removeLocalEventMonitor()
        monitoredWindow = window
        lastInTopZone = nil
        lastInBottomZone = nil

        guard let window else { return }
        window.acceptsMouseMovedEvents = true
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handlePointerEvent(event)
            }
            return event
        }
    }

    private func removeLocalEventMonitor() {
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
    }

    private func handlePointerEvent(_ event: NSEvent) {
        guard let window = self.window, event.window === window else { return }
        let contentView = window.contentView ?? self
        let bounds = contentView.bounds
        let pt = contentView.convert(event.locationInWindow, from: nil)

        guard let zones = PlayerPointerEdgeDetector.zones(
            point: pt,
            in: bounds,
            isFlipped: contentView.isFlipped
        ) else {
            if lastInTopZone != nil || lastInBottomZone != nil {
                lastInTopZone = nil
                lastInBottomZone = nil
                onPointerExited?()
            }
            return
        }

        let inTopZone = zones.inTopZone
        let inBottomZone = zones.inBottomZone
        let now = ProcessInfo.processInfo.systemUptime
        let zoneChanged = (lastInTopZone != inTopZone) || (lastInBottomZone != inBottomZone)
        guard zoneChanged || (now - lastPointerReportTime) > 0.08 else { return }

        lastInTopZone = inTopZone
        lastInBottomZone = inBottomZone
        lastPointerReportTime = now
        onPointerLocation?(inTopZone, inBottomZone)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        handlePointerEvent(event)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        handlePointerEvent(event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        lastInTopZone = nil
        lastInBottomZone = nil
        onPointerExited?()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            pendingClickWorkItem?.cancel()
            pendingClickWorkItem = nil
            onDoubleClick?()
            return
        }
        guard event.clickCount == 1 else { return }

        // If user starts dragging past a small threshold, initiate native window drag.
        let initial = event.locationInWindow
        if dragToMoveWindow, let window {
            let nextEvent = window.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp],
                until: Date(timeIntervalSinceNow: 0.14),
                inMode: .eventTracking,
                dequeue: false
            )
            if let next = nextEvent, next.type == .leftMouseDragged {
                let dx = next.locationInWindow.x - initial.x
                let dy = next.locationInWindow.y - initial.y
                if hypot(dx, dy) > 1.5 {
                    pendingClickWorkItem?.cancel()
                    pendingClickWorkItem = nil
                    onStartDrag?()
                    return
                }
            }
        }

        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.onSingleClick?()
            }
        }
        pendingClickWorkItem?.cancel()
        pendingClickWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    override func scrollWheel(with event: NSEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastScrollTime >= 0.08 else { return }
        if abs(event.scrollingDeltaY) > 1.5 {
            lastScrollTime = now
            onScrollDeltaY?(event.scrollingDeltaY)
        }
    }
}

/// Resolves the hosting `NSWindow` so `PlayerKeyboardMonitor` scopes exclusively to it.
private struct PlayerWindowAccessor: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> WindowReportingNSView {
        let view = WindowReportingNSView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: WindowReportingNSView, context: Context) {
        nsView.onWindow = onWindow
    }
}

private final class WindowReportingNSView: NSView {
    var onWindow: (@MainActor (NSWindow) -> Void)?
    private weak var lastReportedWindow: NSWindow?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, window !== lastReportedWindow else { return }
        lastReportedWindow = window
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window else { return }
            MainActor.assumeIsolated {
                self.onWindow?(window)
            }
        }
    }
}
