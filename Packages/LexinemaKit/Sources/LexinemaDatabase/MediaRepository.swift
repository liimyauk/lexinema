import Foundation
import LexinemaCore

/// `media_entries` / `media_versions` / `user_data` — port of
/// `db/media_repository.dart`.
///
/// * `entry`: movie / series / episode (`kind` + optional tmdb/imdb + parent).
/// * `version`: one specific file of an entry on a source (size/etag/dimensions).
/// * `user_data`: position / watched / favorite / play count.
public final class MediaRepository: Sendable {
    public let db: LexinemaDatabase

    public init(_ db: LexinemaDatabase) {
        self.db = db
    }

    // MARK: - Entries

    public func entryById(_ id: Int) -> EntryRow? {
        db.query("SELECT * FROM media_entries WHERE id = ? LIMIT 1", [.int(Int64(id))])
            .first.map { EntryRow.fromRow($0) }
    }

    public func entryByTmdb(_ tmdbId: String) -> EntryRow? {
        db.query("SELECT * FROM media_entries WHERE tmdb_id = ? LIMIT 1", [.text(tmdbId)])
            .first.map { EntryRow.fromRow($0) }
    }

    public func entryByImdb(_ imdbId: String) -> EntryRow? {
        db.query("SELECT * FROM media_entries WHERE imdb_id = ? LIMIT 1", [.text(imdbId)])
            .first.map { EntryRow.fromRow($0) }
    }

    @discardableResult
    public func insertEntry(_ entry: EntryRow) -> Int {
        db.execute(
            "INSERT INTO media_entries (kind, tmdb_id, imdb_id, title, year, "
                + "community_rating, overview, poster_ref, backdrop_ref, people_json, "
                + "parent_entry_id, index_number, runtime_ms, added_at) "
                + "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, COALESCE(?, CURRENT_TIMESTAMP))",
            [
                .text(entry.kind),
                .optionalText(entry.tmdbId),
                .optionalText(entry.imdbId),
                .text(entry.title),
                .optionalInt(entry.year),
                .optionalDouble(entry.communityRating),
                .optionalText(entry.overview),
                .optionalText(entry.posterRef),
                .optionalText(entry.backdropRef),
                .optionalText(entry.peopleJson),
                .optionalInt(entry.parentEntryId),
                .optionalInt(entry.indexNumber),
                .optionalInt(entry.runtimeMs),
                .optionalText(entry.addedAt),
            ]
        )
        return db.lastInsertRowId
    }

    public func updateEntryMetadata(
        _ id: Int,
        title: String? = nil,
        year: Int? = nil,
        communityRating: Double? = nil,
        overview: String? = nil,
        posterRef: String? = nil,
        backdropRef: String? = nil,
        peopleJson: String? = nil,
        runtimeMs: Int? = nil
    ) {
        db.execute(
            "UPDATE media_entries SET title = COALESCE(?, title), year = COALESCE(?, year), "
                + "community_rating = COALESCE(?, community_rating), overview = COALESCE(?, overview), "
                + "poster_ref = COALESCE(?, poster_ref), backdrop_ref = COALESCE(?, backdrop_ref), "
                + "people_json = COALESCE(?, people_json), runtime_ms = COALESCE(?, runtime_ms) WHERE id = ?",
            [
                .optionalText(title),
                .optionalInt(year),
                .optionalDouble(communityRating),
                .optionalText(overview),
                .optionalText(posterRef),
                .optionalText(backdropRef),
                .optionalText(peopleJson),
                .optionalInt(runtimeMs),
                .int(Int64(id)),
            ]
        )
    }

    /// Recently added (videos tab "Recently added").
    public func recentlyAdded(limit: Int = 60) -> [EntryRow] {
        db.query("SELECT * FROM media_entries ORDER BY added_at DESC, id DESC LIMIT ?", [.int(Int64(limit))])
            .map { EntryRow.fromRow($0) }
    }

    public func children(_ parentId: Int) -> [EntryRow] {
        db.query(
            "SELECT * FROM media_entries WHERE parent_entry_id = ? ORDER BY index_number ASC, id ASC",
            [.int(Int64(parentId))]
        ).map { EntryRow.fromRow($0) }
    }

