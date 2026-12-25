import LexinemaCore
import LexinemaDanmaku
import LexinemaLearning
import LexinemaPlayback
import SwiftUI

// MARK: - Gear Settings Popover

public struct PlayerSettingsPopoverView: View {
    @Bindable public var viewModel: PlayerViewModel

    public init(viewModel: PlayerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let zh = S.currentLanguage == .simplifiedChinese

        GlassSurface(
            role: .popover,
            cornerRadius: 14,
            padding: EdgeInsets(top: 10, leading: 12, bottom: 12, trailing: 12),
            darkOverlay: true
        ) {
            VStack(alignment: .leading, spacing: 10) {
                popoverHeader(title: S.settings) { viewModel.activePopover = nil }

                // Volume boost (100–200%)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(zh ? "音量增强" : "Volume Boost")
                            .font(LexType.footnote)
                            .foregroundStyle(LexTheme.overlayTextSecondary)
                        Spacer()
                        Text("\(100 + viewModel.volumeBoostPercent)%")
                            .font(LexType.tabularCaption)
                            .foregroundStyle(LexTheme.overlayTextPrimary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(viewModel.volumeBoostPercent) },
                            set: { viewModel.setVolumeBoostPercent(Int($0.rounded())) }
                        ),
                        in: 0...100,
                        step: 10
                    )
                    .tint(LexTheme.overlayAccent)
                }

                popoverDivider()

