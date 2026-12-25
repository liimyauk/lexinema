import LexinemaCore
import LexinemaDatabase
import LexinemaLearning
import LexinemaScraper
import LexinemaSources
import LexinemaState
import SwiftUI

/// Modern cinema-style aggregated Home screen (also hosts single-server mode when `lockedSourceId` is set).
public struct HomeView: View {
    @Environment(\.lexTheme) private var theme

    public let appState: AppState
    public let collapsed: Bool
    public let lockedSourceId: String?
    public let searchTrigger: Int
    public let onCloseBranch: (() -> Void)?
    public let onOpenServers: (() -> Void)?
    public let onOpenFiles: (() -> Void)?
    public let onNavigate: ((MainNavigationDestination) -> Void)?

    // Top tab state inside Home (0 = Home, 2 = Search)
    @State private var activeTab = 0
    @State private var isLoading = false
    @State private var loadedOnce = false
    @State private var showCustomizeSheet = false
    @State private var refreshingRandom = false
    @State private var switchingSimilar = false
    @State private var loadSeq = 0

    // Aggregated remote server data keyed by sourceId
    @State private var viewsBySource: [String: [CatalogView]] = [:]
    @State private var resumeBySource: [String: [CatalogItem]] = [:]
    @State private var nextUpBySource: [String: [CatalogItem]] = [:]
    @State private var latestBySource: [String: [CatalogItem]] = [:]
    @State private var latestByLib: [String: [String: [CatalogItem]]] = [:]
    @State private var favoritesBySource: [String: [CatalogItem]] = [:]
    @State private var collectionsBySource: [String: [CatalogItem]] = [:]
    @State private var randomBySource: [String: [CatalogItem]] = [:]
    @State private var topRatedBySource: [String: [CatalogItem]] = [:]
    @State private var recentlyPlayedBySource: [String: [CatalogItem]] = [:]
    @State private var failedSources: [String: (name: String, message: String, needsReauth: Bool)] = [:]

    // Because You Watched seeds
    @State private var similarSeeds: [SimilarSeed] = []
    @State private var activeSeed: SimilarSeed?
    @State private var similarItems: [ScopedCatalogItem] = []

    // Hero favorite optimistic overrides
    @State private var heroFavOverrides: [String: Bool] = [:]

    // Cached local recent items (refreshed outside body to avoid SQLite queries during render)
    @State private var cachedLocalRecentItems: [QueueItem] = []

    // Inline quick search state
    @State private var searchQuery = ""
    @State private var searchSeq = 0
    @State private var searchingRemote = false
    @State private var remoteSearchHits: [String: (name: String, items: [CatalogItem])] = [:]
    @State private var searchTask: Task<Void, Never>?
    @FocusState private var searchFieldFocused: Bool

    public init(
        appState: AppState,
        collapsed: Bool = false,
        lockedSourceId: String? = nil,
        searchTrigger: Int = 0,
        onCloseBranch: (() -> Void)? = nil,
        onOpenServers: (() -> Void)? = nil,
        onOpenFiles: (() -> Void)? = nil,
        onNavigate: ((MainNavigationDestination) -> Void)? = nil
    ) {
        self.appState = appState
        self.collapsed = collapsed
        self.lockedSourceId = lockedSourceId
        self.searchTrigger = searchTrigger
        self.onCloseBranch = onCloseBranch
        self.onOpenServers = onOpenServers
        self.onOpenFiles = onOpenFiles
        self.onNavigate = onNavigate
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }
    private var layout: HomeLayoutConfig { appState.settings.homeLayoutConfig }

    private var allServerConfigs: [SourceConfig] {
        ServerItemPlaybackHelper.homeServerConfigs(from: appState.sources.serverSources)
    }

    private var effectiveScope: String {
        if let lockedSourceId { return lockedSourceId }
        let raw = appState.settings.homeScope
        if raw == "all" || raw == "local" { return raw }
        return allServerConfigs.contains(where: { $0.id == raw }) ? raw : "all"
    }

    private var activeServerConfigs: [SourceConfig] {
        let scope = effectiveScope
        if scope == "local" { return [] }
        if scope == "all" { return allServerConfigs }
        return allServerConfigs.filter { $0.id == scope }
    }

    private var showSourceBadge: Bool {
        lockedSourceId == nil && effectiveScope == "all" && activeServerConfigs.count > 1
    }

    private var localLibrarySignature: String {
        let firstWatching = appState.library.localWatching.first
        let pos = Int((firstWatching?.startPosition ?? 0).rounded())
        return "\(appState.library.localMovies.count)|\(appState.library.localSeries.count)|\(appState.library.localWatching.count)|\(firstWatching?.key ?? "")|\(pos)"
    }

    private func refreshLocalRecentItems() {
        let media = appState.library.media
        cachedLocalRecentItems = media.libraryRows(topLevelOnly: true, limit: 30).compactMap { row in
            guard let entry = media.entryById(row.entryId) else { return nil }
            let version = row.versionId.flatMap { media.versionById($0) }
            return ServerItemPlaybackHelper.buildLocalQueueItem(
                entry: entry,
                version: version,
                positionMs: row.positionMs
            )
        }
    }

    // MARK: - Body

    public var body: some View {
        let hasAnySource = !appState.sources.sources.isEmpty
            || !appState.library.localMovies.isEmpty
            || !appState.library.localSeries.isEmpty

        ZStack(alignment: .top) {
            if !hasAnySource && lockedSourceId == nil && activeTab == 0 {
                onboardingEmptyState
            } else if activeTab == 2 {
                inlineSearchView
                    .padding(.top, theme.isLiquidGlass ? 58 : 56)
            } else {
                homeFeedScrollView
            }

            floatingTopBar
        }
        .background(theme.palette.background)
        .toolbar(.hidden, for: .automatic)
        .sheet(isPresented: $showCustomizeSheet) {
            HomeLayoutSheet(appState: appState)
                .environment(\.lexTheme, theme)
        }
        .task(id: "\(effectiveScope)|\(allServerConfigs.map(\.id).joined(separator: ","))") {
            await loadAll(force: false)
        }
        .onChange(of: localLibrarySignature) { _, _ in
            refreshLocalRecentItems()
        }
        .onChange(of: searchTrigger) { _, _ in
            withAnimation(LexMotion.fast) { activeTab = 2 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                searchFieldFocused = true
            }
        }
    }

    // MARK: - Floating 2-part Glass Top Bar

