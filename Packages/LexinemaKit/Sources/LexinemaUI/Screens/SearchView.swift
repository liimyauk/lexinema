import LexinemaCore
import LexinemaDatabase
import LexinemaLearning
import LexinemaSources
import LexinemaState
import SwiftUI

/// Multi-source concurrent search screen (280ms debounce) with local library,
/// online Emby/Jellyfin servers, and persisted search history chips.
public struct SearchView: View {
    @Environment(\.lexTheme) private var theme

    public let appState: AppState
    public let focusTrigger: Int
    public let onNavigate: ((MainNavigationDestination) -> Void)?

    @State private var query = ""
    @State private var searchSeq = 0
    @State private var searchingRemote = false
    @State private var debounceTask: Task<Void, Never>?
    @State private var localFilterTask: Task<Void, Never>?
    @State private var cachedLocalMatches: [LibraryEntryRow] = []
    @State private var remoteResults: [String: (name: String, items: [CatalogItem])] = [:]
    @FocusState private var fieldFocused: Bool

    private let columns = [
        GridItem(.adaptive(minimum: 144, maximum: 176), spacing: 14, alignment: .top),
    ]

    public init(
        appState: AppState,
        focusTrigger: Int = 0,
        onNavigate: ((MainNavigationDestination) -> Void)? = nil
    ) {
        self.appState = appState
        self.focusTrigger = focusTrigger
        self.onNavigate = onNavigate
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func computeLocalMatches(for raw: String) -> [LibraryEntryRow] {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return appState.library.localAllRows.filter { $0.title.lowercased().contains(q) }
    }

    public var body: some View {
        let locals = cachedLocalMatches
        let hasAny = !locals.isEmpty || !remoteResults.isEmpty

        VStack(spacing: 0) {
            HStack {
                Text(S.search)
                    .font(LexType.title)
                    .foregroundStyle(theme.palette.textPrimary)
                Spacer()
                if searchingRemote {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, LexSpace.gutter)
            .padding(.top, 18)
            .padding(.bottom, 10)

            // Search input pill
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15))
                    .foregroundStyle(theme.palette.textSecondary)
                TextField(S.searchInAllSources, text: $query)
                    .textFieldStyle(.plain)
                    .font(LexType.body)
                    .focused($fieldFocused)
                    .onSubmit {
                        submitSearch(query)
                    }
                    .onChange(of: query) { _, next in
                        scheduleSearch(next)
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                        debounceTask?.cancel()
                        localFilterTask?.cancel()
                        cachedLocalMatches = []
                        remoteResults.removeAll()
                        searchingRemote = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.palette.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: theme.pillRadius, style: .continuous)
                    .fill(theme.isClassic ? theme.palette.card : theme.styledSettingsCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: theme.pillRadius, style: .continuous)
                            .strokeBorder(fieldFocused ? theme.accent : theme.glassBorder, lineWidth: fieldFocused ? 1.4 : 0.75)
                    )
            )
            .padding(.horizontal, LexSpace.gutter)
            .padding(.bottom, 10)

            // Body
            if trimmedQuery.isEmpty {
                searchHistoryView
            } else if !hasAny && !searchingRemote {
                EmptyStateView(
                    systemImage: "magnifyingglass",
                    title: isZh ? "未找到匹配内容" : "No matching items found"
                )
            } else {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        if !locals.isEmpty {
                            sectionTitle(isZh ? "本地资料库 (\(locals.count))" : "Local Library (\(locals.count))")
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                                ForEach(locals, id: \.entryId) { row in
                                    let entryId = row.entryId
                                    CatalogCardView(
                                        title: row.title,
                                        subtitle: row.year.map(String.init),
                                        rating: row.rating,
                                        imageURL: row.posterRef,
                                        style: .poster,
                                        localPathForReveal: row.remoteKey,
                                        imageCache: appState.imageCache,
                                        posterStore: appState.library.posterStore,
                                        onPlay: {
                                            ServerItemPlaybackHelper.playLocalEntry(appState: appState, entryId: entryId)
                                        },
                                        onDetails: {
                                            onNavigate?(.localMediaDetail(entryId: entryId))
                                        },
                                        onRevealInFinder: { appState.library.revealInFinder(path: $0) }
                                    )
                                }
                            }
                            .padding(.horizontal, LexSpace.gutter)
                        }