    public func entryCount() -> Int {
        db.query("SELECT count(*) AS c FROM media_entries").first?.int("c") ?? 0
    }

    /// Children of a series' seasons, ordered by index (season lookup helper).
    public func seasons(of seriesId: Int) -> [EntryRow] {
        db.query(
            "SELECT * FROM media_entries WHERE parent_entry_id = ? ORDER BY index_number ASC, id ASC",
            [.int(Int64(seriesId))]
        ).map { EntryRow.fromRow($0) }
    }

    /// Episodes of a season, ordered by index.
    public func episodes(of seasonId: Int) -> [EntryRow] {
        db.query(
            "SELECT * FROM media_entries WHERE parent_entry_id = ? ORDER BY index_number ASC, id ASC",
            [.int(Int64(seasonId))]
        ).map { EntryRow.fromRow($0) }
    }

    // MARK: - Versions

    @discardableResult
    public func insertVersion(_ version: VersionRow) -> Int {
        db.execute(
            "INSERT INTO media_versions (entry_id, source_id, remote_key, container, "
                + "width, height, file_size, file_modified_at, file_etag, updated_at) "
                + "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, COALESCE(?, CURRENT_TIMESTAMP))",
            [
                .int(Int64(version.entryId)),
                .int(Int64(version.sourceId)),
                .text(version.remoteKey),
                .optionalText(version.container),
                .optionalInt(version.width),
                .optionalInt(version.height),
                .optionalInt(version.fileSize),
                .optionalText(version.fileModifiedAt),
                .optionalText(version.fileEtag),
                .optionalText(version.updatedAt),
            ]
        )
        return db.lastInsertRowId
    }

    /// `media_versions_lookup` is unique(source_id, remote_key): an existing
    /// version is updated in place via a single UPSERT statement. Returns the version row id.
    @discardableResult
    public func upsertVersion(_ version: VersionRow) -> Int {
        let rows = db.query(
            "INSERT INTO media_versions (entry_id, source_id, remote_key, container, "
                + "width, height, file_size, file_modified_at, file_etag, updated_at) "
                + "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, COALESCE(?, CURRENT_TIMESTAMP)) "
                + "ON CONFLICT(source_id, remote_key) DO UPDATE SET "
                + "entry_id = excluded.entry_id, container = excluded.container, "
                + "width = excluded.width, height = excluded.height, "
                + "file_size = excluded.file_size, file_modified_at = excluded.file_modified_at, "
                + "file_etag = excluded.file_etag, updated_at = excluded.updated_at "
                + "RETURNING id",
            [
                .int(Int64(version.entryId)),
                .int(Int64(version.sourceId)),
                .text(version.remoteKey),
                .optionalText(version.container),
                .optionalInt(version.width),
                .optionalInt(version.height),
                .optionalInt(version.fileSize),
                .optionalText(version.fileModifiedAt),
                .optionalText(version.fileEtag),
                .optionalText(version.updatedAt),
            ]
        )
        return rows.first?.int("id") ?? db.lastInsertRowId
    }

    public func versionFor(_ sourceId: Int, _ remoteKey: String) -> VersionRow? {
        db.query(
            "SELECT * FROM media_versions WHERE source_id = ? AND remote_key = ? LIMIT 1",
            [.int(Int64(sourceId)), .text(remoteKey)]
        ).first.map { VersionRow.fromRow($0) }
    }

    /// Single version lookup by `entry_id` using the `media_versions_entry` index.
    public func versionForEntry(_ entryId: Int) -> VersionRow? {
        db.query(
            "SELECT * FROM media_versions WHERE entry_id = ? LIMIT 1",
            [.int(Int64(entryId))]
        ).first.map { VersionRow.fromRow($0) }
    }

    /// Video size backfill.
    public func setVersionSize(_ versionId: Int, width: Int? = nil, height: Int? = nil) {
        db.execute(
            "UPDATE media_versions SET width = ?, height = ? WHERE id = ?",
            [.optionalInt(width), .optionalInt(height), .int(Int64(versionId))]
        )
    }

