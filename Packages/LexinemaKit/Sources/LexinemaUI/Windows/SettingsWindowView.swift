import AppKit
import LexinemaCore
import LexinemaState
import SwiftUI

// MARK: - SettingsSection

/// The five left-rail sections of the native Settings window.
///
/// Product note: the original "授权 / License" section and every PRO badge
/// are deliberately absent — all features are free in this clone.
public enum SettingsSection: String, CaseIterable, Sendable, Identifiable {
    case general
    case play
    case danmaku
    case extensions
    case about

    public var id: String { rawValue }

    /// Localized rail title (reads the live `S.*` table).
    public var label: String {
        switch self {
        case .general: return S.settingsGeneral
        case .play: return S.settingsPlay
        case .danmaku: return S.danmaku
        case .extensions: return S.settingsExtensions
        case .about: return S.settingsAbout
        }
    }

    /// SF Symbol glyph shown in the rail tile.
    public var systemImage: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .play: return "play.circle"
        case .danmaku: return "bubble.left"
        case .extensions: return "puzzlepiece"
        case .about: return "info.circle"
        }
    }

    /// Fixed per-section tint (original `_iconColorOf`).
    public var tintHex: UInt32 {
        switch self {
        case .general: return 0xFF0A84FF
        case .play: return 0xFFFF9F0A
        case .danmaku: return 0xFF30D158
        case .extensions: return 0xFFBF5AF2
        case .about: return 0xFF64D2FF
        }
    }

    public var tint: Color { Color(argb: tintHex) }
}

// MARK: - SettingsWindowView

/// Full native Settings window: left 192pt navigation rail + right card column
/// (`maxWidth: 780`). Every control two-way binds `appState.settings`,
/// `SecureStore` or `AppState` directly.
public struct SettingsWindowView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    public let appState: AppState

    @State private var section: SettingsSection = .general

    public init(appState: AppState) {
        self.appState = appState
    }

    private var settings: SettingsModel { appState.settings }

    private var theme: LexTheme {
        LexTheme(
            themeMode: settings.themeMode,
            systemColorScheme: systemColorScheme,
            accentColor: settings.accentColor,
            interfaceStyle: settings.interfaceStyle
        )
    }

    public var body: some View {
        let activeTheme = theme
        AmbientStyleBackdrop(baseColor: activeTheme.palette.settingsBackground) {
            HStack(spacing: 0) {
                SettingsRail(section: $section, theme: activeTheme)

                if !activeTheme.isLiquidGlass {
                    Rectangle()
                        .fill(activeTheme.palette.settingsSeparator)
                        .frame(width: 1)
                }

                SettingsDetailColumn(appState: appState, section: section)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .environment(\.lexTheme, activeTheme)
        .preferredColorScheme(settings.themeMode == .system ? nil : activeTheme.colorScheme)
        .task {
            // Secrets live only in SecureStore; hydrate them once when the window appears.
            await settings.loadSecrets()
            settings.refreshSystemProxy()
        }
    }
}

// MARK: - Left rail

private struct SettingsRail: View {
    @Binding var section: SettingsSection
    let theme: LexTheme

    private static let width: CGFloat = 192
    /// Traffic-light clearance under the transparent titlebar
    /// (`.fullSizeContentView` + `titlebarAppearsTransparent` on the host window).
    private static let titlebarClearance: CGFloat = 34

    var body: some View {
        Group {
            if theme.isClassic {
                navColumn
                    .frame(width: Self.width)
                    .padding(.top, Self.titlebarClearance)
                    .background(theme.palette.settingsNav)
            } else if theme.isLiquidGlass {
                GlassSurface(
                    role: .sidebar,
                    cornerRadius: theme.panelRadius,
                    padding: EdgeInsets(top: 14, leading: 10, bottom: 14, trailing: 10),
                    color: theme.styledSidebarSurface
                ) {
                    navColumn
                }
                .frame(width: Self.width)
                .padding(EdgeInsets(top: Self.titlebarClearance, leading: 12, bottom: 12, trailing: 0))
            } else {
                navColumn
                    .frame(width: Self.width)
                    .padding(.top, Self.titlebarClearance)
                    .background {
                        VisualEffectBackground(material: .sidebar, blendingMode: .behindWindow)
                            .environment(\.colorScheme, theme.colorScheme)
                        theme.styledSidebarSurface
                    }
            }
        }
    }

    private var navColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(S.settings)
                .font(.system(size: 18, weight: .heavy))
                .foregroundStyle(theme.palette.settingsNavSelectedText)
                .padding(EdgeInsets(top: 4, leading: 10, bottom: 14, trailing: 10))

            ForEach(SettingsSection.allCases) { item in
                railItem(item)
            }

            Spacer(minLength: 0)
        }
    }

    private func railItem(_ item: SettingsSection) -> some View {
        let selected = section == item
        let tint = item.tint
        return Button {
            section = item
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(selected ? tint : tint.opacity(0.16))
                        .frame(width: 24, height: 24)
                    Image(systemName: item.systemImage)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(selected ? .white : tint)
                }

                Text(item.label)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? theme.palette.settingsNavSelectedText : theme.palette.settingsNavText)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                    .fill(selected ? theme.styledSidebarSelected : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                    .strokeBorder(theme.isClassic && selected ? theme.palette.settingsSeparator : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.bottom, 4)
        .accessibilityIdentifier("settings-section-\(item.rawValue)")
    }
}

// MARK: - Right detail column

private struct SettingsDetailColumn: View {
    let appState: AppState
    let section: SettingsSection

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                switch section {
                case .general:
                    SettingsGeneralSection(appState: appState)
                case .play:
                    SettingsPlaySection(appState: appState)
                case .danmaku:
                    SettingsDanmakuSection(appState: appState)
                case .extensions:
                    SettingsExtensionsSection(appState: appState)
                case .about:
                    SettingsAboutSection(appState: appState)
                }
            }
            .padding(EdgeInsets(top: 28, leading: 26, bottom: 36, trailing: 26))
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - General

private struct SettingsGeneralSection: View {
    let appState: AppState
    @Bindable private var settings: SettingsModel
    @Environment(\.lexTheme) private var theme