    private var floatingTopBar: some View {
        HStack(spacing: 12) {
            // Left: scope switcher (or locked server badge)
            SwiftUIGlassSurface(
                cornerRadius: theme.pillRadius,
                material: .regular,
                padding: EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6),
                showShadow: true
            ) {
                HStack(spacing: 4) {
                    if let lockedSourceId {
                        if let onCloseBranch {
                            Button(action: onCloseBranch) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(theme.palette.textSecondary)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help(S.back)
                        }
                        if let cfg = allServerConfigs.first(where: { $0.id == lockedSourceId })
                            ?? appState.sources.serverSources.first(where: { $0.id == lockedSourceId }) {
                            HStack(spacing: 6) {
                                SourceKindIcon(kind: cfg.kind, size: 13)
                                Text(cfg.name)
                                    .font(LexType.footnote.weight(.semibold))
                                    .foregroundStyle(theme.palette.textPrimary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 28)
                        }
                    } else {
                        scopeChip(title: S.tabAll, value: "all", icon: nil)
                        ForEach(allServerConfigs.prefix(4), id: \.id) { cfg in
                            scopeChip(title: cfg.name, value: cfg.id, icon: cfg.kind)
                        }
                        if !appState.library.localMovies.isEmpty || !appState.library.localSeries.isEmpty {
                            scopeChip(title: isZh ? "本地" : "Local", value: "local", icon: .local)
                        }
                    }
                }
            }

            Spacer(minLength: 12)

            // Right: fixed-width ⌘K search capsule + status + customize + refresh
            HStack(spacing: 8) {
                searchCapsule(theme: theme)

                SwiftUIGlassSurface(
                    cornerRadius: theme.pillRadius,
                    material: .regular,
                    padding: EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6),
                    showShadow: true
                ) {
                    HStack(spacing: 4) {
                        if !failedSources.isEmpty {
                            Image(systemName: "wifi.exclamationmark")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(LexTheme.warning)
                                .padding(.horizontal, 6)
                                .frame(height: 28)
                                .help(failedSources.values.map { "\($0.name): \($0.message)" }.joined(separator: "\n"))
                        }
                        iconAction(symbol: "slider.horizontal.3", help: isZh ? "自定义首页布局" : "Customize Home") {
                            showCustomizeSheet = true
                        }
                        Button {
                            Task { await loadAll(force: true) }
                        } label: {
                            Group {
                                if isLoading {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(theme.palette.textPrimary)
                                }
                            }
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(S.refresh)
                    }
                }
            }
        }
        .padding(.horizontal, LexSpace.gutter)
        .padding(.top, theme.isLiquidGlass ? 10 : 8)
    }