    /// Versions missing width/height (video size backfill input).
    public func versionsMissingVideoSize(limit: Int = 20) -> [VersionRow] {
        db.query(
            "SELECT * FROM media_versions WHERE width IS NULL OR height IS NULL "
                + "ORDER BY updated_at ASC LIMIT ?",
            [.int(Int64(limit))]
        ).map { VersionRow.fromRow($0) }
    }

    // MARK: - Library views (scrape results → playable cards)

    /// Library view: top-level entries (movie/series/no-parent fallback) or
    /// "watching" entries.
    ///
    /// * default (`topLevelOnly`): movies and fallback entries own a version;
    ///   series rows qualify through `EXISTS` (series → season → episode
    ///   versions) with version columns null (expanded on play).
    /// * `watching`: entries with progress not yet finished (movies / episodes;
    ///   series rows have no own `user_data` and never match).
    /// * `favorite`: favorites (`user_data.favorite = 1`), not restricted to
    ///   top level — the favorites page / videos tab "Favorites" data source.
    public func libraryRows(
        topLevelOnly: Bool = true,
        watching: Bool = false,
        favorite: Bool = false,
        limit: Int = 500
    ) -> [LibraryEntryRow] {
        let selectColumns = "SELECT e.id AS entry_id, e.kind, e.tmdb_id, e.title, e.year, "
            + "e.community_rating, e.overview, e.poster_ref, e.parent_entry_id, "
            + "e.index_number, e.added_at, v.id AS version_id, v.source_id, "
            + "v.remote_key, v.width, v.height, "
            + "COALESCE(u.position_ms, 0) AS position_ms, "
            + "COALESCE(u.played, 0) AS played, "
            + "e.runtime_ms, e.backdrop_ref, "
            + "COALESCE(u.favorite, 0) AS favorite "
        let singleVersionJoin = "LEFT JOIN media_versions v ON v.id = ("
            + "SELECT mv.id FROM media_versions mv WHERE mv.entry_id = e.id ORDER BY mv.id ASC LIMIT 1) "
        let sql: String
        if watching {
            sql = selectColumns
                + "FROM media_entries e "
                + singleVersionJoin
                + "LEFT JOIN user_data u ON u.entry_id = e.id "
                + "WHERE u.position_ms > 0 AND u.played = 0 "
                + "ORDER BY e.added_at DESC, e.id DESC LIMIT ?"
        } else if favorite {
            sql = selectColumns
                + "FROM media_entries e "
                + singleVersionJoin
                + "LEFT JOIN user_data u ON u.entry_id = e.id "
                + "WHERE u.favorite = 1 "
                + "ORDER BY e.added_at DESC, e.id DESC LIMIT ?"
        } else if topLevelOnly {
            // Single-pass CTE collects entry IDs with direct or nested episode versions,
            // deduplicated by e.id (avoiding double correlated EXISTS scans and multi-version duplicates).
            sql = "WITH top_ids(id) AS ("
                + "SELECT v.entry_id FROM media_versions v "
                + "UNION "
                + "SELECT ep.parent_entry_id FROM media_versions v "
                + "JOIN media_entries ep ON ep.id = v.entry_id "
                + "WHERE ep.parent_entry_id IS NOT NULL "
                + "UNION "
                + "SELECT se.parent_entry_id FROM media_versions v "
                + "JOIN media_entries ep ON ep.id = v.entry_id "
                + "JOIN media_entries se ON se.id = ep.parent_entry_id "
                + "WHERE se.parent_entry_id IS NOT NULL"
                + ") "
                + selectColumns
                + "FROM top_ids t "
                + "JOIN media_entries e ON e.id = t.id "
                + singleVersionJoin
                + "LEFT JOIN user_data u ON u.entry_id = e.id "
                + "WHERE (e.kind IN ('movie','series') OR e.parent_entry_id IS NULL) "
                + "ORDER BY e.added_at DESC, e.id DESC LIMIT ?"
        } else {
            sql = selectColumns
                + "FROM media_entries e "
                + singleVersionJoin
                + "LEFT JOIN user_data u ON u.entry_id = e.id "
                + "ORDER BY e.added_at DESC, e.id DESC LIMIT ?"
        }
        return db.query(sql, [.int(Int64(limit))]).map { LibraryEntryRow.fromRow($0) }
    }

