import Foundation

/// Original library schema contract (13 tables + 9 indexes).
///
/// The final schema text is a hard contract: `sqlite3 <db> .schema` must match
/// the original **byte for byte**, so the DDL keeps `IF NOT EXISTS`, double
/// quoted identifiers, `CHECK (...)` spelling and the original creation order.
///
/// The v8 `connections_json` change is an in-place `ALTER TABLE` rewrite:
/// SQLite rewrites the `sources` row of `sqlite_master` (drops `IF NOT EXISTS`,
/// appends the new column after `created_at`) **without moving it** — the
/// golden v9 snapshot still lists `sources` first, before every other table
/// and index, with the column appended in its CREATE text. The migration
/// grouping therefore mirrors `lib/db/tables.dart` exactly:
///
/// * v6 = `[track_selections, subtitle_track_languages]`
/// * v7 = the 8 indexes
/// * v8 = `[ALTER TABLE "sources" ADD COLUMN "connections_json" TEXT NULL]`
/// * v9 = `[danmaku_selections, danmaku_selections_item]`
///
/// A fresh v0→v9 build and a real v7→v9 / v8→v9 upgrade all end with the same
/// byte-for-byte `.schema` text.
public enum LexinemaTables {
    /// The library schema version (`PRAGMA user_version`: 1.1.1 = 8, 1.2.0 = 9).
    public static let schemaVersion = 9

    /// 1.1.1's version (used by upgrade-path tests).
    public static let schemaVersion111 = 8

    /// The image cache schema version (`lexinemaImageCache.db` measured = 3).
    public static let imageCacheSchemaVersion = 3

    /// The image cache table DDL (`flutter_cache_manager`'s sqflite storage).
    public static let imageCacheObjectTable = """
    CREATE TABLE cacheObject (
            _id integer primary key,
            url text,
            key text,
            relativePath text,
            eTag text,
            validTill integer,
            touched integer,
            length integer
            )
    """

    // MARK: - Table DDL (verbatim from lib/db/tables.dart)

    static let sources = """
    CREATE TABLE IF NOT EXISTS "sources" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, "type" TEXT NOT NULL, "name" TEXT NOT NULL, "base_url" TEXT NULL, "local_path" TEXT NULL, "local_paths_json" TEXT NULL, "credential_ref" TEXT NULL, "remote_user_id" TEXT NULL, "needs_reauth" INTEGER NOT NULL DEFAULT 0 CHECK ("needs_reauth" IN (0, 1)), "enabled" INTEGER NOT NULL DEFAULT 1 CHECK ("enabled" IN (0, 1)), "show_in_sidebar" INTEGER NOT NULL DEFAULT 1 CHECK ("show_in_sidebar" IN (0, 1)), "sort_order" INTEGER NOT NULL DEFAULT 0, "created_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP))
    """

    static let mediaEntries = """
    CREATE TABLE IF NOT EXISTS "media_entries" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, "kind" TEXT NOT NULL, "tmdb_id" TEXT NULL, "imdb_id" TEXT NULL, "title" TEXT NOT NULL, "year" INTEGER NULL, "community_rating" REAL NULL, "overview" TEXT NULL, "poster_ref" TEXT NULL, "backdrop_ref" TEXT NULL, "people_json" TEXT NULL, "parent_entry_id" INTEGER NULL REFERENCES media_entries (id), "index_number" INTEGER NULL, "runtime_ms" INTEGER NULL, "added_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP))
    """

    static let mediaVersions = """
    CREATE TABLE IF NOT EXISTS "media_versions" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, "entry_id" INTEGER NOT NULL REFERENCES media_entries (id) ON DELETE CASCADE, "source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "remote_key" TEXT NOT NULL, "container" TEXT NULL, "width" INTEGER NULL, "height" INTEGER NULL, "file_size" INTEGER NULL, "file_modified_at" TEXT NULL, "file_etag" TEXT NULL, "updated_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP))
    """

    static let userData = """
    CREATE TABLE IF NOT EXISTS "user_data" ("entry_id" INTEGER NOT NULL REFERENCES media_entries (id) ON DELETE CASCADE, "position_ms" INTEGER NOT NULL DEFAULT 0, "played" INTEGER NOT NULL DEFAULT 0 CHECK ("played" IN (0, 1)), "favorite" INTEGER NOT NULL DEFAULT 0 CHECK ("favorite" IN (0, 1)), "play_count" INTEGER NOT NULL DEFAULT 0, "updated_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP), PRIMARY KEY ("entry_id"))
    """