    /// v3 `⌘K` search capsule: unified glass surface, restrained width, 36pt outer height.
    private func searchCapsule(theme: LexTheme) -> some View {
        let isSearching = activeTab == 2
        return Button {
            withAnimation(LexMotion.fast) { activeTab = 2 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                searchFieldFocused = true
            }
        } label: {
            SwiftUIGlassSurface(
                cornerRadius: theme.pillRadius,
                material: .regular,
                padding: EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 8),
                color: isSearching ? theme.accent.opacity(theme.isLight ? 0.14 : 0.18) : nil,
                borderColor: isSearching ? theme.accent.opacity(0.32) : nil,
                showShadow: true
            ) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isSearching ? theme.accent : theme.palette.textSecondary)
                    Text(isZh ? "搜索影片、剧集…" : "Search movies, shows…")
                        .font(LexType.footnote)
                        .foregroundStyle(isSearching ? theme.palette.textPrimary : theme.palette.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("⌘K")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.palette.textTertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(theme.isClassic ? theme.palette.card : Color.primary.opacity(0.08))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(theme.palette.divider, lineWidth: 0.5)
                                )
                        )
                }
                .frame(minWidth: 160, idealWidth: 204, maxWidth: 204)
                .frame(height: 28)
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .help("\(S.search) (⌘K)")
    }

    private func closeInlineSearch() {
        searchFieldFocused = false
        withAnimation(LexMotion.fast) { activeTab = 0 }
    }

    private func scopeChip(title: String, value: String, icon: SourceKind?) -> some View {
        let selected = (effectiveScope == value) && activeTab == 0
        return Button {
            appState.settings.homeScope = value
            closeInlineSearch()
        } label: {
            HStack(spacing: 5) {
                if let icon {
                    SourceKindIcon(kind: icon, size: 12)
                }
                Text(title)
                    .font(LexType.footnote.weight(selected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(selected ? .white : theme.palette.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background {
                if selected {
                    Capsule().fill(theme.accent)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func iconAction(symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.palette.textPrimary)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Home Feed ScrollView

    private var homeFeedScrollView: some View {
        let heroCandidates = buildHeroCandidates()
        let heroSlides = heroCandidates.map(makeHeroSlide)

        return ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 26) {
                if layout.heroSource != .off && !heroSlides.isEmpty {
                    HeroSpotlightView(
                        slides: heroSlides,
                        height: 360,
                        imageCache: appState.imageCache,
                        posterStore: appState.library.posterStore,
                        onPlay: { slide in
                            if let candidate = heroCandidates.first(where: { $0.id == slide.id }) {
                                handleHeroPlay(candidate)
                            }
                        },
                        onDetails: { slide in
                            if let candidate = heroCandidates.first(where: { $0.id == slide.id }) {
                                handleHeroDetails(candidate)
                            }
                        },
                        onToggleFavorite: { slide in
                            if let candidate = heroCandidates.first(where: { $0.id == slide.id }) {
                                handleHeroFavorite(candidate)
                            }
                        }
                    )
                } else {
                    Spacer().frame(height: 68)
                }

                if !failedSources.isEmpty {
                    failedBanner
                }

                if isLoading && !loadedOnce {
                    LoadingSkeletonRow(count: 6, cardWidth: CGFloat(layout.density.posterWidth))
                }

                ForEach(layout.visibleSections, id: \.self) { section in
                    sectionView(for: section)
                }
            }
            .padding(.bottom, LexSpace.xxl)
        }
        .ignoresSafeArea(edges: .top)
    }

    private var failedBanner: some View {
        VStack(spacing: 6) {
            ForEach(Array(failedSources.keys.sorted()), id: \.self) { sid in
                if let info = failedSources[sid] {
                    HStack(spacing: 10) {
                        Image(systemName: info.needsReauth ? "lock.trianglebadge.exclamationmark" : "wifi.exclamationmark")
                            .foregroundStyle(LexTheme.warning)
                        Text("\(info.name): \(info.message)")
                            .font(LexType.footnote)
                            .foregroundStyle(theme.palette.textPrimary)
                            .lineLimit(1)
                        Spacer()
                        Button(info.needsReauth ? S.relogin : S.retry) {
                            Task { await loadAll(force: true) }
                        }
                        .font(LexType.footnote.weight(.semibold))
                        .foregroundStyle(theme.accent)
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                            .fill(LexTheme.warning.opacity(0.12))
                            .overlay(
                                RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                                    .strokeBorder(LexTheme.warning.opacity(0.35), lineWidth: 0.75)
                            )
                    )
                }
            }
        }
        .padding(.horizontal, LexSpace.gutter)
    }

    // MARK: - Section Views

    @ViewBuilder
    private func sectionView(for section: HomeSectionId) -> some View {
        switch section {
        case .libraries:
            librariesSection
        case .upNext:
            upNextSection
        case .latest:
            latestSection
        case .collections:
            collectionsSection
        case .randomPicks:
            randomPicksSection
        case .becauseYouWatched:
            becauseYouWatchedSection
        case .topRatedUnwatched:
            topRatedSection
        case .favorites:
            favoritesSection
        }
    }

    @ViewBuilder
    private var librariesSection: some View {
        let libs = scopedLibraries()
        if !libs.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeaderRow(title: S.myMedia)
                if layout.libraryStyle == .chips {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(libs) { entry in
                                Button {
                                    onNavigate?(.library(sourceId: entry.sourceId, view: entry.view, parentId: nil, parentTitle: nil))
                                } label: {
                                    SwiftUIGlassSurface(
                                        cornerRadius: theme.pillRadius,
                                        material: .ultraThin,
                                        padding: EdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14),
                                        showShadow: false
                                    ) {
                                        HStack(spacing: 8) {
                                            Image(systemName: LibraryDisplayHelpers.symbol(for: entry.view.collectionType))
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(theme.accent)
                                            Text(entry.view.name)
                                                .font(LexType.body.weight(.semibold))
                                                .foregroundStyle(theme.palette.textPrimary)
                                            if let count = entry.view.childCount, count > 0 {
                                                Text("\(count)")
                                                    .font(LexType.tabularCaption)
                                                    .foregroundStyle(theme.palette.textTertiary)
                                            }
                                            if showSourceBadge {
                                                Text(entry.sourceName)
                                                    .font(LexType.caption)
                                                    .foregroundStyle(theme.palette.textSecondary)
                                            }
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, LexSpace.gutter)
                    }
                } else {
                    HorizontalShelfScroll(items: libs, itemWidth: 236) { entry in
                        HomeLibraryCardView(
                            entry: entry,
                            showSourceBadge: showSourceBadge,
                            isZh: isZh,
                            imageCache: appState.imageCache,
                            posterStore: appState.library.posterStore
                        ) {
                            onNavigate?(.library(sourceId: entry.sourceId, view: entry.view, parentId: nil, parentTitle: nil))
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var upNextSection: some View {
        let remoteResume = scopedItems(from: resumeBySource)
        let remoteNextUp = scopedItems(from: nextUpBySource)
        let localWatching = (effectiveScope == "all" || effectiveScope == "local") ? appState.library.localWatching : []
        let cardWidth = CGFloat(layout.density.landscapeWidth)

        if layout.mergeUpNext {
            let entries = mergeUpNextItems(
                remoteResume: remoteResume,
                remoteNextUp: remoteNextUp,
                localWatching: localWatching,
                showSourceBadge: showSourceBadge,
                isZh: isZh
            )
            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeaderRow(title: isZh ? "待看" : "Up Next")
                    upNextShelf(entries: entries, cardWidth: cardWidth)
                }
            }
        } else {
            let resumeEntries = buildResumeOnly(
                remoteResume: remoteResume,
                localWatching: localWatching,
                showSourceBadge: showSourceBadge,
                isZh: isZh
            )
            let nextEntries = buildNextUpOnly(
                remoteResume: remoteResume,
                remoteNextUp: remoteNextUp,
                showSourceBadge: showSourceBadge,
                isZh: isZh
            )
            if !resumeEntries.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeaderRow(title: S.tabContinue)
                    upNextShelf(entries: resumeEntries, cardWidth: cardWidth)
                }
            }
            if !nextEntries.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeaderRow(title: isZh ? "接下来" : "Next Up")
                    upNextShelf(entries: nextEntries, cardWidth: cardWidth)
                }
            }
        }
    }

    private func upNextShelf(entries: [UpNextEntry], cardWidth: CGFloat) -> some View {
        HorizontalShelfScroll(items: entries, itemWidth: cardWidth) { entry in
            CatalogCardView(
                title: entry.title,
                subtitle: entry.remainingText ?? entry.subtitle,
                imageURL: entry.imageUrl,
                fallbackImageURL: entry.fallbackImageUrl,
                headers: entry.remote?.item.headers ?? [:],
                style: .landscape,
                progress: entry.progress,
                isFavorite: entry.remote?.item.favorite ?? false,
                isPlayed: entry.remote?.item.played ?? false,
                sourceBadge: entry.sourceBadge,
                cornerBadge: entry.badge,
                imageCache: appState.imageCache,
                posterStore: appState.library.posterStore,
                onPlay: {
                    Task {
                        if let remote = entry.remote {
                            await ServerItemPlaybackHelper.playCatalogItem(
                                appState: appState,
                                sourceId: remote.sourceId,
                                item: remote.item,
                                resume: true
                            )
                        } else if let local = entry.local {
                            await ServerItemPlaybackHelper.playQueueItem(appState: appState, item: local)
                        }
                    }
                },
                onDetails: {
                    if let remote = entry.remote {
                        onNavigate?(.mediaDetail(sourceId: remote.sourceId, item: remote.item))
                    } else if let local = entry.local {
                        openLocalQueueItemDetail(local)
                    }
                },
                onToggleFavorite: entry.remote.map { remote in
                    {
                        Task {
                            if await ServerItemPlaybackHelper.toggleFavorite(
                                appState: appState,
                                sourceId: remote.sourceId,
                                item: remote.item
                            ) != nil {
                                await loadAll(force: true)
                            }
                        }
                    }
                },
                onTogglePlayed: entry.remote.map { remote in
                    {
                        Task {
                            if await ServerItemPlaybackHelper.togglePlayed(
                                appState: appState,
                                sourceId: remote.sourceId,
                                item: remote.item
                            ) != nil {
                                await loadAll(force: true)
                            }
                        }
                    }
                }
            )
        }
    }

    @ViewBuilder
    private var latestSection: some View {
        let posterWidth = CGFloat(layout.density.posterWidth)
        if layout.groupLatestByLibrary && !latestByLib.isEmpty {
            ForEach(scopedLibraries()) { entry in
                if let items = latestByLib[entry.sourceId]?[entry.view.id], !items.isEmpty {
                    let scoped = items.map {
                        ScopedCatalogItem(
                            sourceId: entry.sourceId,
                            sourceName: entry.sourceName,
                            sourceKind: entry.sourceKind,
                            item: $0
                        )
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeaderRow(
                            title: showSourceBadge ? "\(entry.view.name) · \(entry.sourceName)" : entry.view.name,
                            subtitle: S.tabRecent,
                            onViewAll: {
                                onNavigate?(.library(sourceId: entry.sourceId, view: entry.view, parentId: nil, parentTitle: nil))
                            }
                        )
                        posterShelf(items: scoped, width: posterWidth)
                    }
                }
            }
        } else {
            let flat = scopedItems(from: latestBySource)
            if !flat.isEmpty {
                let firstSourceId = flat.first?.sourceId ?? ""
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeaderRow(
                        title: S.tabRecent,
                        onViewAll: {
                            onNavigate?(.sectionItems(
                                title: S.tabRecent,
                                items: flat.map(\.item),
                                sourceId: firstSourceId
                            ))
                        }
                    )
                    posterShelf(items: flat, width: posterWidth)
                }
            }
        }

        if (effectiveScope == "all" || effectiveScope == "local") && !cachedLocalRecentItems.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeaderRow(title: isZh ? "本地最近添加" : "Local Recently Added")
                HorizontalShelfScroll(items: cachedLocalRecentItems.prefix(20).map { LocalShelfItem(item: $0) }, itemWidth: posterWidth) { wrap in
                    CatalogCardView(
                        title: wrap.item.title,
                        subtitle: wrap.item.year.map(String.init),
                        imageURL: wrap.item.posterUrl,
                        style: .poster,
                        sourceBadge: showSourceBadge ? (isZh ? "本地" : "Local") : nil,
                        localPathForReveal: wrap.item.target.localPath,
                        imageCache: appState.imageCache,
                        posterStore: appState.library.posterStore,
                        onPlay: {
                            Task { await ServerItemPlaybackHelper.playQueueItem(appState: appState, item: wrap.item) }
                        },
                        onDetails: { openLocalQueueItemDetail(wrap.item) },
                        onRevealInFinder: { appState.library.revealInFinder(path: $0) }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var collectionsSection: some View {
        let collections = scopedItems(from: collectionsBySource)
        if !collections.isEmpty {
            let posterWidth = CGFloat(layout.density.posterWidth)
            VStack(alignment: .leading, spacing: 10) {
                SectionHeaderRow(
                    title: isZh ? "合集与片单" : "Collections",
                    onViewAll: {
                        onNavigate?(.sectionItems(
                            title: isZh ? "合集与片单" : "Collections",
                            items: collections.map(\.item),
                            sourceId: collections.first?.sourceId ?? ""
                        ))
                    }
                )
                posterShelf(items: collections, width: posterWidth)
            }
        }
    }

    @ViewBuilder
    private var randomPicksSection: some View {
        let picks = scopedItems(from: randomBySource)
        if !picks.isEmpty {
            let posterWidth = CGFloat(layout.density.posterWidth)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(isZh ? "今天看什么" : "Discover")
                        .font(LexType.headline)
                        .foregroundStyle(theme.palette.textPrimary)
                    Spacer()
                    Button {
                        Task { await shuffleRandom() }
                    } label: {
                        HStack(spacing: 4) {
                            if refreshingRandom {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "shuffle")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            Text(isZh ? "换一批" : "Shuffle")
                                .font(LexType.footnote.weight(.medium))
                        }
                        .foregroundStyle(theme.accent)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, LexSpace.gutter)

                posterShelf(items: picks, width: posterWidth)
            }
        }
    }

    @ViewBuilder
    private var becauseYouWatchedSection: some View {
        if !similarSeeds.isEmpty && !similarItems.isEmpty {
            let posterWidth = CGFloat(layout.density.posterWidth)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text(isZh ? "因为你看过" : "Because You Watched")
                        .font(LexType.headline)
                        .foregroundStyle(theme.palette.textPrimary)
                    if switchingSimilar {
                        ProgressView().controlSize(.mini)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(similarSeeds.prefix(6)) { seed in
                                let selected = (activeSeed?.uniqueKey == seed.uniqueKey)
                                Button {
                                    Task { await selectSimilarSeed(seed) }
                                } label: {
                                    Text(seed.title)
                                        .font(LexType.caption.weight(selected ? .semibold : .medium))
                                        .foregroundStyle(selected ? .white : theme.palette.textSecondary)
                                        .lineLimit(1)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(
                                            Capsule().fill(selected ? theme.accent : theme.palette.card)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, LexSpace.gutter)

                posterShelf(items: similarItems, width: posterWidth)
            }
        }
    }

    @ViewBuilder
    private var topRatedSection: some View {
        let top = sortTopRatedItems(scopedItems(from: topRatedBySource))
        if !top.isEmpty {
            let posterWidth = CGFloat(layout.density.posterWidth)
            VStack(alignment: .leading, spacing: 10) {
                SectionHeaderRow(
                    title: isZh ? "高分未看" : "Top Rated Unwatched",
                    onViewAll: {
                        onNavigate?(.sectionItems(
                            title: isZh ? "高分未看" : "Top Rated Unwatched",
                            items: top.map(\.item),
                            sourceId: top.first?.sourceId ?? ""
                        ))
                    }
                )
                posterShelf(items: top, width: posterWidth)
            }
        }
    }

    @ViewBuilder
    private var favoritesSection: some View {
        let remoteFavs = scopedItems(from: favoritesBySource)
        if !remoteFavs.isEmpty {
            let posterWidth = CGFloat(layout.density.posterWidth)
            VStack(alignment: .leading, spacing: 10) {
                SectionHeaderRow(
                    title: S.favorites,
                    onViewAll: {
                        onNavigate?(.sectionItems(
                            title: S.favorites,
                            items: remoteFavs.map(\.item),
                            sourceId: remoteFavs.first?.sourceId ?? ""
                        ))
                    }
                )
                posterShelf(items: remoteFavs, width: posterWidth)
            }
        }
    }

    private func posterShelf(items: [ScopedCatalogItem], width: CGFloat) -> some View {
        HorizontalShelfScroll(items: items, itemWidth: width) { scoped in
            CatalogCardView(
                item: scoped.item,
                style: .poster,
                sourceBadge: showSourceBadge ? scoped.sourceName : nil,
                imageCache: appState.imageCache,
                posterStore: appState.library.posterStore,
                onPlay: {
                    Task {
                        await ServerItemPlaybackHelper.playCatalogItem(
                            appState: appState,
                            sourceId: scoped.sourceId,
                            item: scoped.item
                        )
                    }
                },
                onDetails: {
                    if scoped.item.isFolder || scoped.item.type == "Movie" {
                        onNavigate?(.mediaDetail(sourceId: scoped.sourceId, item: scoped.item))
                    } else {
                        Task {
                            await ServerItemPlaybackHelper.playCatalogItem(
                                appState: appState,
                                sourceId: scoped.sourceId,
                                item: scoped.item
                            )
                        }
                    }
                },
                onToggleFavorite: {
                    Task {
                        if await ServerItemPlaybackHelper.toggleFavorite(
                            appState: appState,
                            sourceId: scoped.sourceId,
                            item: scoped.item
                        ) != nil {
                            await loadAll(force: true)
                        }
                    }
                },
                onTogglePlayed: {
                    Task {
                        if await ServerItemPlaybackHelper.togglePlayed(
                            appState: appState,
                            sourceId: scoped.sourceId,
                            item: scoped.item
                        ) != nil {
                            await loadAll(force: true)
                        }
                    }
                }
            )
        }
    }

    // MARK: - Inline Search Tab

    private var inlineSearchView: some View {
        let localHits = localSearchMatches()
        let columns = [GridItem(.adaptive(minimum: 144, maximum: 176), spacing: 14, alignment: .top)]

        return VStack(spacing: 12) {
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(theme.palette.textSecondary)
                    TextField(
                        lockedSourceId != nil ? S.searchInServer : S.searchInAllSources,
                        text: $searchQuery
                    )
                    .textFieldStyle(.plain)
                    .font(LexType.body)
                    .focused($searchFieldFocused)
                    .onSubmit { triggerInlineSearch(searchQuery) }
                    .onChange(of: searchQuery) { _, next in
                        scheduleInlineSearch(next)
                    }
                    if searchingRemote {
                        ProgressView().controlSize(.small)
                    }
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                            remoteSearchHits.removeAll()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(theme.palette.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 40)
                .background(
                    RoundedRectangle(cornerRadius: theme.pillRadius, style: .continuous)
                        .fill(theme.styledSettingsCard)
                        .overlay(
                            RoundedRectangle(cornerRadius: theme.pillRadius, style: .continuous)
                                .strokeBorder(theme.glassBorder, lineWidth: 0.75)
                        )
                )

                Button(action: closeInlineSearch) {
                    HStack(spacing: 4) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                        Text(isZh ? "返回" : "Done")
                            .font(LexType.footnote.weight(.semibold))
                    }
                    .foregroundStyle(theme.palette.textPrimary)
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: theme.pillRadius, style: .continuous)
                            .fill(theme.styledSettingsCard)
                            .overlay(
                                RoundedRectangle(cornerRadius: theme.pillRadius, style: .continuous)
                                    .strokeBorder(theme.glassBorder, lineWidth: 0.75)
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: theme.pillRadius, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("\(S.close) (Esc)")
            }
            .padding(.horizontal, LexSpace.gutter)

            if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                EmptyStateView(systemImage: "magnifyingglass", title: S.searchInAllSources)
            } else if localHits.isEmpty && remoteSearchHits.isEmpty && !searchingRemote {
                EmptyStateView(
                    systemImage: "magnifyingglass",
                    title: isZh ? "未找到匹配内容" : "No matching items found"
                )
            } else {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        if !localHits.isEmpty {
                            Text(isZh ? "本地资料库 (\(localHits.count))" : "Local Library (\(localHits.count))")
                                .font(LexType.headline)
                                .foregroundStyle(theme.palette.textPrimary)
                                .padding(.horizontal, LexSpace.gutter)
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                                ForEach(localHits, id: \.key) { item in
                                    CatalogCardView(
                                        title: item.title,
                                        subtitle: item.year.map(String.init),
                                        imageURL: item.posterUrl,
                                        imageCache: appState.imageCache,
                                        posterStore: appState.library.posterStore,
                                        onPlay: {
                                            Task { await ServerItemPlaybackHelper.playQueueItem(appState: appState, item: item) }
                                        },
                                        onDetails: { openLocalQueueItemDetail(item) }
                                    )
                                }
                            }
                            .padding(.horizontal, LexSpace.gutter)
                        }
                        ForEach(Array(remoteSearchHits.keys.sorted()), id: \.self) { sid in
                            if let bucket = remoteSearchHits[sid] {
                                Text("\(bucket.name) (\(bucket.items.count))")
                                    .font(LexType.headline)
                                    .foregroundStyle(theme.palette.textPrimary)
                                    .padding(.horizontal, LexSpace.gutter)
                                LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                                    ForEach(bucket.items) { item in
                                        CatalogCardView(
                                            item: item,
                                            imageCache: appState.imageCache,
                                            posterStore: appState.library.posterStore,
                                            onPlay: {
                                                Task {
                                                    await ServerItemPlaybackHelper.playCatalogItem(
                                                        appState: appState,
                                                        sourceId: sid,
                                                        item: item
                                                    )
                                                }
                                            },
                                            onDetails: {
                                                onNavigate?(.mediaDetail(sourceId: sid, item: item))
                                            }
                                        )
                                    }
                                }
                                .padding(.horizontal, LexSpace.gutter)
                            }
                        }
                    }
                    .padding(.bottom, LexSpace.xxl)
                }
            }
        }
        .onExitCommand { closeInlineSearch() }
        .onKeyPress(.escape) {
            closeInlineSearch()
            return .handled
        }
    }

    // MARK: - Onboarding Empty State

    private var onboardingEmptyState: some View {
        VStack(spacing: LexSpace.lg) {
            Spacer()
            Image(systemName: "play.rectangle.on.rectangle.fill")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(theme.accent)
            Text(isZh ? "欢迎使用 Lexinema" : "Welcome to Lexinema")
                .font(LexType.display)
                .foregroundStyle(theme.palette.textPrimary)
            Text(isZh ? "添加 Emby / Jellyfin / Plex 媒体服务器，或连接本地与网络文件源以开始观影。" : "Add an Emby, Jellyfin, or Plex media server, or connect local and network file sources to begin.")
                .font(LexType.body)
                .foregroundStyle(theme.palette.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            HStack(spacing: LexSpace.md) {
                if let onOpenServers {
                    Button(action: onOpenServers) {
                        Label(isZh ? "添加媒体服务器" : "Add Media Server", systemImage: "server.rack")
                            .font(LexType.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.accent))
                    }
                    .buttonStyle(.plain)
                }
                if let onOpenFiles {
                    Button(action: onOpenFiles) {
                        Label(isZh ? "添加文件源" : "Add File Source", systemImage: "folder.badge.plus")
                            .font(LexType.body.weight(.semibold))
                            .foregroundStyle(theme.palette.textPrimary)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: theme.controlRadius)
                                    .fill(theme.palette.card)
                                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(theme.palette.divider, lineWidth: 1))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, LexSpace.gutter)
    }

    // MARK: - Data loading

    private func loadAll(force: Bool) async {
        loadSeq += 1
        let seq = loadSeq
        refreshLocalRecentItems()
        let servers = activeServerConfigs
        if servers.isEmpty {
            failedSources.removeAll()
            loadedOnce = true
            isLoading = false
            return
        }

        isLoading = true
        if force {
            for cfg in servers {
                await appState.sources.invalidateCatalog(sourceId: cfg.id)
            }
        }

        var nextFailures: [String: (name: String, message: String, needsReauth: Bool)] = [:]

        for cfg in servers {
            guard seq == loadSeq else { return }
            if cfg.kind == .plex {
                do {
                    guard let plex = await ServerItemPlaybackHelper.plexSource(appState: appState, sourceId: cfg.id) else {
                        continue
                    }
                    let views = try await plex.catalogViews()
                    let resume = (try? await plex.catalogResume(limit: 20)) ?? []
                    let nextUp = (try? await plex.nextUpItems(limit: 20)) ?? []
                    let latest = (try? await plex.catalogLatest(limit: 20)) ?? []

                    guard seq == loadSeq else { return }
                    appState.sources.setOnlineState(cfg.id, online: true)
                    appState.sources.updateServerViews(sourceId: cfg.id, views: views)
                    viewsBySource[cfg.id] = views
                    resumeBySource[cfg.id] = resume
                    nextUpBySource[cfg.id] = nextUp
                    latestBySource[cfg.id] = latest
                    favoritesBySource[cfg.id] = []
                    collectionsBySource[cfg.id] = []
                    randomBySource[cfg.id] = []
                    topRatedBySource[cfg.id] = []
                    recentlyPlayedBySource[cfg.id] = []

                    var perLib: [String: [CatalogItem]] = [:]
                    for view in views.prefix(8) {
                        if let items = try? await plex.catalogLatestForView(viewId: view.id, limit: 16),
                           !items.isEmpty {
                            perLib[view.id] = items
                        }
                    }
                    latestByLib[cfg.id] = perLib
                } catch {
                    let message = "\(error)"
                    appState.sources.setOnlineState(cfg.id, online: false, error: message)
                    nextFailures[cfg.id] = (cfg.name, S.cannotConnectSourceHint, false)
                }
                continue
            }
            do {
                guard let src = try await ServerItemPlaybackHelper.ensureServerLoggedIn(appState: appState, sourceId: cfg.id) else {
                    continue
                }
                let catalog = appState.catalogService
                async let viewsTask = catalog.views(for: src, force: force)
                async let resumeTask = catalog.resume(for: src, limit: 20, force: force)
                async let nextUpTask = catalog.nextUp(for: src, limit: 20, force: force)
                async let latestTask = catalog.latest(for: src, limit: 20, force: force)
                async let favsTask = catalog.favorites(for: src, force: force)
                async let collectionsTask = catalog.collections(for: src, limit: 20, force: force)
                async let randomTask = catalog.randomPicks(for: src, limit: 16, force: force)
                async let topTask = catalog.topRatedUnwatched(for: src, limit: 16, force: force)
                async let playedTask = catalog.recentlyPlayed(for: src, limit: 8, force: force)

                let views = (try? await viewsTask) ?? []
                let resume = (try? await resumeTask) ?? []
                let nextUp = (try? await nextUpTask) ?? []
                let latest = (try? await latestTask) ?? []
                let favs = (try? await favsTask) ?? []
                let collections = (try? await collectionsTask) ?? []
                let random = (try? await randomTask) ?? []
                let top = (try? await topTask) ?? []
                let played = (try? await playedTask) ?? []

                guard seq == loadSeq else { return }
                appState.sources.updateServerViews(sourceId: cfg.id, views: views)
                viewsBySource[cfg.id] = views
                resumeBySource[cfg.id] = resume
                nextUpBySource[cfg.id] = nextUp
                latestBySource[cfg.id] = latest
                favoritesBySource[cfg.id] = favs
                collectionsBySource[cfg.id] = collections
                randomBySource[cfg.id] = random
                topRatedBySource[cfg.id] = top
                recentlyPlayedBySource[cfg.id] = played

                var perLib: [String: [CatalogItem]] = [:]
                for view in views.prefix(8) {
                    if let items = try? await catalog.latestForView(for: src, viewId: view.id, limit: 16, force: force),
                       !items.isEmpty {
                        perLib[view.id] = items
                    }
                }
                latestByLib[cfg.id] = perLib
            } catch let authErr as JellyfinAuthException {
                nextFailures[cfg.id] = (cfg.name, authErr.message, true)
            } catch {
                nextFailures[cfg.id] = (cfg.name, S.cannotConnectSourceHint, false)
            }
        }

        guard seq == loadSeq else { return }
        failedSources = nextFailures
        loadedOnce = true
        isLoading = false

        await refreshSimilarSeeds()
    }

    private func shuffleRandom() async {
        guard !refreshingRandom else { return }
        refreshingRandom = true
        defer { refreshingRandom = false }
        for cfg in activeServerConfigs {
            if let src = await ServerItemPlaybackHelper.jellyfinSource(appState: appState, sourceId: cfg.id),
               let picks = try? await appState.catalogService.randomPicks(for: src, limit: 16, force: true) {
                randomBySource[cfg.id] = picks
            }
        }
    }

    private func refreshSimilarSeeds() async {
        let seeds = collectSimilarSeeds(
            recentlyPlayed: scopedItems(from: recentlyPlayedBySource),
            resume: scopedItems(from: resumeBySource),
            favorites: scopedItems(from: favoritesBySource),
            maxSeeds: 8
        )
        similarSeeds = seeds
        guard let first = seeds.first else {
            activeSeed = nil
            similarItems = []
            return
        }
        await selectSimilarSeed(first)
    }

    private func selectSimilarSeed(_ seed: SimilarSeed) async {
        activeSeed = seed
        switchingSimilar = true
        defer { switchingSimilar = false }
        let items: [CatalogItem]?
        if seed.sourceKind == .plex,
           let plex = await ServerItemPlaybackHelper.plexSource(appState: appState, sourceId: seed.sourceId) {
            items = try? await plex.similarItems(itemId: seed.itemId)
        } else if let src = await ServerItemPlaybackHelper.jellyfinSource(appState: appState, sourceId: seed.sourceId) {
            items = try? await appState.catalogService.similar(for: src, itemId: seed.itemId)
        } else {
            items = nil
        }
        guard let items else {
            similarItems = []
            return
        }
        similarItems = items.map {
            ScopedCatalogItem(
                sourceId: seed.sourceId,
                sourceName: seed.sourceName,
                sourceKind: seed.sourceKind,
                item: $0
            )
        }
    }

    private func scheduleInlineSearch(_ raw: String) {
        searchTask?.cancel()
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            remoteSearchHits.removeAll()
            searchingRemote = false
            return
        }
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled else { return }
            await runRemoteSearch(q)
        }
    }

    private func triggerInlineSearch(_ raw: String) {
        searchTask?.cancel()
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        Task {
            await appState.settings.addSearchHistory(q)
            await runRemoteSearch(q)
        }
    }

    private func runRemoteSearch(_ query: String) async {
        searchSeq += 1
        let seq = searchSeq
        let servers = activeServerConfigs
        guard !servers.isEmpty else {
            searchingRemote = false
            return
        }
        searchingRemote = true
        var results: [String: (name: String, items: [CatalogItem])] = [:]
        for cfg in servers {
            if cfg.kind == .plex {
                if let plex = await ServerItemPlaybackHelper.plexSource(appState: appState, sourceId: cfg.id),
                   let hits = try? await plex.catalogSearch(term: query),
                   !hits.isEmpty {
                    results[cfg.id] = (cfg.name, hits)
                }
            } else if let src = try? await ServerItemPlaybackHelper.ensureServerLoggedIn(appState: appState, sourceId: cfg.id),
                      let hits = try? await appState.catalogService.search(for: src, term: query),
                      !hits.isEmpty {
                results[cfg.id] = (cfg.name, hits)
            }
        }
        guard seq == searchSeq else { return }
        remoteSearchHits = results
        searchingRemote = false
    }

    // MARK: - Aggregation Helpers

    private func scopedItems(from map: [String: [CatalogItem]]) -> [ScopedCatalogItem] {
        var out: [ScopedCatalogItem] = []
        for cfg in activeServerConfigs {
            for item in map[cfg.id] ?? [] {
                out.append(ScopedCatalogItem(
                    sourceId: cfg.id,
                    sourceName: cfg.name,
                    sourceKind: cfg.kind,
                    item: item
                ))
            }
        }
        return out
    }

    private func scopedLibraries() -> [HomeLibraryEntry] {
        var out: [HomeLibraryEntry] = []
        for cfg in activeServerConfigs {
            for view in viewsBySource[cfg.id] ?? [] {
                let items = latestByLib[cfg.id]?[view.id] ?? []
                let artItem = items.first(where: {
                    ($0.backdropUrl?.isEmpty == false)
                        || ($0.stillUrl?.isEmpty == false)
                        || ($0.posterUrl?.isEmpty == false)
                }) ?? items.first
                let artURL = artItem?.backdropUrl ?? artItem?.stillUrl ?? artItem?.posterUrl
                out.append(HomeLibraryEntry(
                    sourceId: cfg.id,
                    sourceName: cfg.name,
                    sourceKind: cfg.kind,
                    view: view,
                    posterUrl: artURL,
                    headers: artItem?.headers ?? [:]
                ))
            }
        }
        return out
    }

    private func buildHeroCandidates() -> [HeroCandidate] {
        let localActive = (effectiveScope == "all" || effectiveScope == "local")
        return buildHeroPool(
            mode: layout.heroSource,
            latest: scopedItems(from: latestBySource),
            resume: scopedItems(from: resumeBySource),
            nextUp: scopedItems(from: nextUpBySource),
            randomPicks: scopedItems(from: randomBySource),
            localResume: localActive ? appState.library.localWatching : [],
            localRecent: localActive ? cachedLocalRecentItems : [],
            limit: 8
        )
    }

    private func makeHeroSlide(_ candidate: HeroCandidate) -> HeroSpotlightSlide {
        switch candidate {
        case .remote(let scoped):
            let it = scoped.item
            let fav = heroFavOverrides[scoped.uniqueKey] ?? it.favorite
            return HeroSpotlightSlide(
                id: candidate.id,
                title: it.seriesName?.isEmpty == false ? it.seriesName! : it.title,
                subtitle: it.seriesName?.isEmpty == false ? cleanCatalogEpisodeName(it, isZh: isZh) : nil,
                overview: it.overview,
                imageURL: it.backdropUrl ?? it.stillUrl ?? it.posterUrl,
                fallbackImageURL: it.posterUrl,
                headers: it.headers,
                rating: it.communityRating,
                year: it.year,
                genres: it.genres,
                qualityBadge: it.primaryQualityBadge,
                sourceLabel: showSourceBadge ? scoped.sourceName : nil,
                progress: catalogProgressOf(it),
                isFavorite: fav
            )
        case .local(let item):
            return HeroSpotlightSlide(
                id: candidate.id,
                title: item.title,
                subtitle: item.seriesName,
                overview: item.overview,
                imageURL: item.posterUrl,
                year: item.year,
                sourceLabel: showSourceBadge ? (isZh ? "本地" : "Local") : nil
            )
        }
    }

    private func handleHeroPlay(_ candidate: HeroCandidate) {
        Task {
            switch candidate {
            case .remote(let scoped):
                await ServerItemPlaybackHelper.playCatalogItem(
                    appState: appState,
                    sourceId: scoped.sourceId,
                    item: scoped.item,
                    resume: true
                )
            case .local(let item):
                await ServerItemPlaybackHelper.playQueueItem(appState: appState, item: item)
            }
        }
    }

    private func handleHeroDetails(_ candidate: HeroCandidate) {
        switch candidate {
        case .remote(let scoped):
            onNavigate?(.mediaDetail(sourceId: scoped.sourceId, item: scoped.item))
        case .local(let item):
            openLocalQueueItemDetail(item)
        }
    }

    private func handleHeroFavorite(_ candidate: HeroCandidate) {
        guard case .remote(let scoped) = candidate else { return }
        let current = heroFavOverrides[scoped.uniqueKey] ?? scoped.item.favorite
        let target = !current
        heroFavOverrides[scoped.uniqueKey] = target
        Task {
            let confirmed = await ServerItemPlaybackHelper.toggleFavorite(
                appState: appState,
                sourceId: scoped.sourceId,
                item: scoped.item,
                desiredFavorite: target
            )
            if let confirmed {
                heroFavOverrides[scoped.uniqueKey] = confirmed
            } else {
                heroFavOverrides[scoped.uniqueKey] = current
            }
        }
    }

    private func localSearchMatches() -> [QueueItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return cachedLocalRecentItems.filter { $0.title.lowercased().contains(q) }
    }

    private func openLocalQueueItemDetail(_ item: QueueItem) {
        if item.key.hasPrefix("entry:"), let id = Int(item.key.dropFirst("entry:".count)) {
            onNavigate?(.localMediaDetail(entryId: id))
        } else if item.key.hasPrefix("db:"),
                  let versionId = Int(item.key.dropFirst("db:".count)),
                  let version = appState.library.media.versionById(versionId) {
            onNavigate?(.localMediaDetail(entryId: version.entryId))
        } else {
            Task { await ServerItemPlaybackHelper.playQueueItem(appState: appState, item: item) }
        }
    }

}