    /// Single library row point lookup by `entry_id`.
    public func libraryRow(entryId: Int) -> LibraryEntryRow? {
        let sql = "SELECT e.id AS entry_id, e.kind, e.tmdb_id, e.title, e.year, "
            + "e.community_rating, e.overview, e.poster_ref, e.parent_entry_id, "
            + "e.index_number, e.added_at, v.id AS version_id, v.source_id, "
            + "v.remote_key, v.width, v.height, "
            + "COALESCE(u.position_ms, 0) AS position_ms, "
            + "COALESCE(u.played, 0) AS played, "
            + "e.runtime_ms, e.backdrop_ref, "
            + "COALESCE(u.favorite, 0) AS favorite "
            + "FROM media_entries e "
            + "LEFT JOIN media_versions v ON v.id = ("
            + "SELECT mv.id FROM media_versions mv WHERE mv.entry_id = e.id ORDER BY mv.id ASC LIMIT 1) "
            + "LEFT JOIN user_data u ON u.entry_id = e.id "
            + "WHERE e.id = ? LIMIT 1"
        return db.query(sql, [.int(Int64(entryId))]).first.map { LibraryEntryRow.fromRow($0) }
    }

    /// All episode versions under a series (or season), in season/episode order.
    public func episodeVersionsOf(_ seriesEntryId: Int) -> [VersionRow] {
        db.query(
            "SELECT v.* FROM media_versions v "
                + "JOIN media_entries ep ON ep.id = v.entry_id "
                + "WHERE ep.kind = 'episode' AND ("
                + "  ep.parent_entry_id = ? "
                + "  OR ep.parent_entry_id IN (SELECT id FROM media_entries WHERE parent_entry_id = ?)"
                + ") ORDER BY ep.parent_entry_id ASC, ep.index_number ASC, ep.id ASC",
            [.int(Int64(seriesEntryId)), .int(Int64(seriesEntryId))]
        ).map { VersionRow.fromRow($0) }
    }

    /// Primary version row for each episode under a series (or season), keyed by episode `entry_id`.
    /// Uses a single joined query (no N+1) and picks the earliest `media_versions.id` per episode.
    public func episodePrimaryVersionsOf(_ seriesEntryId: Int) -> [Int: VersionRow] {
        let rows = db.query(
            "SELECT v.* FROM media_versions v "
                + "JOIN media_entries ep ON ep.id = v.entry_id "
                + "WHERE ep.kind = 'episode' AND ("
                + "  ep.parent_entry_id = ? "
                + "  OR ep.parent_entry_id IN (SELECT id FROM media_entries WHERE parent_entry_id = ?)"
                + ") ORDER BY ep.parent_entry_id ASC, ep.index_number ASC, ep.id ASC, v.id ASC",
            [.int(Int64(seriesEntryId)), .int(Int64(seriesEntryId))]
        ).map { VersionRow.fromRow($0) }
        var map: [Int: VersionRow] = [:]
        map.reserveCapacity(rows.count)
        for row in rows where map[row.entryId] == nil {
            map[row.entryId] = row
        }
        return map
    }

    /// One joined query for the episode playback queue fields (avoids N+1).
    public func episodePlaybackRowsOf(_ seriesEntryId: Int) -> [LibraryEntryRow] {
        db.query(
            "SELECT ep.id AS entry_id, ep.kind, ep.tmdb_id, ep.title, ep.year, "
                + "ep.community_rating, ep.overview, ep.poster_ref, ep.parent_entry_id, "
                + "ep.index_number, ep.added_at, v.id AS version_id, v.source_id, "
                + "v.remote_key, v.width, v.height, "
                + "COALESCE(u.position_ms, 0) AS position_ms, "
                + "COALESCE(u.played, 0) AS played, "
                + "ep.runtime_ms, ep.backdrop_ref, "
                + "COALESCE(u.favorite, 0) AS favorite "
                + "FROM media_versions v "
                + "JOIN media_entries ep ON ep.id = v.entry_id "
                + "LEFT JOIN user_data u ON u.entry_id = ep.id "
                + "WHERE ep.kind = 'episode' AND ("
                + "  ep.parent_entry_id = ? "
                + "  OR ep.parent_entry_id IN (SELECT id FROM media_entries WHERE parent_entry_id = ?)"
                + ") ORDER BY ep.parent_entry_id ASC, ep.index_number ASC, ep.id ASC",
            [.int(Int64(seriesEntryId)), .int(Int64(seriesEntryId))]
        ).map { LibraryEntryRow.fromRow($0) }
    }

