import LexinemaCore
import LexinemaDatabase
import LexinemaScraper
import LexinemaSources
import LexinemaState
import SwiftUI

/// Primary macOS application shell (v3 "cinema glass island"):
///
/// - **Dual-rounded, equal-height canvas**: the liquid-glass layout is a single
///   `10pt`-inset `HStack` of two parallel islands — a full-height translucent
///   sidebar and a same-height rounded content canvas `theme.palette.background`
///   — both with `16pt` continuous corners, so the top edge (`10pt`), bottom
///   edge (`10pt`) and corner radius (`16pt`) are strictly aligned on all four
///   sides. Frosted-glass and classic modes run edge-to-edge (`0pt` inset,
///   `0pt` radius) with a crisp 1px divider.
/// - **Traffic-light Chrome row**: an `44pt` header in the sidebar lines up the
///   expand/collapse toggle with the native window controls; in collapsed
///   (`72pt`) mode the expand button sits centered right below the traffic
///   light clearance.
/// - **Compact primary navigation**: Home / Videos / Favorites.
///   Global `⌘K` and `SidebarSelection.search` still route straight to search —
///   the redundant sidebar row was removed.
/// - **Source groups**: a collapsible header (chevron + title + count chip)
///   with a hover-highlighted `+` manage button, per-source `22×22pt` icon
///   tiles with glowing status dots, and a context menu for per-source
///   sidebar visibility (`server-sidebar-visible-<id>` /
///   `file-source-sidebar-visible-<id>`).
/// - **Bottom utility zone**: a live "back to player" mini card driven by
///   `appState.playbackQueue.currentItem`, plus a hover-highlighted Settings row
///   with its `⌘,` keycap.
/// - **Resize**: the `10pt` gap between the islands is the transparent resize
///   hot zone (`170...340pt`, double-click resets to `220pt`).
public struct AppShellView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    public let appState: AppState

    @State private var selection: SidebarSelection = .home
    @State private var searchTrigger = 0
    @State private var resetToken = 0
    @State private var resetTarget: SidebarSelection?

    /// Fixed island geometry shared by both columns.
    static let islandCornerRadius: CGFloat = 13
    static let collapsedSidebarWidth: CGFloat = 72
    static let outerInset: CGFloat = 8
    static let liquidChromeRowHeight: CGFloat = 38
    static let dockedChromeRowHeight: CGFloat = 52

    public init(appState: AppState) {
        self.appState = appState
    }

    private var theme: LexTheme {
        LexTheme(
            themeMode: appState.settings.themeMode,
            systemColorScheme: systemColorScheme,
            accentColor: appState.settings.accentColor,
            interfaceStyle: appState.settings.interfaceStyle
        )
    }

    /// Outer inset around the two parallel islands (`8pt` in liquid glass, `0` otherwise).
    private var canvasInset: CGFloat {
        theme.isLiquidGlass ? Self.outerInset : 0
    }

    /// Corner radius shared by the sidebar island and the content canvas.
    private var canvasRadius: CGFloat {
        theme.isLiquidGlass ? Self.islandCornerRadius : 0
    }

    /// Floating window backdrop behind the two islands (liquid glass only).
    private var windowBackdrop: Color {
        theme.isLight ? Color(rgb: 0xF7F7F8) : Color(rgb: 0x0C0C0F)
    }

    public var body: some View {
        let activeTheme = theme
        AmbientStyleBackdrop(baseColor: windowBackdrop) {
            HStack(spacing: 0) {
                AppSidebarContainerView(
                    appState: appState,
                    selection: selection,
                    theme: activeTheme,
                    canvasRadius: canvasRadius,
                    onSelect: select
                )
                AppContentHostView(
                    appState: appState,
                    selection: selection,
                    searchTrigger: searchTrigger,
                    resetTarget: resetTarget,
                    resetToken: resetToken,
                    theme: activeTheme,
                    canvasRadius: canvasRadius,
                    onSelect: select,
                    onTriggerQuickSearch: triggerQuickSearch
                )
            }
            .padding(canvasInset)
            .ignoresSafeArea(.container, edges: .top)
        }
        .environment(\.lexTheme, activeTheme)
        .preferredColorScheme(appState.settings.themeMode == .system ? nil : activeTheme.colorScheme)
        .onChange(of: appState.lastUiEvent) { _, event in
            handleUiEvent(event)
        }
        .onAppear {
            handleUiEvent(appState.lastUiEvent)
        }
        .background {
            // Hidden ⌘K shortcut trigger so quick search works from any branch.
            Button("") {
                triggerQuickSearch()
            }
            .keyboardShortcut("k", modifiers: .command)
            .opacity(0)
            .frame(width: 0, height: 0)
        }
    }

    // MARK: - Event handling

    private func handleUiEvent(_ event: AppUiEvent?) {
        guard let event else { return }
        switch event {
        case .quickSearch:
            triggerQuickSearch()
        case .navigateSidebar(let raw):
            if let target = SidebarSelection.from(sidebarIdentifier: raw) {
                select(target)
            }
        case .openSettings, .checkUpdates, .openFiles:
            break
        }
    }

    private func triggerQuickSearch() {
        switch selection {
        case .home:
            resetTarget = .home
            resetToken += 1
            searchTrigger += 1
        case .server:
            searchTrigger += 1
        default:
            select(.search)
            searchTrigger += 1
        }
    }

    private func select(_ target: SidebarSelection) {
        if selection == target {
            resetTarget = target
            resetToken += 1
        } else {
            selection = target
        }
    }

    // MARK: - Sidebar toggle helpers (unit-testable)

    public static func toggledGroupExpanded(current: Bool, hasItems: Bool) -> Bool {
        hasItems ? !current : current
    }

    public static func toggledServerLibraryIds(collapsedIds: Set<String>, sourceId: String) -> Set<String> {
        var next = collapsedIds
        if next.contains(sourceId) {
            next.remove(sourceId)
        } else {
            next.insert(sourceId)
        }
        return next
    }

    public static func resolvedServerRowAction(
        isAlreadySelected: Bool,
        hasLibraries: Bool,
        collapsedIds: Set<String>,
        sourceId: String
    ) -> (shouldSelect: Bool, nextCollapsedIds: Set<String>) {
        guard hasLibraries else {
            return (shouldSelect: true, nextCollapsedIds: collapsedIds)
        }
        if isAlreadySelected {
            return (
                shouldSelect: false,
                nextCollapsedIds: toggledServerLibraryIds(collapsedIds: collapsedIds, sourceId: sourceId)
            )
        }
        var next = collapsedIds
        next.remove(sourceId)
        return (shouldSelect: true, nextCollapsedIds: next)
    }
}