private struct HomeLibraryCardView: View {
    @Environment(\.lexTheme) private var theme

    let entry: HomeLibraryEntry
    let showSourceBadge: Bool
    let isZh: Bool
    let imageCache: ImageCacheService?
    let posterStore: PosterStore?
    let action: () -> Void

    @State private var isHovered = false
    @State private var hoverTask: Task<Void, Never>?

    private var symbol: String {
        LibraryDisplayHelpers.symbol(for: entry.view.collectionType)
    }

    private var fallbackGradientColors: [Color] {
        switch entry.view.collectionType?.lowercased() {
        case "tvshows":
            return [Color(rgb: 0x1E2656), Color(rgb: 0x34438A)]
        case "movies":
            return [Color(rgb: 0x35253E), Color(rgb: 0x593A5C)]
        case "boxsets":
            return [Color(rgb: 0x3B2B1E), Color(rgb: 0x6E4C28)]
        case "music":
            return [Color(rgb: 0x1B383B), Color(rgb: 0x2B5B60)]
        case "homevideos", "photos":
            return [Color(rgb: 0x1E3538), Color(rgb: 0x2D5158)]
        default:
            return [Color(rgb: 0x1E2532), Color(rgb: 0x344256)]
        }
    }

    private var subtitleText: String? {
        var parts: [String] = []
        if let count = entry.view.childCount, count > 0 {
            parts.append(isZh ? "\(count) 项" : "\(count) items")
        }
        if showSourceBadge {
            parts.append(entry.sourceName)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
        let hoverShadow = isHovered ? theme.cardHoverShadows(hovered: true).first : nil

        Button(action: action) {
            ZStack {
                // Cinematic fallback gradient + watermark icon (always beneath art)
                LinearGradient(
                    colors: fallbackGradientColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Image(systemName: symbol)
                    .font(.system(size: 62, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.10))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .offset(x: 8, y: -10)

                // Remote cover art strictly locked to 236×132 with top alignment (no GeometryReader)
                if let url = entry.posterUrl, !url.isEmpty {
                    Color.clear
                        .frame(width: 236, height: 132)
                        .overlay(alignment: .top) {
                            CachedRemoteImage(
                                url: url,
                                headers: entry.headers,
                                contentMode: .fill,
                                maxPixelSize: 560,
                                showPlaceholder: false,
                                imageCache: imageCache,
                                posterStore: posterStore
                            )
                            .scaleEffect(isHovered ? 1.03 : 1.0)
                            .animation(LexMotion.base, value: isHovered)
                        }
                        .clipped()
                }

                // 3-stop smooth bottom scrim for crisp white typography
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black.opacity(0.28), location: 0.48),
                        .init(color: .black.opacity(0.84), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Top-left frosted category badge
                VStack {
                    HStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(.ultraThinMaterial)
                            .environment(\.colorScheme, .dark)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.black.opacity(0.32))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
                            )
                            .frame(width: 26, height: 26)
                            .overlay {
                                Image(systemName: symbol)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        Spacer()
                    }
                    Spacer()
                }
                .padding(10)

                // Bottom title, metadata & trailing chevron
                VStack {
                    Spacer()
                    HStack(alignment: .bottom, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.view.name)
                                .font(.system(size: 15.5, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if let subtitleText {
                                Text(subtitleText)
                                    .font(LexType.tabularCaption)
                                    .foregroundStyle(.white.opacity(0.78))
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(isHovered ? 0.94 : 0.62))
                            .offset(x: isHovered ? 2 : 0)
                            .padding(.bottom, 2)
                            .animation(LexMotion.fast, value: isHovered)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
            }
            .frame(width: 236, height: 132)
            .clipShape(shape)
            .overlay(shape.strokeBorder(theme.cardBorderColor(hovered: isHovered), lineWidth: theme.cardBorderWidth))
            .background {
                if let hoverShadow {
                    shape
                        .fill(Color.black)
                        .shadow(
                            color: hoverShadow.color,
                            radius: hoverShadow.radius,
                            x: hoverShadow.x,
                            y: hoverShadow.y
                        )
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoverTask?.cancel()
            if hovering {
                hoverTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 45_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation(LexMotion.fast) {
                        isHovered = true
                    }
                }
            } else {
                hoverTask = nil
                withAnimation(LexMotion.fast) {
                    isHovered = false
                }
            }
        }
        .onDisappear {
            hoverTask?.cancel()
            hoverTask = nil
        }
    }
}

private struct LocalShelfItem: Identifiable {
    let item: QueueItem
    var id: String { item.key }
}

// MARK: - Customize Home Layout Sheet

private struct HomeLayoutSheet: View {
    @Environment(\.lexTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    public let appState: AppState

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    private var draft: Binding<HomeLayoutConfig> {
        Binding(
            get: { appState.settings.homeLayoutConfig },
            set: { appState.settings.homeLayoutConfig = $0 }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LexSpace.md) {
            HStack {
                Text(isZh ? "自定义首页布局" : "Customize Home Layout")
                    .font(LexType.title)
                    .foregroundStyle(theme.palette.textPrimary)
                Spacer()
                Button(isZh ? "恢复默认" : "Reset") {
                    appState.settings.homeLayoutConfig = .defaults
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.accent)
                Button(isZh ? "完成" : "Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }

            Form {
                Section(isZh ? "外观与展示" : "Display") {
                    Picker(isZh ? "顶部焦点来源" : "Hero Source", selection: draft.heroSource) {
                        ForEach(HomeHeroSource.allCases, id: \.self) { src in
                            Text(src.label).tag(src)
                        }
                    }
                    Picker(isZh ? "媒体库入口形态" : "Library Style", selection: draft.libraryStyle) {
                        ForEach(HomeLibraryStyle.allCases, id: \.self) { st in
                            Text(st.label).tag(st)
                        }
                    }
                    Picker(isZh ? "卡片密度" : "Card Density", selection: draft.density) {
                        ForEach(HomeCardDensity.allCases, id: \.self) { d in
                            Text(d.label).tag(d)
                        }
                    }
                    Toggle(isZh ? "合并「继续观看」与「接下来」" : "Merge Continue Watching & Next Up", isOn: draft.mergeUpNext)
                    Toggle(isZh ? "按媒体库分组显示最近添加" : "Group Latest by Library", isOn: draft.groupLatestByLibrary)
                }

                Section(isZh ? "模块顺序与开关" : "Sections Order & Visibility") {
                    let ordered = appState.settings.homeLayoutConfig.normalizedOrder
                    ForEach(Array(ordered.enumerated()), id: \.element) { idx, section in
                        HStack(spacing: 10) {
                            Toggle(isOn: Binding(
                                get: { appState.settings.homeLayoutConfig.isSectionVisible(section) },
                                set: { visible in
                                    var hidden = appState.settings.homeLayoutConfig.hiddenSections
                                    if visible { hidden.remove(section) } else { hidden.insert(section) }
                                    appState.settings.homeLayoutConfig = appState.settings.homeLayoutConfig.copyWith(hiddenSections: hidden)
                                }
                            )) {
                                Text(section.label)
                            }
                            Spacer()
                            Button {
                                moveSection(at: idx, delta: -1)
                            } label: {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .buttonStyle(.plain)
                            .disabled(idx == 0)
                            Button {
                                moveSection(at: idx, delta: 1)
                            } label: {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .buttonStyle(.plain)
                            .disabled(idx == ordered.count - 1)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
        .padding(LexSpace.lg)
        .frame(width: 480, height: 560)
        .background(theme.palette.background)
    }

    private func moveSection(at index: Int, delta: Int) {
        var order = appState.settings.homeLayoutConfig.normalizedOrder
        let target = index + delta
        guard order.indices.contains(index), order.indices.contains(target) else { return }
        order.swapAt(index, target)
        appState.settings.homeLayoutConfig = appState.settings.homeLayoutConfig.copyWith(sectionOrder: order)
    }
}