    /// Local resume: the `db:<versionId>` queue key looks up its entry here.
    public func versionById(_ versionId: Int) -> VersionRow? {
        db.query("SELECT * FROM media_versions WHERE id = ? LIMIT 1", [.int(Int64(versionId))])
            .first.map { VersionRow.fromRow($0) }
    }

    /// Record a version's position / completion (the local resume write path).
    public func recordVersionPosition(_ versionId: Int, positionMs: Int, finished: Bool) {
        guard let version = versionById(versionId) else { return }
        if finished {
            recordPlayed(version.entryId)
        } else {
            recordPosition(version.entryId, positionMs)
        }
    }

    // MARK: - user_data

    public func userData(_ entryId: Int) -> UserData {
        db.query("SELECT * FROM user_data WHERE entry_id = ? LIMIT 1", [.int(Int64(entryId))])
            .first.map { UserData.fromRow($0) } ?? UserData(entryId: entryId)
    }

    /// Record playback position (resume).
    public func recordPosition(_ entryId: Int, _ positionMs: Int) {
        db.execute(
            "INSERT INTO user_data (entry_id, position_ms, updated_at) VALUES (?, ?, CURRENT_TIMESTAMP) "
                + "ON CONFLICT(entry_id) DO UPDATE SET position_ms = excluded.position_ms, "
                + "updated_at = CURRENT_TIMESTAMP",
            [.int(Int64(entryId)), .int(Int64(positionMs))]
        )
    }

    /// Playback finished: position 0, watched = 1, play count +1.
    public func recordPlayed(_ entryId: Int) {
        db.execute(
            "INSERT INTO user_data (entry_id, position_ms, played, play_count, updated_at) "
                + "VALUES (?, 0, 1, 1, CURRENT_TIMESTAMP) "
                + "ON CONFLICT(entry_id) DO UPDATE SET position_ms = 0, played = 1, "
                + "play_count = play_count + 1, updated_at = CURRENT_TIMESTAMP",
            [.int(Int64(entryId))]
        )
    }

    public func setFavorite(_ entryId: Int, _ favorite: Bool) {
        db.execute(
            "INSERT INTO user_data (entry_id, favorite, updated_at) VALUES (?, ?, CURRENT_TIMESTAMP) "
                + "ON CONFLICT(entry_id) DO UPDATE SET favorite = excluded.favorite, "
                + "updated_at = CURRENT_TIMESTAMP",
            [.int(Int64(entryId)), .bool(favorite)]
        )
    }

    /// Mark / unmark watched (does not change play count).
    public func setPlayedFlag(_ entryId: Int, _ played: Bool) {
        db.execute(
            "INSERT INTO user_data (entry_id, played, updated_at) VALUES (?, ?, CURRENT_TIMESTAMP) "
                + "ON CONFLICT(entry_id) DO UPDATE SET played = excluded.played, "
                + "updated_at = CURRENT_TIMESTAMP",
            [.int(Int64(entryId)), .bool(played)]
        )
    }

    public func playedEntries(limit: Int = 100) -> [UserData] {
        db.query(
            "SELECT * FROM user_data WHERE played = 1 ORDER BY updated_at DESC LIMIT ?",
            [.int(Int64(limit))]
        ).map { UserData.fromRow($0) }
    }

    /// Watched-but-not-finished entries (home "Continue watching" source).
    public func watchingEntries(limit: Int = 100) -> [UserData] {
        db.query(
            "SELECT * FROM user_data WHERE position_ms > 0 AND played = 0 ORDER BY updated_at DESC LIMIT ?",
            [.int(Int64(limit))]
        ).map { UserData.fromRow($0) }
    }

    /// Favorites (home "Favorites" source).
    public func favoriteEntries(limit: Int = 200) -> [UserData] {
        db.query(
            "SELECT * FROM user_data WHERE favorite = 1 ORDER BY updated_at DESC LIMIT ?",
            [.int(Int64(limit))]
        ).map { UserData.fromRow($0) }
    }
}