    init(appState: AppState) {
        self.appState = appState
        self._settings = Bindable(wrappedValue: appState.settings)
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    @State private var usage: StorageUsageSummary?
    @State private var ttsCacheBytes: Int = 0
    @State private var toast: String?
    @State private var proxyPassword: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // ── 外观 ─────────────────────────────────────────────
            SettingsSectionTitle(S.appearance)
            SettingsCard {
                SettingsRow(title: S.language) {
                    SettingsSegment(
                        options: AppLanguage.allCases,
                        value: settings.language,
                        label: { $0.label }
                    ) { settings.language = $0 }
                }
                SettingsRow(title: S.theme) {
                    SettingsSegment(
                        options: AppThemeMode.allCases,
                        value: settings.themeMode,
                        label: { $0.label }
                    ) { settings.themeMode = $0 }
                }
                SettingsRow(title: S.accentColor) {
                    AccentSwatches(selected: settings.accentColor) { settings.accentColor = $0 }
                }
                SettingsRow(
                    title: isZh ? "界面风格" : "Interface Style",
                    subtitle: isZh
                        ? "切换液态玻璃、毛玻璃与经典简约界面风格"
                        : "Choose between Liquid Glass, Frosted Glass, and Classic"
                ) {
                    SettingsSegment(
                        options: InterfaceStyle.allCases,
                        value: settings.interfaceStyle,
                        label: { $0.label }
                    ) { settings.interfaceStyle = $0 }
                }
                SettingsSwitchRow(
                    title: isZh ? "服务器首页轮播图" : "Server home carousel",
                    subtitle: isZh
                        ? "在媒体服务器首页顶部轮流展示最新电影与最近更新剧集"
                        : "Show featured movies and recently updated shows carousel on server home",
                    isOn: Binding(
                        get: { settings.homeLayoutConfig.heroSource != .off },
                        set: { newValue in
                            settings.homeLayoutConfig = settings.homeLayoutConfig.copyWith(
                                heroSource: newValue ? .featured : .off
                            )
                        }
                    )
                )
            }

            // ── 网络代理 ─────────────────────────────────────────
            SettingsSectionTitle(isZh ? "网络代理" : "Network Proxy")
            SettingsCard {
                SettingsRow(
                    title: isZh ? "代理模式" : "Proxy Mode",
                    subtitle: isZh
                        ? "控制媒体服务器与网络请求的代理策略，也可为单个来源单独覆盖"
                        : "Control proxy routing for media servers and requests; can be overridden per source"
                ) {
                    SettingsSegment(
                        options: ProxyMode.allCases,
                        value: settings.proxyMode,
                        label: { $0.label }
                    ) { settings.proxyMode = $0 }
                }

                if settings.proxyMode == .custom {
                    CustomProxyEditor(settings: settings, proxyPassword: $proxyPassword, onToast: showToast)
                        .padding(EdgeInsets(top: 4, leading: 16, bottom: 14, trailing: 16))
                }

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: settings.systemProxy.enabled ? "checkmark.circle.fill" : "circle.slash")
                        .font(.system(size: 12))
                        .foregroundStyle(settings.systemProxy.enabled ? LexTheme.success : theme.palette.settingsRowHint)
                    Text(settings.systemProxy.describe())
                        .font(LexType.caption)
                        .foregroundStyle(theme.palette.settingsRowHint)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(EdgeInsets(top: 2, leading: 16, bottom: 12, trailing: 16))
            }

            // ── 存储与缓存 ───────────────────────────────────────
            SettingsSectionTitle(S.storage)
            SettingsCard {
                SettingsRow(
                    title: S.imageCache,
                    subtitle: usage.map { "\(S.used) \(formatBytes($0.imageCacheBytes))" }
                ) {
                    SettingsLinkButton(S.clearCache) {
                        ImageLoaderCache.shared.clearMemory()
                        do {
                            try appState.clearImageCache()
                            showToast(S.imageCacheCleared)
                        } catch {
                            showToast(S.openFailed(error: "\(error)"))
                        }
                        refreshUsage()
                    }
                }
                SettingsRow(
                    title: isZh ? "播放缓存" : "Playback cache",
                    subtitle: usage.map { "\(S.used) \(formatBytes($0.playbackCacheBytes))" }
                ) {
                    SettingsLinkButton(isZh ? "清除缓存" : "Clear") {
                        Task { @MainActor in
                            await appState.clearPlaybackCache()
                            refreshUsage()
                        }
                    }
                }
                SettingsRow(
                    title: isZh ? "学习缓存（翻译 / 词典）" : "Learning cache (translation / dictionary)",
                    subtitle: usage.map {
                        "\(S.used) \(formatBytes($0.translationCacheBytes)) · \(isZh ? "词典" : "Dictionary") \($0.dictionaryCount) \(isZh ? "词条" : "entries")"
                    }
                ) {
                    SettingsLinkButton(isZh ? "清除缓存" : "Clear") {
                        Task { @MainActor in
                            await appState.clearLearningCache()
                            refreshUsage()
                        }
                    }
                }
                SettingsRow(
                    title: isZh ? "语音缓存" : "Speech cache",
                    subtitle: "\(S.used) \(formatBytes(ttsCacheBytes))"
                ) {
                    SettingsLinkButton(isZh ? "清除缓存" : "Clear") {
                        Task { @MainActor in
                            try? await appState.tts.clearCache()
                            refreshUsage()
                        }
                    }
                }
                SettingsRow(title: S.logs) {
                    SettingsLinkButton(S.openDirectory) {
                        if !appState.openLogsDirectory() {
                            showToast(S.logDirUnavailable)
                        }
                    }
                }
                SettingsRow(
                    title: isZh ? "图片缓存上限" : "Image cache limit",
                    subtitle: isZh ? "超过上限时自动清理最旧的图片缓存" : "Oldest cached images are evicted when the limit is exceeded"
                ) {
                    SettingsDropdown(
                        options: Self.imageCacheLimits,
                        value: settings.imageCacheMaxBytes,
                        label: { "\($0 / (1024 * 1024)) MB" }
                    ) { settings.imageCacheMaxBytes = $0 }
                }
            }

            // ── 元数据与在线字幕凭证 ─────────────────────────────
            SettingsSectionTitle(isZh ? "元数据与在线字幕凭证" : "Metadata & Online Subtitles")
            SettingsCard {
                SettingsDebouncedFieldRow(
                    title: "TMDB API Key",
                    subtitle: isZh ? "写入后立即热重建刮削管线" : "Hot-reloads the scraper pipeline on save",
                    placeholder: isZh ? "TMDB v3 API Key" : "TMDB v3 API Key",
                    value: settings.tmdbApiKey,
                    isSecure: true,
                    onCommit: { settings.tmdbApiKey = $0 }
                )
                SettingsDebouncedFieldRow(
                    title: "OpenSubtitles API Key",
                    subtitle: isZh ? "保存在系统钥匙串（Keychain）" : "Stored in the system Keychain",
                    placeholder: "API Key",
                    value: settings.openSubtitlesApiKey,
                    isSecure: true,
                    onCommit: { settings.openSubtitlesApiKey = $0 }
                )
                SettingsDebouncedFieldRow(
                    title: isZh ? "OpenSubtitles 用户名" : "OpenSubtitles Username",
                    placeholder: isZh ? "用户名" : "Username",
                    value: settings.openSubtitlesUsername,
                    isSecure: false,
                    onCommit: { settings.openSubtitlesUsername = $0 }
                )
                SettingsDebouncedFieldRow(
                    title: isZh ? "OpenSubtitles 密码" : "OpenSubtitles Password",
                    placeholder: isZh ? "密码" : "Password",
                    value: settings.openSubtitlesPassword,
                    isSecure: true,
                    onCommit: { settings.openSubtitlesPassword = $0 }
                )
            }

