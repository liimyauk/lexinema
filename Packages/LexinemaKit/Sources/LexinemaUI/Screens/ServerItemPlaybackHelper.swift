import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaSources
import LexinemaState

/// Shared queue construction, login session sync, and remote/local media actions
/// used across Home, Library, Detail, Search, Favorites, SectionItems, and Videos.
public enum ServerItemPlaybackHelper {
    // MARK: - Pure queue builders (unit-testable offline)

    /// Build a single `QueueItem` for a remote catalog item (movie or standalone video),
    /// supporting multi-version selection and optional resume position.
    public static func buildCatalogQueueItem(
        sourceId: String,
        sourceKind: SourceKind? = nil,
        item: CatalogItem,
        versionIndex: Int = 0,
        resume: Bool = true
    ) -> QueueItem {
        let selectedVersion: MediaVersion? = {
            guard !item.mediaVersions.isEmpty else { return nil }
            let clamped = min(max(versionIndex, 0), item.mediaVersions.count - 1)
            return item.mediaVersions[clamped]
        }()

        let streamURL = selectedVersion?.streamRef ?? item.streamRef
        let headers = selectedVersion?.headers ?? item.headers
        let startPosition: TimeInterval? = {
            guard resume, let ticks = item.positionTicks, ticks > 0 else { return nil }
            return TimeInterval(ticks) / 10_000_000.0
        }()

        return QueueItem(
            key: "\(sourceId):\(item.id)",
            title: item.title,
            target: StreamTarget(url: streamURL, headers: headers),
            posterUrl: item.stillUrl ?? item.posterUrl,
            sourceId: sourceId,
            remoteItemId: item.id,
            startPosition: startPosition,
            entryKind: item.type.lowercased(),
            sourceType: sourceKind?.wire,
            year: item.year,
            overview: item.overview,
            seriesId: item.seriesId,
            seriesName: item.seriesName,
            seasonNumber: item.seasonNumber,
            episodeNumber: item.episodeNumber
        )
    }

    /// Build a playback queue from a season's episode list and return the target `startIndex`.
    public static func buildEpisodeQueue(
        sourceId: String,
        sourceKind: SourceKind? = nil,
        targetEpisode: CatalogItem,
        seasonEpisodes: [CatalogItem],
        resume: Bool = true
    ) -> (items: [QueueItem], startIndex: Int) {
        let episodes = seasonEpisodes.isEmpty ? [targetEpisode] : seasonEpisodes
        let items = episodes.map { ep -> QueueItem in
            let isTarget = (ep.id == targetEpisode.id)
            let effectiveResume = isTarget ? resume : true
            let sourceItem: CatalogItem = {
                if isTarget, let pos = targetEpisode.positionTicks, pos > 0 {
                    var copy = ep
                    copy.positionTicks = pos
                    return copy
                }
                return ep
            }()
            return buildCatalogQueueItem(
                sourceId: sourceId,
                sourceKind: sourceKind,
                item: sourceItem,
                versionIndex: 0,
                resume: effectiveResume
            )
        }
        let idx = episodes.firstIndex(where: { $0.id == targetEpisode.id }) ?? 0
        return (items, idx)
    }

    /// Build a `QueueItem` from a local SQLite `EntryRow` + `VersionRow`.
    public static func buildLocalQueueItem(
        entry: EntryRow,
        version: VersionRow?,
        positionMs: Int = 0,
        seriesName: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil
    ) -> QueueItem? {
        guard let remoteKey = version?.remoteKey, !remoteKey.isEmpty else { return nil }
        let target: StreamTarget
        if remoteKey.hasPrefix("http://") || remoteKey.hasPrefix("https://") {
            target = StreamTarget(url: remoteKey)
        } else {
            target = StreamTarget(localPath: remoteKey)
        }
        let key = version?.id.map { "db:\($0)" } ?? "entry:\(entry.id ?? 0)"
        let startPosition: TimeInterval? = positionMs > 0 ? TimeInterval(positionMs) / 1000.0 : nil
        return QueueItem(
            key: key,
            title: entry.title,
            target: target,
            posterUrl: entry.posterRef,
            sourceId: version.map { "\($0.sourceId)" },
            remoteItemId: remoteKey,
            startPosition: startPosition,
            entryKind: entry.kind,
            sourceType: SourceKind.local.wire,
            year: entry.year,
            overview: entry.overview,
            seriesName: seriesName,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber
        )
    }