/// One `media_entries` row.
public struct EntryRow: Sendable, Equatable {
    public var id: Int?
    public var kind: String
    public var tmdbId: String?
    public var imdbId: String?
    public var title: String
    public var year: Int?
    public var communityRating: Double?
    public var overview: String?
    public var posterRef: String?
    public var backdropRef: String?
    public var peopleJson: String?
    public var parentEntryId: Int?
    public var indexNumber: Int?
    public var runtimeMs: Int?
    public var addedAt: String?

    public init(
        id: Int? = nil,
        kind: String,
        tmdbId: String? = nil,
        imdbId: String? = nil,
        title: String,
        year: Int? = nil,
        communityRating: Double? = nil,
        overview: String? = nil,
        posterRef: String? = nil,
        backdropRef: String? = nil,
        peopleJson: String? = nil,
        parentEntryId: Int? = nil,
        indexNumber: Int? = nil,
        runtimeMs: Int? = nil,
        addedAt: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.tmdbId = tmdbId
        self.imdbId = imdbId
        self.title = title
        self.year = year
        self.communityRating = communityRating
        self.overview = overview
        self.posterRef = posterRef
        self.backdropRef = backdropRef
        self.peopleJson = peopleJson
        self.parentEntryId = parentEntryId
        self.indexNumber = indexNumber
        self.runtimeMs = runtimeMs
        self.addedAt = addedAt
    }

    public static func fromRow(_ row: SQLiteRow) -> EntryRow {
        EntryRow(
            id: row.int("id"),
            kind: row.string("kind") ?? "",
            tmdbId: row.string("tmdb_id"),
            imdbId: row.string("imdb_id"),
            title: row.string("title") ?? "",
            year: row.int("year"),
            communityRating: row.double("community_rating"),
            overview: row.string("overview"),
            posterRef: row.string("poster_ref"),
            backdropRef: row.string("backdrop_ref"),
            peopleJson: row.string("people_json"),
            parentEntryId: row.int("parent_entry_id"),
            indexNumber: row.int("index_number"),
            runtimeMs: row.int("runtime_ms"),
            addedAt: row.string("added_at")
        )
    }
}

/// One `media_versions` row.
public struct VersionRow: Sendable, Equatable {
    public var id: Int?
    public var entryId: Int
    public var sourceId: Int
    public var remoteKey: String
    public var container: String?
    public var width: Int?
    public var height: Int?
    public var fileSize: Int?
    public var fileModifiedAt: String?
    public var fileEtag: String?
    public var updatedAt: String?

    public init(
        id: Int? = nil,
        entryId: Int,
        sourceId: Int,
        remoteKey: String,
        container: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        fileSize: Int? = nil,
        fileModifiedAt: String? = nil,
        fileEtag: String? = nil,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.entryId = entryId
        self.sourceId = sourceId
        self.remoteKey = remoteKey
        self.container = container
        self.width = width
        self.height = height
        self.fileSize = fileSize
        self.fileModifiedAt = fileModifiedAt
        self.fileEtag = fileEtag
        self.updatedAt = updatedAt
    }

    public static func fromRow(_ row: SQLiteRow) -> VersionRow {
        VersionRow(
            id: row.int("id"),
            entryId: row.int("entry_id") ?? 0,
            sourceId: row.int("source_id") ?? 0,
            remoteKey: row.string("remote_key") ?? "",
            container: row.string("container"),
            width: row.int("width"),
            height: row.int("height"),
            fileSize: row.int("file_size"),
            fileModifiedAt: row.string("file_modified_at"),
            fileEtag: row.string("file_etag"),
            updatedAt: row.string("updated_at")
        )
    }

    /// Converts stored version columns into `MediaTechSpecs` with URL sanitization.
    public func toTechSpecs(sourceLabel: String? = nil) -> MediaTechSpecs {
        let video: MediaVideoStreamInfo?
        if (width ?? 0) > 0 || (height ?? 0) > 0 {
            video = MediaVideoStreamInfo(width: width, height: height)
        } else {
            video = nil
        }
        return MediaTechSpecs(
            container: container,
            sizeBytes: fileSize.map(Int64.init),
            filePath: MediaTechSpecFormatter.sanitizeFilePath(remoteKey),
            video: video,
            sourceLabel: sourceLabel
        )
    }
}

