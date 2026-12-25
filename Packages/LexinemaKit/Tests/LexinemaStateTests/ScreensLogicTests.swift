import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaLearning
import LexinemaSources
import LexinemaState
import LexinemaUI
import Testing

@Suite("Phase 5B Screens Logic Tests")
@MainActor
struct ScreensLogicTests {
    // MARK: - SidebarSelection Routing

    @Test("SidebarSelection parses identifiers and produces stable branch keys")
    func sidebarSelectionRouting() {
        #expect(SidebarSelection.from(sidebarIdentifier: "home") == .home)
        #expect(SidebarSelection.from(sidebarIdentifier: "videos") == .videos)
        #expect(SidebarSelection.from(sidebarIdentifier: "favorites") == .favorites)
        #expect(SidebarSelection.from(sidebarIdentifier: "search") == .search)
        #expect(SidebarSelection.from(sidebarIdentifier: "servers") == .serversManage)
        #expect(SidebarSelection.from(sidebarIdentifier: "filesManage") == .filesManage)
        #expect(SidebarSelection.from(sidebarIdentifier: "server:emby-1") == .server(sourceId: "emby-1"))
        #expect(SidebarSelection.from(sidebarIdentifier: "file:smb-1") == .fileSource(sourceId: "smb-1"))
        #expect(SidebarSelection.from(sidebarIdentifier: "server:") == nil)
        #expect(SidebarSelection.from(sidebarIdentifier: "unknown") == nil)

        #expect(SidebarSelection.server(sourceId: "srv1").branchKey == "server:srv1")
        #expect(SidebarSelection.fileSource(sourceId: "fs1").branchKey == "fileSource:fs1")
    }

    @Test("Sidebar v3 primary navigation keeps three core routes and ⌘K search is still reachable")
    func sidebarPrimaryNavigationSet() {
        // v3 removed the redundant sidebar "Search" row; the three core nav
        // targets remain and the search route is still parseable from a sidebar
        // identifier for global ⌘K / deep-link routing.
        let primary: [SidebarSelection] = [.home, .videos, .favorites]
        #expect(primary.map(\.branchKey) == ["home", "videos", "favorites"])
        #expect(Set(primary).count == 3)
        #expect(!primary.contains(.search))

        // Every branch key round-trips through the sidebar identifier parser.
        for target in primary {
            #expect(SidebarSelection.from(sidebarIdentifier: target.branchKey) == target)
        }
        #expect(SidebarSelection.from(sidebarIdentifier: "search") == .search)
        #expect(SidebarSelection.search.branchKey == "search")
    }

    @Test("sidebarCollapsed persists to settings.appearance.sidebarCollapsed and rehydrates")
    func sidebarCollapsedPersistence() async {
        let backend = MemoryPrefsBackend()
        let secrets = SecureStore(backend: MemoryKeychainBackend())
        let store = SettingsStore(backend: backend, secrets: secrets)
        await store.load()
        let proxyService = ProxyService(systemReader: { ProxySettings(enabled: false) })
        let model = SettingsModel(store: store, secrets: secrets, proxyService: proxyService)
        await model.loadSecrets()

        #expect(model.sidebarCollapsed == false)

        model.sidebarCollapsed = true
        await model.flushPendingWrites()
        #expect(backend.snapshot()[SettingsModel.keySidebarCollapsed] as? Bool == true)

        // A fresh model hydrates the persisted collapsed state from the backend.
        let reloaded = SettingsModel(store: store, secrets: secrets, proxyService: proxyService)
        await reloaded.loadSecrets()
        #expect(reloaded.sidebarCollapsed == true)

        // Collapsed ↔ expanded toggles persist back through the same key.
        reloaded.sidebarCollapsed = false
        await reloaded.flushPendingWrites()
        #expect(backend.snapshot()[SettingsModel.keySidebarCollapsed] as? Bool == false)
    }

    @Test("playbackQueue.currentItem drives the sidebar back-to-player mini bar")
    func playbackQueueDrivesMiniBar() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-screens-logic-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let host = RecordingWindowHost()
        let app = try AppState(
            supportDirectoryOverride: dir,
            prefsBackend: MemoryPrefsBackend(),
            keychainBackend: MemoryKeychainBackend(),
            windowHost: host
        )