    static let scrapeQueue = """
    CREATE TABLE IF NOT EXISTS "scrape_queue" ("source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "remote_key" TEXT NOT NULL, "file_size" INTEGER NULL, "file_modified_at" TEXT NULL, "file_etag" TEXT NULL, "status" TEXT NOT NULL DEFAULT 'pending', "attempts" INTEGER NOT NULL DEFAULT 0, "error" TEXT NULL, "updated_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP), PRIMARY KEY ("source_id", "remote_key"))
    """

    static let remoteFavorites = """
    CREATE TABLE IF NOT EXISTS "remote_favorites" ("source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "remote_key" TEXT NOT NULL, "added_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP), PRIMARY KEY ("source_id", "remote_key"))
    """

    static let translationCache = """
    CREATE TABLE IF NOT EXISTS "translation_cache" ("cache_key" TEXT NOT NULL, "translation" TEXT NOT NULL, "size_bytes" INTEGER NOT NULL, "last_access_ms" INTEGER NOT NULL, PRIMARY KEY ("cache_key"))
    """

    static let dictionaryCache = """
    CREATE TABLE IF NOT EXISTS "dictionary_cache" ("cache_key" TEXT NOT NULL, "entry_json" TEXT NOT NULL, "fetched_at_ms" INTEGER NOT NULL, PRIMARY KEY ("cache_key"))
    """

    static let externalSubtitleFiles = """
    CREATE TABLE IF NOT EXISTS "external_subtitle_files" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, "source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "remote_key" TEXT NOT NULL, "path" TEXT NOT NULL, "origin" TEXT NOT NULL, "language" TEXT NOT NULL, "title" TEXT NOT NULL, "added_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP))
    """

    static let fileBrowserPreferences = """
    CREATE TABLE IF NOT EXISTS "file_browser_preferences" ("source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "folder_view" INTEGER NOT NULL DEFAULT 0 CHECK ("folder_view" IN (0, 1)), "layout" TEXT NOT NULL DEFAULT 'grid', "sort" TEXT NOT NULL DEFAULT 'name', "sort_descending" INTEGER NOT NULL DEFAULT 0 CHECK ("sort_descending" IN (0, 1)), PRIMARY KEY ("source_id"))
    """

    static let trackSelections = """
    CREATE TABLE IF NOT EXISTS "track_selections" ("source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "remote_key" TEXT NOT NULL, "audio_ordinal" INTEGER NULL, "subtitle_remembered" INTEGER NOT NULL DEFAULT 0 CHECK ("subtitle_remembered" IN (0, 1)), "subtitle_ordinal" INTEGER NULL, "subtitle_path" TEXT NULL, "updated_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP), PRIMARY KEY ("source_id", "remote_key"))
    """

    static let subtitleTrackLanguages = """
    CREATE TABLE IF NOT EXISTS "subtitle_track_languages" ("source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "remote_key" TEXT NOT NULL, "track_key" TEXT NOT NULL, "languages" TEXT NOT NULL, "detected_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP), PRIMARY KEY ("source_id", "remote_key", "track_key"))
    """

    // MARK: - Index DDL

    static let idxMediaEntriesTmdb = "CREATE INDEX media_entries_tmdb ON media_entries (tmdb_id)"
    static let idxMediaEntriesImdb = "CREATE INDEX media_entries_imdb ON media_entries (imdb_id)"
    static let idxMediaEntriesParent = "CREATE INDEX media_entries_parent ON media_entries (parent_entry_id)"
    static let idxMediaVersionsEntry = "CREATE INDEX media_versions_entry ON media_versions (entry_id)"
    static let idxMediaVersionsLookup = "CREATE UNIQUE INDEX media_versions_lookup ON media_versions (source_id, remote_key)"
    static let idxScrapeQueueStatus = "CREATE INDEX scrape_queue_status ON scrape_queue (status, updated_at)"
    static let idxTranslationCacheLastAccess = "CREATE INDEX translation_cache_last_access ON translation_cache (last_access_ms)"
    static let idxExternalSubtitleFilesItem = "CREATE INDEX external_subtitle_files_item ON external_subtitle_files (source_id, remote_key)"