                // VideoFit picker
                VStack(alignment: .leading, spacing: 5) {
                    Text(zh ? "画面比例" : "Aspect Ratio")
                        .font(LexType.footnote)
                        .foregroundStyle(LexTheme.overlayTextSecondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 6)], spacing: 6) {
                        ForEach(VideoFit.allCases, id: \.self) { fit in
                            let selected = viewModel.videoFit == fit
                            Button {
                                viewModel.videoFit = fit
                            } label: {
                                Text(videoFitLabel(fit, zh: zh))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(selected ? .white : LexTheme.overlayTextSecondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(selected ? LexTheme.overlayAccent : LexTheme.overlayChip)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                popoverDivider()

                // PlaybackMode + Shuffle
                VStack(alignment: .leading, spacing: 5) {
                    Text(zh ? "播放模式" : "Playback Mode")
                        .font(LexType.footnote)
                        .foregroundStyle(LexTheme.overlayTextSecondary)
                    ForEach(PlaybackMode.allCases, id: \.self) { mode in
                        let selected = viewModel.appState.settings.playbackMode == mode
                        Button {
                            viewModel.appState.settings.playbackMode = mode
                        } label: {
                            HStack {
                                Text(mode.label)
                                    .font(LexType.footnote)
                                    .foregroundStyle(LexTheme.overlayTextPrimary)
                                Spacer()
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(LexTheme.overlayAccent)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(selected ? LexTheme.overlaySelected : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    HStack {
                        Text(zh ? "随机播放" : "Shuffle")
                            .font(LexType.footnote)
                            .foregroundStyle(LexTheme.overlayTextPrimary)
                        Spacer()
                        LexinemaSwitch(isOn: $viewModel.shuffleEnabled, overlay: true)
                    }
                    .padding(.horizontal, 8)
                }

                popoverDivider()

                HStack {
                    Text(zh ? "语言学习模式" : "Learning Mode")
                        .font(LexType.footnote)
                        .foregroundStyle(LexTheme.overlayTextPrimary)
                    Spacer()
                    LexinemaSwitch(
                        isOn: Binding(
                            get: { viewModel.appState.settings.learningMode },
                            set: {
                                viewModel.appState.settings.learningMode = $0
                                viewModel.syncSubtitleRenderingMode()
                            }
                        ),
                        overlay: true
                    )
                }
            }
            .frame(width: 280)
        }
    }

    private func videoFitLabel(_ fit: VideoFit, zh: Bool) -> String {
        switch fit {
        case .contain: return zh ? "适应" : "Fit"
        case .cover: return zh ? "填充" : "Fill"
        case .fill: return zh ? "拉伸" : "Stretch"
        case .ratio16x9: return "16:9"
        case .ratio4x3: return "4:3"
        }
    }
}

// MARK: - Speed Popover

public struct PlayerSpeedPopoverView: View {
    @Bindable public var viewModel: PlayerViewModel

    public init(viewModel: PlayerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let zh = S.currentLanguage == .simplifiedChinese

        GlassSurface(
            role: .popover,
            cornerRadius: 14,
            padding: EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10),
            darkOverlay: true
        ) {
            VStack(alignment: .leading, spacing: 6) {
                popoverHeader(title: zh ? "倍速播放" : "Playback Speed") { viewModel.activePopover = nil }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 6)], spacing: 6) {
                    ForEach(PlayerViewModel.speedPresets, id: \.self) { rate in
                        let selected = abs(viewModel.speed - rate) < 0.01
                        Button {
                            viewModel.setSpeed(rate)
                        } label: {
                            Text(String(format: "%.2gx", rate))
                                .font(LexType.tabularCaption)
                                .foregroundStyle(selected ? .white : LexTheme.overlayTextPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(selected ? LexTheme.overlayAccent : LexTheme.overlayChip)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                popoverDivider()
                HStack {
                    Text(zh ? "记住倍速" : "Remember speed")
                        .font(LexType.footnote)
                        .foregroundStyle(LexTheme.overlayTextPrimary)
                    Spacer()
                    LexinemaSwitch(
                        isOn: Binding(
                            get: { viewModel.appState.settings.rememberSpeed },
                            set: { viewModel.appState.settings.rememberSpeed = $0 }
                        ),
                        overlay: true
                    )
                }
            }
            .frame(width: 220)
        }
    }
}

// MARK: - Audio & Subtitle Tracks Popover

public struct PlayerTracksPopoverView: View {
    @Bindable public var viewModel: PlayerViewModel
    @State private var showOsSearch = false
    @State private var osQuery = ""

    public init(viewModel: PlayerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let zh = S.currentLanguage == .simplifiedChinese

        GlassSurface(
            role: .popover,
            cornerRadius: 14,
            padding: EdgeInsets(top: 10, leading: 12, bottom: 12, trailing: 12),
            darkOverlay: true
        ) {
            VStack(alignment: .leading, spacing: 8) {
                popoverHeader(title: zh ? "音轨与字幕" : "Audio & Subtitles") { viewModel.activePopover = nil }

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        // Audio tracks
                        Text(zh ? "音轨" : "Audio")
                            .font(LexType.caption)
                            .foregroundStyle(LexTheme.overlayTextSecondary)
                        if viewModel.audioTracks.isEmpty {
                            Text(zh ? "默认音轨" : "Default audio")
                                .font(LexType.footnote)
                                .foregroundStyle(LexTheme.overlayTextSecondary)
                        } else {
                            ForEach(viewModel.audioTracks) { track in
                                trackRow(
                                    title: formatTrackLabel(track, fallbackPrefix: zh ? "音轨" : "Audio"),
                                    selected: viewModel.selectedAudioTrackId == track.id
                                ) {
                                    viewModel.selectAudioTrack(id: track.id)
                                }
                            }
                        }

                        popoverDivider()

                        // Subtitle tracks
                        HStack {
                            Text(zh ? "字幕" : "Subtitles")
                                .font(LexType.caption)
                                .foregroundStyle(LexTheme.overlayTextSecondary)
                            Spacer()
                            Button {
                                viewModel.activePopover = .subtitleStyle
                            } label: {
                                Label(zh ? "样式" : "Style", systemImage: "textformat")
                                    .font(LexType.caption)
                                    .foregroundStyle(LexTheme.overlayAccent)
                            }
                            .buttonStyle(.plain)
                        }

                        trackRow(
                            title: zh ? "关闭字幕" : "Off",
                            selected: viewModel.selectedSubtitleTrackId == nil
                        ) {
                            viewModel.selectSubtitleTrack(id: nil)
                        }
                        ForEach(viewModel.subtitleTracks) { track in
                            trackRow(
                                title: formatTrackLabel(track, fallbackPrefix: zh ? "字幕" : "Sub"),
                                selected: viewModel.selectedSubtitleTrackId == track.id
                            ) {
                                viewModel.selectSubtitleTrack(id: track.id)
                            }
                        }

                        // Subtitle delay
                        popoverDivider()
                        HStack(spacing: 6) {
                            Text(zh ? "字幕延迟" : "Delay")
                                .font(LexType.footnote)
                                .foregroundStyle(LexTheme.overlayTextSecondary)
                            Spacer()
                            stepPill("-0.1s") { viewModel.setSubtitleDelay(viewModel.subtitleDelaySec - 0.1) }
                            Text(String(format: "%+.1fs", viewModel.subtitleDelaySec))
                                .font(LexType.tabularCaption)
                                .foregroundStyle(LexTheme.overlayTextPrimary)
                                .frame(minWidth: 44)
                            stepPill("+0.1s") { viewModel.setSubtitleDelay(viewModel.subtitleDelaySec + 0.1) }
                            stepPill(zh ? "复位" : "0") { viewModel.setSubtitleDelay(0) }
                        }

                        // Import / OpenSubtitles
                        HStack(spacing: 8) {
                            Button {
                                viewModel.importExternalSubtitleWithPanel()
                            } label: {
                                Label(zh ? "导入本地" : "Import", systemImage: "square.and.arrow.down")
                                    .font(LexType.caption)
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(RoundedRectangle(cornerRadius: 7).fill(LexTheme.overlayChip))
                            }
                            .buttonStyle(.plain)

                            Button {
                                showOsSearch.toggle()
                                if osQuery.isEmpty { osQuery = viewModel.currentItem?.title ?? "" }
                            } label: {
                                Label("OpenSubtitles", systemImage: "magnifyingglass")
                                    .font(LexType.caption)
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(RoundedRectangle(cornerRadius: 7).fill(LexTheme.overlayChip))
                            }
                            .buttonStyle(.plain)
                        }

                        if showOsSearch {
                            HStack(spacing: 6) {
                                TextField(zh ? "输入关键词" : "Search keyword", text: $osQuery)
                                    .textFieldStyle(.plain)
                                    .font(LexType.footnote)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))
                                Button(zh ? "搜索" : "Search") {
                                    viewModel.searchOpenSubtitles(query: osQuery)
                                }
                                .buttonStyle(.plain)
                                .font(LexType.caption)
                                .foregroundStyle(LexTheme.overlayAccent)
                            }
                            if viewModel.isSearchingSubtitles {
                                ProgressView().controlSize(.small).tint(.white)
                            } else {
                                ForEach(Array(viewModel.openSubtitlesHits.prefix(6).enumerated()), id: \.offset) { _, hit in
                                    Button {
                                        viewModel.downloadOpenSubtitle(hit)
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(hit.release.isEmpty ? "Subtitle #\(hit.fileId)" : hit.release)
                                                    .font(.system(size: 11.5))
                                                    .foregroundStyle(LexTheme.overlayTextPrimary)
                                                    .lineLimit(1)
                                                Text("\(hit.language) · ↓\(hit.downloadCount)")
                                                    .font(.system(size: 10))
                                                    .foregroundStyle(LexTheme.overlayTextSecondary)
                                            }
                                            Spacer()
                                            Image(systemName: "arrow.down.circle")
                                                .foregroundStyle(LexTheme.overlayAccent)
                                        }
                                        .padding(6)
                                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.05)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        if let status = viewModel.subtitleStatusMessage {
                            Text(status)
                                .font(LexType.caption)
                                .foregroundStyle(LexTheme.overlayTextSecondary)
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
            .frame(width: 320)
        }
    }

    private func formatTrackLabel(_ track: MPVTrack, fallbackPrefix: String) -> String {
        var parts: [String] = []
        if let title = track.title, !title.isEmpty { parts.append(title) }
        if let lang = track.lang, !lang.isEmpty { parts.append(lang.uppercased()) }
        if let codec = track.codec, !codec.isEmpty { parts.append(codec.uppercased()) }
        if track.isExternal { parts.append("EXT") }
        return parts.isEmpty ? "\(fallbackPrefix) #\(track.id)" : parts.joined(separator: " · ")
    }
}

// MARK: - Danmaku Control Popover

public struct PlayerDanmakuPopoverView: View {
    @Bindable public var viewModel: PlayerViewModel
    @State private var searchQuery = ""

    public init(viewModel: PlayerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let zh = S.currentLanguage == .simplifiedChinese
        let settings = viewModel.appState.settings

        GlassSurface(
            role: .popover,
            cornerRadius: 14,
            padding: EdgeInsets(top: 10, leading: 12, bottom: 12, trailing: 12),
            darkOverlay: true
        ) {
            VStack(alignment: .leading, spacing: 10) {
                popoverHeader(title: zh ? "弹幕" : "Danmaku") { viewModel.activePopover = nil }

                HStack {
                    Text(zh ? "启用弹幕" : "Enable Danmaku")
                        .font(LexType.footnote)
                        .foregroundStyle(LexTheme.overlayTextPrimary)
                    Spacer()
                    LexinemaSwitch(
                        isOn: Binding(
                            get: { settings.danmakuEnabled },
                            set: { settings.danmakuEnabled = $0 }
                        ),
                        overlay: true
                    )
                }

                // Time offset
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(zh ? "时间偏移" : "Time Offset")
                            .font(LexType.footnote)
                            .foregroundStyle(LexTheme.overlayTextSecondary)
                        Spacer()
                        Text(String(format: "%+.1fs", Double(viewModel.danmakuOffsetMs) / 1000.0))
                            .font(LexType.tabularCaption)
                            .foregroundStyle(LexTheme.overlayTextPrimary)
                    }
                    HStack(spacing: 4) {
                        stepPill("-5s") { viewModel.adjustDanmakuOffset(byMs: -5000) }
                        stepPill("-0.5s") { viewModel.adjustDanmakuOffset(byMs: -500) }
                        stepPill(zh ? "复位" : "0") { viewModel.setDanmakuOffset(0) }
                        stepPill("+0.5s") { viewModel.adjustDanmakuOffset(byMs: 500) }
                        stepPill("+5s") { viewModel.adjustDanmakuOffset(byMs: 5000) }
                    }
                }

                popoverDivider()

                // Online match & XML import
                HStack(spacing: 6) {
                    TextField(zh ? "匹配番剧/文件名" : "Match anime/filename", text: $searchQuery)
                        .textFieldStyle(.plain)
                        .font(LexType.footnote)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))
                    Button(zh ? "匹配" : "Match") {
                        viewModel.searchDanmaku(query: searchQuery)
                    }
                    .buttonStyle(.plain)
                    .font(LexType.caption)
                    .foregroundStyle(LexTheme.overlayAccent)
                    Button {
                        viewModel.importDanmakuXMLWithPanel()
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 12))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .help(zh ? "导入本地 XML" : "Import XML")
                }

                if viewModel.isSearchingDanmaku {
                    ProgressView().controlSize(.small).tint(.white)
                } else if !viewModel.danmakuSearchMatches.isEmpty {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(viewModel.danmakuSearchMatches.prefix(6), id: \.episodeId) { match in
                                Button {
                                    viewModel.selectDanmakuMatch(match)
                                } label: {
                                    HStack {
                                        Text(match.label)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(LexTheme.overlayTextPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                        if viewModel.danmakuSelection?.episodeId == match.episodeId {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(LexTheme.overlayAccent)
                                        }
                                    }
                                    .padding(6)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.05)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 110)
                }

                if let msg = viewModel.danmakuStatusMessage {
                    Text(msg)
                        .font(LexType.caption)
                        .foregroundStyle(LexTheme.overlayTextSecondary)
                }

                popoverDivider()

                // Appearance sliders
                danmakuSlider(zh ? "字号" : "Font Size", "\(settings.danmakuFontSize)pt") {
                    Slider(
                        value: Binding(
                            get: { Double(settings.danmakuFontSize) },
                            set: { settings.danmakuFontSize = Int($0.rounded()) }
                        ),
                        in: 12...48,
                        step: 1
                    )
                }
                danmakuSlider(zh ? "不透明度" : "Opacity", "\(settings.danmakuOpacity)%") {
                    Slider(
                        value: Binding(
                            get: { Double(settings.danmakuOpacity) },
                            set: { settings.danmakuOpacity = Int($0.rounded()) }
                        ),
                        in: 10...100,
                        step: 5
                    )
                }
                danmakuSlider(zh ? "显示区域" : "Area", "\(settings.danmakuArea)%") {
                    Slider(
                        value: Binding(
                            get: { Double(settings.danmakuArea) },
                            set: { settings.danmakuArea = Int($0.rounded()) }
                        ),
                        in: 25...100,
                        step: 25
                    )
                }
                danmakuSlider(zh ? "速度" : "Speed", String(format: "%.1fx", settings.danmakuSpeed)) {
                    Slider(
                        value: Binding(
                            get: { settings.danmakuSpeed },
                            set: { settings.danmakuSpeed = $0 }
                        ),
                        in: 0.5...2.0,
                        step: 0.1
                    )
                }

                // 5 type filter toggles
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 5)], spacing: 5) {
                    filterToggle(zh ? "滚动" : "Scroll", isOn: Binding(get: { settings.danmakuShowScroll }, set: { settings.danmakuShowScroll = $0 }))
                    filterToggle(zh ? "顶部" : "Top", isOn: Binding(get: { settings.danmakuShowTop }, set: { settings.danmakuShowTop = $0 }))
                    filterToggle(zh ? "底部" : "Bottom", isOn: Binding(get: { settings.danmakuShowBottom }, set: { settings.danmakuShowBottom = $0 }))
                    filterToggle(zh ? "高级" : "Fixed", isOn: Binding(get: { settings.danmakuShowFixed }, set: { settings.danmakuShowFixed = $0 }))
                    filterToggle(zh ? "彩色" : "Color", isOn: Binding(get: { settings.danmakuShowColored }, set: { settings.danmakuShowColored = $0 }))
                }
            }
            .frame(width: 310)
        }
        .onAppear {
            if searchQuery.isEmpty {
                searchQuery = viewModel.currentItem?.title ?? ""
            }
        }
    }

    private func danmakuSlider<S: View>(_ label: String, _ text: String, @ViewBuilder slider: () -> S) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(LexType.caption)
                .foregroundStyle(LexTheme.overlayTextSecondary)
                .frame(width: 52, alignment: .leading)
            slider().tint(LexTheme.overlayAccent)
            Text(text)
                .font(LexType.tabularCaption)
                .foregroundStyle(LexTheme.overlayTextPrimary)
                .frame(width: 40, alignment: .trailing)
        }
    }

    private func filterToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(isOn.wrappedValue ? .white : LexTheme.overlayTextSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isOn.wrappedValue ? LexTheme.overlayAccent : LexTheme.overlayChip)
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Drawers Picker Popover

