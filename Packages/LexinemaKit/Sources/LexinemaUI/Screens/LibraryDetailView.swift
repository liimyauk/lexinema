import LexinemaCore
import LexinemaSources
import LexinemaState
import SwiftUI

/// Media library browser and container drill-down (`Series` / `Season` / `Folder` / `BoxSet`).
public struct LibraryDetailView: View {
    @Environment(\.lexTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    private static let pageSize = 100

    public let appState: AppState
    public let sourceId: String
    public let view: CatalogView?
    public let parentId: String?
    public let parentTitle: String?
    public let showBackButton: Bool
    public let onNavigate: ((MainNavigationDestination) -> Void)?

    @State private var query: CatalogQuery
    @State private var items: [CatalogItem] = []
    @State private var total = 0
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var loadMoreFailed = false
    @State private var errorMessage = ""
    @State private var needsReauth = false
    @State private var filters: CatalogFilters?
    @State private var filtersLoaded = false
    @State private var showFilterPopover = false
    @State private var reloadSeq = 0

    private let columns = [
        GridItem(.adaptive(minimum: 144, maximum: 176), spacing: 14, alignment: .top),
    ]

    public init(
        appState: AppState,
        sourceId: String,
        view: CatalogView? = nil,
        parentId: String? = nil,
        parentTitle: String? = nil,
        showBackButton: Bool = true,
        onNavigate: ((MainNavigationDestination) -> Void)? = nil
    ) {
        self.appState = appState
        self.sourceId = sourceId
        self.view = view
        self.parentId = parentId
        self.parentTitle = parentTitle
        self.showBackButton = showBackButton
        self.onNavigate = onNavigate
        self._query = State(initialValue: LibrarySortOption.loadQuery(from: appState.settingsStore, view: view))
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }
    private var containerMode: Bool { view == nil }
    private var effectiveParentId: String { view?.id ?? parentId ?? "" }
    private var title: String { view?.name ?? parentTitle ?? "" }
    private var recursive: Bool { !containerMode }
    private var includeItemTypes: String {
        containerMode ? "Movie,Series,Season,Episode,Video" : "Movie,Series"
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            if needsReauth {
                reauthBanner
            }
            contentBody
        }
        .background(theme.palette.background)
        .toolbar(.hidden, for: .automatic)
        .task {
            await reload()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            if showBackButton {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.palette.textPrimary)
                        .frame(width: 34, height: 34)
                        .lexinemaCircleButtonSurface(theme: theme)
                }
                .buttonStyle(.plain)
                .help(S.back)
            }

            Text(title)
                .font(LexType.title)
                .foregroundStyle(theme.palette.textPrimary)
                .lineLimit(1)

            if total > 0 {
                Text("\(total)")
                    .font(LexType.tabularCaption.weight(.semibold))
                    .foregroundStyle(theme.palette.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(theme.palette.card)
                            .overlay(Capsule().strokeBorder(theme.palette.divider, lineWidth: 0.5))
                    )
            }

            Spacer()