// MARK: - Sidebar observation boundary

/// Isolates sidebar width dragging, online-status probing, and server-view
/// loading so 120Hz resizes or background probes never invalidate the main content canvas.
private struct AppSidebarContainerView: View {
    let appState: AppState
    let selection: SidebarSelection
    let theme: LexTheme
    let canvasRadius: CGFloat
    let onSelect: (SidebarSelection) -> Void

    @State private var collapsedServerLibraryIds: Set<String> = []
    @State private var isResizingSidebar = false
    @State private var dragStartWidth: CGFloat?
    @State private var draggingWidth: CGFloat?

    private var isCollapsed: Bool { appState.settings.sidebarCollapsed }
    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    private var displayedSidebarWidth: CGFloat {
        if isCollapsed {
            return AppShellView.collapsedSidebarWidth
        }
        return draggingWidth ?? CGFloat(appState.settings.sidebarWidth)
    }

    private func chromeRowHeight(theme: LexTheme) -> CGFloat {
        theme.isLiquidGlass ? AppShellView.liquidChromeRowHeight : AppShellView.dockedChromeRowHeight
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebarIsland
            sidebarResizeHandle
        }
        .task(id: "\(appState.settings.sidebarServersExpanded)|\(appState.sources.visibleServerSources.map(\.id).joined(separator: ","))") {
            guard appState.settings.sidebarServersExpanded else { return }
            let servers = appState.sources.visibleServerSources
            guard !servers.isEmpty else { return }
            let appState = self.appState
            await withTaskGroup(of: Void.self) { group in
                for server in servers {
                    group.addTask {
                        await appState.sources.ensureServerViewsLoaded(sourceId: server.id)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var sidebarIsland: some View {
        let content = sidebarContent
            .frame(width: displayedSidebarWidth)
            .frame(maxHeight: .infinity)

        if theme.isLiquidGlass {
            GlassSurface(
                role: .sidebar,
                cornerRadius: canvasRadius,
                color: theme.styledSidebarSurface,
                showShadow: true
            ) {
                content
            }
            .fixedSize(horizontal: true, vertical: false)
        } else if theme.isClassic {
            content
                .background(theme.palette.sidebar)
        } else {
            content
                .background {
                    VisualEffectBackground(material: .sidebar, blendingMode: .behindWindow, isLight: theme.isLight)
                        .environment(\.colorScheme, theme.colorScheme)
                    theme.styledSidebarSurface
                }
        }
    }

    @ViewBuilder
    private var sidebarContent: some View {
        let visibleServers = appState.sources.visibleServerSources
        let visibleFiles = appState.sources.visibleFileSources

        VStack(spacing: 0) {
            sidebarChromeRow

            // Primary nav + source groups scroll
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: isCollapsed ? 5 : 3) {
                    navRow(
                        title: S.home,
                        systemImage: selection == .home ? "house.fill" : "house",
                        isSelected: selection == .home
                    ) { onSelect(.home) }

                    navRow(
                        title: S.videos,
                        systemImage: selection == .videos ? "play.rectangle.fill" : "play.rectangle",
                        isSelected: selection == .videos
                    ) { onSelect(.videos) }

                    navRow(
                        title: S.favorites,
                        systemImage: selection == .favorites ? "heart.fill" : "heart",
                        isSelected: selection == .favorites
                    ) { onSelect(.favorites) }

                    Rectangle()
                        .fill(theme.palette.divider.opacity(0.6))
                        .frame(height: 0.5)
                        .padding(.horizontal, isCollapsed ? 16 : 12)
                        .padding(.vertical, 6)

                    // Servers group
                    sourceGroup(
                        title: S.servers,
                        systemImage: "server.rack",
                        expanded: Binding(
                            get: { appState.settings.sidebarServersExpanded },
                            set: { appState.settings.sidebarServersExpanded = $0 }
                        ),
                        allSources: appState.sources.serverSources,
                        visibleSources: visibleServers,
                        isServer: true,
                        manageTitle: S.manageServers,
                        manageTarget: .serversManage
                    )

                    // Files group
                    sourceGroup(
                        title: S.files,
                        systemImage: selection == .filesManage ? "folder.fill" : "folder",
                        expanded: Binding(
                            get: { appState.settings.sidebarFilesExpanded },
                            set: { appState.settings.sidebarFilesExpanded = $0 }
                        ),
                        allSources: appState.sources.fileSources,
                        visibleSources: visibleFiles,
                        isServer: false,
                        manageTitle: isZh ? "管理文件源" : "Manage File Sources",
                        manageTarget: .filesManage
                    )
                }
                .padding(.horizontal, isCollapsed ? 10 : 10)
                .padding(.vertical, isCollapsed ? 8 : 4)
            }

            bottomUtilityZone
        }
    }

    @ViewBuilder
    private var sidebarChromeRow: some View {
        let rowHeight = chromeRowHeight(theme: theme)
        if isCollapsed {
            VStack(spacing: 0) {
                Spacer().frame(height: rowHeight)
                SidebarIconButton(systemImage: "sidebar.left", help: isZh ? "展开侧边栏" : "Expand Sidebar", size: 30) {
                    withAnimation(LexMotion.base) {
                        appState.settings.sidebarCollapsed = false
                    }
                }
                Spacer().frame(height: 4)
            }
            .frame(maxWidth: .infinity)
        } else {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                SidebarIconButton(systemImage: "sidebar.left", help: isZh ? "收起侧边栏" : "Collapse Sidebar", size: 28) {
                    withAnimation(LexMotion.base) {
                        appState.settings.sidebarCollapsed = true
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: rowHeight)
        }
    }

    @ViewBuilder
    private func navRow(
        title: String,
        systemImage: String,
        isSelected: Bool,
        badge: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        SidebarNavRow(
            title: title,
            systemImage: systemImage,
            isSelected: isSelected,
            collapsed: isCollapsed,
            badge: badge,
            theme: theme,
            action: action
        )
    }

    @ViewBuilder
    private func sourceGroup(
        title: String,
        systemImage: String,
        expanded: Binding<Bool>,
        allSources: [SourceConfig],
        visibleSources: [SourceConfig],
        isServer: Bool,
        manageTitle: String,
        manageTarget: SidebarSelection
    ) -> some View {
        let headerSelected = (selection == manageTarget)

        if isCollapsed {
            VStack(spacing: 4) {
                SidebarNavRow(
                    title: title,
                    systemImage: systemImage,
                    isSelected: headerSelected,
                    collapsed: true,
                    badge: nil,
                    theme: theme,
                    action: { onSelect(manageTarget) }
                )
                .contextMenu {
                    sourceVisibilityMenu(allSources: allSources, isServer: isServer)
                }

                if !visibleSources.isEmpty {
                    VStack(spacing: 3) {
                        ForEach(visibleSources, id: \.id) { source in
                            let target: SidebarSelection = isServer
                                ? .server(sourceId: source.id)
                                : .fileSource(sourceId: source.id)
                            let isSelected = (selection == target)
                            let online = appState.sources.onlineStatus[source.id]
                            let needsReauth = appState.sources.needsReauthIds.contains(source.id)

                            SidebarSourceTile(
                                source: source,
                                isSelected: isSelected,
                                showStatusDot: isServer,
                                statusColor: statusColor(online: online, needsReauth: needsReauth),
                                theme: theme,
                                action: { onSelect(target) }
                            )
                            .contextMenu {
                                sourceItemMenu(source: source, isServer: isServer, manageTitle: manageTitle, manageTarget: manageTarget)
                            }
                        }
                    }
                }
            }
        } else {
            VStack(spacing: 2) {
                SidebarGroupHeader(
                    title: title,
                    systemImage: systemImage,
                    hasItems: !visibleSources.isEmpty,
                    isExpanded: expanded.wrappedValue,
                    isManaging: headerSelected,
                    theme: theme,
                    onToggle: {
                        withAnimation(LexMotion.fast) {
                            expanded.wrappedValue.toggle()
                        }
                    },
                    onManage: {
                        onSelect(manageTarget)
                        let nextExpanded = AppShellView.toggledGroupExpanded(
                            current: expanded.wrappedValue,
                            hasItems: !visibleSources.isEmpty
                        )
                        if nextExpanded != expanded.wrappedValue {
                            withAnimation(LexMotion.fast) {
                                expanded.wrappedValue = nextExpanded
                            }
                        }
                    }
                )
                .contextMenu {
                    sourceVisibilityMenu(allSources: allSources, isServer: isServer)
                }

                if expanded.wrappedValue && !visibleSources.isEmpty {
                    ForEach(visibleSources, id: \.id) { source in
                        let target: SidebarSelection = isServer
                            ? .server(sourceId: source.id)
                            : .fileSource(sourceId: source.id)
                        let isSelected = (selection == target)
                        let online = appState.sources.onlineStatus[source.id]
                        let needsReauth = appState.sources.needsReauthIds.contains(source.id)
                        let views = isServer ? (appState.sources.serverViews[source.id] ?? []) : []
                        let isLibrariesExpanded = !collapsedServerLibraryIds.contains(source.id)

                        SidebarSourceRow(
                            source: source,
                            isSelected: isSelected,
                            showStatusDot: isServer,
                            statusColor: statusColor(online: online, needsReauth: needsReauth),
                            hasLibraries: isServer && !views.isEmpty,
                            isLibrariesExpanded: isLibrariesExpanded,
                            theme: theme,
                            action: {
                                let resolution = AppShellView.resolvedServerRowAction(
                                    isAlreadySelected: isSelected,
                                    hasLibraries: isServer && !views.isEmpty,
                                    collapsedIds: collapsedServerLibraryIds,
                                    sourceId: source.id
                                )
                                if resolution.shouldSelect {
                                    onSelect(target)
                                }
                                if resolution.nextCollapsedIds != collapsedServerLibraryIds {
                                    withAnimation(LexMotion.fast) {
                                        collapsedServerLibraryIds = resolution.nextCollapsedIds
                                    }
                                }
                            },
                            onToggleLibraries: {
                                withAnimation(LexMotion.fast) {
                                    collapsedServerLibraryIds = AppShellView.toggledServerLibraryIds(
                                        collapsedIds: collapsedServerLibraryIds,
                                        sourceId: source.id
                                    )
                                }
                            }
                        )
                        .contextMenu {
                            sourceItemMenu(source: source, isServer: isServer, manageTitle: manageTitle, manageTarget: manageTarget)
                        }

                        if isServer && isLibrariesExpanded && !views.isEmpty {
                            ForEach(views, id: \.id) { view in
                                let libTarget: SidebarSelection = .serverLibrary(sourceId: source.id, viewId: view.id)
                                SidebarLibraryRow(
                                    view: view,
                                    isSelected: selection == libTarget,
                                    theme: theme,
                                    action: { onSelect(libTarget) }
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func sourceItemMenu(
        source: SourceConfig,
        isServer: Bool,
        manageTitle: String,
        manageTarget: SidebarSelection
    ) -> some View {
        let target: SidebarSelection = isServer
            ? .server(sourceId: source.id)
            : .fileSource(sourceId: source.id)

        Button(isZh ? "在侧边栏中隐藏" : "Hide from Sidebar") {
            appState.settings.setSourceVisibleInSidebar(source.id, isServer: isServer, visible: false)
        }
        Button(manageTitle) {
            onSelect(manageTarget)
        }
        if isServer {
            Button(S.refresh) {
                Task { await appState.sources.invalidateCatalog(sourceId: source.id) }
            }
        }
        Divider()
        Button(S.delete, role: .destructive) {
            Task {
                if selection == target {
                    onSelect(.home)
                }
                await appState.sources.deleteSource(id: source.id)
            }
        }
    }

    @ViewBuilder
    private func sourceVisibilityMenu(allSources: [SourceConfig], isServer: Bool) -> some View {
        if allSources.isEmpty {
            Text(isZh ? "暂无来源" : "No sources")
        } else {
            Text(isZh ? "侧边栏显示" : "Show in Sidebar")
            Divider()
            ForEach(allSources, id: \.id) { source in
                let visible = appState.settings.isSourceVisibleInSidebar(source.id, isServer: isServer)
                Button {
                    appState.settings.setSourceVisibleInSidebar(source.id, isServer: isServer, visible: !visible)
                } label: {
                    if visible {
                        Label(source.name, systemImage: "checkmark")
                    } else {
                        Text(source.name)
                    }
                }
            }
        }
    }

    private func statusColor(online: Bool?, needsReauth: Bool) -> Color? {
        if needsReauth { return LexTheme.warning }
        guard let online else { return nil }
        return online ? LexTheme.success.opacity(0.85) : LexTheme.danger.opacity(0.85)
    }

    private var bottomUtilityZone: some View {
        VStack(spacing: 0) {
            Divider()
                .overlay(theme.palette.divider)
                .padding(.horizontal, 12)

            ActivePlaybackMiniCardHost(
                appState: appState,
                collapsed: isCollapsed,
                theme: theme
            )

            SidebarSettingsButton(
                collapsed: isCollapsed,
                theme: theme,
                action: { appState.emitUiEvent(.openSettings) }
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    private var sidebarResizeGesture: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                if dragStartWidth == nil {
                    dragStartWidth = CGFloat(appState.settings.sidebarWidth)
                }
                isResizingSidebar = true
                let base = dragStartWidth ?? CGFloat(appState.settings.sidebarWidth)
                draggingWidth = min(max(base + value.translation.width, 170.0), 340.0)
            }
            .onEnded { _ in
                if let finalWidth = draggingWidth {
                    appState.settings.sidebarWidth = Double(finalWidth)
                }
                isResizingSidebar = false
                dragStartWidth = nil
                draggingWidth = nil
            }
    }

    @ViewBuilder
    private var sidebarResizeHandle: some View {
        if isCollapsed {
            if theme.isLiquidGlass {
                Color.clear.frame(width: AppShellView.outerInset)
            } else {
                theme.palette.divider.frame(width: 1).frame(maxHeight: .infinity)
            }
        } else if theme.isLiquidGlass {
            ZStack {
                Color.clear
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(isResizingSidebar ? theme.accent : Color.clear)
                    .frame(width: 2, height: isResizingSidebar ? 120 : nil)
                    .shadow(
                        color: isResizingSidebar ? theme.accent.opacity(0.5) : .clear,
                        radius: 6
                    )
            }
            .frame(width: AppShellView.outerInset)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(sidebarResizeGesture)
            .onTapGesture(count: 2) {
                withAnimation(LexMotion.base) {
                    draggingWidth = nil
                    appState.settings.sidebarWidth = 220.0
                }
            }
        } else {
            (isResizingSidebar ? theme.accent : theme.palette.divider)
                .frame(width: 1)
                .frame(maxHeight: .infinity)
                .overlay {
                    Color.clear
                        .frame(width: 7)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onHover { hovering in
                            if hovering {
                                NSCursor.resizeLeftRight.push()
                            } else {
                                NSCursor.pop()
                            }
                        }
                        .gesture(sidebarResizeGesture)
                        .onTapGesture(count: 2) {
                            withAnimation(LexMotion.base) {
                                draggingWidth = nil
                                appState.settings.sidebarWidth = 220.0
                            }
                        }
                }
                .zIndex(10)
        }
    }
}

// MARK: - Playback mini card observation boundary

/// Isolates observation of `playbackQueue.currentItem` and `isActivelyPlaying`
/// so track switches and pause/resume never trigger sidebar or content rebuilds.
private struct ActivePlaybackMiniCardHost: View {
    let appState: AppState
    let collapsed: Bool
    let theme: LexTheme

    var body: some View {
        if let current = appState.playbackQueue.currentItem {
            ActivePlaybackMiniCard(
                item: current,
                isPlaying: appState.playbackQueue.isActivelyPlaying,
                collapsed: collapsed,
                theme: theme,
                imageCache: appState.imageCache,
                posterStore: appState.library.posterStore
            ) {
                Task { await appState.windowHost.openPlayer() }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
        }
    }
}

// MARK: - Content canvas observation boundary

/// Hosts per-branch `NavigationStack`s independently from sidebar state probes,
/// resize drags, and playback queue updates.
private struct AppContentHostView: View {
    let appState: AppState
    let selection: SidebarSelection
    let searchTrigger: Int
    let resetTarget: SidebarSelection?
    let resetToken: Int
    let theme: LexTheme
    let canvasRadius: CGFloat
    let onSelect: (SidebarSelection) -> Void
    let onTriggerQuickSearch: () -> Void

    @State private var homePath = NavigationPath()
    @State private var videosPath = NavigationPath()
    @State private var favoritesPath = NavigationPath()
    @State private var searchPath = NavigationPath()
    @State private var serversManagePath = NavigationPath()
    @State private var filesManagePath = NavigationPath()
    @State private var serverPaths: [String: NavigationPath] = [:]
    @State private var libraryPaths: [String: NavigationPath] = [:]
    @State private var fileSourcePaths: [String: NavigationPath] = [:]

    private var isCollapsed: Bool { appState.settings.sidebarCollapsed }

    var body: some View {
        let content = contentArea
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        Group {
            if theme.isLiquidGlass {
                let shape = RoundedRectangle(cornerRadius: canvasRadius, style: .continuous)
                ZStack {
                    if theme.isLight {
                        shape
                            .fill(theme.palette.background)
                            .shadow(color: Color.black.opacity(0.032), radius: 12, x: 0, y: 3)
                    } else {
                        shape
                            .fill(theme.palette.background)
                            .shadow(color: shadowColor(first: true), radius: 24, x: 0, y: 10)
                            .shadow(color: shadowColor(first: false), radius: 16, x: 0, y: 2)
                    }
                    content
                        .clipShape(shape)
                        .overlay(shape.strokeBorder(theme.glassBorder, lineWidth: 0.5))
                }
            } else {
                content
                    .background(theme.palette.background)
            }
        }
        .onChange(of: resetToken) { _, _ in
            if let resetTarget {
                resetPath(for: resetTarget)
            }
        }
    }

    private func resetPath(for target: SidebarSelection) {
        switch target {
        case .home: homePath = NavigationPath()
        case .videos: videosPath = NavigationPath()
        case .favorites: favoritesPath = NavigationPath()
        case .search: searchPath = NavigationPath()
        case .serversManage: serversManagePath = NavigationPath()
        case .filesManage: filesManagePath = NavigationPath()
        case .server(let id): serverPaths[id] = NavigationPath()
        case .serverLibrary(let sourceId, let viewId): libraryPaths["\(sourceId):\(viewId)"] = NavigationPath()
        case .fileSource(let id): fileSourcePaths[id] = NavigationPath()
        }
    }

    private func shadowColor(first: Bool) -> Color {
        if first {
            return .black.opacity(theme.isLight ? 0.06 : 0.30)
        }
        return theme.accent.opacity(theme.isLight ? 0.04 : 0.07)
    }

    @ViewBuilder
    private var contentArea: some View {
        switch selection {
        case .home:
            NavigationStack(path: $homePath) {
                HomeView(
                    appState: appState,
                    collapsed: isCollapsed,
                    searchTrigger: searchTrigger,
                    onOpenServers: { onSelect(.serversManage) },
                    onOpenFiles: { onSelect(.filesManage) },
                    onNavigate: { homePath.append($0) }
                )
                .navigationDestination(for: MainNavigationDestination.self) { dest in
                    destinationView(dest, path: $homePath)
                }
            }

        case .videos:
            NavigationStack(path: $videosPath) {
                VideosView(
                    appState: appState,
                    collapsed: isCollapsed,
                    onNavigate: { videosPath.append($0) }
                )
                .navigationDestination(for: MainNavigationDestination.self) { dest in
                    destinationView(dest, path: $videosPath)
                }
            }

        case .favorites:
            NavigationStack(path: $favoritesPath) {
                FavoritesView(
                    appState: appState,
                    collapsed: isCollapsed,
                    onNavigate: { favoritesPath.append($0) }
                )
                .navigationDestination(for: MainNavigationDestination.self) { dest in
                    destinationView(dest, path: $favoritesPath)
                }
            }

        case .search:
            NavigationStack(path: $searchPath) {
                SearchView(
                    appState: appState,
                    focusTrigger: searchTrigger,
                    onNavigate: { searchPath.append($0) }
                )
                .navigationDestination(for: MainNavigationDestination.self) { dest in
                    destinationView(dest, path: $searchPath)
                }
            }

        case .serversManage:
            NavigationStack(path: $serversManagePath) {
                SourcesView(
                    appState: appState,
                    scope: .servers,
                    collapsed: isCollapsed,
                    onOpenServerSource: { cfg in onSelect(.server(sourceId: cfg.id)) },
                    onOpenFileSource: { cfg in onSelect(.fileSource(sourceId: cfg.id)) }
                )
                .navigationDestination(for: MainNavigationDestination.self) { dest in
                    destinationView(dest, path: $serversManagePath)
                }
            }

        case .filesManage:
            NavigationStack(path: $filesManagePath) {
                SourcesView(
                    appState: appState,
                    scope: .files,
                    collapsed: isCollapsed,
                    onOpenServerSource: { cfg in onSelect(.server(sourceId: cfg.id)) },
                    onOpenFileSource: { cfg in onSelect(.fileSource(sourceId: cfg.id)) }
                )
                .navigationDestination(for: MainNavigationDestination.self) { dest in
                    destinationView(dest, path: $filesManagePath)
                }
            }

        case .server(let sourceId):
            let binding = Binding<NavigationPath>(
                get: { serverPaths[sourceId] ?? NavigationPath() },
                set: { serverPaths[sourceId] = $0 }
            )
            NavigationStack(path: binding) {
                ServerHomeView(
                    appState: appState,
                    sourceId: sourceId,
                    searchTrigger: searchTrigger,
                    onCloseBranch: { onSelect(.home) },
                    onNavigate: { binding.wrappedValue.append($0) }
                )
                .id(sourceId)
                .navigationDestination(for: MainNavigationDestination.self) { dest in
                    destinationView(dest, path: binding)
                }
            }

        case .serverLibrary(let sourceId, let viewId):
            let key = "\(sourceId):\(viewId)"
            let binding = Binding<NavigationPath>(
                get: { libraryPaths[key] ?? NavigationPath() },
                set: { libraryPaths[key] = $0 }
            )
            let resolvedView = appState.sources.serverViews[sourceId]?.first(where: { $0.id == viewId })
            NavigationStack(path: binding) {
                LibraryDetailView(
                    appState: appState,
                    sourceId: sourceId,
                    view: resolvedView,
                    parentId: resolvedView == nil ? viewId : nil,
                    parentTitle: resolvedView?.name,
                    showBackButton: false,
                    onNavigate: { binding.wrappedValue.append($0) }
                )
                .id(key)
                .navigationDestination(for: MainNavigationDestination.self) { dest in
                    destinationView(dest, path: binding)
                }
            }

        case .fileSource(let sourceId):
            let binding = Binding<NavigationPath>(
                get: { fileSourcePaths[sourceId] ?? NavigationPath() },
                set: { fileSourcePaths[sourceId] = $0 }
            )
            NavigationStack(path: binding) {
                BrowseView(
                    appState: appState,
                    initialSourceId: sourceId,
                    onBack: { onSelect(.filesManage) }
                )
                .id(sourceId)
                .navigationDestination(for: MainNavigationDestination.self) { dest in
                    destinationView(dest, path: binding)
                }
            }
        }
    }

    @ViewBuilder
    private func destinationView(
        _ destination: MainNavigationDestination,
        path: Binding<NavigationPath>
    ) -> some View {
        switch destination {
        case .library(let sourceId, let view, let parentId, let parentTitle):
            LibraryDetailView(
                appState: appState,
                sourceId: sourceId,
                view: view,
                parentId: parentId,
                parentTitle: parentTitle,
                onNavigate: { path.wrappedValue.append($0) }
            )
        case .mediaDetail(let sourceId, let item):
            MediaDetailView(
                appState: appState,
                sourceId: sourceId,
                item: item,
                onNavigate: { path.wrappedValue.append($0) }
            )
        case .localMediaDetail(let entryId):
            MediaDetailView(
                appState: appState,
                localEntryId: entryId,
                onNavigate: { path.wrappedValue.append($0) }
            )
        case .person(let sourceId, let person):
            PersonDetailView(
                appState: appState,
                sourceId: sourceId,
                person: person,
                onNavigate: { path.wrappedValue.append($0) }
            )
        case .sectionItems(let title, let items, let sourceId):
            SectionItemsView(
                appState: appState,
                sourceId: sourceId,
                title: title,
                items: items,
                onNavigate: { path.wrappedValue.append($0) }
            )
        case .browse(let sourceId, let initialPath):
            BrowseView(
                appState: appState,
                initialSourceId: sourceId,
                initialPath: initialPath
            )
        }
    }
}

// MARK: - Sidebar hover primitives

/// Hover + emphasis palette shared by sidebar rows and buttons.
private extension LexTheme {
    var sidebarHoverFill: Color {
        isLight ? Color(rgb: 0x0F172A, alpha: 0.05) : Color.white.opacity(0.065)
    }

    var sidebarSelectedFill: Color {
        accent.opacity(isLight ? 0.12 : 0.18)
    }

    var sidebarSelectedStroke: Color {
        isLight ? Color.clear : accent.opacity(0.28)
    }

    var sidebarSelectedForeground: Color {
        guard isLight else { return accent }
        // Light mode: darken the accent toward the ink color so the label
        // stays legible on the `13%` accent tint (macOS 14-safe, no Color.mix).
        let rgb = accentColor.argb & 0x00FF_FFFF
        let r = Double((rgb >> 16) & 0xFF)
        let g = Double((rgb >> 8) & 0xFF)
        let b = Double(rgb & 0xFF)
        let ink = (r: 0x1D, g: 0x1D, b: 0x1F)
        let mix = 0.28
        let darkened = Color(
            .sRGB,
            red: (r * (1 - mix) + Double(ink.r) * mix) / 255.0,
            green: (g * (1 - mix) + Double(ink.g) * mix) / 255.0,
            blue: (b * (1 - mix) + Double(ink.b) * mix) / 255.0,
            opacity: 1.0
        )
        return darkened
    }

    var sidebarTileFill: Color {
        isLight ? Color(rgb: 0x0F172A, alpha: 0.055) : Color.white.opacity(0.07)
    }
}

/// Primary navigation row (expanded row + collapsed 72pt icon/compact label).
private struct SidebarNavRow: View {
    let title: String
    let systemImage: String
    let isSelected: Bool
    let collapsed: Bool
    let badge: String?
    let theme: LexTheme
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Group {
                if collapsed {
                    VStack(spacing: 4) {
                        Image(systemName: systemImage)
                            .font(.system(size: 17, weight: isSelected ? .semibold : .medium))
                        Text(title)
                            .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? theme.sidebarSelectedForeground : theme.palette.sidebarText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(selectionFill)
                            .overlay {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(theme.sidebarSelectedStroke, lineWidth: 0.5)
                                }
                            }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: systemImage)
                            .font(.system(size: 14.5, weight: isSelected ? .semibold : .medium))
                            .frame(width: 20)
                            .foregroundStyle(isSelected ? theme.sidebarSelectedForeground : theme.palette.sidebarText)
                        Text(title)
                            .font(LexType.body.weight(isSelected ? .semibold : .regular))
                            .lineLimit(1)
                            .foregroundStyle(isSelected ? (theme.isLight ? theme.sidebarSelectedForeground : theme.palette.selectedForeground) : theme.palette.sidebarText)
                        Spacer(minLength: 4)
                        if let badge, !badge.isEmpty {
                            Text(badge)
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(theme.palette.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(theme.palette.divider.opacity(0.9)))
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 36)
                    .background {
                        RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                            .fill(selectionFill)
                            .overlay {
                                if isSelected && !theme.isLight {
                                    RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                                        .strokeBorder(theme.sidebarSelectedStroke, lineWidth: 0.5)
                                }
                            }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(LexMotion.fast) { isHovered = hovering }
        }
        .help(collapsed ? title : "")
    }

    private var selectionFill: Color {
        if isSelected { return theme.sidebarSelectedFill }
        if isHovered { return theme.sidebarHoverFill }
        return .clear
    }
}

/// Expanded source row: clean borderless icon + name + subtle status dot,
/// plus an optional disclosure chevron to toggle nested library shortcuts.
private struct SidebarSourceRow: View {
    let source: SourceConfig
    let isSelected: Bool
    let showStatusDot: Bool
    let statusColor: Color?
    let hasLibraries: Bool
    let isLibrariesExpanded: Bool
    let theme: LexTheme
    let action: () -> Void
    let onToggleLibraries: () -> Void

    @State private var isHovered = false
    @State private var isChevronHovered = false

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: action) {
                HStack(spacing: 8) {
                    SourceKindIcon(kind: source.kind, size: 15)
                        .frame(width: 18)
                    Text(source.name)
                        .font(LexType.body.weight(isSelected ? .semibold : .regular))
                        .lineLimit(1)
                        .foregroundStyle(isSelected ? (theme.isLight ? theme.sidebarSelectedForeground : theme.palette.selectedForeground) : theme.palette.sidebarText)
                    Spacer(minLength: 4)
                    if showStatusDot, let statusColor {
                        SidebarStatusDot(color: statusColor)
                    }
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if hasLibraries {
                Button(action: onToggleLibraries) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isChevronHovered ? theme.palette.textSecondary : theme.palette.textTertiary)
                        .rotationEffect(.degrees(isLibrariesExpanded ? 90 : 0))
                        .animation(LexMotion.fast, value: isLibrariesExpanded)
                        .frame(width: 22, height: 22)
                        .background {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isChevronHovered ? theme.sidebarHoverFill : .clear)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    withAnimation(LexMotion.fast) { isChevronHovered = hovering }
                }
                .help(isLibrariesExpanded ? (isZh ? "折叠" : "Collapse") : (isZh ? "展开" : "Expand"))
            }
        }
        .padding(.leading, 26)
        .padding(.trailing, hasLibraries ? 6 : 10)
        .frame(height: 32)
        .background {
            RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                .fill(selectionFill)
                .overlay {
                    if isSelected && !theme.isLight {
                        RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                            .strokeBorder(theme.sidebarSelectedStroke, lineWidth: 0.5)
                    }
                }
        }
        .contentShape(RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
        .onHover { hovering in
            withAnimation(LexMotion.fast) { isHovered = hovering }
        }
    }

    private var selectionFill: Color {
        if isSelected { return theme.sidebarSelectedFill }
        if isHovered { return theme.sidebarHoverFill }
        return .clear
    }
}

/// Nested server library shortcut row under an expanded server in the sidebar.
private struct SidebarLibraryRow: View {
    let view: CatalogView
    let isSelected: Bool
    let theme: LexTheme
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: LibraryDisplayHelpers.symbol(for: view.collectionType))
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .frame(width: 16)
                    .foregroundStyle(isSelected ? theme.sidebarSelectedForeground : theme.palette.textSecondary)
                Text(view.name)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .foregroundStyle(isSelected ? (theme.isLight ? theme.sidebarSelectedForeground : theme.palette.selectedForeground) : theme.palette.sidebarText)
                Spacer(minLength: 4)
            }
            .padding(.leading, 40)
            .padding(.trailing, 10)
            .frame(height: 30)
            .background {
                RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                    .fill(selectionFill)
                    .overlay {
                        if isSelected && !theme.isLight {
                            RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                                .strokeBorder(theme.sidebarSelectedStroke, lineWidth: 0.5)
                        }
                    }
            }
            .contentShape(RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(LexMotion.fast) { isHovered = hovering }
        }
    }

    private var selectionFill: Color {
        if isSelected { return theme.sidebarSelectedFill }
        if isHovered { return theme.sidebarHoverFill }
        return .clear
    }
}

/// Collapsed (72pt) source tile: clean icon pill with an optional subtle status dot.
private struct SidebarSourceTile: View {
    let source: SourceConfig
    let isSelected: Bool
    let showStatusDot: Bool
    let statusColor: Color?
    let theme: LexTheme
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            SourceKindIcon(kind: source.kind, size: 16)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selectionFill)
                        .overlay {
                            if isSelected && !theme.isLight {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(theme.sidebarSelectedStroke, lineWidth: 0.5)
                            }
                        }
                }
                .overlay(alignment: .bottomTrailing) {
                    if showStatusDot, let statusColor {
                        SidebarStatusDot(color: statusColor)
                            .padding(.trailing, 7)
                            .padding(.bottom, 5)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(LexMotion.fast) { isHovered = hovering }
        }
        .help(source.name)
    }

    private var selectionFill: Color {
        if isSelected { return theme.sidebarSelectedFill }
        if isHovered { return theme.sidebarHoverFill }
        return .clear
    }
}

/// Group navigation row visually identical to `SidebarNavRow`, with an optional
/// trailing disclosure chevron when the group has visible child sources.
private struct SidebarGroupHeader: View {
    let title: String
    let systemImage: String
    let hasItems: Bool
    let isExpanded: Bool
    let isManaging: Bool
    let theme: LexTheme
    let onToggle: () -> Void
    let onManage: () -> Void

    @State private var isHovered = false
    @State private var isChevronHovered = false

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onManage) {
                HStack(spacing: 10) {
                    Image(systemName: systemImage)
                        .font(.system(size: 14.5, weight: isManaging ? .semibold : .medium))
                        .frame(width: 20)
                        .foregroundStyle(isManaging ? theme.sidebarSelectedForeground : theme.palette.sidebarText)
                    Text(title)
                        .font(LexType.body.weight(isManaging ? .semibold : .regular))
                        .lineLimit(1)
                        .foregroundStyle(isManaging ? (theme.isLight ? theme.sidebarSelectedForeground : theme.palette.selectedForeground) : theme.palette.sidebarText)
                    Spacer(minLength: 4)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if hasItems {
                Button(action: onToggle) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(isChevronHovered ? theme.palette.textSecondary : theme.palette.textTertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .animation(LexMotion.fast, value: isExpanded)
                        .frame(width: 24, height: 24)
                        .background {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isChevronHovered ? theme.sidebarHoverFill : .clear)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    withAnimation(LexMotion.fast) { isChevronHovered = hovering }
                }
                .help(isExpanded ? (isZh ? "折叠" : "Collapse") : (isZh ? "展开" : "Expand"))
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, hasItems ? 6 : 10)
        .frame(height: 36)
        .background {
            RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                .fill(selectionFill)
                .overlay {
                    if isManaging && !theme.isLight {
                        RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                            .strokeBorder(theme.sidebarSelectedStroke, lineWidth: 0.5)
                    }
                }
        }
        .contentShape(RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
        .onHover { hovering in
            withAnimation(LexMotion.fast) { isHovered = hovering }
        }
    }

    private var selectionFill: Color {
        if isManaging { return theme.sidebarSelectedFill }
        if isHovered { return theme.sidebarHoverFill }
        return .clear
    }
}

/// Hoverable sidebar chrome icon button (expand / collapse).
private struct SidebarIconButton: View {
    let systemImage: String
    let help: String
    let size: CGFloat
    let action: () -> Void

    @Environment(\.lexTheme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(isHovered ? theme.palette.textPrimary : theme.palette.textSecondary)
                .frame(width: size, height: size)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isHovered ? theme.sidebarHoverFill : .clear)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(LexMotion.fast) { isHovered = hovering }
        }
        .help(help)
    }
}

/// Settings row with keycap, or centered icon button when collapsed.
private struct SidebarSettingsButton: View {
    let collapsed: Bool
    let theme: LexTheme
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            if collapsed {
                VStack(spacing: 4) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 16, weight: .medium))
                    Text(S.settings)
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(theme.palette.sidebarText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isHovered ? theme.sidebarHoverFill : .clear)
                }
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                HStack(spacing: 9) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 18)
                    Text(S.settings)
                        .font(LexType.body)
                    Spacer()
                    Text("⌘,")
                        .font(LexType.caption)
                        .foregroundStyle(theme.palette.textTertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(theme.isClassic ? theme.palette.card : theme.sidebarTileFill)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(theme.palette.divider, lineWidth: 0.5)
                                )
                        )
                }
                .foregroundStyle(theme.palette.sidebarText)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background {
                    RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                        .fill(isHovered ? theme.sidebarHoverFill : .clear)
                }
                .contentShape(RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(LexMotion.fast) { isHovered = hovering }
        }
        .help("\(S.settings) (⌘,)")
    }
}