    /// v9 danmaku selection table (1.2.0 `danmaku_selections`; DDL taken from
    /// the real 1.2.0 library `.schema` output).
    static let danmakuSelections = """
    CREATE TABLE IF NOT EXISTS "danmaku_selections" ("source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "remote_key" TEXT NOT NULL, "kind" TEXT NOT NULL, "api_id" TEXT NULL, "episode_id" INTEGER NULL, "title" TEXT NOT NULL, "local_path" TEXT NULL, "offset_ms" INTEGER NOT NULL DEFAULT 0, "updated_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP), PRIMARY KEY ("source_id", "remote_key"))
    """

    static let idxDanmakuSelectionsItem = "CREATE INDEX danmaku_selections_item ON danmaku_selections (source_id, remote_key)"

    /// The v8 change: the `sources.connections_json` column (1.1.1).
    static let addConnectionsJson = #"ALTER TABLE "sources" ADD COLUMN "connections_json" TEXT NULL"#

    // MARK: - Migration groups

    /// v1 → v9 migration chain: each entry is the list of statements one
    /// version adds. The concatenation (``createStatements``) must match the
    /// original `sqlite_master` order exactly, otherwise `.schema` comparison
    /// fails.
    ///
    /// Grouping (which statements belong to which version) is inferred for the
    /// early versions but the concatenated order is not: tables first, then the
    /// v8 `ALTER` (so SQLite rewrites `sources` in place right after the other
    /// tables), then the indexes, then the v9 danmaku table + index.
    ///
    /// v8 and v9 are pinned by the real upgrade DBs / the 1.2.0 snapshot.
    public static let migrations: [[String]] = [
        // v1 sources / entries / versions / user data
        [sources, mediaEntries, mediaVersions, userData],
        // v2 scrape queue / remote favorites
        [scrapeQueue, remoteFavorites],
        // v3 translation / dictionary caches
        [translationCache, dictionaryCache],
        // v4 external subtitle registration
        [externalSubtitleFiles],
        // v5 file browser preferences
        [fileBrowserPreferences],
        // v6 track selection memory / subtitle track languages
        [trackSelections, subtitleTrackLanguages],
        // v7 indexes (the original puts all indexes in this one migration)
        [
            idxMediaEntriesTmdb,
            idxMediaEntriesImdb,
            idxMediaEntriesParent,
            idxMediaVersionsEntry,
            idxMediaVersionsLookup,
            idxScrapeQueueStatus,
            idxTranslationCacheLastAccess,
            idxExternalSubtitleFilesItem,
        ],
        // v8 sources.connections_json (1.1.1; an in-place ALTER: SQLite rewrites
        // the `sources` CREATE text and keeps its position in sqlite_master,
        // which is exactly what the golden v9 `.schema` shows).
        [addConnectionsJson],
        // v9 danmaku selections (1.2.0; the real 1.2.0 `.schema` places the
        // table and its index after `external_subtitle_files_item`).
        [danmakuSelections, idxDanmakuSelectionsItem],
    ]

    /// All statements for a fresh database, in `sqlite_master` order.
    public static var createStatements: [String] {
        migrations.flatMap { $0 }
    }

    /// Statements for one migration step (1-based version).
    public static func migration(forVersion version: Int) -> [String] {
        guard version >= 1, version <= migrations.count else { return [] }
        return migrations[version - 1]
    }

    /// Table names created by the schema, in creation order.
    public static let tableNames: [String] = [
        "sources", "media_entries", "media_versions", "user_data", "scrape_queue",
        "remote_favorites", "translation_cache", "dictionary_cache", "external_subtitle_files",
        "file_browser_preferences", "track_selections", "subtitle_track_languages",
        "danmaku_selections",
    ]

    /// Index names created by the schema.
    public static let indexNames: [String] = [
        "media_entries_tmdb", "media_entries_imdb", "media_entries_parent",
        "media_versions_entry", "media_versions_lookup", "scrape_queue_status",
        "translation_cache_last_access", "external_subtitle_files_item",
        "danmaku_selections_item",
    ]
}

/// Convenience aliases matching the Dart constant names.
public let lexinemaSchemaVersion = LexinemaTables.schemaVersion
public let lexinemaSchemaVersion111 = LexinemaTables.schemaVersion111
public let lexinemaImageCacheSchemaVersion = LexinemaTables.imageCacheSchemaVersion
public let imageCacheObjectTable = LexinemaTables.imageCacheObjectTable
public let lexinemaMigrations: [[String]] = LexinemaTables.migrations
public var lexinemaCreateStatements: [String] { LexinemaTables.createStatements }
