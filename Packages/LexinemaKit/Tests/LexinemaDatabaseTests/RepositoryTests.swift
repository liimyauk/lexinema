import XCTest
@testable import LexinemaDatabase
import LexinemaCore

/// Repository contract tests: one assertion per table behaviour.
final class RepositoryTests: XCTestCase {
    private var dir: URL!
    private var db: LexinemaDatabase!
    private var sourceId: Int!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_repo_tests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        db = try LexinemaDatabase.open(dir.appendingPathComponent("lexinema.sqlite").path)
        sourceId = SourcesRepository(db).insert(SourceRow(
            type: "emby",
            name: "客厅 Emby",
            baseUrl: "http://srv:8096",
            credentialRef: "source:srv1"
        ))
    }

    override func tearDownWithError() throws {
        db.close()
        try? FileManager.default.removeItem(at: dir)
    }

    /// Insert a second source (e.g. a local one) and return its id.
    @discardableResult
    private func insertSource(_ type: String = "local", name: String = "本地") -> Int {
        SourcesRepository(db).insert(SourceRow(type: type, name: name))
    }

    // MARK: sources

    func testSourcesCrudAndCascade() {
        let repo = SourcesRepository(db)
        XCTAssertEqual(repo.count(), 1)
        let row = repo.byId(sourceId)!
        XCTAssertEqual(row.type, "emby")
        XCTAssertEqual(row.name, "客厅 Emby")
        XCTAssertTrue(row.enabled)
        XCTAssertTrue(row.showInSidebar)
        XCTAssertNotNil(row.createdAt)
        XCTAssertNil(row.connectionsJson)

        repo.setNeedsReauth(sourceId, true)
        XCTAssertTrue(repo.byId(sourceId)!.needsReauth)

        repo.update(SourceRow(id: sourceId, type: "emby", name: "客厅 Emby 2", baseUrl: "http://srv:8096", sortOrder: 3))
        XCTAssertEqual(repo.byId(sourceId)!.name, "客厅 Emby 2")
        XCTAssertEqual(repo.byId(sourceId)!.sortOrder, 3)
        XCTAssertEqual(repo.byType("emby").count, 1)
        XCTAssertTrue(repo.byType("plex").isEmpty)

        // Connections JSON round-trips through the v8 column.
        repo.update(SourceRow(id: sourceId, type: "emby", name: "客厅 Emby 2", connectionsJson: "[{\"uri\":\"http://srv:8096\"}]"))
        XCTAssertEqual(repo.byId(sourceId)!.connectionsJson, "[{\"uri\":\"http://srv:8096\"}]")

        // Ordering: sort_order then id.
        let second = insertSource("plex", name: "Plex")
        repo.update(SourceRow(id: second, type: "plex", name: "Plex", sortOrder: -1))
        XCTAssertEqual(repo.all().first?.id, second)

        // Cascade: dependent rows disappear with the source.
        ScrapeQueueRepository(db).enqueue(sourceId: sourceId, remoteKey: "/a.mkv")
        RemoteFavoritesRepository(db).add(sourceId, "/a.mkv")
        TrackSelectionsRepository(db).saveAudio(sourceId, "/a.mkv", 0)
        ExternalSubtitlesRepository(db).add(
            sourceId: sourceId, remoteKey: "/a.mkv", path: "/tmp/a.zh.srt",
            origin: ExternalSubtitlesRepository.originSidecar, language: "zh", title: "中文"
        )
        repo.savePreferences(FileBrowserPreferences(sourceId: sourceId, folderView: true))
        DanmakuSelectionsRepository(db).save(DanmakuSelection(
            sourceId: sourceId, remoteKey: "/a.mkv", kind: .manual, title: "t"
        ))
        repo.delete(sourceId)
        XCTAssertEqual(repo.count(), 1)
        XCTAssertEqual(ScrapeQueueRepository(db).count(), 0)
        XCTAssertEqual(RemoteFavoritesRepository(db).count(), 0)
        XCTAssertEqual(TrackSelectionsRepository(db).count(), 0)
        XCTAssertEqual(ExternalSubtitlesRepository(db).count(), 0)
        XCTAssertEqual(DanmakuSelectionsRepository(db).count(), 0)
        XCTAssertEqual(db.query("SELECT * FROM file_browser_preferences").count, 0)
    }

    func testFileBrowserPreferencesDefaultsAndUpsert() {
        let repo = SourcesRepository(db)
        let defaults = repo.preferences(sourceId)
        XCTAssertEqual(defaults.layout, "grid")
        XCTAssertEqual(defaults.sort, "name")
        XCTAssertFalse(defaults.folderView)
        XCTAssertFalse(defaults.sortDescending)

        repo.savePreferences(FileBrowserPreferences(
            sourceId: sourceId, folderView: true, layout: "list", sort: "added", sortDescending: true
        ))
        let saved = repo.preferences(sourceId)
        XCTAssertTrue(saved.folderView)
        XCTAssertEqual(saved.layout, "list")
        XCTAssertEqual(saved.sort, "added")
        XCTAssertTrue(saved.sortDescending)
        XCTAssertEqual(db.query("SELECT * FROM file_browser_preferences").count, 1)

        // Second save updates in place (ON CONFLICT source_id).
        repo.savePreferences(FileBrowserPreferences(sourceId: sourceId, folderView: false, layout: "grid", sort: "name"))
        XCTAssertFalse(repo.preferences(sourceId).folderView)
        XCTAssertEqual(db.query("SELECT * FROM file_browser_preferences").count, 1)
    }

    // MARK: media + user_data

    func testMediaEntriesVersionsUserData() {
        let repo = MediaRepository(db)
        let entryId = repo.insertEntry(EntryRow(kind: "movie", tmdbId: "603", title: "The Matrix", year: 1999))
        XCTAssertEqual(repo.entryByTmdb("603")?.title, "The Matrix")
        XCTAssertEqual(repo.entryById(entryId)?.year, 1999)
        XCTAssertEqual(repo.entryCount(), 1)

        // tmdb / imdb lookups
        let byImdb = repo.insertEntry(EntryRow(kind: "movie", imdbId: "tt0133093", title: "Matrix IMDB"))
        XCTAssertEqual(repo.entryByImdb("tt0133093")?.id, byImdb)

        // Version upsert: unique(source_id, remote_key) keeps one row and updates it.
        repo.upsertVersion(VersionRow(entryId: entryId, sourceId: sourceId, remoteKey: "/movies/matrix.mkv", container: "mkv", fileSize: 1024))
        repo.upsertVersion(VersionRow(entryId: entryId, sourceId: sourceId, remoteKey: "/movies/matrix.mkv", container: "mkv", fileSize: 2048))
        XCTAssertEqual(db.query("SELECT * FROM media_versions").count, 1)
        XCTAssertEqual(repo.versionFor(sourceId, "/movies/matrix.mkv")?.fileSize, 2048)

        let versionId = repo.versionFor(sourceId, "/movies/matrix.mkv")!.id!
        repo.setVersionSize(versionId, width: 1920, height: 1080)
        XCTAssertEqual(repo.versionFor(sourceId, "/movies/matrix.mkv")?.width, 1920)
        XCTAssertTrue(repo.versionsMissingVideoSize().isEmpty)

        // user_data: position / favorite / played / play count.
        XCTAssertEqual(repo.userData(entryId).positionMs, 0)
        repo.recordPosition(entryId, 540000)
        XCTAssertEqual(repo.userData(entryId).positionMs, 540000)
        XCTAssertFalse(repo.userData(entryId).played)
        XCTAssertEqual(repo.watchingEntries().map(\.entryId), [entryId])

        repo.setFavorite(entryId, true)
        XCTAssertTrue(repo.userData(entryId).favorite)
        XCTAssertEqual(repo.favoriteEntries().map(\.entryId), [entryId])

        repo.recordPlayed(entryId)
        let data = repo.userData(entryId)
        XCTAssertEqual(data.positionMs, 0)
        XCTAssertTrue(data.played)
        XCTAssertEqual(data.playCount, 1)
        XCTAssertTrue(data.favorite)
        XCTAssertEqual(repo.playedEntries().count, 1)
        XCTAssertTrue(repo.watchingEntries().isEmpty)

        repo.setPlayedFlag(entryId, false)
        XCTAssertFalse(repo.userData(entryId).played)
        XCTAssertEqual(repo.userData(entryId).playCount, 1)

        // Metadata update is COALESCE-style (nil keeps the old value).
        repo.updateEntryMetadata(entryId, posterRef: "lexinemaImageCache/x.jpg")
        XCTAssertEqual(repo.entryById(entryId)?.posterRef, "lexinemaImageCache/x.jpg")
        XCTAssertEqual(repo.entryById(entryId)?.title, "The Matrix")

        // recordVersionPosition routes to the entry's user_data.
        repo.recordVersionPosition(versionId, positionMs: 12345, finished: false)
        XCTAssertEqual(repo.userData(entryId).positionMs, 12345)
        repo.recordVersionPosition(versionId, positionMs: 0, finished: true)
        XCTAssertTrue(repo.userData(entryId).played)
        XCTAssertNil(repo.versionById(99999))
    }

    func testMediaEpisodeHierarchyAndSeasons() {
        let repo = MediaRepository(db)
        let seriesId = repo.insertEntry(EntryRow(kind: "series", tmdbId: "1399", title: "Series"))
        let season1 = repo.insertEntry(EntryRow(kind: "season", title: "Season 1", parentEntryId: seriesId, indexNumber: 1))
        let season2 = repo.insertEntry(EntryRow(kind: "season", title: "Season 2", parentEntryId: seriesId, indexNumber: 2))
        let ep1 = repo.insertEntry(EntryRow(kind: "episode", title: "S01E01", parentEntryId: season1, indexNumber: 1))
        let ep2 = repo.insertEntry(EntryRow(kind: "episode", title: "S01E02", parentEntryId: season1, indexNumber: 2))
        let ep3 = repo.insertEntry(EntryRow(kind: "episode", title: "S02E01", parentEntryId: season2, indexNumber: 1))

        XCTAssertEqual(repo.children(seriesId).map(\.id), [season1, season2])
        XCTAssertEqual(repo.seasons(of: seriesId).map(\.id), [season1, season2])
        XCTAssertEqual(repo.episodes(of: season1).map(\.id), [ep1, ep2])
        XCTAssertEqual(repo.episodes(of: season2).map(\.id), [ep3])

        repo.upsertVersion(VersionRow(entryId: ep1, sourceId: sourceId, remoteKey: "/s01e01.mkv"))
        repo.upsertVersion(VersionRow(entryId: ep2, sourceId: sourceId, remoteKey: "/s01e02.mkv"))
        repo.upsertVersion(VersionRow(entryId: ep3, sourceId: sourceId, remoteKey: "/s02e01.mkv"))

        // Series order: season then episode index.
        XCTAssertEqual(repo.episodeVersionsOf(seriesId).map(\.remoteKey), ["/s01e01.mkv", "/s01e02.mkv", "/s02e01.mkv"])
        XCTAssertEqual(repo.episodePlaybackRowsOf(seriesId).map(\.remoteKey), ["/s01e01.mkv", "/s01e02.mkv", "/s02e01.mkv"])
        XCTAssertTrue(repo.episodeVersionsOf(season1).count == 2)

        // Recently added is newest-first.
        XCTAssertEqual(repo.recentlyAdded(limit: 2).map(\.id), [ep3, ep2])

        // Library view default: top-level entries with a version, or series with episode versions.
        let topLevel = repo.libraryRows()
        XCTAssertTrue(topLevel.contains { $0.entryId == seriesId })
        XCTAssertFalse(topLevel.contains { $0.entryId == ep1 })
    }

    func testMediaLibraryViewsWatchingFavoriteAndLimit() {
        let repo = MediaRepository(db)
        let movie = repo.insertEntry(EntryRow(kind: "movie", title: "Movie"))
        repo.upsertVersion(VersionRow(entryId: movie, sourceId: sourceId, remoteKey: "/m.mkv"))
        let other = repo.insertEntry(EntryRow(kind: "movie", title: "Other"))
        repo.upsertVersion(VersionRow(entryId: other, sourceId: sourceId, remoteKey: "/o.mkv"))

        let all = repo.libraryRows(topLevelOnly: true)
        XCTAssertEqual(Set(all.map(\.entryId)), [movie, other])
        XCTAssertEqual(all.first?.versionId != nil, true)

        repo.recordPosition(movie, 5000)
        XCTAssertEqual(repo.libraryRows(watching: true).map(\.entryId), [movie])
        XCTAssertEqual(repo.libraryRows(watching: true).first?.positionMs, 5000)

        repo.setFavorite(other, true)
        XCTAssertEqual(repo.libraryRows(favorite: true).map(\.entryId), [other])

        // Non top-level mode includes every entry (1 = 1).
        XCTAssertEqual(repo.libraryRows(topLevelOnly: false).count, 2)

        // An entry without any version does not show in the top-level view.
        let orphan = repo.insertEntry(EntryRow(kind: "movie", title: "Orphan"))
        XCTAssertFalse(repo.libraryRows(topLevelOnly: true).contains { $0.entryId == orphan })
        XCTAssertEqual(repo.libraryRows(topLevelOnly: true, limit: 1).count, 1)
    }

    // MARK: scrape_queue

    func testScrapeQueueEnqueueDedupeStateMachineAndRetries() {
        let repo = ScrapeQueueRepository(db)
        repo.enqueue(sourceId: sourceId, remoteKey: "/a.mkv", fileSize: 100, fileEtag: "W/\"1\"")
        XCTAssertEqual(repo.count(), 1)
        XCTAssertEqual(repo.statusCounts(), [ScrapeQueueRepository.pending: 1])
        XCTAssertEqual(repo.nextBatch().first?.remoteKey, "/a.mkv")

        // Same fingerprint re-enqueue does not reset a finished task.
        repo.markStatus(sourceId, "/a.mkv", ScrapeQueueRepository.done)
        repo.enqueue(sourceId: sourceId, remoteKey: "/a.mkv", fileSize: 100, fileEtag: "W/\"1\"")
        XCTAssertEqual(repo.statusCounts(), [ScrapeQueueRepository.done: 1])

        // Fingerprint change re-queues.
        repo.enqueue(sourceId: sourceId, remoteKey: "/a.mkv", fileSize: 200, fileEtag: "W/\"2\"")
        XCTAssertEqual(repo.statusCounts(), [ScrapeQueueRepository.pending: 1])

        repo.markFailed(sourceId, "/a.mkv", error: "boom")
        XCTAssertTrue(repo.nextBatch().isEmpty)
        let task = repo.task(sourceId, "/a.mkv")!
        XCTAssertEqual(task.attempts, 1)
        XCTAssertEqual(task.error, "boom")
        XCTAssertEqual(task.status, ScrapeQueueRepository.failed)

        // stale running reset
        repo.enqueue(sourceId: sourceId, remoteKey: "/b.mkv")
        repo.markStatus(sourceId, "/b.mkv", ScrapeQueueRepository.running)
        XCTAssertTrue(repo.nextBatch().isEmpty)
        repo.resetStaleRunning()
        XCTAssertEqual(repo.nextBatch().first?.remoteKey, "/b.mkv")
        XCTAssertEqual(repo.nextBatch(limit: 1).count, 1)

        repo.remove(sourceId, "/a.mkv")
        XCTAssertEqual(repo.count(), 1)
    }

    func testScrapeQueueTaskSnapshotToScrapeJob() {
        let repo = ScrapeQueueRepository(db)
        repo.enqueue(sourceId: sourceId, remoteKey: "/x.mkv")
        let job = repo.nextBatch().first!.job
        XCTAssertEqual(job.sourceId, sourceId)
        XCTAssertEqual(job.remoteKey, "/x.mkv")
        XCTAssertEqual(job.attempts, 0)
        XCTAssertEqual(repo.statusCounts().values.reduce(0, +), 1)
    }

    // MARK: remote_favorites

    func testRemoteFavoritesMirrorAndReconcile() {
        let repo = RemoteFavoritesRepository(db)
        repo.add(sourceId, "/a.mkv")
        repo.add(sourceId, "/a.mkv") // idempotent
        XCTAssertTrue(repo.contains(sourceId, "/a.mkv"))
        XCTAssertEqual(repo.count(), 1)

        let first = repo.reconcile(sourceId, ["/a.mkv", "/b.mkv"])
        XCTAssertEqual(first.added, ["/b.mkv"])
        XCTAssertTrue(first.removed.isEmpty)

        let second = repo.reconcile(sourceId, ["/b.mkv"])
        XCTAssertEqual(second.removed, ["/a.mkv"])
        XCTAssertEqual(repo.keys(sourceId), ["/b.mkv"])

        repo.remove(sourceId, "/b.mkv")
        XCTAssertEqual(repo.count(), 0)
        XCTAssertFalse(repo.contains(sourceId, "/b.mkv"))
        XCTAssertEqual(repo.keys(sourceId), [])
    }

    // MARK: learning_cache

    func testLearningTranslationCacheLruEviction() {
        let repo = LearningCacheRepository(db)
        XCTAssertNil(repo.translation("t:hello"))
        repo.putTranslation(cacheKey: "t:hello", translation: "你好", nowMs: 100)
        XCTAssertEqual(repo.translation("t:hello"), "你好")
        XCTAssertEqual(repo.translationBytes(), "你好".utf8.count)
        repo.touchTranslation("t:hello", nowMs: 500)

        repo.putTranslation(cacheKey: "t:world", translation: "世界", nowMs: 200)
        // Budget fits one entry: the least recently accessed (t:world at 200) goes first.
        let removed = repo.evictTranslations(maxBytes: "你好".utf8.count)
        XCTAssertEqual(removed, 1)
        XCTAssertNil(repo.translation("t:world"))
        XCTAssertEqual(repo.translation("t:hello"), "你好")
        // Over budget: nothing to evict.
        XCTAssertEqual(repo.evictTranslations(maxBytes: 10_000), 0)

        // Overwrite refreshes the size and translation.
        repo.putTranslation(cacheKey: "t:hello", translation: "您好", nowMs: 900)
        XCTAssertEqual(repo.translation("t:hello"), "您好")
        XCTAssertEqual(repo.translationBytes(), "您好".utf8.count)
        XCTAssertEqual(repo.evictTranslations(maxBytes: 0), 1)
        XCTAssertEqual(repo.translationBytes(), 0)
    }

    func testLearningDictionaryCacheAndWordPrefix() {
        let repo = LearningCacheRepository(db)
        XCTAssertNil(repo.dictionaryEntry("d:hello"))
        XCTAssertNil(repo.dictionaryFetchedAt("d:hello"))
        repo.putDictionaryEntry(cacheKey: "d:hello", entryJson: "{\"ipa\":\"həˈloʊ\"}", fetchedAtMs: 7)
        XCTAssertEqual(repo.dictionaryEntry("d:hello"), "{\"ipa\":\"həˈloʊ\"}")
        XCTAssertEqual(repo.dictionaryFetchedAt("d:hello"), 7)
        XCTAssertEqual(repo.dictionaryCount(), 1)

        repo.putDictionaryEntry(cacheKey: "word:hello", entryJson: "{\"word\":\"hello\"}", fetchedAtMs: 10)
        repo.putDictionaryEntry(cacheKey: "word:world", entryJson: "{\"word\":\"world\"}", fetchedAtMs: 20)
        repo.putDictionaryEntry(cacheKey: "word:100%_off", entryJson: "{}", fetchedAtMs: 30)

        // `word:` prefix list, newest first.
        let words = repo.recentDictionaryEntries(prefix: "word:")
        XCTAssertEqual(words.map(\.0), ["word:100%_off", "word:world", "word:hello"])
        XCTAssertEqual(words.first?.1, "{}")
        XCTAssertEqual(repo.recentDictionaryEntries(prefix: "word:wor").map(\.0), ["word:world"])
        // LIKE wildcards in the prefix are escaped.
        XCTAssertEqual(repo.recentDictionaryEntries(prefix: "word:100%_").map(\.0), ["word:100%_off"])
        XCTAssertEqual(repo.recentDictionaryEntries().count, 4)
        XCTAssertEqual(repo.recentDictionaryEntries(limit: 1).map(\.0), ["word:100%_off"])

        repo.deleteDictionaryEntry("word:hello")
        XCTAssertNil(repo.dictionaryEntry("word:hello"))
        XCTAssertEqual(repo.dictionaryCount(), 3)
    }

    // MARK: external_subtitles

    func testExternalSubtitlesRegisterAndDedupe() {
        let repo = ExternalSubtitlesRepository(db)
        let id = repo.add(
            sourceId: sourceId, remoteKey: "/a.mkv", path: "/tmp/a.zh.srt",
            origin: ExternalSubtitlesRepository.originOpenSubtitles, language: "zh",
            title: "中文（OpenSubtitles）"
        )
        XCTAssertGreaterThan(id, 0)
        XCTAssertEqual(repo.forMedia(sourceId, "/a.mkv").count, 1)
        XCTAssertTrue(repo.existsPath(sourceId, "/a.mkv", "/tmp/a.zh.srt"))
        XCTAssertFalse(repo.existsPath(sourceId, "/a.mkv", "/tmp/b.srt"))
        XCTAssertFalse(repo.existsPath(sourceId, "/other.mkv", "/tmp/a.zh.srt"))

        let second = repo.add(
            sourceId: sourceId, remoteKey: "/a.mkv", path: "/tmp/a.en.srt",
            origin: ExternalSubtitlesRepository.originManual, language: "en", title: "English"
        )
        XCTAssertEqual(repo.forMedia(sourceId, "/a.mkv").map(\.id), [id, second])
        XCTAssertEqual(repo.forMedia(sourceId, "/a.mkv").count, 2)

        repo.remove(id)
        XCTAssertEqual(repo.count(), 1)
        XCTAssertEqual(ExternalSubtitlesRepository.originRemote, "remote")
        XCTAssertEqual(ExternalSubtitlesRepository.originSidecar, "sidecar")
    }

    // MARK: track_selections

    func testTrackSelectionsAudioAndSubtitleMemoryAreIndependent() {
        let repo = TrackSelectionsRepository(db)
        repo.saveAudio(sourceId, "/a.mkv", 2)
        var selection = repo.get(sourceId, "/a.mkv")
        XCTAssertEqual(selection.audioOrdinal, 2)
        XCTAssertFalse(selection.subtitleRemembered)

        repo.saveSubtitle(sourceId, "/a.mkv", path: "/subs/a.zh.srt")
        selection = repo.get(sourceId, "/a.mkv")
        XCTAssertEqual(selection.audioOrdinal, 2)
        XCTAssertTrue(selection.subtitleRemembered)
        XCTAssertEqual(selection.subtitlePath, "/subs/a.zh.srt")

        repo.saveSubtitle(sourceId, "/a.mkv", ordinal: 1)
        selection = repo.get(sourceId, "/a.mkv")
        XCTAssertEqual(selection.subtitleOrdinal, 1)
        XCTAssertNil(selection.subtitlePath)
        XCTAssertEqual(repo.count(), 1)

        // Audio memory with nil clears the ordinal but keeps the subtitle.
        repo.saveAudio(sourceId, "/a.mkv", nil)
        selection = repo.get(sourceId, "/a.mkv")
        XCTAssertNil(selection.audioOrdinal)
        XCTAssertEqual(selection.subtitleOrdinal, 1)

        // Unknown media returns an empty selection.
        let empty = repo.get(sourceId, "/unknown.mkv")
        XCTAssertNil(empty.audioOrdinal)
        XCTAssertFalse(empty.subtitleRemembered)

        repo.clear(sourceId, "/a.mkv")
        XCTAssertEqual(repo.count(), 0)
    }

    // MARK: subtitle_track_languages

    func testSubtitleTrackLanguagesDetectCache() {
        let repo = SubtitleTrackLanguagesRepository(db)
        XCTAssertNil(repo.languages(sourceId, "/a.mkv", "sub:0"))
        repo.save(sourceId, "/a.mkv", "sub:0", ["zh", "en"])
        XCTAssertEqual(repo.languages(sourceId, "/a.mkv", "sub:0"), ["zh", "en"])
        repo.save(sourceId, "/a.mkv", "sub:0", ["zh"])
        XCTAssertEqual(repo.languages(sourceId, "/a.mkv", "sub:0"), ["zh"])
        XCTAssertEqual(repo.count(), 1)
        // Composite primary key: a different track is a new row.
        repo.save(sourceId, "/a.mkv", "sub:1", ["ja"])
        XCTAssertEqual(repo.count(), 2)
        XCTAssertEqual(repo.languages(sourceId, "/a.mkv", "sub:1"), ["ja"])
        XCTAssertNil(repo.languages(sourceId, "/b.mkv", "sub:0"))
        // Bad stored JSON decodes to an empty list.
        db.execute("UPDATE subtitle_track_languages SET languages = 'not json' WHERE track_key = 'sub:1'")
        XCTAssertEqual(repo.languages(sourceId, "/a.mkv", "sub:1"), [])
    }

    // MARK: danmaku_selections

    func testDanmakuSelectionSaveReadOverwrite() {
        let repo = DanmakuSelectionsRepository(db)
        XCTAssertNil(repo.forMedia(sourceId, "ep01.mkv"))

        let saved = repo.save(DanmakuSelection(
            sourceId: sourceId, remoteKey: "ep01.mkv", kind: .episode,
            title: "某番 · 第1话", apiId: "https://api.dandanplay.net", episodeId: 1024, offsetMs: 500
        ))
        XCTAssertTrue(saved)
        let row = repo.forMedia(sourceId, "ep01.mkv")!
        XCTAssertEqual(row.kind, .episode)
        XCTAssertEqual(row.title, "某番 · 第1话")
        XCTAssertEqual(row.apiId, "https://api.dandanplay.net")
        XCTAssertEqual(row.episodeId, 1024)
        XCTAssertNil(row.localPath)
        XCTAssertEqual(row.offsetMs, 500)
        XCTAssertTrue(row.isRemote)
        XCTAssertNotNil(row.updatedAt)

        // Primary-key conflict is an upsert, not an append.
        repo.save(DanmakuSelection(
            sourceId: sourceId, remoteKey: "ep01.mkv", kind: .manual, title: "新的", episodeId: 2, offsetMs: -300
        ))
        XCTAssertEqual(repo.count(), 1)
        XCTAssertEqual(repo.forMedia(sourceId, "ep01.mkv")?.title, "新的")
        XCTAssertEqual(repo.forMedia(sourceId, "ep01.mkv")?.episodeId, 2)
        XCTAssertEqual(repo.forMedia(sourceId, "ep01.mkv")?.offsetMs, -300)
        XCTAssertEqual(repo.forMedia(sourceId, "ep01.mkv")?.kind, .manual)

        // Local selection stores local_path.
        repo.save(DanmakuSelection(
            sourceId: sourceId, remoteKey: "movie.mkv", kind: .local, title: "danmaku.xml", localPath: "/tmp/danmaku.xml"
        ))
        let local = repo.forMedia(sourceId, "movie.mkv")!
        XCTAssertEqual(local.kind, .local)
        XCTAssertEqual(local.localPath, "/tmp/danmaku.xml")
        XCTAssertFalse(local.isRemote)
    }

    func testDanmakuOffsetUpdateRemoveAndCascade() {
        let repo = DanmakuSelectionsRepository(db)
        repo.save(DanmakuSelection(sourceId: sourceId, remoteKey: "ep03.mkv", kind: .episode, title: "第3话", episodeId: 3))
        XCTAssertTrue(repo.saveOffset(sourceId, "ep03.mkv", 1200))
        let row = repo.forMedia(sourceId, "ep03.mkv")!
        XCTAssertEqual(row.offsetMs, 1200)
        XCTAssertEqual(row.title, "第3话")
        // Missing row → false.
        XCTAssertFalse(repo.saveOffset(sourceId, "nope.mkv", 100))

        for key in ["a.mkv", "b.mkv"] {
            repo.save(DanmakuSelection(sourceId: sourceId, remoteKey: key, kind: .manual, title: key))
        }
        XCTAssertTrue(repo.remove(sourceId, "a.mkv"))
        XCTAssertNil(repo.forMedia(sourceId, "a.mkv"))
        XCTAssertNotNil(repo.forMedia(sourceId, "b.mkv"))
        XCTAssertFalse(repo.remove(sourceId, "a.mkv"))

        // Cascade on source delete.
        db.execute("DELETE FROM sources WHERE id = ?", [.int(Int64(sourceId))])
        XCTAssertEqual(repo.count(), 0)
    }

    func testDanmakuSelectionsAreKeyedBySourceAndRemoteKey() {
        let other = insertSource("smb", name: "NAS")
        let repo = DanmakuSelectionsRepository(db)
        repo.save(DanmakuSelection(sourceId: sourceId, remoteKey: "same.mkv", kind: .manual, title: "源一"))
        repo.save(DanmakuSelection(sourceId: other, remoteKey: "same.mkv", kind: .manual, title: "源二"))
        XCTAssertEqual(repo.count(), 2)
        XCTAssertEqual(repo.forMedia(sourceId, "same.mkv")?.title, "源一")
        XCTAssertEqual(repo.forMedia(other, "same.mkv")?.title, "源二")
        XCTAssertEqual(repo.selections(forSource: other).map(\.title), ["源二"])
        // Unknown kind falls back to manual.
        XCTAssertEqual(DanmakuSelectionKind.fromWire("bogus"), .manual)
        XCTAssertEqual(DanmakuSelectionKind.fromWire(nil), .manual)
        XCTAssertEqual(DanmakuSelectionKind.episode.wire, "episode")
        XCTAssertEqual(repo.forMedia(sourceId, "same.mkv")?.copyWith(offsetMs: 77).offsetMs, 77)
    }

    // MARK: SQLite wrapper

    func testSQLiteConnectionBindsValuesAndReportsChanges() throws {
        let conn = try SQLiteConnection(path: ":memory:")
        try conn.execute("CREATE TABLE t (id INTEGER PRIMARY KEY AUTOINCREMENT, s TEXT, n INTEGER, d REAL, b BLOB)")
        try conn.execute(
            "INSERT INTO t (s, n, d, b) VALUES (?, ?, ?, ?)",
            [.text("你好"), .int(Int64(42)), .double(1.5), .blob(Data([1, 2, 3]))]
        )
        XCTAssertEqual(conn.lastInsertRowId, 1)
        XCTAssertEqual(conn.updatedRows, 1)
        let rows = try conn.query("SELECT * FROM t WHERE id = ?", [.int(Int64(1))])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].string("s"), "你好")
        XCTAssertEqual(rows[0].int("n"), 42)
        XCTAssertEqual(rows[0].double("d"), 1.5)
        XCTAssertEqual(rows[0].data("b"), Data([1, 2, 3]))
        XCTAssertEqual(rows[0].columns.count, 5)
        // Unknown column reads as null.
        XCTAssertTrue(rows[0].isNull("missing"))
        XCTAssertNil(rows[0].string("missing"))

        // Binding a NULL and querying with nil binds.
        try conn.execute("INSERT INTO t (s) VALUES (?)", [.null])
        XCTAssertEqual(conn.lastInsertRowId, 2)
        let nullRow = try conn.query("SELECT * FROM t WHERE id = ?", [.int(Int64(2))]).first!
        XCTAssertNil(nullRow.string("s"))
        XCTAssertNil(nullRow.int("n"))

        // An error carries the SQL text and code.
        do {
            try conn.query("SELECT * FROM no_such_table")
            XCTFail("expected throw")
        } catch let error as SQLiteError {
            XCTAssertEqual(error.sql, "SELECT * FROM no_such_table")
            XCTAssertTrue(error.message.lowercased().contains("no such table"))
        }
        // Mutations report changed rows.
        try conn.execute("UPDATE t SET n = 7 WHERE id = 1")
        XCTAssertEqual(conn.updatedRows, 1)
        try conn.execute("UPDATE t SET n = 7 WHERE id = 999")
        XCTAssertEqual(conn.updatedRows, 0)
        conn.close()
    }

    func testSQLiteConnectionTransactionRollsBackOnThrow() throws {
        let conn = try SQLiteConnection(path: ":memory:")
        try conn.execute("CREATE TABLE t (v INTEGER)")
        do {
            try conn.transaction {
                try conn.execute("INSERT INTO t (v) VALUES (1)")
                try conn.execute("INSERT INTO t (v) VALUES (2)")
                throw NSError(domain: "test", code: 1)
            }
            XCTFail("expected throw")
        } catch {
            // rollback happened
        }
        XCTAssertEqual(try conn.query("SELECT * FROM t").count, 0)

        var committed = 0
        try conn.transaction {
            try conn.execute("INSERT INTO t (v) VALUES (3)")
            committed += 1
        }
        XCTAssertEqual(committed, 1)
        XCTAssertEqual(try conn.query("SELECT * FROM t").count, 1)
        // Nested transactions join the outer one.
        do {
            try conn.transaction {
                try conn.execute("INSERT INTO t (v) VALUES (4)")
                try conn.transaction {
                    try conn.execute("INSERT INTO t (v) VALUES (5)")
                    throw NSError(domain: "test", code: 2)
                }
            }
            XCTFail("expected throw")
        } catch {
            //
        }
        XCTAssertEqual(try conn.query("SELECT * FROM t").count, 1)
        conn.close()
        // Using a closed connection fails cleanly.
        XCTAssertThrowsError(try conn.query("SELECT 1"))
    }

    func testLexinemaDatabaseExecuteScriptAndTransaction() throws {
        let db = LexinemaDatabaseTestsHelper.open()
        defer { db.close() }
        try db.connection.executeScript([
            "INSERT INTO sources (type, name) VALUES ('local', 'a')",
            "INSERT INTO sources (type, name) VALUES ('local', 'b')",
        ])
        XCTAssertEqual(SourcesRepository(db).count(), 2)
        do {
            try db.connection.executeScript([
                "INSERT INTO sources (type, name) VALUES ('local', 'c')",
                "INSERT INTO no_such_table VALUES (1)",
            ])
            XCTFail("expected throw")
        } catch {
            //
        }
        XCTAssertEqual(SourcesRepository(db).count(), 2, "the script rolled back")
        try db.run("INSERT INTO sources (type, name) VALUES ('local', 'd')")
        XCTAssertEqual(SourcesRepository(db).count(), 3)
        XCTAssertEqual(db.updatedRows, 1)
        XCTAssertGreaterThan(db.lastInsertRowId, 0)
    }

    // MARK: image cache service

    func testImageCacheServiceWritesFilesAndPrunesLru() throws {
        let support = dir.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let backend = MemoryPrefsBackend()
        let settings = SettingsStore(backend: backend)
        awaitLoad(settings)
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let cache = ImageCacheService(supportDir: support, settings: settings, clock: { clock.now })
        try cache.open()

        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + [UInt8](repeating: 0, count: 56))
        let file = try cache.put(png, key: "tmdb:poster:603", url: "https://image.tmdb.org/t/p/w500/x.png")
        XCTAssertTrue(file.path.hasPrefix(cache.directory.path))
        XCTAssertTrue(file.path.hasSuffix(".png"))
        let name = file.lastPathComponent
        let uuidRegex = try! NSRegularExpression(
            pattern: #"^[0-9a-f]{8}-[0-9a-f]{4}-1[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\.png$"#
        )
        XCTAssertNotNil(uuidRegex.firstMatch(in: name, range: NSRange(location: 0, length: (name as NSString).length)), name)
        XCTAssertTrue(FileManager.default.fileExists(atPath: support.appendingPathComponent("lexinemaImageCache.db").path))
        XCTAssertEqual(cache.count, 1)
        XCTAssertEqual(cache.totalBytes, 64)
        XCTAssertEqual(try Data(contentsOf: file).count, 64)

        // Read + touch.
        clock.advance(10)
        let again = try cache.get("tmdb:poster:603")
        XCTAssertEqual(again?.path, file.path)
        XCTAssertEqual(try cache.database.find("tmdb:poster:603")?.touched, Int(clock.now.timeIntervalSince1970 * 1000))

        // Extension sniffing.
        let jpeg = Data([0xFF, 0xD8, 0xFF] + [UInt8](repeating: 0, count: 13))
        XCTAssertTrue(try cache.put(jpeg, key: "b").path.hasSuffix(".jpg"))
        XCTAssertTrue(try cache.put(png, key: "c", extension: ".webp").path.hasSuffix(".webp"))

        // Key reuse removes the old file.
        let first = try cache.put(png, key: "k")
        let second = try cache.put(png, key: "k")
        XCTAssertNotEqual(first.path, second.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))

        // Row without file → get returns nil and drops the row.
        let gone = try cache.put(png, key: "gone")
        try FileManager.default.removeItem(at: gone)
        XCTAssertNil(try cache.get("gone"))
        XCTAssertNil(try cache.database.find("gone"))

        // LRU: limit fits one 100-byte entry.
        let lruSupport = dir.appendingPathComponent("lru", isDirectory: true)
        try FileManager.default.createDirectory(at: lruSupport, withIntermediateDirectories: true)
        // (put() calls prune() itself, so raising the cap to 200 first stops
        // the write from evicting "old" before the manual prune below.)
        let lruClock = MutableTestClock(Date(timeIntervalSince1970: 1_810_000_000))
        let lru = ImageCacheService(supportDir: lruSupport, settings: nil, maxBytes: 200, clock: { lruClock.now })
        try lru.open()
        let old = Data([0xFF, 0xD8, 0xFF] + [UInt8](repeating: 0, count: 97))
        try lru.put(old, key: "old")
        lruClock.advance(60)
        let keep = try lru.put(old, key: "new")
        lruClock.advance(60)
        XCTAssertEqual(lru.count, 2)
        let removed = try lru.prune(maxBytes: 100)
        XCTAssertEqual(removed, 1)
        XCTAssertEqual(lru.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
        XCTAssertEqual(lru.totalBytes, 100)

        // settings limit applies live; clear removes files and rows.
        try cache.clear()
        XCTAssertEqual(cache.count, 0)
        XCTAssertTrue(try cache.get("k") == nil)
        cache.close()
        lru.close()
        XCTAssertThrowsError(try cache.get("x")) // closed service
    }

    func testImageCacheServiceDefaultMaxBytesAndNotOpened() {
        let backend = MemoryPrefsBackend()
        let settings = SettingsStore(backend: backend)
        let cache = ImageCacheService(supportDir: dir, settings: settings)
        XCTAssertEqual(cache.effectiveMaxBytes, SettingsStore.defaultImageCacheMaxBytes)
        XCTAssertEqual(ImageCacheService.dirName, "lexinemaImageCache")
        XCTAssertThrowsError(try cache.get("x")) { error in
            XCTAssertTrue("\(error)".contains("ImageCacheService.open()"))
        }
    }

    func testUUIDv1ShapeAndDeterminism() {
        let uuid = UUIDv1.generate(time: Date(timeIntervalSince1970: 1_800_000_000), random: { 0x1234_5678_9abc_def0 })
        XCTAssertEqual(uuid.count, 36)
        XCTAssertEqual(uuid.split(separator: "-").count, 5)
        let regex = try! NSRegularExpression(pattern: #"^[0-9a-f]{8}-[0-9a-f]{4}-1[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"#)
        XCTAssertNotNil(regex.firstMatch(in: uuid, range: NSRange(location: 0, length: (uuid as NSString).length)), uuid)
    }

    // MARK: helpers

    private func awaitLoad(_ settings: SettingsStore) {
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            await settings.load()
            semaphore.signal()
        }
        semaphore.wait()
    }
}

/// Clock that can be advanced between requests in cache tests.
final class MutableTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ start: Date) { value = start }

    var now: Date { lock.lock(); defer { lock.unlock() }; return value }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        value = value.addingTimeInterval(seconds)
        lock.unlock()
    }
}

/// Helper to open a throwaway database at a temp path.
enum LexinemaDatabaseTestsHelper {
    static func open(_ name: String = "lexinema.sqlite") -> LexinemaDatabase {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_db_helper_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // swiftlint:disable:next force_try
        return try! LexinemaDatabase.open(dir.appendingPathComponent(name).path)
    }
}