public struct PlayerDrawersPopoverView: View {
    @Bindable public var viewModel: PlayerViewModel

    public init(viewModel: PlayerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let zh = S.currentLanguage == .simplifiedChinese

        GlassSurface(
            role: .popover,
            cornerRadius: 14,
            padding: EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8),
            darkOverlay: true
        ) {
            VStack(alignment: .leading, spacing: 3) {
                PlayerDrawerPickerRow(
                    icon: "list.bullet",
                    title: zh ? "播放列表" : "Playlist",
                    count: viewModel.queue.count,
                    active: viewModel.activeDrawer == .playlist
                ) {
                    viewModel.toggleDrawer(.playlist)
                }

                PlayerDrawerPickerRow(
                    icon: "bookmark.square",
                    title: zh ? "章节" : "Chapters",
                    count: viewModel.chapters.count,
                    active: viewModel.activeDrawer == .chapters
                ) {
                    viewModel.toggleDrawer(.chapters)
                }

                PlayerDrawerPickerRow(
                    icon: "text.alignleft",
                    title: zh ? "学习字幕列表" : "Subtitle List",
                    count: viewModel.cues.count,
                    active: viewModel.activeDrawer == .subtitles
                ) {
                    viewModel.toggleDrawer(.subtitles)
                }
            }
            .frame(width: 210)
        }
    }
}

