import Foundation
import LexinemaCore

/// `lexinemaImageCache.db` — the sqflite database behind the original
/// `services/image_cache_service.dart` (`flutter_cache_manager`'s `cacheObject`
/// table).
///
/// Consistency rules:
/// * file name `lexinemaImageCache.db`, `user_version = 3` (measured);
/// * the table DDL is replicated verbatim (``LexinemaTables/imageCacheObjectTable``);
/// * cache objects live next to it in `lexinemaImageCache/<uuid>.<ext>`, rows
///   store `relativePath`.
public final class ImageCacheDatabase: @unchecked Sendable {
    public let connection: SQLiteConnection
    public let path: String

    public static let dbFileName = "lexinemaImageCache.db"

    private init(connection: SQLiteConnection, path: String) {
        self.connection = connection
        self.path = path
    }

    deinit {
        connection.close()
    }

    /// Open (create / rebuild as needed) the image cache database.
    public static func open(_ path: String, log: DbLog? = nil) throws -> ImageCacheDatabase {
        let fileManager = FileManager.default
        let existed = fileManager.fileExists(atPath: path)
        let size = (try? fileManager.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0
        let fresh = !existed || size == 0

        let connection = try SQLiteConnection(path: path)
        do {
            try connection.execute("PRAGMA journal_mode = delete")
            let version = try connection.query("PRAGMA user_version").first?.int("user_version") ?? 0
            if fresh {
                try connection.execute(LexinemaTables.imageCacheObjectTable)
                try connection.execute("PRAGMA user_version = \(LexinemaTables.imageCacheSchemaVersion)")
            } else if version != LexinemaTables.imageCacheSchemaVersion {
                // The cache is disposable: a wrong version rebuilds an empty db.
                try connection.execute("DROP TABLE IF EXISTS cacheObject")
                try connection.execute(LexinemaTables.imageCacheObjectTable)
                try connection.execute("PRAGMA user_version = \(LexinemaTables.imageCacheSchemaVersion)")
            }
            let count = (try? connection.query("SELECT count(*) AS c FROM cacheObject").first?.int("c")) ?? 0
            log?(
                "lexinema.media",
                "Opened image cache at v\(LexinemaTables.imageCacheSchemaVersion) objects=\(count)",
                .opened
            )
            return ImageCacheDatabase(connection: connection, path: path)
        } catch {
            connection.close()
            throw error
        }
    }

    public var userVersion: Int {
        (try? connection.query("PRAGMA user_version").first?.int("user_version")) ?? 0
    }

    public func count() -> Int {
        (try? connection.query("SELECT count(*) AS c FROM cacheObject").first?.int("c")) ?? 0
    }

    public func totalBytes() -> Int {
        (try? connection.query("SELECT sum(length) AS s FROM cacheObject").first?.int("s")) ?? 0
    }

    /// All objects, most recently touched first.
    public func objects() -> [ImageCacheObject] {
        let rows = (try? connection.query(
            "SELECT _id, url, key, relativePath, eTag, validTill, touched, length FROM cacheObject ORDER BY touched DESC"
        )) ?? []
        return rows.compactMap(ImageCacheObject.fromRow)
    }

    public func find(_ key: String) -> ImageCacheObject? {
        let rows = (try? connection.query(
            "SELECT _id, url, key, relativePath, eTag, validTill, touched, length FROM cacheObject WHERE key = ? LIMIT 1",
            [.text(key)]
        )) ?? []
        return rows.first.flatMap(ImageCacheObject.fromRow)
    }

    /// Insert or update one row (the `flutter_cache_manager` `updateOrInsert`).
    ///
    /// The original schema has no unique index on `key` (only the `_id` primary
    /// key), so this looks up first then writes.
    public func upsert(_ object: ImageCacheObject) {
        let existing = (try? connection.query(
            "SELECT _id FROM cacheObject WHERE key = ? LIMIT 1",
            [.optionalText(object.key)]
        )) ?? []
        if existing.isEmpty {
            try? connection.execute(
                "INSERT INTO cacheObject (url, key, relativePath, eTag, validTill, touched, length) VALUES (?, ?, ?, ?, ?, ?, ?)",
                [
                    .optionalText(object.url),
                    .optionalText(object.key),
                    .text(object.relativePath),
                    .optionalText(object.eTag),
                    .optionalInt(object.validTill),
                    .int(Int64(object.touched)),
                    .optionalInt(object.length),
                ]
            )
        } else if let rowId = existing.first?.int("_id") {
            try? connection.execute(
                "UPDATE cacheObject SET url = ?, relativePath = ?, eTag = ?, validTill = ?, touched = ?, length = ? WHERE _id = ?",
                [
                    .optionalText(object.url),
                    .text(object.relativePath),
                    .optionalText(object.eTag),
                    .optionalInt(object.validTill),
                    .int(Int64(object.touched)),
                    .optionalInt(object.length),
                    .int(Int64(rowId)),
                ]
            )
        }
    }

    /// Touch: update `touched` (the original's "lastAccess").
    public func touch(_ key: String, touchedMs: Int) {
        try? connection.execute(
            "UPDATE cacheObject SET touched = ? WHERE key = ?",
            [.int(Int64(touchedMs)), .text(key)]
        )
    }

    public func remove(_ key: String) {
        try? connection.execute("DELETE FROM cacheObject WHERE key = ?", [.text(key)])
    }

    /// Rows eligible for eviction, least recently touched first (LRU).
    public func oldestFirst() -> [ImageCacheObject] {
        let rows = (try? connection.query(
            "SELECT _id, url, key, relativePath, eTag, validTill, touched, length FROM cacheObject ORDER BY touched ASC"
        )) ?? []
        return rows.compactMap(ImageCacheObject.fromRow)
    }

    public func close() {
        connection.close()
    }
}

/// One `cacheObject` row.
public struct ImageCacheObject: Sendable, Equatable {
    public var id: Int?
    public var url: String?
    public var key: String?
    public var relativePath: String
    public var eTag: String?
    public var validTill: Int?
    public var touched: Int
    public var length: Int?

    public init(
        id: Int? = nil,
        url: String? = nil,
        key: String? = nil,
        relativePath: String,
        eTag: String? = nil,
        validTill: Int? = nil,
        touched: Int,
        length: Int? = nil
    ) {
        self.id = id
        self.url = url
        self.key = key
        self.relativePath = relativePath
        self.eTag = eTag
        self.validTill = validTill
        self.touched = touched
        self.length = length
    }

    public static func fromRow(_ row: SQLiteRow) -> ImageCacheObject? {
        guard !row.isNull("relativePath") || !row.isNull("_id") else { return nil }
        return ImageCacheObject(
            id: row.int("_id"),
            url: row.string("url"),
            key: row.string("key"),
            relativePath: row.string("relativePath") ?? "",
            eTag: row.string("eTag"),
            validTill: row.int("validTill"),
            touched: row.int("touched") ?? 0,
            length: row.int("length")
        )
    }
}