/// Minimal solid status dot (online green / re-auth orange / offline red).
private struct SidebarStatusDot: View {
    let color: Color

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 6, height: 6)
    }
}

/// Live "back to the player" mini card shown while a queue item is active.
/// Collapsed mode renders a `44×44pt` mini cover block.
private struct ActivePlaybackMiniCard: View {
    let item: QueueItem
    let isPlaying: Bool
    let collapsed: Bool
    let theme: LexTheme
    let imageCache: ImageCacheService?
    let posterStore: PosterStore?
    let onTap: () -> Void

    @State private var isHovered = false

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    private var subtitleLine: String {
        if let season = item.seasonNumber, let episode = item.episodeNumber, episode > 0 {
            return isZh ? "第 \(season) 季 · 第 \(episode) 集" : "S\(season) · E\(episode)"
        }
        if let season = item.seasonNumber, season > 0, item.entryKind == "episode" {
            return isZh ? "第 \(season) 季" : "Season \(season)"
        }
        return isZh ? "点击回到播放器" : "Back to Player"
    }

    var body: some View {
        Button(action: onTap) {
            if collapsed {
                cover(size: 44)
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(theme.sidebarSelectedFill)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(theme.sidebarSelectedStroke, lineWidth: 0.5)
                    }
                    .scaleEffect(isHovered ? 1.04 : 1.0)
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                HStack(spacing: 9) {
                    cover(size: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title)
                            .font(LexType.footnote.weight(.semibold))
                            .foregroundStyle(theme.palette.textPrimary)
                            .lineLimit(1)
                        Text(subtitleLine)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(theme.palette.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.palette.textTertiary)
                }
                .padding(.horizontal, 8)
                .frame(height: 46)
                .background {
                    RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                        .fill(isHovered ? theme.sidebarSelectedFill : theme.sidebarTileFill)
                        .overlay {
                            RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                                .strokeBorder(
                                    isHovered ? theme.sidebarSelectedStroke : theme.glassBorder,
                                    lineWidth: 0.5
                                )
                        }
                }
                .contentShape(RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(LexMotion.fast) { isHovered = hovering }
        }
        .help(isZh ? "回到播放器" : "Back to Player")
    }

    private func cover(size: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [theme.accent.opacity(0.85), theme.accent.opacity(0.35)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            if let poster = item.posterUrl, !poster.isEmpty {
                CachedRemoteImage(
                    url: poster,
                    contentMode: .fill,
                    maxPixelSize: 120,
                    imageCache: imageCache,
                    posterStore: posterStore
                )
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.black.opacity(0.32))
                )
            }
            AnimatedWaveformGlyph(color: .white, isPlaying: isPlaying)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
        )
    }
}

/// Lightweight animated equalizer glyph layered over the mini cover.
/// Stops repeating animations immediately when playback is paused/inactive.
private struct AnimatedWaveformGlyph: View {
    let color: Color
    let isPlaying: Bool
    @State private var animating = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { index in
                Capsule()
                    .fill(color)
                    .frame(width: 2.5, height: barHeight(index))
                    .animation(
                        isPlaying
                            ? .easeInOut(duration: 0.55)
                                .repeatForever(autoreverses: true)
                                .delay(Double(index) * 0.16)
                            : .easeOut(duration: 0.15),
                        value: animating
                    )
            }
        }
        .frame(width: 16, height: 14)
        .onAppear { animating = isPlaying }
        .onChange(of: isPlaying) { _, playing in
            animating = playing
        }
    }

    private func barHeight(_ index: Int) -> CGFloat {
        let base: [CGFloat] = [7, 12, 9]
        return animating ? base[(index + 1) % 3] : base[index]
    }
}