/// One `libraryRows()` row: entry + version + watch state.
public struct LibraryEntryRow: Sendable, Equatable {
    public var entryId: Int
    public var kind: String
    public var tmdbId: String?
    public var title: String
    public var year: Int?
    public var rating: Double?
    public var overview: String?
    public var posterRef: String?
    public var parentEntryId: Int?
    public var indexNumber: Int?
    public var addedAt: String?
    /// Series rows have no own version (versions live on episodes); these can be nil.
    public var versionId: Int?
    public var sourceId: Int?
    public var remoteKey: String?
    public var width: Int?
    public var height: Int?
    public var positionMs: Int
    public var played: Bool
    public var runtimeMs: Int?
    public var backdropRef: String?
    public var favorite: Bool

    public init(
        entryId: Int,
        kind: String,
        tmdbId: String? = nil,
        title: String,
        year: Int? = nil,
        rating: Double? = nil,
        overview: String? = nil,
        posterRef: String? = nil,
        parentEntryId: Int? = nil,
        indexNumber: Int? = nil,
        addedAt: String? = nil,
        versionId: Int? = nil,
        sourceId: Int? = nil,
        remoteKey: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        positionMs: Int = 0,
        played: Bool = false,
        runtimeMs: Int? = nil,
        backdropRef: String? = nil,
        favorite: Bool = false
    ) {
        self.entryId = entryId
        self.kind = kind
        self.tmdbId = tmdbId
        self.title = title
        self.year = year
        self.rating = rating
        self.overview = overview
        self.posterRef = posterRef
        self.parentEntryId = parentEntryId
        self.indexNumber = indexNumber
        self.addedAt = addedAt
        self.versionId = versionId
        self.sourceId = sourceId
        self.remoteKey = remoteKey
        self.width = width
        self.height = height
        self.positionMs = positionMs
        self.played = played
        self.runtimeMs = runtimeMs
        self.backdropRef = backdropRef
        self.favorite = favorite
    }

    public static func fromRow(_ row: SQLiteRow) -> LibraryEntryRow {
        LibraryEntryRow(
            entryId: row.int("entry_id") ?? 0,
            kind: row.string("kind") ?? "",
            tmdbId: row.string("tmdb_id"),
            title: row.string("title") ?? "",
            year: row.int("year"),
            rating: row.double("community_rating"),
            overview: row.string("overview"),
            posterRef: row.string("poster_ref"),
            parentEntryId: row.int("parent_entry_id"),
            indexNumber: row.int("index_number"),
            addedAt: row.string("added_at"),
            versionId: row.int("version_id"),
            sourceId: row.int("source_id"),
            remoteKey: row.string("remote_key"),
            width: row.int("width"),
            height: row.int("height"),
            positionMs: row.int("position_ms") ?? 0,
            played: (row.int("played") ?? 0) != 0,
            runtimeMs: row.int("runtime_ms"),
            backdropRef: row.string("backdrop_ref"),
            favorite: (row.int("favorite") ?? 0) != 0
        )
    }
}

/// One `user_data` row.
public struct UserData: Sendable, Equatable {
    public var entryId: Int
    public var positionMs: Int
    public var played: Bool
    public var favorite: Bool
    public var playCount: Int
    public var updatedAt: String?

    public init(
        entryId: Int,
        positionMs: Int = 0,
        played: Bool = false,
        favorite: Bool = false,
        playCount: Int = 0,
        updatedAt: String? = nil
    ) {
        self.entryId = entryId
        self.positionMs = positionMs
        self.played = played
        self.favorite = favorite
        self.playCount = playCount
        self.updatedAt = updatedAt
    }

    public static func fromRow(_ row: SQLiteRow) -> UserData {
        UserData(
            entryId: row.int("entry_id") ?? 0,
            positionMs: row.int("position_ms") ?? 0,
            played: (row.int("played") ?? 0) != 0,
            favorite: (row.int("favorite") ?? 0) != 0,
            playCount: row.int("play_count") ?? 0,
            updatedAt: row.string("updated_at")
        )
    }
}
