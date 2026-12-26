import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaState
import LexinemaUI
import Testing

/// Regression coverage for `[file] error: Cannot open file '7584'`: media-server entries
/// stored in the local SQLite library keep the server item id in `remote_key`, which must
/// never be opened as a local file path.
@Suite("Local Library Remote Key Regression Tests")
@MainActor
struct LocalLibraryRemoteKeyRegressionTests {
    private let movie = EntryRow(id: 10, kind: "movie", title: "Avatar", year: 2009, posterRef: "p10.jpg")

    @Test("Emby version remote_key is not turned into a local path")
    func embyRemoteKeyIsNotALocalPath() {
        let version = VersionRow(id: 30, entryId: 10, sourceId: 1, remoteKey: "7584")
        let item = ServerItemPlaybackHelper.buildLocalQueueItem(
            entry: movie,
            version: version,
            positionMs: 0,
            sourceKind: .emby,
            sourceConfigId: "emby-1"
        )

        #expect(item != nil)
        #expect(item?.target.localPath == nil)
        #expect(item?.target.url == nil)
        #expect(item?.remoteItemId == "7584")
        #expect(item?.sourceType == SourceKind.emby.wire)
        #expect(item?.sourceId == "emby-1")
    }

    @Test("Jellyfin episode rows keep placeholder targets and server wiring")
    func jellyfinEpisodeRowsKeepPlaceholderTargets() {
        let rows = [
            LibraryEntryRow(entryId: 101, kind: "episode", title: "Ep 1", indexNumber: 1, versionId: 1, sourceId: 1, remoteKey: "7584", positionMs: 12_000),
            LibraryEntryRow(entryId: 102, kind: "episode", title: "Ep 2", indexNumber: 2, versionId: 2, sourceId: 1, remoteKey: "7585", positionMs: 0),
        ]
        let queue = ServerItemPlaybackHelper.buildLocalEpisodeQueue(
            seriesTitle: "Show",
            targetEntryId: 102,
            rows: rows,
            sourceKind: .jellyfin,
            sourceConfigId: "jelly-1"
        )

        #expect(queue.items.count == 2)
        #expect(queue.startIndex == 1)
        #expect(queue.items.allSatisfy { $0.target.localPath == nil && $0.target.url == nil })
        #expect(queue.items[0].remoteItemId == "7584")
        #expect(queue.items[1].sourceType == SourceKind.jellyfin.wire)
        #expect(queue.items[1].sourceId == "jelly-1")
        #expect(queue.items[0].startPosition == 12.0)
    }

    @Test("File sources keep local paths and HTTP streams keep URLs")
    func fileSourceBehaviourUnchanged() {
        let localVersion = VersionRow(id: 31, entryId: 10, sourceId: 3, remoteKey: "/Movies/avatar.mkv")
        let localItem = ServerItemPlaybackHelper.buildLocalQueueItem(
            entry: movie,
            version: localVersion,
            positionMs: 0,
            sourceKind: .local
        )
        #expect(localItem?.target.localPath == "/Movies/avatar.mkv")
        #expect(localItem?.target.url == nil)
        #expect(localItem?.sourceType == SourceKind.local.wire)

        let httpVersion = VersionRow(id: 32, entryId: 10, sourceId: 4, remoteKey: "https://cdn.example/avatar.mp4")
        let httpItem = ServerItemPlaybackHelper.buildLocalQueueItem(
            entry: movie,
            version: httpVersion,
            positionMs: 0,
            sourceKind: .emby,
            sourceConfigId: "emby-1"
        )
        #expect(httpItem?.target.url == "https://cdn.example/avatar.mp4")
        #expect(httpItem?.target.localPath == nil)
    }

    @Test("Unknown source kind falls back to treating remote_key as a local path")
    func unknownSourceKindFallsBackToLocalPath() {
        let version = VersionRow(id: 33, entryId: 10, sourceId: 5, remoteKey: "/Movies/avatar.mkv")
        let item = ServerItemPlaybackHelper.buildLocalQueueItem(entry: movie, version: version)
        #expect(item?.target.localPath == "/Movies/avatar.mkv")
        #expect(item?.sourceType == SourceKind.local.wire)
    }
}