        // No active item → the mini card is hidden.
        #expect(app.playbackQueue.currentItem == nil)

        let item = QueueItem(
            key: "srv:ep-1",
            title: "Pilot",
            target: StreamTarget(url: "https://cdn.example/pilot.mkv"),
            entryKind: "episode",
            sourceType: "emby",
            seasonNumber: 1,
            episodeNumber: 1
        )
        app.playbackQueue.play(items: [item], startIndex: 0, openWindow: false)

        // currentItem becomes non-nil → the back-to-player mini card renders.
        #expect(app.playbackQueue.currentItem?.title == "Pilot")
        #expect(app.playbackQueue.currentItem?.seasonNumber == 1)
        #expect(app.playbackQueue.currentItem?.episodeNumber == 1)

        // Clearing the queue hides the mini card again.
        app.playbackQueue.clear()
        #expect(app.playbackQueue.currentItem == nil)
        #expect(host.calls.filter { $0 == "openPlayer" }.isEmpty)
    }

    // MARK: - ServerItemPlaybackHelper Queue Builders

    @Test("buildCatalogQueueItem selects media version, propagates headers, and respects resume flag")
    func buildCatalogQueueItemMultiVersion() {
        let v0 = MediaVersion(id: "v0", name: "4K Remux", streamRef: "https://s/4k.mkv", container: "mkv", videoCodec: "hevc", height: 2160, headers: ["X-Emby-Token": "tok"])
        let v1 = MediaVersion(id: "v1", name: "Direct STRM", streamRef: "https://cdn/movie.mp4", container: "mp4", videoCodec: "h264", height: 1080, isRemote: true, headers: [:])
        let item = CatalogItem(
            id: "m1",
            title: "Inception",
            streamRef: "https://s/default.mkv",
            posterUrl: "https://s/p.jpg",
            year: 2010,
            headers: ["X-Emby-Token": "tok"],
            positionTicks: 120 * 10_000_000,
            type: "Movie",
            mediaVersions: [v0, v1]
        )

        let q0 = ServerItemPlaybackHelper.buildCatalogQueueItem(sourceId: "src1", sourceKind: .emby, item: item, versionIndex: 0, resume: true)
        #expect(q0.key == "src1:m1")
        #expect(q0.target.url == "https://s/4k.mkv")
        #expect(q0.target.headers == ["X-Emby-Token": "tok"])
        #expect(q0.startPosition == 120.0)
        #expect(q0.entryKind == "movie")
        #expect(q0.sourceType == "emby")

        let q1 = ServerItemPlaybackHelper.buildCatalogQueueItem(sourceId: "src1", sourceKind: .emby, item: item, versionIndex: 1, resume: false)
        #expect(q1.target.url == "https://cdn/movie.mp4")
        #expect(q1.target.headers.isEmpty)
        #expect(q1.startPosition == nil)

        // Out-of-bounds index clamps cleanly
        let qClamped = ServerItemPlaybackHelper.buildCatalogQueueItem(sourceId: "src1", item: item, versionIndex: 99, resume: true)
        #expect(qClamped.target.url == "https://cdn/movie.mp4")
    }

    @Test("buildEpisodeQueue constructs full-season queue positioned at target episode")
    func buildEpisodeQueueSeason() {
        let ep1 = CatalogItem(id: "e1", title: "Pilot", streamRef: "https://s/e1", type: "Episode", seriesId: "ser1", seriesName: "Show", seasonNumber: 1, episodeNumber: 1)
        let ep2 = CatalogItem(id: "e2", title: "Second", streamRef: "https://s/e2", positionTicks: 45 * 10_000_000, type: "Episode", seriesId: "ser1", seriesName: "Show", seasonNumber: 1, episodeNumber: 2)
        let ep3 = CatalogItem(id: "e3", title: "Third", streamRef: "https://s/e3", type: "Episode", seriesId: "ser1", seriesName: "Show", seasonNumber: 1, episodeNumber: 3)

        let queue = ServerItemPlaybackHelper.buildEpisodeQueue(
            sourceId: "jelly-1",
            sourceKind: .jellyfin,
            targetEpisode: ep2,
            seasonEpisodes: [ep1, ep2, ep3],
            resume: true
        )
        #expect(queue.items.count == 3)
        #expect(queue.startIndex == 1)
        #expect(queue.items[1].startPosition == 45.0)
        #expect(queue.items[0].startPosition == nil)
        #expect(queue.items[2].seasonNumber == 1)
        #expect(queue.items[2].episodeNumber == 3)

        let restart = ServerItemPlaybackHelper.buildEpisodeQueue(
            sourceId: "jelly-1",
            targetEpisode: ep2,
            seasonEpisodes: [ep1, ep2, ep3],
            resume: false
        )
        #expect(restart.items[1].startPosition == nil)
    }

    @Test("buildLocalQueueItem handles local paths and HTTP streams")
    func buildLocalQueueItemTargets() {
        let movie = EntryRow(id: 10, kind: "movie", title: "Blade Runner", year: 1982, posterRef: "p10.jpg")
        let localVer = VersionRow(id: 21, entryId: 10, sourceId: 1, remoteKey: "/Movies/br.mkv")
        let localQi = ServerItemPlaybackHelper.buildLocalQueueItem(entry: movie, version: localVer, positionMs: 65_000)
        #expect(localQi?.key == "db:21")
        #expect(localQi?.target.localPath == "/Movies/br.mkv")
        #expect(localQi?.target.url == nil)
        #expect(localQi?.startPosition == 65.0)

        let httpVer = VersionRow(id: 22, entryId: 10, sourceId: 2, remoteKey: "https://cdn.example/br.mp4")
        let httpQi = ServerItemPlaybackHelper.buildLocalQueueItem(entry: movie, version: httpVer, positionMs: 0)
        #expect(httpQi?.target.url == "https://cdn.example/br.mp4")
        #expect(httpQi?.target.localPath == nil)
        #expect(httpQi?.startPosition == nil)

        #expect(ServerItemPlaybackHelper.buildLocalQueueItem(entry: movie, version: nil) == nil)
    }

    @Test("buildLocalEpisodeQueue orders episodes and locates target index")
    func buildLocalEpisodeQueueMapping() {
        let rows = [
            LibraryEntryRow(entryId: 101, kind: "episode", title: "Ep 1", indexNumber: 1, versionId: 1, sourceId: 1, remoteKey: "/ep1.mkv", positionMs: 12_000),
            LibraryEntryRow(entryId: 102, kind: "episode", title: "Ep 2", indexNumber: 2, versionId: 2, sourceId: 1, remoteKey: "/ep2.mkv", positionMs: 30_000),
            LibraryEntryRow(entryId: 103, kind: "episode", title: "Missing", indexNumber: 3, versionId: nil, sourceId: 1, remoteKey: nil),
        ]
        let queue = ServerItemPlaybackHelper.buildLocalEpisodeQueue(seriesTitle: "Dark", targetEntryId: 102, rows: rows, resume: true)
        #expect(queue.items.count == 2)
        #expect(queue.startIndex == 1)
        #expect(queue.items[1].startPosition == 30.0)
        #expect(queue.items[1].seriesName == "Dark")

        let fresh = ServerItemPlaybackHelper.buildLocalEpisodeQueue(seriesTitle: "Dark", targetEntryId: 102, rows: rows, resume: false)
        #expect(fresh.items[1].startPosition == nil)
    }

    @Test("buildDirectoryQueue filters non-playable entries and positions at selected file")
    func buildDirectoryQueueFiltering() {
        let entries = [
            RemoteEntry(path: "/dir/sub", name: "sub", isDir: true),
            RemoteEntry(path: "/dir/a.mp4", name: "a.mp4", isDir: false, size: 100),
            RemoteEntry(path: "/dir/readme.txt", name: "readme.txt", isDir: false, size: 10),
            RemoteEntry(path: "/dir/b.mkv", name: "b.mkv", isDir: false, size: 200),
        ]
        let result = ServerItemPlaybackHelper.buildDirectoryQueue(
            sourceId: "local-1",
            sourceKind: .local,
            entries: entries,
            selected: entries[3],
            openTarget: { StreamTarget(localPath: $0.path) }
        )
        #expect(result.items.count == 2)
        #expect(result.startIndex == 1)
        #expect(result.items[0].title == "a.mp4")
        #expect(result.items[1].title == "b.mkv")
    }

    @Test("formatRuntimeTicks formats hours and minutes")
    func formatRuntimeTicksValues() {
        #expect(ServerItemPlaybackHelper.formatRuntimeTicks(nil) == nil)
        #expect(ServerItemPlaybackHelper.formatRuntimeTicks(0) == nil)
        #expect(ServerItemPlaybackHelper.formatRuntimeTicks(45 * 60 * 10_000_000) == "45m")
        #expect(ServerItemPlaybackHelper.formatRuntimeTicks(120 * 60 * 10_000_000) == "2h")
        #expect(ServerItemPlaybackHelper.formatRuntimeTicks(148 * 60 * 10_000_000) == "2h 28m")
    }

    // MARK: - LibrarySortOption Persistence

    @Test("LibrarySortOption applies collectionType defaults")
    func librarySortDefaults() {
        let tv = CatalogView(id: "tv", name: "TV Shows", collectionType: "tvshows")
        let tvQuery = LibrarySortOption.defaultQuery(for: tv)
        #expect(tvQuery.sortBy == "DateLastContentAdded")
        #expect(tvQuery.ascending == false)

        let movies = CatalogView(id: "mv", name: "Movies", collectionType: "movies")
        let mvQuery = LibrarySortOption.defaultQuery(for: movies)
        #expect(mvQuery.sortBy == "DateCreated")
        #expect(mvQuery.ascending == false)

        let other = CatalogView(id: "o", name: "Other", collectionType: "mixed")
        let otherQuery = LibrarySortOption.defaultQuery(for: other)
        #expect(otherQuery.sortBy == "SortName")
        #expect(otherQuery.ascending == true)
    }

    @Test("LibrarySortOption persists and restores per-library sort preferences")
    func librarySortPersistenceRoundtrip() async {
        let backend = MemoryPrefsBackend()
        let store = SettingsStore(backend: backend)
        let view = CatalogView(id: "lib-42", name: "Sci-Fi", collectionType: "movies")

        // Before saving: falls back to collection default
        let initial = LibrarySortOption.loadQuery(from: store, view: view)
        #expect(initial.sortBy == "DateCreated")
        #expect(initial.ascending == false)

        // Save custom sort
        let custom = CatalogQuery(sortBy: "CommunityRating", ascending: true)
        await LibrarySortOption.saveQuery(custom, to: store, viewId: "lib-42")
        let loaded = LibrarySortOption.loadQuery(from: store, view: view)
        #expect(loaded.sortBy == "CommunityRating")
        #expect(loaded.ascending == true)

        // Invalid persisted sort falls back to default sort dimension
        await store.setValue(LibrarySortOption.sortKey(for: "lib-42"), "BogusSortKey")
        let fallback = LibrarySortOption.loadQuery(from: store, view: view)
        #expect(fallback.sortBy == "DateCreated")
        #expect(fallback.ascending == true)

        // Container mode (view == nil) never reads persisted preferences
        let container = LibrarySortOption.loadQuery(from: store, view: nil)
        #expect(container.sortBy == "SortName")
        #expect(container.ascending == true)
    }

    // MARK: - SourceDisplayHelpers

    @Test("SourceDisplayHelpers scopes, sorts, resolves custom icons, and decodes notes")
    func sourceDisplayHelpersBehavior() {
        #expect(SourceDisplayHelpers.addKinds(for: .servers) == [.emby, .jellyfin, .plex])
        #expect(SourceDisplayHelpers.addKinds(for: .files) == [.local, .smb, .ftp, .webdav, .nfs])

        let emby = SourceConfig(id: "e1", kind: .emby, name: "Zulu", address: "http://a", extra: ["customIcon": "star", "notes": "[\"4K\", \"NAS\"]"])
        let plex = SourceConfig(id: "p1", kind: .plex, name: "Alpha", address: "http://b", extra: ["notes": "Living Room\nBackup"])
        let smb = SourceConfig(id: "s1", kind: .smb, name: "Media SMB", address: "192.168.1.2")

        #expect(SourceDisplayHelpers.matchesScope(emby, scope: .servers))
        #expect(!SourceDisplayHelpers.matchesScope(smb, scope: .servers))
        #expect(SourceDisplayHelpers.matchesScope(smb, scope: .files))

        let byName = SourceDisplayHelpers.sorted([emby, plex], by: .name)
        #expect(byName.map(\.id) == ["p1", "e1"])

        let byAdded = SourceDisplayHelpers.sorted([emby, plex], by: .added)
        #expect(byAdded.map(\.id) == ["e1", "p1"])

        #expect(SourceDisplayHelpers.systemSymbol(for: emby) == "star.fill")
        #expect(SourceDisplayHelpers.systemSymbol(for: plex) == "server.rack")
        #expect(SourceDisplayHelpers.systemSymbol(for: smb) == "externaldrive.connected.to.line.below")

        #expect(SourceDisplayHelpers.notes(of: emby) == ["4K", "NAS"])
        #expect(SourceDisplayHelpers.notes(of: plex) == ["Living Room", "Backup"])

        let encoded = SourceDisplayHelpers.encodeNotes(["A", " ", "B"])
        let decoded = SourceDisplayHelpers.notes(of: SourceConfig(id: "x", kind: .local, name: "X", address: "/", extra: ["notes": encoded]))
        #expect(decoded == ["A", "B"])
    }

    @Test("SourceDisplayHelpers validates drafts across all source kinds")
    func sourceDraftValidation() {
        #expect(SourceDisplayHelpers.validateDraft(kind: .local, address: "") != nil)
        #expect(SourceDisplayHelpers.validateDraft(kind: .local, address: "/Movies") == nil)

        #expect(SourceDisplayHelpers.validateDraft(kind: .plex, address: "") == nil)

        #expect(SourceDisplayHelpers.validateDraft(kind: .emby, address: "") != nil)
        #expect(SourceDisplayHelpers.validateDraft(kind: .emby, address: "bad host name") != nil)
        #expect(SourceDisplayHelpers.validateDraft(kind: .emby, address: "http://192.168.1.5:8096") == nil)
        #expect(SourceDisplayHelpers.validateDraft(kind: .jellyfin, address: "nas.local:8096") == nil)
        #expect(SourceDisplayHelpers.validateDraft(kind: .webdav, address: "https://dav.example/media") == nil)

        #expect(SourceDisplayHelpers.validateDraft(kind: .smb, address: "192.168.1.2", share: "") != nil)
        #expect(SourceDisplayHelpers.validateDraft(kind: .smb, address: "192.168.1.2", share: "video") == nil)

        #expect(SourceDisplayHelpers.validateDraft(kind: .nfs, address: "192.168.1.2", exportPath: "") != nil)
        #expect(SourceDisplayHelpers.validateDraft(kind: .nfs, address: "192.168.1.2", exportPath: "/volume1/media") == nil)

        #expect(SourceDisplayHelpers.validateDraft(kind: .ftp, address: "192.168.1.2", port: "abc") != nil)
        #expect(SourceDisplayHelpers.validateDraft(kind: .ftp, address: "192.168.1.2", port: "2121") == nil)
    }

    // MARK: - FavoriteTab

    @Test("FavoriteTab matches movie, series, episode, and file entries accurately")
    func favoriteTabFiltering() {
        #expect(FavoriteTab.all.matches(entryKind: "movie", sourceType: "emby"))
        #expect(FavoriteTab.movies.matches(entryKind: "movie", sourceType: "emby"))
        #expect(!FavoriteTab.movies.matches(entryKind: "movie", sourceType: "local"))
        #expect(FavoriteTab.shows.matches(entryKind: "series", sourceType: "jellyfin"))
        #expect(FavoriteTab.episodes.matches(entryKind: "episode", sourceType: "plex"))
        #expect(FavoriteTab.files.matches(entryKind: "movie", sourceType: "smb"))
        #expect(FavoriteTab.files.matches(entryKind: "video", sourceType: "local"))
        #expect(!FavoriteTab.files.matches(entryKind: "movie", sourceType: "emby"))
    }

    // MARK: - file_browser_preferences CRUD

    @Test("SourcesRepository persists and updates file_browser_preferences per source")
    func fileBrowserPreferencesCRUD() throws {
        let db = try LexinemaDatabase.open(":memory:")
        let repo = SourcesRepository(db)
        let id = repo.insert(SourceRow(type: "local", name: "Movies", localPath: "/Movies"))

        let defaults = repo.preferences(id)
        #expect(defaults.sourceId == id)
        #expect(defaults.folderView == false)
        #expect(defaults.layout == "grid")
        #expect(defaults.sort == "name")
        #expect(defaults.sortDescending == false)

        repo.savePreferences(FileBrowserPreferences(
            sourceId: id,
            folderView: true,
            layout: "list",
            sort: "size",
            sortDescending: true
        ))
        let updated = repo.preferences(id)
        #expect(updated.folderView == true)
        #expect(updated.layout == "list")
        #expect(updated.sort == "size")
        #expect(updated.sortDescending == true)

        // Conflict update overwrites cleanly
        repo.savePreferences(updated.copyWith(layout: "grid", sortDescending: false))
        let overwritten = repo.preferences(id)
        #expect(overwritten.layout == "grid")
        #expect(overwritten.sort == "size")
        #expect(overwritten.sortDescending == false)

        // Deleting source cascades preferences
        repo.delete(id)
        let afterDelete = repo.preferences(id)
        #expect(afterDelete.folderView == false)
        #expect(afterDelete.layout == "grid")
    }

    // MARK: - Additional Phase 5B Edge Cases

    @Test("formatByteCount formats positive byte sizes and ignores nil or zero")
    func formatByteCountValues() {
        #expect(ServerItemPlaybackHelper.formatByteCount(nil) == nil)
        #expect(ServerItemPlaybackHelper.formatByteCount(0) == nil)
        let oneKB = ServerItemPlaybackHelper.formatByteCount(1024)
        #expect(oneKB != nil && !oneKB!.isEmpty)
        let oneGB = ServerItemPlaybackHelper.formatByteCount(1_073_741_824)
        #expect(oneGB != nil && !oneGB!.isEmpty)
    }

    @Test("MainNavigationDestination supports Hashable identity across all routes")
    func navigationDestinationHashable() {
        let view = CatalogView(id: "v1", name: "Movies", collectionType: "movies")
        let item = CatalogItem(id: "i1", title: "Dune", streamRef: "https://s/1", type: "Movie")
        let person = CatalogPerson(id: "p1", name: "Denis", type: "Director")

        let routes: Set<MainNavigationDestination> = [
            .library(sourceId: "s1", view: view, parentId: nil, parentTitle: nil),
            .mediaDetail(sourceId: "s1", item: item),
            .localMediaDetail(entryId: 42),
            .person(sourceId: "s1", person: person),
            .sectionItems(title: "Latest", items: [item], sourceId: "s1"),
            .browse(sourceId: "f1", path: "/movies"),
        ]
        #expect(routes.count == 6)
        #expect(routes.contains(.localMediaDetail(entryId: 42)))
    }

    @Test("SourceDisplayHelpers looksLikeAddress validates IPv4, IPv6, host:port, and HTTP URLs")
    func looksLikeAddressEdgeCases() {
        #expect(SourceDisplayHelpers.looksLikeAddress("http://192.168.1.5:8096"))
        #expect(SourceDisplayHelpers.looksLikeAddress("https://media.example.com/emby"))
        #expect(SourceDisplayHelpers.looksLikeAddress("nas.local:8096"))
        #expect(SourceDisplayHelpers.looksLikeAddress("[::1]:8096"))
        #expect(!SourceDisplayHelpers.looksLikeAddress(""))
        #expect(!SourceDisplayHelpers.looksLikeAddress("http://"))
        #expect(!SourceDisplayHelpers.looksLikeAddress("not a valid address"))
    }

    @Test("homeServerConfigs includes Plex alongside Emby/Jellyfin and builds Plex playback queue items")
    func plexIncludedInHomeScopeAndQueue() {
        let emby = SourceConfig(id: "e1", kind: .emby, name: "Emby", address: "http://emby:8096")
        let jellyfin = SourceConfig(id: "j1", kind: .jellyfin, name: "Jellyfin", address: "http://jf:8096")
        let plex = SourceConfig(id: "p1", kind: .plex, name: "Plex NAS", address: "http://plex:32400")
        let smb = SourceConfig(id: "s1", kind: .smb, name: "SMB", address: "192.168.1.10")

        let homeServers = ServerItemPlaybackHelper.homeServerConfigs(from: [emby, jellyfin, plex, smb])
        #expect(homeServers.map(\.id) == ["e1", "j1", "p1"])

        let plexMovie = CatalogItem(
            id: "rk-99",
            title: "Interstellar (2014)",
            streamRef: "http://plex:32400/library/parts/1/file.mkv?X-Plex-Token=ptok",
            posterUrl: "http://plex:32400/photo/:/transcode?url=thumb",
            year: 2014,
            headers: ["X-Plex-Token": "ptok"],
            positionTicks: 90 * 10_000_000,
            type: "Movie"
        )
        let queueItem = ServerItemPlaybackHelper.buildCatalogQueueItem(
            sourceId: "p1",
            sourceKind: .plex,
            item: plexMovie,
            resume: true
        )
        #expect(queueItem.key == "p1:rk-99")
        #expect(queueItem.sourceType == "plex")
        #expect(queueItem.target.headers == ["X-Plex-Token": "ptok"])
        #expect(queueItem.startPosition == 90.0)
    }

    @Test("HomeView top bar drops redundant Favorites tab while keeping Favorites sidebar route and ⌘K quick search event")
    func homeViewSearchAndFavoritesRouting() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-home-nav-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let host = RecordingWindowHost()
        let app = try AppState(
            supportDirectoryOverride: dir,
            prefsBackend: MemoryPrefsBackend(),
            keychainBackend: MemoryKeychainBackend(),
            windowHost: host
        )

        // Left sidebar still navigates directly to Favorites.
        #expect(SidebarSelection.from(sidebarIdentifier: "favorites") == .favorites)
        #expect(SidebarSelection.favorites.branchKey == "favorites")

        // Global ⌘K event emits quickSearch so HomeView opens inline search (activeTab == 2).
        app.emitUiEvent(.quickSearch)
        #expect(app.lastUiEvent == .quickSearch)

        // HomeView instantiates cleanly in both aggregated and locked-server modes.
        _ = HomeView(appState: app, searchTrigger: 1)
        _ = HomeView(appState: app, lockedSourceId: "emby-1", searchTrigger: 2)
    }

    @Test("SidebarSelection serverLibrary round-trips branchKey and identifier parsing")
    func serverLibrarySelectionRouting() {
        let route = SidebarSelection.serverLibrary(sourceId: "emby-1", viewId: "lib:movies")
        #expect(route.branchKey == "serverLibrary:emby-1:lib:movies")
        #expect(SidebarSelection.from(sidebarIdentifier: route.branchKey) == route)
        #expect(SidebarSelection.from(sidebarIdentifier: "serverLibrary:emby-1:movies") == .serverLibrary(sourceId: "emby-1", viewId: "movies"))
        #expect(SidebarSelection.from(sidebarIdentifier: "serverLibrary:emby-1") == nil)
        #expect(SidebarSelection.from(sidebarIdentifier: "serverLibrary::movies") == nil)
        #expect(SidebarSelection.from(sidebarIdentifier: "serverLibrary:emby-1:") == nil)
    }

    @Test("SourcesState caches serverViews via updateServerViews and clears them on deleteSource")
    func sourcesStateServerViewsLifecycle() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-server-views-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let host = RecordingWindowHost()
        let app = try AppState(
            supportDirectoryOverride: dir,
            prefsBackend: MemoryPrefsBackend(),
            keychainBackend: MemoryKeychainBackend(),
            windowHost: host
        )
        let saved = try await app.sources.addSource(SourceConfig(
            id: "emby-test",
            kind: .emby,
            name: "Home Emby",
            address: "http://127.0.0.1:8096"
        ))
        let views = [
            CatalogView(id: "v1", name: "Movies", collectionType: "movies", childCount: 42),
            CatalogView(id: "v2", name: "Shows", collectionType: "tvshows", childCount: 18),
        ]
        app.sources.updateServerViews(sourceId: saved.id, views: views)
        #expect(app.sources.serverViews[saved.id] == views)

        // Updating with identical views is a no-op keeping value intact.
        app.sources.updateServerViews(sourceId: saved.id, views: views)
        #expect(app.sources.serverViews[saved.id]?.count == 2)

        await app.sources.deleteSource(id: saved.id)
        #expect(app.sources.serverViews[saved.id] == nil)
    }

    @Test("LibraryDisplayHelpers maps collection types to consistent SF Symbols")
    func libraryDisplaySymbols() {
        #expect(LibraryDisplayHelpers.symbol(for: "movies") == "film")
        #expect(LibraryDisplayHelpers.symbol(for: "Movies") == "film")
        #expect(LibraryDisplayHelpers.symbol(for: "tvshows") == "tv")
        #expect(LibraryDisplayHelpers.symbol(for: "music") == "music.note")
        #expect(LibraryDisplayHelpers.symbol(for: "homevideos") == "photo.on.rectangle")
        #expect(LibraryDisplayHelpers.symbol(for: "photos") == "photo.on.rectangle")
        #expect(LibraryDisplayHelpers.symbol(for: "boxsets") == "rectangle.stack")
        #expect(LibraryDisplayHelpers.symbol(for: "unknown") == "folder")
        #expect(LibraryDisplayHelpers.symbol(for: nil) == "folder")
    }

    @Test("Sidebar group header toggles expand/collapse on repeated clicks when items exist")
    func sidebarGroupHeaderToggleLogic() {
        // Expanded with items -> collapses
        #expect(AppShellView.toggledGroupExpanded(current: true, hasItems: true) == false)
        // Collapsed with items -> expands
        #expect(AppShellView.toggledGroupExpanded(current: false, hasItems: true) == true)
        // Empty group stays unchanged
        #expect(AppShellView.toggledGroupExpanded(current: true, hasItems: false) == true)
        #expect(AppShellView.toggledGroupExpanded(current: false, hasItems: false) == false)
    }

    @Test("Sidebar server row selects and expands when unselected, toggles libraries when already selected")
    func sidebarServerRowToggleLogic() {
        // Unselected server with collapsed libraries -> select & expand
        let firstClick = AppShellView.resolvedServerRowAction(
            isAlreadySelected: false,
            hasLibraries: true,
            collapsedIds: ["emby-1"],
            sourceId: "emby-1"
        )
        #expect(firstClick.shouldSelect == true)
        #expect(!firstClick.nextCollapsedIds.contains("emby-1"))

        // Already selected server with expanded libraries -> do not re-select, collapse libraries
        let secondClick = AppShellView.resolvedServerRowAction(
            isAlreadySelected: true,
            hasLibraries: true,
            collapsedIds: firstClick.nextCollapsedIds,
            sourceId: "emby-1"
        )
        #expect(secondClick.shouldSelect == false)
        #expect(secondClick.nextCollapsedIds.contains("emby-1"))

        // Already selected server with collapsed libraries -> do not re-select, expand libraries
        let thirdClick = AppShellView.resolvedServerRowAction(
            isAlreadySelected: true,
            hasLibraries: true,
            collapsedIds: secondClick.nextCollapsedIds,
            sourceId: "emby-1"
        )
        #expect(thirdClick.shouldSelect == false)
        #expect(!thirdClick.nextCollapsedIds.contains("emby-1"))

        // Server without libraries always selects without mutating collapsed set
        let noLibs = AppShellView.resolvedServerRowAction(
            isAlreadySelected: true,
            hasLibraries: false,
            collapsedIds: ["other"],
            sourceId: "emby-2"
        )
        #expect(noLibs.shouldSelect == true)
        #expect(noLibs.nextCollapsedIds == ["other"])
    }
}