    /// Build a playback queue for a local series season from pre-joined `LibraryEntryRow`s.
    public static func buildLocalEpisodeQueue(
        seriesTitle: String,
        targetEntryId: Int,
        rows: [LibraryEntryRow],
        resume: Bool = true
    ) -> (items: [QueueItem], startIndex: Int) {
        var items: [QueueItem] = []
        var targetIndex = 0
        for row in rows {
            guard let remoteKey = row.remoteKey, !remoteKey.isEmpty else { continue }
            let isTarget = (row.entryId == targetEntryId)
            if isTarget { targetIndex = items.count }
            let target = (remoteKey.hasPrefix("http://") || remoteKey.hasPrefix("https://"))
                ? StreamTarget(url: remoteKey)
                : StreamTarget(localPath: remoteKey)
            let startPosition: TimeInterval? = {
                if isTarget && !resume { return nil }
                return row.positionMs > 0 ? TimeInterval(row.positionMs) / 1000.0 : nil
            }()
            items.append(QueueItem(
                key: row.versionId.map { "db:\($0)" } ?? "entry:\(row.entryId)",
                title: row.title,
                target: target,
                posterUrl: row.posterRef,
                sourceId: row.sourceId.map { "\($0)" },
                remoteItemId: remoteKey,
                startPosition: startPosition,
                entryKind: "episode",
                sourceType: SourceKind.local.wire,
                year: row.year,
                overview: row.overview,
                seriesName: seriesTitle,
                episodeNumber: row.indexNumber
            ))
        }
        return (items, targetIndex)
    }

    /// Build a playback queue from a directory listing in `BrowseView`, positioning at `selected`.
    public static func buildDirectoryQueue(
        sourceId: String,
        sourceKind: SourceKind,
        entries: [RemoteEntry],
        selected: RemoteEntry,
        openTarget: (RemoteEntry) -> StreamTarget
    ) -> (items: [QueueItem], startIndex: Int) {
        let playables = entries.filter(\.playable)
        let list = playables.contains(where: { $0.path == selected.path }) ? playables : [selected]
        let items = list.map { entry in
            QueueItem(
                key: "\(sourceId):\(entry.path)",
                title: entry.name,
                target: openTarget(entry),
                sourceId: sourceId,
                remoteItemId: entry.path,
                entryKind: "video",
                sourceType: sourceKind.wire
            )
        }
        let startIndex = list.firstIndex(where: { $0.path == selected.path }) ?? 0
        return (items, startIndex)
    }

    /// Human-readable file size formatter (e.g. `1.2 GB`).
    public static func formatByteCount(_ bytes: Int?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }

    /// Human-readable duration formatter from Emby/Jellyfin ticks (`10_000_000` ticks = 1s).
    public static func formatRuntimeTicks(_ ticks: Int?) -> String? {
        guard let ticks, ticks > 0 else { return nil }
        let totalMinutes = max(1, Int((Double(ticks) / 10_000_000.0 / 60.0).rounded()))
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        if hours > 0 {
            return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
        }
        return "\(mins)m"
    }

    // MARK: - MainActor actions wired to AppState

    @MainActor
    public static func sourceConfig(appState: AppState, sourceId: String) -> SourceConfig? {
        appState.sources.sources.first(where: { $0.id == sourceId })
    }

    /// Returns all media server sources eligible for the Home / Search views
    /// (Emby, Jellyfin, and Plex).
    public static func homeServerConfigs(from sources: [SourceConfig]) -> [SourceConfig] {
        sources.filter { $0.kind.isServer }
    }

    @MainActor
    public static func plexSource(appState: AppState, sourceId: String) async -> PlexSource? {
        guard let config = sourceConfig(appState: appState, sourceId: sourceId),
              config.kind == .plex else {
            return nil
        }
        let live = await appState.sources.ensureLiveSource(for: config)
        return live as? PlexSource
    }

