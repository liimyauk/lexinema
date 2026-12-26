import LexinemaCore
import LexinemaSources
import LexinemaState
import SwiftUI

/// Generic "View All" grid screen used by Home sections.
public struct SectionItemsView: View {
    @Environment(\.lexTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    public let appState: AppState
    public let sourceId: String
    public let title: String
    public let initialItems: [CatalogItem]
    public let onNavigate: ((MainNavigationDestination) -> Void)?

    @State private var items: [CatalogItem]
    @State private var isRefreshing = false

    private let columns = [
        GridItem(.adaptive(minimum: 144, maximum: 176), spacing: 14, alignment: .top),
    ]

    public init(
        appState: AppState,
        sourceId: String,
        title: String,
        items: [CatalogItem],
        onNavigate: ((MainNavigationDestination) -> Void)? = nil
    ) {
        self.appState = appState
        self.sourceId = sourceId
        self.title = title
        self.initialItems = items
        self.onNavigate = onNavigate
        self._items = State(initialValue: items)
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            if items.isEmpty {
                EmptyStateView(
                    systemImage: "film.stack",
                    title: S.emptyVideos
                )
            } else {
                ScrollView(.vertical) {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                        ForEach(items) { item in
                            let itemSourceId = sourceId
                            CatalogCardView(
                                item: item,
                                style: .poster,
                                imageCache: appState.imageCache,
                                posterStore: appState.library.posterStore,
                                onPlay: {
                                    Task {
                                        await ServerItemPlaybackHelper.playCatalogItem(
                                            appState: appState,
                                            sourceId: itemSourceId,
                                            item: item
                                        )
                                    }
                                },
                                onDetails: {
                                    openItem(item, sourceId: itemSourceId)
                                },
                                onToggleFavorite: itemSourceId.isEmpty ? nil : {
                                    Task {
                                        if let updated = await ServerItemPlaybackHelper.toggleFavorite(
                                            appState: appState,
                                            sourceId: itemSourceId,
                                            item: item
                                        ) {
                                            updateItem(id: item.id) { $0.favorite = updated }
                                        }
                                    }
                                },
                                onTogglePlayed: itemSourceId.isEmpty ? nil : {
                                    Task {
                                        if let updated = await ServerItemPlaybackHelper.togglePlayed(
                                            appState: appState,
                                            sourceId: itemSourceId,
                                            item: item
                                        ) {
                                            updateItem(id: item.id) { $0.played = updated }
                                        }
                                    }
                                }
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
    }

    private var header: some View {
        HStack(spacing: 12) {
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

            Text(title)
                .font(LexType.title)
                .foregroundStyle(theme.palette.textPrimary)
                .lineLimit(1)

            if !items.isEmpty {
                Text("\(items.count)")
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

            if !sourceId.isEmpty {
                Button {
                    Task { await refresh() }
                } label: {
                    if isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 34, height: 34)
                            .lexinemaCircleButtonSurface(theme: theme)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(theme.palette.textPrimary)
                            .frame(width: 34, height: 34)
                            .lexinemaCircleButtonSurface(theme: theme)
                    }
                }
                .buttonStyle(.plain)
                .help(S.refresh)
            }
        }
        .padding(.horizontal, LexSpace.gutter)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    private func openItem(_ item: CatalogItem, sourceId: String) {
        if item.isFolder || item.type == "Movie" {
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

    private func refresh() async {
        guard !isRefreshing, !sourceId.isEmpty else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await appState.sources.invalidateCatalog(sourceId: sourceId)
        guard let src = try? await ServerItemPlaybackHelper.ensureServerLoggedIn(appState: appState, sourceId: sourceId) else {
            return
        }
        let snapshot = items
        guard !snapshot.isEmpty else { return }
        var refreshed = snapshot
        let maxConcurrent = 4

        await withTaskGroup(of: (Int, CatalogItem).self) { group in
            var nextIdx = 0
            for _ in 0..<min(maxConcurrent, snapshot.count) {
                let idx = nextIdx
                let old = snapshot[idx]
                nextIdx += 1
                group.addTask {
                    if Task.isCancelled { return (idx, old) }
                    if let detail = try? await src.itemDetail(itemId: old.id) {
                        return (idx, detail.item)
                    }
                    return (idx, old)
                }
            }
            while let (idx, updated) = await group.next() {
                refreshed[idx] = updated
                if Task.isCancelled { break }
                if nextIdx < snapshot.count {
                    let next = nextIdx
                    let old = snapshot[next]
                    nextIdx += 1
                    group.addTask {
                        if Task.isCancelled { return (next, old) }
                        if let detail = try? await src.itemDetail(itemId: old.id) {
                            return (next, detail.item)
                        }
                        return (next, old)
                    }
                }
            }
        }
        guard !Task.isCancelled else { return }
        items = refreshed
    }
}