                        ForEach(Array(remoteResults.keys.sorted()), id: \.self) { sid in
                            if let bucket = remoteResults[sid] {
                                sectionTitle("\(bucket.name) (\(bucket.items.count))")
                                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                                    ForEach(bucket.items) { item in
                                        CatalogCardView(
                                            item: item,
                                            style: .poster,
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
                    .padding(.top, 8)
                    .padding(.bottom, LexSpace.xxl)
                }
            }
        }
        .background(theme.palette.background)
        .toolbar(.hidden, for: .automatic)
        .onAppear {
            fieldFocused = true
            cachedLocalMatches = computeLocalMatches(for: query)
        }
        .onDisappear {
            debounceTask?.cancel()
            localFilterTask?.cancel()
        }
        .onChange(of: focusTrigger) { _, _ in
            fieldFocused = true
        }
        .onChange(of: appState.library.librarySnapshotVersion) { _, _ in
            cachedLocalMatches = computeLocalMatches(for: query)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(LexType.headline)
            .foregroundStyle(theme.palette.textPrimary)
            .padding(.horizontal, LexSpace.gutter)
    }

    private var searchHistoryView: some View {
        let history = appState.settings.searchHistory
        return Group {
            if history.isEmpty {
                EmptyStateView(systemImage: "magnifyingglass", title: S.searchInAllSources)
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text(isZh ? "搜索历史" : "Search History")
                                .font(LexType.headline)
                                .foregroundStyle(theme.palette.textPrimary)
                            Spacer()
                            Button(isZh ? "清空全部" : "Clear All") {
                                Task { await appState.settings.clearSearchHistory() }
                            }
                            .font(LexType.footnote)
                            .foregroundStyle(theme.palette.textSecondary)
                            .buttonStyle(.plain)
                        }

                        FlexibleChipGrid(items: history, spacing: 8) { term in
                            HStack(spacing: 6) {
                                Button {
                                    query = term
                                    submitSearch(term)
                                } label: {
                                    Text(term)
                                        .font(LexType.body)
                                        .foregroundStyle(theme.palette.textPrimary)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    Task { await appState.settings.removeSearchHistory(term) }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(theme.palette.textTertiary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(theme.isClassic ? theme.palette.card : theme.styledSettingsCard)
                                    .overlay(Capsule().strokeBorder(theme.glassBorder, lineWidth: 0.75))
                            )
                        }
                    }
                    .padding(.horizontal, LexSpace.gutter)
                    .padding(.top, 14)
                }
            }
        }
    }

    private func scheduleSearch(_ raw: String) {
        debounceTask?.cancel()
        localFilterTask?.cancel()
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            searchSeq += 1
            cachedLocalMatches = []
            remoteResults.removeAll()
            searchingRemote = false
            return
        }
        localFilterTask = Task {
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            cachedLocalMatches = computeLocalMatches(for: q)
        }
        debounceTask = Task {
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled else { return }
            await searchRemoteSources(q)
        }
    }

    private func submitSearch(_ raw: String) {
        debounceTask?.cancel()
        localFilterTask?.cancel()
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            cachedLocalMatches = []
            return
        }
        cachedLocalMatches = computeLocalMatches(for: q)
        Task {
            await appState.settings.addSearchHistory(q)
            await searchRemoteSources(q)
        }
    }

    private func searchRemoteSources(_ term: String) async {
        searchSeq += 1
        let seq = searchSeq
        let servers = ServerItemPlaybackHelper.homeServerConfigs(from: appState.sources.serverSources)
        guard !servers.isEmpty else {
            searchingRemote = false
            return
        }
        searchingRemote = true

        let appState = self.appState
        let catalog = appState.catalogService
        var collected: [String: (name: String, items: [CatalogItem])] = [:]
        await withTaskGroup(of: (String, String, [CatalogItem])?.self) { group in
            for cfg in servers {
                group.addTask {
                    if cfg.kind == .plex {
                        guard let plex = await ServerItemPlaybackHelper.plexSource(appState: appState, sourceId: cfg.id),
                              let hits = try? await plex.catalogSearch(term: term),
                              !hits.isEmpty else {
                            return nil
                        }
                        return (cfg.id, cfg.name, hits)
                    } else {
                        guard let src = try? await ServerItemPlaybackHelper.ensureServerLoggedIn(appState: appState, sourceId: cfg.id),
                              let hits = try? await catalog.search(for: src, term: term),
                              !hits.isEmpty else {
                            return nil
                        }
                        return (cfg.id, cfg.name, hits)
                    }
                }
            }
            for await result in group {
                if let (id, name, hits) = result {
                    collected[id] = (name, hits)
                }
            }
        }

        guard seq == searchSeq else { return }
        remoteResults = collected
        searchingRemote = false
    }
}