    @MainActor
    public static func jellyfinSource(appState: AppState, sourceId: String) async -> JellyfinEmbySource? {
        guard let config = sourceConfig(appState: appState, sourceId: sourceId),
              config.kind == .emby || config.kind == .jellyfin else {
            return nil
        }
        let live = await appState.sources.ensureLiveSource(for: config)
        return live as? JellyfinEmbySource
    }

    @MainActor
    public static func serverSource(appState: AppState, sourceId: String) async -> (any MediaSource)? {
        guard let config = sourceConfig(appState: appState, sourceId: sourceId) else {
            return nil
        }
        return await appState.sources.ensureLiveSource(for: config)
    }

    /// Ensure an Emby/Jellyfin source is logged in, persisting fresh session tokens
    /// back into `SourcesState` and flagging `needsReauth` on 401 failures.
    @MainActor
    @discardableResult
    public static func ensureServerLoggedIn(
        appState: AppState,
        sourceId: String,
        force: Bool = false
    ) async throws -> JellyfinEmbySource? {
        guard let src = await jellyfinSource(appState: appState, sourceId: sourceId) else {
            return nil
        }
        do {
            try await src.ensureLogin(force: force)
            appState.sources.markNeedsReauth(sourceId, false)
            appState.sources.setOnlineState(sourceId, online: true)

            // Persist session token changes when a fresh login occurred.
            let freshExtra = await src.sessionExtra()
            if !freshExtra.isEmpty, var config = sourceConfig(appState: appState, sourceId: sourceId) {
                let changed = freshExtra.contains { key, value in config.extra[key] != value }
                if changed {
                    for (k, v) in freshExtra {
                        config.extra[k] = v
                    }
                    _ = try? await appState.sources.updateSource(config)
                }
            }
            return src
        } catch let authErr as JellyfinAuthException {
            appState.sources.markNeedsReauth(sourceId, true)
            appState.sources.setOnlineState(sourceId, online: false, error: authErr.message)
            throw authErr
        } catch {
            appState.sources.setOnlineState(sourceId, online: false, error: "\(error)")
            throw error
        }
    }

    /// Play a remote catalog item (expanding same-season episodes into a queue when playing an episode).
    @MainActor
    public static func playCatalogItem(
        appState: AppState,
        sourceId: String,
        item: CatalogItem,
        seasonEpisodes: [CatalogItem] = [],
        versionIndex: Int = 0,
        resume: Bool = true
    ) async {
        let kind = sourceConfig(appState: appState, sourceId: sourceId)?.kind

        if item.isEpisode {
            var episodes = seasonEpisodes
            if episodes.isEmpty, let seriesId = item.seriesId, !seriesId.isEmpty,
               let live = await serverSource(appState: appState, sourceId: sourceId) {
                let fetched = try? await withThrowingTaskGroup(of: [CatalogItem].self) { group in
                    group.addTask {
                        try await live.catalogEpisodes(parentId: seriesId, recursive: true)
                    }
                    group.addTask {
                        try await Task.sleep(nanoseconds: 2_000_000_000)
                        return []
                    }
                    let first = try await group.next() ?? []
                    group.cancelAll()
                    return first
                }
                if let fetched {
                    let sameSeason = item.seasonNumber == nil
                        ? fetched
                        : fetched.filter { $0.seasonNumber == item.seasonNumber }
                    if sameSeason.contains(where: { $0.id == item.id }) {
                        episodes = sameSeason
                    }
                }
            }
            if episodes.count > 1 {
                let queue = buildEpisodeQueue(
                    sourceId: sourceId,
                    sourceKind: kind,
                    targetEpisode: item,
                    seasonEpisodes: episodes,
                    resume: resume
                )
                appState.playbackQueue.play(items: queue.items, startIndex: queue.startIndex, openWindow: true)
                return
            }
        }

        let single = buildCatalogQueueItem(
            sourceId: sourceId,
            sourceKind: kind,
            item: item,
            versionIndex: versionIndex,
            resume: resume
        )
        appState.playbackQueue.playSingle(single, openWindow: true)
    }