            // ── 隐私 ─────────────────────────────────────────────
            SettingsSectionTitle(S.privacySection)
            SettingsCard {
                SettingsSwitchRow(
                    title: S.sendAnonymousUsage,
                    subtitle: S.privacyExplain,
                    isOn: $settings.telemetryEnabled
                )
            }
        }
        .onAppear(perform: refreshUsage)
        .onChange(of: appState.settings.imageCacheMaxBytes) { _, _ in refreshUsage() }
        .overlay(alignment: .bottom) {
            if let toast {
                SettingsToast(message: toast) { self.toast = nil }
            }
        }
    }

    private static let imageCacheLimits: [Int] = [
        256 * 1024 * 1024,
        512 * 1024 * 1024,
        1024 * 1024 * 1024,
        2048 * 1024 * 1024,
    ]

    private func refreshUsage() {
        Task { @MainActor in
            let summary = await appState.storageUsageSummary()
            usage = summary
            ttsCacheBytes = await appState.tts.cacheBytes
        }
    }

    private func showToast(_ message: String) {
        toast = message
    }
}

private struct CustomProxyEditor: View {
    private enum ProxyField: Hashable {
        case host, port, username, password
    }

    let settings: SettingsModel
    @Binding var proxyPassword: String
    let onToast: (String) -> Void

    @Environment(\.lexTheme) private var theme
    @State private var hostDraft = ""
    @State private var portDraft = ""
    @State private var usernameDraft = ""
    @State private var passwordDraft = ""
    @State private var commitTask: Task<Void, Never>?
    @State private var passwordCommitTask: Task<Void, Never>?
    @FocusState private var focusedField: ProxyField?

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                SettingsTextField(
                    placeholder: isZh ? "主机（如 127.0.0.1）" : "Host (e.g. 127.0.0.1)",
                    text: $hostDraft
                )
                .focused($focusedField, equals: .host)
                .onSubmit { commitConnectionFields() }
                .onChange(of: hostDraft) { _, _ in scheduleConnectionCommit() }

                SettingsTextField(
                    placeholder: isZh ? "端口" : "Port",
                    text: $portDraft
                )
                .frame(width: 90)
                .focused($focusedField, equals: .port)
                .onSubmit { commitConnectionFields() }
                .onChange(of: portDraft) { _, _ in scheduleConnectionCommit() }
            }
            HStack(spacing: 8) {
                SettingsTextField(
                    placeholder: isZh ? "用户名（可选）" : "Username (optional)",
                    text: $usernameDraft
                )
                .focused($focusedField, equals: .username)
                .onSubmit { commitConnectionFields() }
                .onChange(of: usernameDraft) { _, _ in scheduleConnectionCommit() }

                SettingsSecureField(
                    placeholder: isZh ? "密码（可选）" : "Password (optional)",
                    text: $passwordDraft
                )
                .focused($focusedField, equals: .password)
                .onSubmit { commitPassword() }
                .onChange(of: passwordDraft) { _, _ in schedulePasswordCommit() }
            }
        }
        .onAppear {
            hostDraft = settings.proxyHost
            portDraft = settings.proxyPort > 0 ? "\(settings.proxyPort)" : ""
            usernameDraft = settings.proxyUsername
            passwordDraft = proxyPassword
        }
        .task {
            let loaded = await settings.proxyPassword()
            proxyPassword = loaded
            if focusedField != .password {
                passwordDraft = loaded
            }
        }
        .onChange(of: focusedField) { oldValue, newValue in
            if oldValue != nil && oldValue != newValue {
                if oldValue == .password {
                    commitPassword()
                } else {
                    commitConnectionFields()
                }
            }
        }
        .onDisappear {
            commitConnectionFields()
            commitPassword()
        }
    }

    private func scheduleConnectionCommit() {
        commitTask?.cancel()
        commitTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            commitConnectionFields()
        }
    }

    private func commitConnectionFields() {
        commitTask?.cancel()
        commitTask = nil
        let host = hostDraft.trimmingCharacters(in: .whitespaces)
        let port = Int(portDraft.trimmingCharacters(in: .whitespaces)) ?? 0
        let user = usernameDraft.trimmingCharacters(in: .whitespaces)
        if settings.proxyHost != host { settings.proxyHost = host }
        if settings.proxyPort != port { settings.proxyPort = port }
        if settings.proxyUsername != user { settings.proxyUsername = user }
    }

    private func schedulePasswordCommit() {
        passwordCommitTask?.cancel()
        passwordCommitTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            commitPassword()
        }
    }

    private func commitPassword() {
        passwordCommitTask?.cancel()
        passwordCommitTask = nil
        let next = passwordDraft
        guard next != proxyPassword else { return }
        proxyPassword = next
        Task { @MainActor in
            do {
                try await settings.setProxyPassword(next)
            } catch {
                onToast(S.openFailed(error: "\(error)"))
            }
        }
    }
}

// MARK: - Play

private struct SettingsPlaySection: View {
    let appState: AppState
    @Bindable private var settings: SettingsModel
    @Environment(\.lexTheme) private var theme