            // Sort menu (8+1 dimensions + ascending/descending)
            Menu {
                ForEach(LibrarySortOption.dimensions, id: \.self) { dim in
                    Button {
                        var next = query
                        next.sortBy = dim
                        updateQuery(next)
                    } label: {
                        if query.sortBy == dim {
                            Label(LibrarySortOption.label(for: dim, isZh: isZh), systemImage: "checkmark")
                        } else {
                            Text(LibrarySortOption.label(for: dim, isZh: isZh))
                        }
                    }
                }
                Divider()
                Button {
                    var next = query
                    next.ascending = true
                    updateQuery(next)
                } label: {
                    if query.ascending {
                        Label(isZh ? "升序" : "Ascending", systemImage: "checkmark")
                    } else {
                        Text(isZh ? "升序" : "Ascending")
                    }
                }
                Button {
                    var next = query
                    next.ascending = false
                    updateQuery(next)
                } label: {
                    if !query.ascending {
                        Label(isZh ? "降序" : "Descending", systemImage: "checkmark")
                    } else {
                        Text(isZh ? "降序" : "Descending")
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: query.ascending ? "arrow.up" : "arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                    Text(LibrarySortOption.label(for: query.sortBy, isZh: isZh))
                        .font(LexType.footnote.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(theme.palette.textPrimary)
                .padding(.horizontal, 11)
                .frame(height: 32)
                .background(
                    Capsule()
                        .fill(theme.isClassic ? theme.palette.card : theme.glassSurface)
                        .overlay(Capsule().strokeBorder(theme.glassBorder, lineWidth: theme.cardBorderWidth))
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            // Filter popover button
            Button {
                showFilterPopover.toggle()
                if !filtersLoaded {
                    Task { await loadFilters() }
                }
            } label: {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(query.isActive ? theme.accent : theme.palette.textPrimary)
                    .frame(width: 34, height: 34)
                    .lexinemaCircleButtonSurface(theme: theme, active: query.isActive)
            }
            .buttonStyle(.plain)
            .help(S.filter)
            .popover(isPresented: $showFilterPopover, arrowEdge: .bottom) {
                filterPopoverContent
                    .environment(\.lexTheme, theme)
            }

            Button {
                Task { await reload() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.palette.textPrimary)
                    .frame(width: 34, height: 34)
                    .lexinemaCircleButtonSurface(theme: theme)
            }
            .buttonStyle(.plain)
            .help(S.refresh)
        }
        .padding(.horizontal, LexSpace.gutter)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    private var reauthBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.trianglebadge.exclamationmark")
                .foregroundStyle(LexTheme.warning)
            Text(errorMessage.isEmpty ? (isZh ? "需要重新认证" : "Authentication required") : errorMessage)
                .font(LexType.footnote)
                .foregroundStyle(theme.palette.textPrimary)
            Spacer()
            Button(S.relogin) {
                Task { await relogin() }
            }
            .font(LexType.footnote.weight(.semibold))
            .foregroundStyle(theme.accent)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(LexTheme.warning.opacity(0.14))
        .padding(.horizontal, LexSpace.gutter)
        .padding(.bottom, 6)
    }

    // MARK: - Body

    @ViewBuilder
    private var contentBody: some View {
        if !errorMessage.isEmpty && items.isEmpty && !isLoading {
            EmptyStateView(
                systemImage: needsReauth ? "lock.slash" : "wifi.exclamationmark",
                title: errorMessage,
                actionTitle: needsReauth ? S.relogin : S.retry
            ) {
                Task {
                    if needsReauth { await relogin() } else { await reload() }
                }
            }
        } else if isLoading && items.isEmpty {
            VStack(spacing: 20) {
                LoadingSkeletonRow(count: 6, cardWidth: 144)
                LoadingSkeletonRow(count: 6, cardWidth: 144)
                Spacer()
            }
            .padding(.top, 16)
        } else if items.isEmpty {
            EmptyStateView(
                systemImage: "film.stack",
                title: S.emptyVideos,
                actionTitle: query.isActive ? S.clearFilters : nil,
                action: query.isActive ? { clearFilters() } : nil
            )
        } else {
            let loadMoreTriggerId = items.count > 12 ? items[items.count - 12].id : items.last?.id
            ScrollView(.vertical) {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                    ForEach(items) { item in
                        CatalogCardView(
                            item: item,
                            style: .poster,
                            imageCache: appState.imageCache,
                            posterStore: appState.library.posterStore,
                            onPlay: {
                                Task {
                                    await ServerItemPlaybackHelper.playCatalogItem(
                                        appState: appState,
                                        sourceId: sourceId,
                                        item: item
                                    )
                                }
                            },
                            onDetails: { openItem(item) },
                            onToggleFavorite: {
                                Task {
                                    if let updated = await ServerItemPlaybackHelper.toggleFavorite(
                                        appState: appState,
                                        sourceId: sourceId,
                                        item: item
                                    ) {
                                        updateItem(id: item.id) { $0.favorite = updated }
                                    }
                                }
                            },
                            onTogglePlayed: {
                                Task {
                                    if let updated = await ServerItemPlaybackHelper.togglePlayed(
                                        appState: appState,
                                        sourceId: sourceId,
                                        item: item
                                    ) {
                                        updateItem(id: item.id) { $0.played = updated }
                                    }
                                }
                            }
                        )
                        .onAppear {
                            if item.id == loadMoreTriggerId {
                                Task { await loadMore() }
                            }
                        }
                    }
                }
                .padding(.horizontal, LexSpace.gutter)
                .padding(.top, LexSpace.sm)

                // Footer pagination / retry bar
                Group {
                    if isLoadingMore {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(isZh ? "加载更多…" : "Loading more…")
                                .font(LexType.footnote)
                                .foregroundStyle(theme.palette.textSecondary)
                        }
                        .padding(.vertical, 20)
                    } else if loadMoreFailed {
                        HStack(spacing: 12) {
                            Text(isZh ? "加载更多失败。" : "Failed to load more.")
                                .font(LexType.footnote)
                                .foregroundStyle(LexTheme.danger)
                            Button(S.retry) {
                                loadMoreFailed = false
                                Task { await loadMore() }
                            }
                            .font(LexType.footnote.weight(.semibold))
                            .foregroundStyle(theme.accent)
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 20)
                    } else {
                        Spacer().frame(height: LexSpace.xxl)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - Filter Popover

    private var filterPopoverContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(S.filter)
                    .font(LexType.headline)
                    .foregroundStyle(theme.palette.textPrimary)
                Spacer()
                if query.isActive {
                    Button(S.clearFilters) {
                        clearFilters()
                    }
                    .font(LexType.footnote.weight(.semibold))
                    .foregroundStyle(theme.accent)
                    .buttonStyle(.plain)
                }
            }

            Divider()

            // Play state
            VStack(alignment: .leading, spacing: 6) {
                Text(isZh ? "播放状态" : "Watch Status")
                    .font(LexType.caption.weight(.semibold))
                    .foregroundStyle(theme.palette.textSecondary)
                Picker("", selection: Binding(
                    get: { query.playState },
                    set: { state in
                        var next = query
                        next.playState = state
                        updateQuery(next, persist: false)
                    }
                )) {
                    Text(S.tabAll).tag(CatalogPlayState.any)
                    Text(isZh ? "已看" : "Watched").tag(CatalogPlayState.played)
                    Text(isZh ? "未看" : "Unwatched").tag(CatalogPlayState.unplayed)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Toggle(isZh ? "仅显示收藏" : "Favorites Only", isOn: Binding(
                get: { query.favoriteOnly },
                set: { fav in
                    var next = query
                    next.favoriteOnly = fav
                    updateQuery(next, persist: false)
                }
            ))
            .font(LexType.body)

            if let filters {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 12) {
                        if !filters.genres.isEmpty {
                            chipFilterGroup(
                                title: isZh ? "类型" : "Genres",
                                values: filters.genres,
                                selected: query.genres
                            ) { val in
                                var next = query
                                if let idx = next.genres.firstIndex(of: val) {
                                    next.genres.remove(at: idx)
                                } else {
                                    next.genres.append(val)
                                }
                                updateQuery(next, persist: false)
                            }
                        }
                        if !filters.years.isEmpty {
                            chipFilterGroup(
                                title: isZh ? "年份" : "Years",
                                values: filters.years.prefix(24).map(String.init),
                                selected: query.years.map(String.init)
                            ) { val in
                                guard let year = Int(val) else { return }
                                var next = query
                                if let idx = next.years.firstIndex(of: year) {
                                    next.years.remove(at: idx)
                                } else {
                                    next.years.append(year)
                                }
                                updateQuery(next, persist: false)
                            }
                        }
                        if !filters.officialRatings.isEmpty {
                            chipFilterGroup(
                                title: isZh ? "分级" : "Ratings",
                                values: filters.officialRatings,
                                selected: query.officialRatings
                            ) { val in
                                var next = query
                                if let idx = next.officialRatings.firstIndex(of: val) {
                                    next.officialRatings.remove(at: idx)
                                } else {
                                    next.officialRatings.append(val)
                                }
                                updateQuery(next, persist: false)
                            }
                        }
                    }
                }
                .frame(maxHeight: 280)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(isZh ? "加载筛选条件…" : "Loading filters…")
                        .font(LexType.footnote)
                        .foregroundStyle(theme.palette.textSecondary)
                }
            }
        }
        .padding(16)
        .frame(width: 340)
    }

    private func chipFilterGroup(
        title: String,
        values: [String],
        selected: [String],
        onToggle: @escaping (String) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(LexType.caption.weight(.semibold))
                .foregroundStyle(theme.palette.textSecondary)
            FlexibleChipGrid(items: values, spacing: 6) { value in
                let isSelected = selected.contains(value)
                Button {
                    onToggle(value)
                } label: {
                    Text(value)
                        .font(LexType.caption.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .white : theme.palette.textPrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(isSelected ? theme.accent : theme.palette.card)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Actions & Networking

    private func openItem(_ item: CatalogItem) {
        if item.type == "BoxSet" {
            onNavigate?(.library(sourceId: sourceId, view: nil, parentId: item.id, parentTitle: item.title))
        } else if item.isFolder || item.type == "Movie" {
            onNavigate?(.mediaDetail(sourceId: sourceId, item: item))
        } else {
            Task {
                await ServerItemPlaybackHelper.playCatalogItem(
                    appState: appState,
                    sourceId: sourceId,
                    item: item
                )
            }
        }
    }

    private func updateItem(id: String, mutate: (inout CatalogItem) -> Void) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        mutate(&items[idx])
    }

    private func clearFilters() {
        var reset = query
        reset.genres = []
        reset.years = []
        reset.officialRatings = []
        reset.playState = .any
        reset.favoriteOnly = false
        updateQuery(reset, persist: false)
    }

    private func updateQuery(_ next: CatalogQuery, persist: Bool = true) {
        query = next
        if persist, let viewId = view?.id {
            Task {
                await LibrarySortOption.saveQuery(next, to: appState.settingsStore, viewId: viewId)
            }
        }
        Task { await reload() }
    }

    private func reload() async {
        reloadSeq += 1
        let seq = reloadSeq
        isLoading = true
        errorMessage = ""
        loadMoreFailed = false

        do {
            if let plex = await ServerItemPlaybackHelper.plexSource(appState: appState, sourceId: sourceId) {
                needsReauth = false
                let page = try await plex.catalogPage(
                    parentId: effectiveParentId,
                    query: query,
                    startIndex: 0,
                    limit: Self.pageSize,
                    recursive: recursive,
                    includeItemTypes: includeItemTypes
                )
                guard seq == reloadSeq else { return }
                appState.sources.setOnlineState(sourceId, online: true)
                items = page?.items ?? []
                total = page?.totalRecordCount ?? items.count
                isLoading = false
                return
            }
            guard let src = try await ServerItemPlaybackHelper.ensureServerLoggedIn(appState: appState, sourceId: sourceId) else {
                isLoading = false
                errorMessage = S.serverUnavailable
                return
            }
            needsReauth = false
            var page = try await appState.catalogService.page(
                for: src,
                parentId: effectiveParentId,
                query: query,
                startIndex: 0,
                limit: Self.pageSize,
                recursive: recursive,
                includeItemTypes: includeItemTypes
            )
            if seq == reloadSeq && !query.isActive && (page == nil || page?.items.isEmpty == true) {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if seq != reloadSeq { return }
                page = try await appState.catalogService.page(
                    for: src,
                    parentId: effectiveParentId,
                    query: query,
                    startIndex: 0,
                    limit: Self.pageSize,
                    recursive: recursive,
                    includeItemTypes: includeItemTypes
                )
            }
            guard seq == reloadSeq else { return }
            items = page?.items ?? []
            total = page?.totalRecordCount ?? items.count
            isLoading = false
        } catch let authErr as JellyfinAuthException {
            guard seq == reloadSeq else { return }
            isLoading = false
            needsReauth = true
            errorMessage = authErr.message
        } catch {
            guard seq == reloadSeq else { return }
            appState.sources.setOnlineState(sourceId, online: false, error: "\(error)")
            isLoading = false
            errorMessage = S.cannotConnectSourceHint
        }
    }

    private func loadMore() async {
        guard !isLoadingMore, !isLoading, !loadMoreFailed else { return }
        guard items.count < total, !items.isEmpty else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page: CatalogPage?
            if let plex = await ServerItemPlaybackHelper.plexSource(appState: appState, sourceId: sourceId) {
                page = try await plex.catalogPage(
                    parentId: effectiveParentId,
                    query: query,
                    startIndex: items.count,
                    limit: Self.pageSize,
                    recursive: recursive,
                    includeItemTypes: includeItemTypes
                )
            } else if let src = await ServerItemPlaybackHelper.jellyfinSource(appState: appState, sourceId: sourceId) {
                page = try await appState.catalogService.page(
                    for: src,
                    parentId: effectiveParentId,
                    query: query,
                    startIndex: items.count,
                    limit: Self.pageSize,
                    recursive: recursive,
                    includeItemTypes: includeItemTypes
                )
            } else {
                return
            }
            if let more = page?.items, !more.isEmpty {
                let existing = Set(items.map(\.id))
                items.append(contentsOf: more.filter { !existing.contains($0.id) })
                total = page?.totalRecordCount ?? total
            }
        } catch {
            loadMoreFailed = true
        }
    }

    private func loadFilters() async {
        guard !filtersLoaded else { return }
        filtersLoaded = true
        if await ServerItemPlaybackHelper.plexSource(appState: appState, sourceId: sourceId) != nil {
            filters = CatalogFilters()
            return
        }
        do {
            guard let src = try await ServerItemPlaybackHelper.ensureServerLoggedIn(appState: appState, sourceId: sourceId) else {
                filtersLoaded = false
                return
            }
            filters = try await appState.catalogService.filtersRelaxed(for: src, parentId: effectiveParentId)
        } catch {
            filtersLoaded = false
        }
    }

    private func relogin() async {
        do {
            _ = try await ServerItemPlaybackHelper.ensureServerLoggedIn(appState: appState, sourceId: sourceId, force: true)
            needsReauth = false
            await reload()
        } catch let authErr as JellyfinAuthException {
            needsReauth = true
            errorMessage = authErr.message
        } catch {
            errorMessage = S.cannotConnectSourceHint
        }
    }
}

/// Simple wrapping horizontal layout for filter chips.
struct FlexibleChipGrid<Item: Hashable, Content: View>: View {
    let items: [Item]
    let spacing: CGFloat
    let content: (Item) -> Content

    init(items: [Item], spacing: CGFloat = 6, @ViewBuilder content: @escaping (Item) -> Content) {
        self.items = items
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        FlexibleChipLayout(spacing: spacing) {
            ForEach(items, id: \.self) { item in
                content(item)
            }
        }
    }
}

private struct FlexibleChipLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 300
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth && x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