    /// Play a local SQLite entry (movie or episode; for series, plays first unwatched or resuming episode).
    @MainActor
    public static func playLocalEntry(appState: AppState, entryId: Int, resume: Bool = true) {
        let media = appState.library.media
        guard let entry = media.entryById(entryId) else { return }

        if entry.kind == "series" {
            let rows = media.episodePlaybackRowsOf(entryId)
            guard !rows.isEmpty else { return }
            let target = rows.first(where: { $0.positionMs > 0 && !$0.played })
                ?? rows.first(where: { !$0.played })
                ?? rows[0]
            let queue = buildLocalEpisodeQueue(
                seriesTitle: entry.title,
                targetEntryId: target.entryId,
                rows: rows,
                resume: resume
            )
            appState.playbackQueue.play(items: queue.items, startIndex: queue.startIndex, openWindow: true)
            return
        }

        // Movie or standalone video
        let row = media.libraryRows(topLevelOnly: false, limit: 1000).first(where: { $0.entryId == entryId })
        if let remoteKey = row?.remoteKey, !remoteKey.isEmpty {
            let version = row?.versionId.flatMap { media.versionById($0) }
            let pos = resume ? (row?.positionMs ?? 0) : 0
            if let qi = buildLocalQueueItem(entry: entry, version: version, positionMs: pos) {
                appState.playbackQueue.playSingle(qi, openWindow: true)
            }
        }
    }

    /// Toggle favorite on a remote Emby/Jellyfin item and invalidate catalog caches.
    @MainActor
    @discardableResult
    public static func toggleFavorite(
        appState: AppState,
        sourceId: String,
        item: CatalogItem,
        desiredFavorite: Bool? = nil
    ) async -> Bool? {
        guard let src = await jellyfinSource(appState: appState, sourceId: sourceId),
              let rowId = appState.sources.rowId(for: sourceId) else {
            return nil
        }
        let next = desiredFavorite ?? !item.favorite
        do {
            let confirmed = try await appState.library.toggleFavorite(
                remoteSource: src,
                sourceRowId: rowId,
                remoteItemId: item.id,
                favorite: next
            )
            await appState.sources.invalidateCatalog(sourceId: sourceId)
            return confirmed
        } catch {
            return nil
        }
    }

    /// Toggle played flag on a remote Emby/Jellyfin/Plex item and invalidate catalog caches.
    @MainActor
    @discardableResult
    public static func togglePlayed(
        appState: AppState,
        sourceId: String,
        item: CatalogItem,
        desiredPlayed: Bool? = nil
    ) async -> Bool? {
        let next = desiredPlayed ?? !item.played
        if let plex = await plexSource(appState: appState, sourceId: sourceId) {
            do {
                try await plex.setPlayed(itemId: item.id, played: next)
                await appState.sources.invalidateCatalog(sourceId: sourceId)
                return next
            } catch {
                return nil
            }
        }
        guard let src = await jellyfinSource(appState: appState, sourceId: sourceId) else {
            return nil
        }
        do {
            let confirmed = try await appState.library.togglePlayed(
                remoteSource: src,
                remoteItemId: item.id,
                played: next
            )
            await appState.sources.invalidateCatalog(sourceId: sourceId)
            return confirmed
        } catch {
            return nil
        }
    }

    /// Hide a remote item from Continue Watching.
    @MainActor
    @discardableResult
    public static func removeFromContinueWatching(
        appState: AppState,
        sourceId: String,
        item: CatalogItem
    ) async -> Bool {
        guard let src = await jellyfinSource(appState: appState, sourceId: sourceId) else {
            return false
        }
        do {
            try await appState.library.mediaItemActions.removeFromContinueWatching(
                source: src,
                itemId: item.id
            )
            await appState.sources.invalidateCatalog(sourceId: sourceId)
            return true
        } catch {
            return false
        }
    }

    /// Open a local or remote `QueueItem` from Favorites / Videos / Search.
    @MainActor
    public static func playQueueItem(appState: AppState, item: QueueItem) async {
        // If placeholder remote item without URL, fetch detail first to build direct stream URL.
        if item.target.url == nil && item.target.localPath == nil,
           let sourceId = item.sourceId,
           let remoteItemId = item.remoteItemId,
           let src = await serverSource(appState: appState, sourceId: sourceId),
           let detail = try? await src.itemDetail(itemId: remoteItemId) {
            await playCatalogItem(appState: appState, sourceId: sourceId, item: detail.item, resume: true)
            return
        }
        appState.playbackQueue.playSingle(item, openWindow: true)
    }
}