    init(appState: AppState) {
        self.appState = appState
        self._settings = Bindable(wrappedValue: appState.settings)
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // ── 基础播控 ─────────────────────────────────────────
            SettingsSectionTitle(isZh ? "基础播控" : "Playback")
            SettingsCard {
                SettingsSliderRow(
                    title: isZh ? "默认音量" : "Default volume",
                    valueText: "\(Int(settings.volume.rounded()))%",
                    value: $settings.volume,
                    range: 0...100,
                    step: 1
                )
                SettingsRow(title: isZh ? "默认播放模式" : "Default playback mode") {
                    SettingsDropdown(
                        options: PlaybackMode.allCases,
                        value: settings.playbackMode,
                        label: { $0.label }
                    ) { settings.playbackMode = $0 }
                }
                SettingsSwitchRow(
                    title: isZh ? "记住播放速度" : "Remember playback speed",
                    subtitle: isZh
                        ? "下次播放时沿用上次使用的倍速"
                        : "Reuse your last playback speed for the next video",
                    isOn: $settings.rememberSpeed
                )
                SettingsRow(
                    title: isZh ? "默认倍速" : "Default speed",
                    subtitle: isZh ? "跟随「记住播放速度」开关" : "Used when «remember speed» is on"
                ) {
                    SettingsDropdown(
                        options: Self.speedPresets,
                        value: settings.playbackSpeed,
                        label: { String(format: "%.2fx", $0) }
                    ) { settings.playbackSpeed = $0 }
                }
                .opacity(settings.rememberSpeed ? 1 : 0.55)
                SettingsRow(title: isZh ? "播放缓存模式" : "Playback cache mode") {
                    SettingsDropdown(
                        options: PlayerCacheMode.allCases,
                        value: settings.cacheMode,
                        label: { $0.label }
                    ) { settings.cacheMode = $0 }
                }
            }

            // ── 交互与窗口行为 ───────────────────────────────────
            SettingsSectionTitle(isZh ? "交互与窗口行为" : "Interaction & Window")
            SettingsCard {
                SettingsSwitchRow(title: S.progressPreview, subtitle: S.progressPreviewHint, isOn: $settings.seekPreviewEnabled)
                SettingsSwitchRow(title: S.edgeControls, subtitle: S.edgeControlsHint, isOn: $settings.autoHideControls)
                SettingsSwitchRow(title: S.playerFitWindow, subtitle: S.playerFitWindowHint, isOn: $settings.autoFitWindow)
                SettingsSwitchRow(
                    title: isZh ? "开始播放时自动全屏" : "Enter full screen on playback start",
                    subtitle: isZh
                        ? "打开视频开始播放时自动进入全屏模式"
                        : "Automatically switch the player window to full screen when playback begins",
                    isOn: $settings.autoFullscreenOnPlay
                )
                SettingsSwitchRow(
                    title: isZh ? "按住画面拖动播放窗口" : "Drag video to move player window",
                    subtitle: isZh
                        ? "在播放画面空白区域按住拖拽即可移动播放窗口"
                        : "Drag on the video area to reposition the player window",
                    isOn: $settings.dragToMoveWindow
                )
                SettingsSwitchRow(
                    title: isZh ? "播放器默认置顶" : "Player always on top",
                    subtitle: isZh ? "打开播放器窗口时始终悬浮在最前" : "Keep the player window floating above other windows",
                    isOn: $settings.playerAlwaysOnTop
                )
                SettingsSwitchRow(title: S.showNetworkSpeed, subtitle: S.showNetworkSpeedHint, isOn: $settings.showNetworkSpeed)
            }

            // ── 轨道与片段跳过 ───────────────────────────────────
            SettingsSectionTitle(isZh ? "轨道与片段跳过" : "Tracks & Segments")
            SettingsCard {
                SettingsSwitchRow(
                    title: isZh ? "自动选择音轨与字幕轨" : "Auto-select audio & subtitle tracks",
                    subtitle: isZh ? "未手动选择时按语言偏好自动匹配轨道" : "Match tracks by language preference when none is chosen",
                    isOn: $settings.autoSelectTrack
                )
                SettingsRow(title: S.preferredSubtitleLanguage, subtitle: S.preferredSubtitleHint) {
                    SettingsDropdown(
                        options: SubtitleLanguage.allCases,
                        value: SubtitleLanguage.fromWire(settings.preferredSubtitleLanguages),
                        label: { $0.label }
                    ) { settings.preferredSubtitleLanguages = $0.wire }
                }
                SettingsRow(
                    title: isZh ? "字幕搜索语言" : "Subtitle search language",
                    subtitle: isZh ? "搜索在线字幕时优先使用的语言" : "Preferred language when searching online subtitles"
                ) {
                    SettingsDropdown(
                        options: SubtitleLanguage.allCases,
                        value: SubtitleLanguage.fromWire(settings.subtitleSearchLanguages),
                        label: { $0.label }
                    ) { settings.subtitleSearchLanguages = $0.wire }
                }
                SettingsRow(title: S.introSkipMode, subtitle: S.skipIntroHint) {
                    SettingsDropdown(
                        options: SegmentSkipMode.allCases,
                        value: settings.introSkipMode,
                        label: { $0.label }
                    ) { settings.introSkipMode = $0 }
                }
                SettingsRow(title: S.creditsSkipMode) {
                    SettingsDropdown(
                        options: SegmentSkipMode.allCases,
                        value: settings.outroSkipMode,
                        label: { $0.label }
                    ) { settings.outroSkipMode = $0 }
                }
            }
        }
    }

    private static let speedPresets: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]
}

// MARK: - Danmaku

private struct SettingsDanmakuSection: View {
    let appState: AppState
    @Bindable private var settings: SettingsModel
    @Environment(\.lexTheme) private var theme

    init(appState: AppState) {
        self.appState = appState
        self._settings = Bindable(wrappedValue: appState.settings)
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionTitle(S.danmakuSettings)
            SettingsCard {
                SettingsSwitchRow(
                    title: S.enableDanmaku,
                    subtitle: S.danmakuEnableHint,
                    isOn: $settings.danmakuEnabled
                )

                SettingsRow(
                    title: S.danmakuType,
                    subtitle: isZh ? "选择要显示的弹幕类型" : "Choose which danmaku types to show"
                ) {
                    HStack(spacing: 6) {
                        DanmakuChip(label: S.danmakuScroll, isOn: $settings.danmakuShowScroll)
                        DanmakuChip(label: S.danmakuTop, isOn: $settings.danmakuShowTop)
                        DanmakuChip(label: S.danmakuBottom, isOn: $settings.danmakuShowBottom)
                        DanmakuChip(label: S.danmakuFixed, isOn: $settings.danmakuShowFixed)
                        DanmakuChip(label: S.danmakuColored, isOn: $settings.danmakuShowColored)
                    }
                }

                SettingsSliderRow(
                    title: S.danmakuSpeed,
                    valueText: String(format: "%.1fx", settings.danmakuSpeed),
                    value: $settings.danmakuSpeed,
                    range: 0.5...2.0,
                    step: 0.1
                )
                SettingsIntSliderRow(
                    title: S.danmakuArea,
                    value: $settings.danmakuArea,
                    range: 25...100,
                    step: 5,
                    label: { "\($0)%" }
                )
                SettingsIntSliderRow(
                    title: S.danmakuFontSize,
                    value: $settings.danmakuFontSize,
                    range: 12...72,
                    step: 1,
                    label: { "\($0)" }
                )
                SettingsIntSliderRow(
                    title: S.opacity,
                    value: $settings.danmakuOpacity,
                    range: 0...100,
                    step: 5,
                    label: { "\($0)%" }
                )
                SettingsSwitchRow(
                    title: S.danmakuConversion,
                    subtitle: isZh ? "将繁体弹幕转换为简体显示" : "Convert traditional Chinese danmaku to simplified",
                    isOn: $settings.danmakuConversion
                )
            }

            SettingsSectionTitle(isZh ? "弹幕源" : "Danmaku Sources")
            SettingsCard {
                VStack(alignment: .leading, spacing: 6) {
                    Text(isZh ? "弹幕源 API 地址" : "Danmaku API endpoints")
                        .font(LexType.body.weight(.medium))
                        .foregroundStyle(theme.palette.settingsRowTitle)
                    Text(isZh ? "每行一个地址，留空则使用默认 https://api.dandanplay.net" : "One endpoint per line; empty uses https://api.dandanplay.net")
                        .font(LexType.caption)
                        .foregroundStyle(theme.palette.settingsRowHint)
                    SettingsDebouncedTextEditor(
                        value: settings.danmakuApis,
                        placeholder: "https://api.dandanplay.net",
                        onCommit: { settings.danmakuApis = $0 }
                    )
                }
                .padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            }

            SettingsSectionTitle(S.danmakuBlockRulesTitle)
            SettingsCard {
                VStack(alignment: .leading, spacing: 6) {
                    Text(S.danmakuBlockRulesHint)
                        .font(LexType.caption)
                        .foregroundStyle(theme.palette.settingsRowHint)
                    SettingsDebouncedTextEditor(
                        value: settings.danmakuBlockRules,
                        placeholder: isZh ? "每行一条规则，支持正则表达式与字面量" : "One rule per line; supports regex and literal matches",
                        onCommit: { settings.danmakuBlockRules = $0 }
                    )
                }
                .padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            }
        }
    }
}

