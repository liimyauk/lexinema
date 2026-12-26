import LexinemaCore
import LexinemaDatabase
import LexinemaSources
import LexinemaState
import SwiftUI

/// Aggregated favorites view merging remote server favorites and local SQLite favorites.
public struct FavoritesView: View {
    @Environment(\.lexTheme) private var theme

    public let appState: AppState
    public let collapsed: Bool
    public let onNavigate: ((MainNavigationDestination) -> Void)?

    @State private var activeTab: FavoriteTab = .all
    @State private var selectedSourceFilter: String = "all"
    @State private var remoteFavorites: [ScopedCatalogItem] = []
    @State private var isLoading = false

    private let columns = [
        GridItem(.adaptive(minimum: 144, maximum: 176), spacing: 14, alignment: .top),
    ]

    public init(
        appState: AppState,
        collapsed: Bool = false,
        onNavigate: ((MainNavigationDestination) -> Void)? = nil
    ) {
        self.appState = appState
        self.collapsed = collapsed
        self.onNavigate = onNavigate
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    private func computeFilteredRemote() -> [ScopedCatalogItem] {
        remoteFavorites.filter { scoped in
            if selectedSourceFilter != "all" && scoped.sourceId != selectedSourceFilter {
                return false
            }
            return activeTab.matches(entryKind: scoped.item.type, sourceType: scoped.sourceKind.wire)
        }
    }

    private func computeFilteredLocal(from localFavorites: [LibraryEntryRow]) -> [LibraryEntryRow] {
        if selectedSourceFilter != "all" && selectedSourceFilter != "local" {
            return []
        }
        return localFavorites.filter { row in
            activeTab.matches(entryKind: row.kind, sourceType: SourceKind.local.wire)
        }
    }

    private func computeSourceFilters(hasLocalFavorites: Bool) -> [(id: String, name: String)] {
        var list: [(id: String, name: String)] = [("all", S.tabAll)]
        let serverIds = Set(remoteFavorites.map(\.sourceId))
        for cfg in appState.sources.serverSources where serverIds.contains(cfg.id) {
            list.append((cfg.id, cfg.name))
        }
        if hasLocalFavorites {
            list.append(("local", isZh ? "本地" : "Local"))
        }
        return list
    }

    public var body: some View {
        let localFavorites = appState.library.localFavoriteRows
        let remoteItems = computeFilteredRemote()
        let localItems = computeFilteredLocal(from: localFavorites)
        let sourceFilters = computeSourceFilters(hasLocalFavorites: !localFavorites.isEmpty)
        let totalCount = remoteItems.count + localItems.count

        VStack(spacing: 0) {
            header(count: totalCount)

            if sourceFilters.count > 2 {
                sourceFilterStrip(filters: sourceFilters)
            }

            if isLoading && remoteItems.isEmpty && localItems.isEmpty {
                VStack(spacing: 20) {
                    LoadingSkeletonRow(count: 6, cardWidth: 144)
                    Spacer()
                }
                .padding(.top, 16)
            } else if totalCount == 0 {
                EmptyStateView(
                    systemImage: "heart",
                    title: S.emptyFavorites
                )
            } else {
                ScrollView(.vertical) {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                        ForEach(remoteItems) { scoped in
                            CatalogCardView(
                                item: scoped.item,
                                style: .poster,
                                sourceBadge: selectedSourceFilter == "all" ? scoped.sourceName : nil,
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
                                    onNavigate?(.mediaDetail(sourceId: scoped.sourceId, item: scoped.item))
                                },
                                onToggleFavorite: {
                                    Task {
                                        if await ServerItemPlaybackHelper.toggleFavorite(
                                            appState: appState,
                                            sourceId: scoped.sourceId,
                                            item: scoped.item,
                                            desiredFavorite: false
                                        ) == false {
                                            remoteFavorites.removeAll { $0.uniqueKey == scoped.uniqueKey }
                                        }
                                    }
                                }
                            )
                        }

                        ForEach(localItems, id: \.entryId) { row in
                            let entryId = row.entryId
                            CatalogCardView(
                                title: row.title,
                                subtitle: row.year.map(String.init),
                                rating: row.rating,
                                imageURL: row.posterRef,
                                style: .poster,
                                isFavorite: true,
                                sourceBadge: selectedSourceFilter == "all" ? (isZh ? "本地" : "Local") : nil,
                                localPathForReveal: row.remoteKey,
                                imageCache: appState.imageCache,
                                posterStore: appState.library.posterStore,
                                onPlay: {
                                    ServerItemPlaybackHelper.playLocalEntry(appState: appState, entryId: entryId)
                                },
                                onDetails: {
                                    onNavigate?(.localMediaDetail(entryId: entryId))
                                },
                                onToggleFavorite: {
                                    Task {
                                        _ = try? await appState.library.toggleFavorite(entryId: entryId, favorite: false)
                                    }
                                },
                                onRevealInFinder: { appState.library.revealInFinder(path: $0) }
                            )
                        }
                    }
                    .padding(.horizontal, LexSpace.gutter)
                    .padding(.top, LexSpace.sm)
                    .padding(.bottom, LexSpace.xxl)
                }
            }
        }
        .background(theme.palette.background)
        .toolbar(.hidden, for: .automatic)
        .task {
            await loadRemoteFavorites(force: false)
        }
    }

    private func header(count: Int) -> some View {
        HStack(spacing: 12) {
            if collapsed {
                Text(S.favorites)
                    .font(LexType.title)
                    .foregroundStyle(theme.palette.textPrimary)
            }

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                ForEach(FavoriteTab.allCases, id: \.self) { tab in
                    let selected = (activeTab == tab)
                    Button {
                        withAnimation(LexMotion.fast) { activeTab = tab }
                    } label: {
                        Text(tab.label)
                            .font(LexType.footnote.weight(selected ? .semibold : .medium))
                            .foregroundStyle(selected ? theme.palette.textPrimary : theme.palette.textSecondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background {
                                if selected {
                                    Capsule()
                                        .fill(theme.isClassic ? theme.palette.tabSelected : Color.primary.opacity(0.14))
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4))
            .background(
                Capsule()
                    .fill(theme.isClassic ? theme.palette.card : theme.styledSettingsSegment)
                    .overlay(
                        Capsule().strokeBorder(theme.isClassic ? theme.palette.divider : theme.glassBorder, lineWidth: 0.6)
                    )
            )

            Spacer(minLength: 8)

            if count > 0 {
                Text("\(count)")
                    .font(LexType.tabularCaption.weight(.semibold))
                    .foregroundStyle(theme.palette.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(theme.palette.card)
                            .overlay(Capsule().strokeBorder(theme.palette.divider, lineWidth: 0.5))
                    )
            }

            Button {
                Task { await loadRemoteFavorites(force: true) }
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

    private func sourceFilterStrip(filters: [(id: String, name: String)]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(filters, id: \.id) { entry in
                    let selected = (selectedSourceFilter == entry.id)
                    Button {
                        selectedSourceFilter = entry.id
                    } label: {
                        Text(entry.name)
                            .font(LexType.caption.weight(selected ? .semibold : .medium))
                            .foregroundStyle(selected ? .white : theme.palette.textSecondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 4.5)
                            .background(Capsule().fill(selected ? theme.accent : theme.palette.card))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, LexSpace.gutter)
            .padding(.bottom, 8)
        }
    }

    private func loadRemoteFavorites(force: Bool) async {
        isLoading = true
        defer { isLoading = false }
        let servers = appState.sources.serverSources.filter { $0.kind == .emby || $0.kind == .jellyfin }
        guard !servers.isEmpty else {
            remoteFavorites = []
            return
        }

        let appState = self.appState
        let catalog = appState.catalogService
        var collected: [ScopedCatalogItem] = []

        await withTaskGroup(of: [ScopedCatalogItem].self) { group in
            for cfg in servers {
                group.addTask {
                    do {
                        guard let src = try await ServerItemPlaybackHelper.ensureServerLoggedIn(appState: appState, sourceId: cfg.id) else {
                            return []
                        }
                        let favs = try await catalog.favorites(for: src, force: force)
                        return favs.map {
                            ScopedCatalogItem(
                                sourceId: cfg.id,
                                sourceName: cfg.name,
                                sourceKind: cfg.kind,
                                item: $0
                            )
                        }
                    } catch {
                        // Keep other sources available when one server fails.
                        return []
                    }
                }
            }
            for await batch in group {
                collected.append(contentsOf: batch)
            }
        }
        guard !Task.isCancelled else { return }
        remoteFavorites = collected
    }
}
