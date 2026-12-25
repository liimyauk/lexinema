import LexinemaCore
import LexinemaDatabase
import LexinemaSources
import LexinemaState
import SwiftUI

/// File-source directory browser (Local / SMB / FTP / WebDAV / NFS) with
/// persistent `file_browser_preferences` (grid/list, flat mode, sort, order).
public struct BrowseView: View {
    @Environment(\.lexTheme) private var theme

    public let appState: AppState
    public let initialSourceId: String?
    public let initialPath: String
    public let onBack: (() -> Void)?

    @State private var sourceId: String?
    @State private var currentPath: String
    @State private var entries: [RemoteEntry] = []
    @State private var prefs = FileBrowserPreferences(sourceId: 0)
    @State private var isLoading = false
    @State private var errorMessage = ""

    private static let flatLimit = 2000

    private let gridColumns = [
        GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 14, alignment: .top),
    ]

    public init(
        appState: AppState,
        initialSourceId: String? = nil,
        initialPath: String = "",
        onBack: (() -> Void)? = nil
    ) {
        self.appState = appState
        self.initialSourceId = initialSourceId
        self.initialPath = initialPath
        self.onBack = onBack
        self._sourceId = State(initialValue: initialSourceId)
        self._currentPath = State(initialValue: initialPath)
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    private var activeConfig: SourceConfig? {
        guard let sourceId else { return appState.sources.fileSources.first }
        return appState.sources.sources.first(where: { $0.id == sourceId })
    }

    private var breadcrumbs: [(label: String, path: String)] {
        var out: [(label: String, path: String)] = [(isZh ? "根目录" : "Root", "")]
        let trimmed = currentPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return out }
        var acc = ""
        for part in trimmed.split(separator: "/") {
            acc = acc.isEmpty ? String(part) : "\(acc)/\(part)"
            if currentPath.hasPrefix("/") {
                out.append((String(part), "/\(acc)"))
            } else {
                out.append((String(part), acc))
            }
        }
        return out
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            pathBar

            if !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(LexType.footnote)
                    .foregroundStyle(LexTheme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, LexSpace.gutter)
                    .padding(.bottom, 6)
            }

            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                EmptyStateView(
                    systemImage: "folder",
                    title: S.noVideosInDir
                )
            } else if prefs.layout == "list" {
                listView
            } else {
                gridView
            }
        }
        .background(theme.palette.background)
        .toolbar(.hidden, for: .automatic)
        .task(id: sourceId ?? initialSourceId ?? "") {
            let resolved = sourceId ?? initialSourceId ?? appState.sources.fileSources.first?.id
            if let resolved {
                sourceId = resolved
                loadPreferences(for: resolved)
                await refresh()
            }
        }
    }

    // MARK: - Header & Breadcrumb Bar

    private var header: some View {
        HStack(spacing: 12) {
            if let onBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.palette.textPrimary)
                        .frame(width: 34, height: 34)
                        .lexinemaCircleButtonSurface(theme: theme)
                }
                .buttonStyle(.plain)
                .help(S.back)
            }

            Text(activeConfig?.name ?? S.fileSources)
                .font(LexType.title)
                .foregroundStyle(theme.palette.textPrimary)
                .lineLimit(1)

            Spacer()

            if appState.sources.fileSources.count > 1 {
                Picker("", selection: Binding(
                    get: { sourceId ?? "" },
                    set: { next in
                        sourceId = next
                        currentPath = ""
                        loadPreferences(for: next)
                        Task { await refresh() }
                    }
                )) {
                    ForEach(appState.sources.fileSources, id: \.id) { cfg in
                        Text(cfg.name).tag(cfg.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
            }
        }
        .padding(.horizontal, LexSpace.gutter)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    private var pathBar: some View {
        HStack(spacing: 8) {
            Button {
                navigateUp()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .disabled(currentPath.isEmpty || prefs.folderView)
            .foregroundStyle((currentPath.isEmpty || prefs.folderView) ? theme.palette.textTertiary : theme.palette.textPrimary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    if prefs.folderView {
                        Text(S.flatAllFiles)
                            .font(LexType.footnote.weight(.medium))
                            .foregroundStyle(theme.palette.textSecondary)
                    } else {
                        ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { idx, crumb in
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(theme.palette.textTertiary)
                            }
                            Button {
                                currentPath = crumb.path
                                Task { await refresh() }
                            } label: {
                                Text(crumb.label)
                                    .font(LexType.footnote.weight(idx == breadcrumbs.count - 1 ? .semibold : .regular))
                                    .foregroundStyle(idx == breadcrumbs.count - 1 ? theme.palette.textPrimary : theme.palette.textSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Spacer(minLength: 6)

            // View & Sort menu persisted to SQLite file_browser_preferences
            Menu {
                Button {
                    savePrefs(prefs.copyWith(layout: prefs.layout == "grid" ? "list" : "grid"))
                } label: {
                    Label(
                        prefs.layout == "grid" ? S.viewAsList : S.viewAsGrid,
                        systemImage: prefs.layout == "grid" ? "list.bullet" : "square.grid.2x2"
                    )
                }
                Button {
                    savePrefs(prefs.copyWith(folderView: !prefs.folderView))
                    Task { await refresh() }
                } label: {
                    if prefs.folderView {
                        Label(isZh ? "平铺所有文件" : "Flat File View", systemImage: "checkmark")
                    } else {
                        Text(isZh ? "平铺所有文件" : "Flat File View")
                    }
                }
                Divider()
                ForEach([("name", isZh ? "名称" : "Name"), ("size", isZh ? "大小" : "Size"), ("date", isZh ? "修改时间" : "Modified")], id: \.0) { key, label in
                    Button {
                        savePrefs(prefs.copyWith(sort: key))
                        entries = sorted(entries)
                    } label: {
                        if prefs.sort == key {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
                Divider()
                Button {
                    savePrefs(prefs.copyWith(sortDescending: !prefs.sortDescending))
                    entries = sorted(entries)
                } label: {
                    if prefs.sortDescending {
                        Label(isZh ? "降序" : "Descending", systemImage: "checkmark")
                    } else {
                        Text(isZh ? "降序" : "Descending")
                    }
                }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.palette.textPrimary)
                    .frame(width: 26, height: 26)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(S.viewMenu)

            Button {
                Task { await refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.palette.textSecondary)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .help(S.refresh)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                .fill(theme.palette.card)
                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(theme.palette.divider, lineWidth: 0.75))
        )
        .padding(.horizontal, LexSpace.gutter)
        .padding(.bottom, 10)
    }

    // MARK: - Grid & List Views

    private var gridView: some View {
        ScrollView(.vertical) {
            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 14) {
                ForEach(entries, id: \.path) { entry in
                    fileGridCard(entry)
                }
            }
            .padding(.horizontal, LexSpace.gutter)
            .padding(.vertical, LexSpace.sm)
            .padding(.bottom, LexSpace.xxl)
        }
    }

    private func fileGridCard(_ entry: RemoteEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                    .fill(theme.palette.card)
                    .overlay(
                        RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                            .strokeBorder(theme.glassBorder, lineWidth: theme.cardBorderWidth)
                    )
                Image(systemName: entry.isDir ? "folder.fill" : (entry.playable ? "play.rectangle.fill" : "doc.fill"))
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(entry.isDir ? theme.accent : (entry.playable ? theme.palette.textPrimary : theme.palette.textTertiary))
            }
            .aspectRatio(16.0 / 10.0, contentMode: .fit)

            Text(entry.name)
                .font(LexType.body.weight(.medium))
                .foregroundStyle(theme.palette.textPrimary)
                .lineLimit(2)
            if let sizeText = ServerItemPlaybackHelper.formatByteCount(entry.size) {
                Text(sizeText)
                    .font(LexType.tabularCaption)
                    .foregroundStyle(theme.palette.textSecondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await open(entry) }
        }
        .contextMenu { entryContextMenu(entry) }
    }

    private var listView: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 4) {
                ForEach(entries, id: \.path) { entry in
                    HStack(spacing: 12) {
                        Image(systemName: entry.isDir ? "folder.fill" : (entry.playable ? "play.rectangle.fill" : "doc.fill"))
                            .font(.system(size: 16))
                            .foregroundStyle(entry.isDir ? theme.accent : (entry.playable ? theme.palette.textPrimary : theme.palette.textTertiary))
                            .frame(width: 24)
                        Text(entry.name)
                            .font(LexType.body)
                            .foregroundStyle(theme.palette.textPrimary)
                            .lineLimit(1)
                        Spacer()
                        if let sizeText = ServerItemPlaybackHelper.formatByteCount(entry.size) {
                            Text(sizeText)
                                .font(LexType.tabularCaption)
                                .foregroundStyle(theme.palette.textSecondary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                            .fill(theme.palette.card.opacity(0.6))
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        Task { await open(entry) }
                    }
                    .contextMenu { entryContextMenu(entry) }
                }
            }
            .padding(.horizontal, LexSpace.gutter)
            .padding(.bottom, LexSpace.xxl)
        }
    }

    @ViewBuilder
    private func entryContextMenu(_ entry: RemoteEntry) -> some View {
        if entry.isDir {
            Button(S.openFolder) {
                Task { await open(entry) }
            }
        } else if entry.playable {
            Button(isZh ? "播放" : "Play") {
                Task { await open(entry) }
            }
            Button(isZh ? "加入播放队列" : "Add to Queue") {
                Task { await enqueueOnly(entry) }
            }
        }
        if activeConfig?.kind == .local {
            Divider()
            Button(S.revealInFileManager) {
                appState.library.revealInFinder(path: entry.path)
            }
        }
    }

    // MARK: - Data & Navigation

    private func loadPreferences(for sourceId: String) {
        guard let rowId = appState.sources.rowId(for: sourceId) else { return }
        prefs = appState.sources.repository.preferences(rowId)
    }

    private func savePrefs(_ next: FileBrowserPreferences) {
        prefs = next
        guard let sourceId, let rowId = appState.sources.rowId(for: sourceId) else { return }
        let persisted = FileBrowserPreferences(
            sourceId: rowId,
            folderView: next.folderView,
            layout: next.layout,
            sort: next.sort,
            sortDescending: next.sortDescending
        )
        appState.sources.repository.savePreferences(persisted)
    }

    private func navigateUp() {
        guard !currentPath.isEmpty else { return }
        if let lastSlash = currentPath.lastIndex(of: "/") {
            let prefix = String(currentPath[..<lastSlash])
            currentPath = prefix.isEmpty ? "" : prefix
        } else {
            currentPath = ""
        }
        Task { await refresh() }
    }

    private func refresh() async {
        guard let config = activeConfig else { return }
        isLoading = true
        errorMessage = ""
        defer { isLoading = false }

        do {
            let live = await appState.sources.ensureLiveSource(for: config)
            let fetched: [RemoteEntry]
            if prefs.folderView {
                fetched = try await listFlat(source: live)
            } else {
                fetched = try await live.list(currentPath)
            }
            entries = sorted(fetched)
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func listFlat(source: any MediaSource) async throws -> [RemoteEntry] {
        var out: [RemoteEntry] = []
        var queue = [currentPath]
        while !queue.isEmpty && out.count < Self.flatLimit {
            let dir = queue.removeFirst()
            let children = try await source.list(dir)
            for entry in children {
                if entry.isDir {
                    queue.append(entry.path)
                } else if entry.playable {
                    out.append(entry)
                    if out.count >= Self.flatLimit { break }
                }
            }
        }
        return out
    }

    private func sorted(_ list: [RemoteEntry]) -> [RemoteEntry] {
        let desc = prefs.sortDescending
        return list.sorted { a, b in
            if a.isDir != b.isDir {
                return a.isDir
            }
            switch prefs.sort {
            case "size":
                let sa = a.size ?? -1
                let sb = b.size ?? -1
                if sa != sb { return desc ? sa > sb : sa < sb }
            default:
                break
            }
            let cmp = a.name.localizedCaseInsensitiveCompare(b.name)
            return desc ? cmp == .orderedDescending : cmp == .orderedAscending
        }
    }

    private func open(_ entry: RemoteEntry) async {
        if entry.isDir {
            currentPath = entry.path
            await refresh()
            return
        }
        guard entry.playable, let config = activeConfig else { return }
        let live = await appState.sources.ensureLiveSource(for: config)

        // For remote file sources (SMB / NFS / FTP / WebDAV), only open the clicked
        // entry to avoid allocating dozens/hundreds of FileBridge handles at once.
        guard config.kind == .local else {
            do {
                let target = try await live.openEntry(entry)
                let item = QueueItem(
                    key: "\(config.id):\(entry.path)",
                    title: entry.name,
                    target: target,
                    sourceId: config.id,
                    remoteItemId: entry.path,
                    entryKind: "video",
                    sourceType: config.kind.wire
                )
                appState.playbackQueue.playSingle(item, openWindow: true)
            } catch {
                errorMessage = S.openFailed(error: "\(error)")
            }
            return
        }

        // Local filesystem: zero network overhead, so queue the full directory.
        var targetsByPath: [String: StreamTarget] = [:]
        let playables = entries.filter(\.playable)
        let list = playables.contains(where: { $0.path == entry.path }) ? playables : [entry]
        for item in list {
            targetsByPath[item.path] = (try? await live.openEntry(item)) ?? StreamTarget(localPath: item.path)
        }
        let queue = ServerItemPlaybackHelper.buildDirectoryQueue(
            sourceId: config.id,
            sourceKind: config.kind,
            entries: entries,
            selected: entry,
            openTarget: { targetsByPath[$0.path] ?? StreamTarget(localPath: $0.path) }
        )
        appState.playbackQueue.play(items: queue.items, startIndex: queue.startIndex, openWindow: true)
    }

    private func enqueueOnly(_ entry: RemoteEntry) async {
        guard entry.playable, let config = activeConfig else { return }
        do {
            let live = await appState.sources.ensureLiveSource(for: config)
            let target = try await live.openEntry(entry)
            appState.playbackQueue.append(QueueItem(
                key: "\(config.id):\(entry.path)",
                title: entry.name,
                target: target,
                sourceId: config.id,
                remoteItemId: entry.path,
                entryKind: "video",
                sourceType: config.kind.wire
            ))
        } catch {
            errorMessage = S.openFailed(error: "\(error)")
        }
    }
}