private struct DanmakuChip: View {
    let label: String
    @Binding var isOn: Bool
    @Environment(\.lexTheme) private var theme

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Text(label)
                .font(.system(size: 12, weight: isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? theme.palette.settingsRowTitle : theme.palette.settingsRowHint)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isOn ? theme.accent.opacity(0.22) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(isOn ? theme.accent.opacity(0.55) : theme.glassBorder, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Extensions / Language learning

private struct SettingsExtensionsSection: View {
    let appState: AppState
    @Bindable private var settings: SettingsModel
    @Environment(\.lexTheme) private var theme

    init(appState: AppState) {
        self.appState = appState
        self._settings = Bindable(wrappedValue: appState.settings)
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    private var learning: Bool { settings.learningMode }
    private var style: SubtitleStyle { settings.subtitleStyle }

    private static let translationLanguages: [String] = ["zh-CN", "zh-TW", "en", "ja", "ko"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionTitle(S.learningSection)
            SettingsCard {
                SettingsSwitchRow(
                    title: S.enable,
                    subtitle: S.learningEnglishOnly,
                    isOn: $settings.learningMode
                )
                SettingsRow(
                    title: S.translationLanguage,
                    enabled: learning
                ) {
                    SettingsDropdown(
                        options: Self.translationLanguages,
                        value: settings.translationTargetLanguage,
                        label: { Self.translationLabel($0) }
                    ) { settings.translationTargetLanguage = $0 }
                }
                .opacity(learning ? 1 : 0.55)
                SettingsSwitchRow(
                    title: S.hoverLookup,
                    subtitle: S.hoverLookupHint,
                    isOn: $settings.wordHoverLookup,
                    enabled: learning
                )
                SettingsSwitchRow(
                    title: S.sentenceNavigation,
                    subtitle: S.sentenceNavigationHint,
                    isOn: $settings.sentenceNavigation,
                    enabled: learning
                )
                SettingsSwitchRow(
                    title: isZh ? "显示译文" : "Show translation",
                    subtitle: isZh
                        ? "关闭后学习模式字幕仅显示原文"
                        : "Turn off to show only the original subtitles in learning mode",
                    isOn: $settings.showSubtitleTranslation,
                    enabled: learning
                )
                SettingsSwitchRow(
                    title: isZh ? "字幕置于画面底部" : "Place subtitles at the bottom",
                    subtitle: isZh
                        ? "学习字幕固定在画面底部而不是默认位置"
                        : "Pin the learning subtitles to the bottom of the picture",
                    isOn: $settings.subtitleBottomPosition,
                    enabled: learning
                )
                SettingsSwitchRow(
                    title: S.subtitleList,
                    subtitle: S.subtitleListHint,
                    isOn: $settings.showSubtitleList,
                    enabled: learning
                )
            }

            SettingsSectionTitleWithAction(S.subtitleStyle) {
                SettingsLinkButton(S.resetDefaults) {
                    settings.subtitleStyle = .fallback
                    settings.playerSubtitleStyle = .fallback
                    settings.playerSubtitleScale = SettingsStore.defaultPlayerSubtitleScale
                }
            }

            SettingsCard {
                SubtitleStylePreviewCanvas(style: style, scale: settings.playerSubtitleScale)
                    .padding(EdgeInsets(top: 12, leading: 16, bottom: 6, trailing: 16))

                SubtitleStyleEditorRow(
                    title: S.subtitleOriginal,
                    color: style.originalColor,
                    colorOptions: SubtitleStyle.colorOptions,
                    size: style.originalSize,
                    weight: style.originalWeight,
                    onColor: { settings.subtitleStyle = style.copyWith(originalColor: $0) },
                    onSize: { settings.subtitleStyle = style.copyWith(originalSize: $0) },
                    onWeight: { settings.subtitleStyle = style.copyWith(originalWeight: $0) }
                )
                SubtitleStyleEditorRow(
                    title: S.subtitleTranslation,
                    color: style.translationColor,
                    colorOptions: SubtitleStyle.colorOptions,
                    size: style.translationSize,
                    weight: style.translationWeight,
                    onColor: { settings.subtitleStyle = style.copyWith(translationColor: $0) },
                    onSize: { settings.subtitleStyle = style.copyWith(translationSize: $0) },
                    onWeight: { settings.subtitleStyle = style.copyWith(translationWeight: $0) }
                )

                // Background colour + opacity
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(S.background)
                            .font(LexType.body.weight(.medium))
                            .foregroundStyle(theme.palette.settingsRowTitle)
                        Text(S.backgroundHint)
                            .font(LexType.caption)
                            .foregroundStyle(theme.palette.settingsRowHint)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 6) {
                        SubtitleColorDots(
                            selected: style.backgroundColor,
                            options: SubtitleStyle.backgroundOptions
                        ) { settings.subtitleStyle = style.copyWith(backgroundColor: $0) }
                        HStack(spacing: 4) {
                            Text(S.opacity)
                                .font(LexType.caption)
                                .foregroundStyle(theme.palette.settingsRowHint)
                            Slider(
                                value: Binding(
                                    get: { min(max(style.backgroundOpacity, 0), 1) },
                                    set: { settings.subtitleStyle = style.copyWith(backgroundOpacity: $0) }
                                ),
                                in: 0...1
                            )
                            .frame(width: 110)
                            .tint(theme.accent)
                            Text("\(Int((style.backgroundOpacity * 100).rounded()))%")
                                .font(LexType.tabularCaption)
                                .foregroundStyle(theme.palette.settingsRowHint)
                                .frame(width: 36, alignment: .trailing)
                        }
                    }
                }
                .padding(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))

                // Player subtitle scale (mpv native subtitle scaling)
                SettingsSliderRow(
                    title: S.playerSubtitleScale,
                    valueText: String(format: "%.2fx", settings.playerSubtitleScale),
                    value: $settings.playerSubtitleScale,
                    range: PlayerSubtitleStyle.minScale...PlayerSubtitleStyle.maxScale,
                    step: PlayerSubtitleStyle.scaleStep
                )
            }
        }
    }

    private static func translationLabel(_ wire: String) -> String {
        switch wire {
        case "zh-CN": return S.languageChinese
        case "zh-TW": return S.subtitleChineseTraditional
        case "en": return S.languageEnglish
        case "ja": return S.subtitleJapanese
        case "ko": return S.subtitleKorean
        default: return wire
        }
    }
}

/// 16:9 dark cinema simulation with live two-line learning subtitle preview.
private struct SubtitleStylePreviewCanvas: View {
    let style: SubtitleStyle
    let scale: Double

    private func fontWeight(_ value: Int) -> Font.Weight {
        switch value {
        case ..<150: return .thin
        case ..<250: return .ultraLight
        case ..<350: return .light
        case ..<450: return .regular
        case ..<550: return .medium
        case ..<650: return .semibold
        case ..<750: return .bold
        case ..<850: return .heavy
        default: return .black
        }
    }

    private var backdropOpacity: Double {
        min(max(style.backgroundOpacity, 0), 1)
    }

    private var originalFontSize: CGFloat {
        max(11, CGFloat(Double(style.originalSize) * 0.62 * scale))
    }

