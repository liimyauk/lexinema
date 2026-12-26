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
    /// Optional overlay supplying unflushed in-memory `touched` timestamps (keyed by `_id`).
    /// Wired by `ImageCacheService` so readers see fresh timestamps without forcing fsync on reads.
    var touchOverlay: (@Sendable () -> [Int: Int])?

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
            // Non-persistent connection-level tuning (does not affect `.schema` or `journal_mode`).
            try? connection.execute("PRAGMA synchronous = NORMAL")
            try? connection.execute("PRAGMA temp_store = MEMORY")
            try? connection.execute("PRAGMA cache_size = -8000")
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

    /// Lightweight metadata rows for in-memory indexing (`ImageCacheService`).
    public func allMetaRows() -> [ImageCacheMeta] {
        let rows = (try? connection.query(
            "SELECT _id, key, relativePath, validTill, touched, length FROM cacheObject"
        )) ?? []
        return rows.compactMap { row -> ImageCacheMeta? in
            guard let id = row.int("_id"), let key = row.string("key") else { return nil }
            return ImageCacheMeta(
                id: id,
                key: key,
                relativePath: row.string("relativePath") ?? "",
                validTill: row.int("validTill"),
                touched: row.int("touched") ?? 0,
                length: row.int("length") ?? 0
            )
        }
    }

    /// All objects, most recently touched first.
    public func objects() -> [ImageCacheObject] {
        let rows = (try? connection.query(
            "SELECT _id, url, key, relativePath, eTag, validTill, touched, length FROM cacheObject ORDER BY touched DESC"
        )) ?? []
        let overlay = touchOverlay?()
        var list = rows.compactMap(ImageCacheObject.fromRow)
        if let overlay, !overlay.isEmpty {
            for i in list.indices {
                if let id = list[i].id, let pending = overlay[id] {
                    list[i].touched = pending
                }
            }
            list.sort { $0.touched > $1.touched }
        }
        return list
    }

    public func find(_ key: String) -> ImageCacheObject? {
        let rows = (try? connection.query(
            "SELECT _id, url, key, relativePath, eTag, validTill, touched, length FROM cacheObject WHERE key = ? LIMIT 1",
            [.text(key)]
        )) ?? []
        guard var object = rows.first.flatMap(ImageCacheObject.fromRow) else { return nil }
        if let id = object.id, let overlay = touchOverlay?(), let pending = overlay[id] {
            object.touched = pending
        }
        return object
    }

    /// Insert or update one row (the `flutter_cache_manager` `updateOrInsert`).
    ///
    /// The original schema has no unique index on `key` (only the `_id` primary
    /// key), so this looks up first then writes.
    public func upsert(_ object: ImageCacheObject) {
        _ = upsertReturningId(object)
    }

    /// Insert or update one row atomically, returning its `_id`.
    @discardableResult
    public func upsertReturningId(_ object: ImageCacheObject) -> Int? {
        try? connection.transaction {
            let existing = try connection.query(
                "SELECT _id FROM cacheObject WHERE key = ? LIMIT 1",
                [.optionalText(object.key)]
            )
            if let rowId = existing.first?.int("_id") {
                try connection.execute(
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
                return rowId
            } else {
                try connection.execute(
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
                return connection.lastInsertRowId
            }
        }
    }

    /// Touch: update `touched` (the original's "lastAccess").
    public func touch(_ key: String, touchedMs: Int) {
        try? connection.execute(
            "UPDATE cacheObject SET touched = ? WHERE key = ?",
            [.int(Int64(touchedMs)), .text(key)]
        )
    }

    /// Batch touch updates by `_id` in a single transaction.
    public func touchBatch(_ updates: [(id: Int, touched: Int)]) {
        guard !updates.isEmpty else { return }
        try? connection.transaction {
            for item in updates {
                try connection.execute(
                    "UPDATE cacheObject SET touched = ? WHERE _id = ?",
                    [.int(Int64(item.touched)), .int(Int64(item.id))]
                )
            }
        }
    }

    public func remove(_ key: String) {
        try? connection.execute("DELETE FROM cacheObject WHERE key = ?", [.text(key)])
    }

    /// Delete rows by `_id` in chunked statements inside a single transaction.
    public func removeByIds(_ ids: [Int]) {
        guard !ids.isEmpty else { return }
        let chunkSize = 500
        try? connection.transaction {
            var offset = 0
            while offset < ids.count {
                let end = min(offset + chunkSize, ids.count)
                let slice = ids[offset..<end]
                let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ",")
                let binds = slice.map { SQLiteBind.int(Int64($0)) }
                try connection.execute("DELETE FROM cacheObject WHERE _id IN (\(placeholders))", binds)
                offset = end
            }
        }
    }

    /// Remove all rows from `cacheObject`.
    public func removeAll() {
        try? connection.execute("DELETE FROM cacheObject")
    }

    /// Rows eligible for eviction, least recently touched first (LRU).
    public func oldestFirst() -> [ImageCacheObject] {
        let rows = (try? connection.query(
            "SELECT _id, url, key, relativePath, eTag, validTill, touched, length FROM cacheObject ORDER BY touched ASC"
        )) ?? []
        let overlay = touchOverlay?()
        var list = rows.compactMap(ImageCacheObject.fromRow)
        if let overlay, !overlay.isEmpty {
            for i in list.indices {
                if let id = list[i].id, let pending = overlay[id] {
                    list[i].touched = pending
                }
            }
            list.sort { $0.touched < $1.touched }
        }
        return list
    }

    public func close() {
        touchOverlay = nil
        connection.close()
    }
}

/// Lightweight in-memory metadata entry for `ImageCacheService`.
public struct ImageCacheMeta: Sendable, Equatable {
    public var id: Int
    public var key: String
    public var relativePath: String
    public var validTill: Int?
    public var touched: Int
    public var length: Int

    public init(
        id: Int,
        key: String,
        relativePath: String,
        validTill: Int? = nil,
        touched: Int,
        length: Int
    ) {
        self.id = id
        self.key = key
        self.relativePath = relativePath
        self.validTill = validTill
        self.touched = touched
        self.length = length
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