private struct PlayerDrawerPickerRow: View {
    let icon: String
    let title: String
    let count: Int
    let active: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(active ? LexTheme.overlayAccent : LexTheme.overlayTextSecondary)
                    .frame(width: 18)

                Text(title)
                    .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? LexTheme.overlayAccent : LexTheme.overlayTextPrimary)
                    .lineLimit(1)

                Spacer(minLength: 6)

                Text("\(count)")
                    .font(LexType.tabularCaption)
                    .foregroundStyle(active ? LexTheme.overlayAccent.opacity(0.9) : LexTheme.overlayTextSecondary)

                if active {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(LexTheme.overlayAccent)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        active
                            ? LexTheme.overlayAccent.opacity(0.20)
                            : (isHovered ? Color.white.opacity(0.10) : Color.clear)
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

// MARK: - Playback Details Inspector Overlay

public struct PlaybackDetailsPanelView: View {
    public let snapshot: PlaybackDetailsSnapshot
    public let onClose: () -> Void

    public init(snapshot: PlaybackDetailsSnapshot, onClose: @escaping () -> Void) {
        self.snapshot = snapshot
        self.onClose = onClose
    }

    public var body: some View {
        let rows = snapshot.buildRows()

        GlassSurface(
            role: .popover,
            cornerRadius: 12,
            padding: EdgeInsets(top: 10, leading: 14, bottom: 12, trailing: 14),
            darkOverlay: true
        ) {
            VStack(alignment: .leading, spacing: 6) {
                popoverHeader(title: S.currentLanguage == .simplifiedChinese ? "播放详情" : "Playback Details", onClose: onClose)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.label)
                            .font(LexType.caption)
                            .foregroundStyle(LexTheme.overlayTextSecondary)
                            .frame(width: 78, alignment: .leading)
                        Text(row.value)
                            .font(LexType.tabularCaption)
                            .foregroundStyle(LexTheme.overlayTextPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(width: 300)
        }
    }
}

// MARK: - Shared Helpers

@MainActor
private func popoverHeader(title: String, onClose: @escaping () -> Void) -> some View {
    HStack {
        Text(title)
            .font(LexType.headline)
            .foregroundStyle(LexTheme.overlayTextPrimary)
        Spacer()
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(LexTheme.overlayTextSecondary)
        }
        .buttonStyle(.plain)
    }
}

@MainActor
private func popoverDivider() -> some View {
    Rectangle()
        .fill(LexTheme.overlayDivider)
        .frame(height: 0.5)
}

@MainActor
private func trackRow(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        HStack {
            Text(title)
                .font(LexType.footnote)
                .foregroundStyle(LexTheme.overlayTextPrimary)
                .lineLimit(1)
            Spacer()
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(LexTheme.overlayAccent)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected ? LexTheme.overlaySelected : Color.clear)
        )
    }
    .buttonStyle(.plain)
}

@MainActor
private func stepPill(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Text(title)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(LexTheme.overlayTextPrimary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(LexTheme.overlayChip)
            )
    }
    .buttonStyle(.plain)
}