    private var translationFontSize: CGFloat {
        max(11, CGFloat(Double(style.translationSize) * 0.62 * scale))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(
                colors: [Color(argb: 0xFF0D0D10), Color(argb: 0xFF1C1C22), Color(argb: 0xFF0A0A0D)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 3) {
                subtitleLine(
                    S.subtitlePreviewOriginal,
                    color: style.originalColor,
                    size: originalFontSize,
                    weight: fontWeight(style.originalWeight)
                )
                subtitleLine(
                    S.subtitlePreview,
                    color: style.translationColor,
                    size: translationFontSize,
                    weight: fontWeight(style.translationWeight)
                )
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 18)
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.75)
        )
    }

    private func subtitleLine(_ text: String, color: UInt32, size: CGFloat, weight: Font.Weight) -> some View {
        Text(text)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(Color(argb: color))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color(argb: style.backgroundColor).opacity(backdropOpacity))
            )
    }
}

private struct SubtitleColorDots: View {
    let selected: UInt32
    let options: [UInt32]
    let onSelect: (UInt32) -> Void
    @Environment(\.lexTheme) private var theme

    var body: some View {
        HStack(spacing: 5) {
            ForEach(options, id: \.self) { argb in
                Button { onSelect(argb) } label: {
                    Circle()
                        .fill(Color(argb: argb))
                        .frame(width: 15, height: 15)
                        .overlay(
                            Circle().strokeBorder(
                                argb == selected ? theme.accent : Color.white.opacity(0.28),
                                lineWidth: argb == selected ? 2 : 0.75
                            )
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct SubtitleStyleEditorRow: View {
    let title: String
    let color: UInt32
    let colorOptions: [UInt32]
    let size: Int
    let weight: Int
    let onColor: (UInt32) -> Void
    let onSize: (Int) -> Void
    let onWeight: (Int) -> Void

    @Environment(\.lexTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title)
                    .font(LexType.body.weight(.medium))
                    .foregroundStyle(theme.palette.settingsRowTitle)
                Spacer(minLength: 0)
                SubtitleColorDots(selected: color, options: colorOptions, onSelect: onColor)
                Text(S.fontSize)
                    .font(LexType.caption)
                    .foregroundStyle(theme.palette.settingsRowHint)
                StepButton(systemImage: "minus") {
                    if size > SubtitleStyle.minFontSize { onSize(size - 1) }
                }
                Text("\(size)")
                    .font(LexType.tabularCaption)
                    .foregroundStyle(theme.palette.settingsRowTitle)
                    .frame(width: 22, alignment: .center)
                StepButton(systemImage: "plus") {
                    if size < SubtitleStyle.maxFontSize { onSize(size + 1) }
                }
                Text(S.fontWeight)
                    .font(LexType.caption)
                    .foregroundStyle(theme.palette.settingsRowHint)
                SettingsDropdown(
                    options: SubtitleStyle.fontWeightOptions,
                    value: weight,
                    label: { "\($0)" }
                ) { onWeight($0) }
            }
        }
        .padding(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
    }
}

private struct StepButton: View {
    let systemImage: String
    let action: () -> Void
    @Environment(\.lexTheme) private var theme

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(theme.palette.settingsRowTitle)
                .frame(width: 18, height: 18)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(theme.styledSettingsSegment)
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - About

private struct SettingsAboutSection: View {
    let appState: AppState
    @Bindable private var settings: SettingsModel
    @Environment(\.lexTheme) private var theme

    init(appState: AppState) {
        self.appState = appState
        self._settings = Bindable(wrappedValue: appState.settings)
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    @State private var checking = false
    @State private var lastCheckDisplay: String = ""
    @State private var toast: String?
    @State private var updatePhase: UpdatePhase = .idle
    @State private var autoCheckUpdates = true
    @State private var autoDownloadUpdates = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brandCard

            SettingsSectionTitle(S.softwareUpdate)
            SettingsCard {
                SettingsRow(
                    title: "\(isZh ? "版本" : "Version") \(LexinemaCore.version)",
                    subtitle: lastCheckDisplay
                ) {
                    if checking {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        SettingsLinkButton(S.checkUpdates, action: checkUpdates)
                    }
                }
                SettingsSwitchRow(
                    title: S.autoCheckUpdates,
                    isOn: Binding(
                        get: { autoCheckUpdates },
                        set: { value in
                            autoCheckUpdates = value
                            Task { @MainActor in
                                await appState.updates.setAutoCheck(value)
                            }
                        }
                    )
                )
                SettingsSwitchRow(
                    title: S.autoDownloadUpdates,
                    isOn: Binding(
                        get: { autoDownloadUpdates },
                        set: { value in
                            autoDownloadUpdates = value
                            Task { @MainActor in
                                await appState.settingsStore.setUpdatesAutoDownload(value)
                            }
                        }
                    )
                )
                SettingsRow(
                    title: isZh ? "更新状态" : "Update status",
                    subtitle: updateStatusSummary
                ) {
                    EmptyView()
                }
            }

            SettingsSectionTitle(S.support)
            SettingsCard {
                SettingsLinkRow(systemImage: "paperplane", title: S.telegram) { open(S.supportTelegramUrl) }
                SettingsLinkRow(systemImage: "chevron.left.forwardslash.chevron.right", title: S.github) { open(S.supportGithubUrl) }
                SettingsLinkRow(systemImage: "bubble.left.and.bubble.right", title: S.feedback) { open(S.supportIssuesUrl) }
                SettingsLinkRow(systemImage: "globe", title: S.website) { open(S.supportWebsiteUrl) }
            }

            SettingsSectionTitle(S.privacySection)
            SettingsCard {
                SettingsSwitchRow(
                    title: S.sendAnonymousUsage,
                    subtitle: S.privacyExplain,
                    isOn: $settings.telemetryEnabled
                )
            }
        }
        .onAppear {
            refreshLastCheck()
            updatePhase = appState.updates.phase
            autoCheckUpdates = appState.settingsStore.updatesAutoCheck
            autoDownloadUpdates = appState.settingsStore.updatesAutoDownload
        }
        .onReceive(NotificationCenter.default.publisher(for: NSSettingsLastCheckChanged)) { _ in
            refreshLastCheck()
        }
        .onChange(of: updatePhase) { _, _ in
            refreshLastCheck()
        }
        .overlay(alignment: .bottom) {
            if let toast {
                SettingsToast(message: toast) { self.toast = nil }
            }
        }
    }

    private var brandCard: some View {
        HStack(spacing: 14) {
            LexinemaAppIconView(size: 56, cornerRadius: 16, symbolSize: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Lexinema")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(theme.palette.textPrimary)
                Text("\(isZh ? "版本" : "Version") \(LexinemaCore.version) (Build \(UpdateService.displayBuild))")
                    .font(LexType.tabularFootnote)
                    .foregroundStyle(theme.palette.textSecondary)
                if !appState.settingsStore.updatesLastCheckText.isEmpty {
                    Text(appState.settingsStore.updatesLastCheckText)
                        .font(LexType.caption)
                        .foregroundStyle(theme.palette.textTertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(EdgeInsets(top: 6, leading: 4, bottom: 18, trailing: 4))
    }

    private var updateStatusSummary: String {
        switch appState.updates.phase {
        case .idle: return isZh ? "尚未检查" : "Not checked"
        case .checking: return S.checkingUpdates
        case .available: return "\(S.updateAvailable) \(appState.updates.latestVersion ?? "")"
        case .downloading: return S.downloadingUpdates
        case .verifying: return S.verifyingUpdate
        case .readyToInstall: return S.updateDownloadedAwaitingInstall
        case .preparingToRestart: return S.preparingUpdate
        case .installing, .reconstructing: return S.installingUpdate
        case .upToDate, .unsupported: return S.upToDate
        case .error: return S.updateCheckFailed
        }
    }

    private func refreshLastCheck() {
        if let last = appState.settingsStore.updatesLastCheck {
            lastCheckDisplay = "\(S.lastCheck): \(Self.formatDateTime(last))"
        } else {
            lastCheckDisplay = S.neverChecked
        }
    }

    private func checkUpdates() {
        guard !checking else { return }
        checking = true
        Task { @MainActor in
            // Open the standalone update window (it auto-runs the check on
            // appear); the About card then reflects the new last-check time.
            await appState.windowHost.openUpdateWindow()
            checking = false
            refreshLastCheck()
            updatePhase = appState.updates.phase
            NotificationCenter.default.post(name: NSSettingsLastCheckChanged, object: nil)
        }
    }

    private func open(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        if !NSWorkspace.shared.open(url) {
            toast = S.cannotOpenBrowser
        }
    }

    @MainActor
    static let cachedDateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    static func formatDateTime(_ date: Date) -> String {
        cachedDateTimeFormatter.string(from: date)
    }
}

/// Notification posted after `updates.lastCheck` is written so the About card
/// can refresh its "last checked" label without polling.
private let NSSettingsLastCheckChanged = Notification.Name("lexinema.settings.lastCheckChanged")

// MARK: - Shared settings widgets

/// Renders the real bundled application icon (`NSImage(named: .applicationIconName)`
/// → `NSApp.applicationIconImage`), falling back to the gradient placeholder
/// only when no app bundle icon is available (e.g. the SwiftPM test runner).
struct LexinemaAppIconView: View {
    let size: CGFloat
    var cornerRadius: CGFloat? = nil
    var symbolSize: CGFloat = 26

    private static var resolvedAppIcon: NSImage? {
        if let icon = NSImage(named: NSImage.applicationIconName), icon.size.width > 0 {
            return icon
        }
        if let icon = NSApp?.applicationIconImage, icon.size.width > 0 {
            return icon
        }
        return nil
    }

    var body: some View {
        if let icon = Self.resolvedAppIcon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius ?? size * 0.2857, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(argb: 0xFF0A84FF), Color(argb: 0xFFBF5AF2)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: size, height: size)
            Image(systemName: "play.rectangle.fill")
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}

private struct SettingsSectionTitle: View {
    @Environment(\.lexTheme) private var theme
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title)
            .font(.system(size: 12.5, weight: .bold))
            .foregroundStyle(theme.palette.textSecondary)
            .padding(EdgeInsets(top: 18, leading: 4, bottom: 8, trailing: 0))
    }
}

/// Section title with a trailing action button (e.g. "Reset to defaults").
private struct SettingsSectionTitleWithAction<Action: View>: View {
    let title: String
    let action: Action

    init(_ title: String, @ViewBuilder action: () -> Action) {
        self.title = title
        self.action = action()
    }

    var body: some View {
        HStack(alignment: .center) {
            SettingsSectionTitle(title)
            Spacer(minLength: 0)
            action
        }
    }
}

private struct SettingsCard<Content: View>: View {
    @Environment(\.lexTheme) private var theme
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
        VStack(spacing: 0) {
            content
        }
        .background {
            if theme.isClassic {
                shape.fill(theme.palette.settingsCard)
            } else {
                ZStack {
                    shape.fill(theme.styledSettingsCard)
                    if let specular = theme.liquidSpecularGradient {
                        specular
                    }
                }
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(theme.isClassic ? theme.palette.settingsSeparator : theme.glassBorder, lineWidth: theme.isClassic ? 1 : 0.5))
        .shadow(
            color: theme.isClassic ? .clear : (theme.isLight ? .black.opacity(0.06) : .black.opacity(0.28)),
            radius: theme.isLiquidGlass ? 16 : 8,
            x: 0,
            y: 4
        )
    }
}

private struct SettingsRow<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let enabled: Bool
    let trailing: Trailing
    @Environment(\.lexTheme) private var theme

    init(
        title: String,
        subtitle: String? = nil,
        enabled: Bool = true,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.enabled = enabled
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(LexType.body.weight(.medium))
                    .foregroundStyle(enabled ? theme.palette.settingsRowTitle : theme.palette.settingsRowHint)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(LexType.caption)
                        .foregroundStyle(theme.palette.settingsRowHint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
    }
}

private struct SettingsSwitchRow: View {
    let title: String
    let subtitle: String?
    let isOn: Binding<Bool>
    let enabled: Bool
    @Environment(\.lexTheme) private var theme

    init(title: String, subtitle: String? = nil, isOn: Binding<Bool>, enabled: Bool = true) {
        self.title = title
        self.subtitle = subtitle
        self.isOn = isOn
        self.enabled = enabled
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(LexType.body.weight(.medium))
                    .foregroundStyle(enabled ? theme.palette.settingsRowTitle : theme.palette.settingsRowHint)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(LexType.caption)
                        .foregroundStyle(theme.palette.settingsRowHint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            LexinemaSwitch(isOn: isOn, isEnabled: enabled)
                .opacity(enabled ? 1 : 0.5)
        }
        .padding(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
    }
}

/// Segmented control matching the original pill `_Segment`.
private struct SettingsSegment<Option: Hashable>: View {
    let options: [Option]
    let value: Option
    let label: (Option) -> String
    let onSelect: (Option) -> Void
    @Environment(\.lexTheme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let selected = option == value
                Button { onSelect(option) } label: {
                    Text(label(option))
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? theme.palette.settingsRowTitle : theme.palette.settingsRowHint)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: theme.isLiquidGlass ? 18 : (theme.isClassic ? 5 : 9), style: .continuous)
                                .fill(selected ? theme.accent.opacity(theme.isLiquidGlass ? 0.22 : 0.24) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: theme.pillRadius, style: .continuous)
                .fill(theme.styledSettingsSegment)
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.pillRadius, style: .continuous)
                .strokeBorder(theme.isClassic ? theme.palette.settingsSegmentBorder : theme.glassBorder, lineWidth: theme.isClassic ? 1 : 0.6)
        )
    }
}

private struct AccentSwatches: View {
    let selected: AccentColor
    let onSelect: (AccentColor) -> Void
    @Environment(\.lexTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            ForEach(AccentColor.allCases, id: \.self) { swatch in
                Button { onSelect(swatch) } label: {
                    Circle()
                        .fill(Color(argb: swatch.argb))
                        .frame(width: 18, height: 18)
                        .overlay(
                            Circle().strokeBorder(
                                swatch == selected ? Color.white : Color.clear,
                                lineWidth: 2
                            ).padding(2)
                        )
                }
                .buttonStyle(.plain)
                .help(swatch.label)
            }
        }
    }
}

/// Unbordered dropdown matching the original `_Dropdown`.
private struct SettingsDropdown<Option: Hashable>: View {
    let options: [Option]
    let value: Option
    let label: (Option) -> String
    let onSelect: (Option) -> Void
    @Environment(\.lexTheme) private var theme

    var body: some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button {
                    onSelect(option)
                } label: {
                    if option == value {
                        Label(label(option), systemImage: "checkmark")
                    } else {
                        Text(label(option))
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(label(value))
                    .font(.system(size: 12))
                    .foregroundStyle(theme.palette.settingsRowTitle)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(theme.palette.settingsRowHint)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                    .fill(theme.styledSettingsSegment)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                    .strokeBorder(theme.isClassic ? theme.palette.settingsSegmentBorder : theme.glassBorder, lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

private struct SettingsLinkButton: View {
    let title: String
    let action: () -> Void
    @Environment(\.lexTheme) private var theme

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(theme.accent)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                        .fill(theme.accent.opacity(theme.isLiquidGlass ? 0.16 : 0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                        .strokeBorder(theme.isLiquidGlass ? theme.accent.opacity(0.35) : Color.clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

private struct SettingsLinkRow: View {
    let systemImage: String
    let title: String
    let action: () -> Void
    @Environment(\.lexTheme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 14))
                    .foregroundStyle(theme.palette.settingsRowTitle)
                    .frame(width: 18)
                Text(title)
                    .font(LexType.body.weight(.medium))
                    .foregroundStyle(theme.palette.settingsRowTitle)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.palette.settingsRowHint)
            }
            .padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct SettingsTextField: View {
    let placeholder: String
    @Binding var text: String
    @Environment(\.lexTheme) private var theme

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(LexType.body)
            .foregroundStyle(theme.palette.settingsRowTitle)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.palette.background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(theme.glassBorder, lineWidth: 0.75)
            )
    }
}

private struct SettingsSecureField: View {
    let placeholder: String
    @Binding var text: String
    @Environment(\.lexTheme) private var theme

    var body: some View {
        SecureField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(LexType.body)
            .foregroundStyle(theme.palette.settingsRowTitle)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.palette.background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(theme.glassBorder, lineWidth: 0.75)
            )
    }
}

/// Debounced credential / text field row committing only on submit, blur,
/// 400ms idle debounce, or disappear to avoid per-keystroke Keychain IPC or scraper rebuilds.
private struct SettingsDebouncedFieldRow: View {
    let title: String
    let subtitle: String?
    let placeholder: String
    let value: String
    let isSecure: Bool
    let onCommit: (String) -> Void

    @Environment(\.lexTheme) private var theme
    @State private var draft = ""
    @State private var commitTask: Task<Void, Never>?
    @FocusState private var isFocused: Bool

    init(
        title: String,
        subtitle: String? = nil,
        placeholder: String,
        value: String,
        isSecure: Bool,
        onCommit: @escaping (String) -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.placeholder = placeholder
        self.value = value
        self.isSecure = isSecure
        self.onCommit = onCommit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(LexType.body.weight(.medium))
                .foregroundStyle(theme.palette.settingsRowTitle)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(LexType.caption)
                    .foregroundStyle(theme.palette.settingsRowHint)
            }
            if isSecure {
                SettingsSecureField(placeholder: placeholder, text: $draft)
                    .focused($isFocused)
                    .onSubmit { commitNow() }
            } else {
                SettingsTextField(placeholder: placeholder, text: $draft)
                    .focused($isFocused)
                    .onSubmit { commitNow() }
            }
        }
        .padding(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
        .onAppear {
            draft = value
        }
        .onChange(of: value) { _, next in
            if !isFocused && next != draft {
                draft = next
            }
        }
        .onChange(of: draft) { _, _ in
            guard isFocused else { return }
            commitTask?.cancel()
            commitTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { return }
                commitNow()
            }
        }
        .onChange(of: isFocused) { wasFocused, nowFocused in
            if wasFocused && !nowFocused {
                commitNow()
            }
        }
        .onDisappear {
            commitNow()
        }
    }

    private func commitNow() {
        commitTask?.cancel()
        commitTask = nil
        if draft != value {
            onCommit(draft)
        }
    }
}

/// Debounced multi-line editor committing only on blur, 400ms idle debounce, or disappear.
private struct SettingsDebouncedTextEditor: View {
    let value: String
    let placeholder: String
    let onCommit: (String) -> Void

    @Environment(\.lexTheme) private var theme
    @State private var draft = ""
    @State private var commitTask: Task<Void, Never>?
    @FocusState private var isFocused: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            if draft.isEmpty {
                Text(placeholder)
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.palette.textTertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $draft)
                .font(.system(size: 12.5))
                .foregroundStyle(theme.palette.settingsRowTitle)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(Color.clear)
                .focused($isFocused)
        }
        .frame(minHeight: 64, maxHeight: 110)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(theme.palette.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(theme.glassBorder, lineWidth: 0.75)
        )
        .onAppear {
            draft = value
        }
        .onChange(of: value) { _, next in
            if !isFocused && next != draft {
                draft = next
            }
        }
        .onChange(of: draft) { _, _ in
            guard isFocused else { return }
            commitTask?.cancel()
            commitTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { return }
                commitNow()
            }
        }
        .onChange(of: isFocused) { wasFocused, nowFocused in
            if wasFocused && !nowFocused {
                commitNow()
            }
        }
        .onDisappear {
            commitNow()
        }
    }

    private func commitNow() {
        commitTask?.cancel()
        commitTask = nil
        if draft != value {
            onCommit(draft)
        }
    }
}

private struct SettingsSliderRow: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    @Environment(\.lexTheme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(LexType.body.weight(.medium))
                .foregroundStyle(theme.palette.settingsRowTitle)
            Spacer(minLength: 0)
            Slider(value: $value, in: range, step: step)
                .frame(width: 150)
                .tint(theme.accent)
            Text(valueText)
                .font(LexType.tabularCaption)
                .foregroundStyle(theme.palette.settingsRowHint)
                .frame(width: 52, alignment: .trailing)
        }
        .padding(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
    }
}

private struct SettingsIntSliderRow: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    let label: (Int) -> String
    @Environment(\.lexTheme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(LexType.body.weight(.medium))
                .foregroundStyle(theme.palette.settingsRowTitle)
            Spacer(minLength: 0)
            Slider(
                value: Binding(
                    get: { Double(value) },
                    set: { value = min(max(Int($0.rounded()), range.lowerBound), range.upperBound) }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound),
                step: Double(step)
            )
            .frame(width: 150)
            .tint(theme.accent)
            Text(label(value))
                .font(LexType.tabularCaption)
                .foregroundStyle(theme.palette.settingsRowHint)
                .frame(width: 52, alignment: .trailing)
        }
        .padding(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
    }
}

private struct SettingsToast: View {
    let message: String
    let onDismiss: () -> Void
    @Environment(\.lexTheme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            Text(message)
                .font(LexType.footnote)
                .foregroundStyle(theme.palette.textPrimary)
            Spacer(minLength: 0)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(theme.palette.textSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                .fill(theme.accent.opacity(0.18))
                .overlay(
                    RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                        .strokeBorder(theme.accent.opacity(0.35), lineWidth: 0.75)
                )
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }
}

// MARK: - Store conveniences used by bindings

private extension SettingsStore {
    @MainActor
    var updatesLastCheckText: String {
        guard let last = updatesLastCheck else { return "" }
        return "\(S.lastCheck): \(SettingsAboutSection.formatDateTime(last))"
    }
}
