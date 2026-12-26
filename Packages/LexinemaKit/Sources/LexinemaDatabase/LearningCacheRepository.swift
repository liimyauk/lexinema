import Foundation
import LexinemaCore

/// `translation_cache` / `dictionary_cache` — port of
/// `db/learning_cache_repository.dart`.
///
/// * `translation_cache`: LRU eviction by `last_access_ms` (the
///   `translation_cache_last_access` index exists for it), `size_bytes` for
///   the usage total.
/// * `dictionary_cache`: lookup result JSON + fetch time.
public final class LearningCacheRepository: @unchecked Sendable {
    public let db: LexinemaDatabase
    private let lock = NSLock()
    private var cachedTranslationBytes: Int?

    public init(_ db: LexinemaDatabase) {
        self.db = db
    }

    // MARK: - translation_cache

    public func translation(_ cacheKey: String) -> String? {
        db.query(
            "SELECT translation FROM translation_cache WHERE cache_key = ? LIMIT 1",
            [.text(cacheKey)]
        ).first?.string("translation")
    }

    /// Refresh `last_access_ms` on a hit (the LRU "recently used" mark).
    public func touchTranslation(_ cacheKey: String, nowMs: Int) {
        db.execute(
            "UPDATE translation_cache SET last_access_ms = ? WHERE cache_key = ?",
            [.int(Int64(nowMs)), .text(cacheKey)]
        )
    }

    public func putTranslation(cacheKey: String, translation: String, nowMs: Int) {
        let newSize = translation.utf8.count
        lock.lock()
        let knownTotal = cachedTranslationBytes
        lock.unlock()

        if let knownTotal {
            do {
                let oldSize = try db.transaction { () -> Int in
                    let prev = try db.select(
                        "SELECT size_bytes FROM translation_cache WHERE cache_key = ? LIMIT 1",
                        [.text(cacheKey)]
                    ).first?.int("size_bytes") ?? 0
                    try db.run(
                        "INSERT INTO translation_cache (cache_key, translation, size_bytes, last_access_ms) "
                            + "VALUES (?, ?, ?, ?) "
                            + "ON CONFLICT(cache_key) DO UPDATE SET translation = excluded.translation, "
                            + "size_bytes = excluded.size_bytes, last_access_ms = excluded.last_access_ms",
                        [
                            .text(cacheKey),
                            .text(translation),
                            .int(Int64(newSize)),
                            .int(Int64(nowMs)),
                        ]
                    )
                    return prev
                }
                lock.lock()
                if cachedTranslationBytes == knownTotal {
                    cachedTranslationBytes = max(0, knownTotal - oldSize + newSize)
                } else {
                    cachedTranslationBytes = nil
                }
                lock.unlock()
            } catch {
                lock.lock()
                cachedTranslationBytes = nil
                lock.unlock()
            }
            return
        }

        db.execute(
            "INSERT INTO translation_cache (cache_key, translation, size_bytes, last_access_ms) "
                + "VALUES (?, ?, ?, ?) "
                + "ON CONFLICT(cache_key) DO UPDATE SET translation = excluded.translation, "
                + "size_bytes = excluded.size_bytes, last_access_ms = excluded.last_access_ms",
            [
                .text(cacheKey),
                .text(translation),
                .int(Int64(newSize)),
                .int(Int64(nowMs)),
            ]
        )
    }

    public func translationBytes() -> Int {
        lock.lock()
        if let cached = cachedTranslationBytes {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let sum = db.query("SELECT sum(size_bytes) AS s FROM translation_cache").first?.int("s") ?? 0
        lock.lock()
        cachedTranslationBytes = sum
        lock.unlock()
        return sum
    }

    /// Evict oldest-`last_access_ms` rows over the budget; returns the count removed.
    public func evictTranslations(maxBytes: Int) -> Int {
        var total = translationBytes()
        // Short-circuit under the budget (avoids a full scan + sort).
        if total <= maxBytes { return 0 }
        var keysToDelete: [String] = []
        for row in db.query(
            "SELECT cache_key, size_bytes FROM translation_cache ORDER BY last_access_ms ASC"
        ) {
            if total <= maxBytes { break }
            keysToDelete.append(row.string("cache_key") ?? "")
            total -= row.int("size_bytes") ?? 0
        }
        if keysToDelete.isEmpty { return 0 }
        let chunkSize = 500
        do {
            try db.transaction {
                var offset = 0
                while offset < keysToDelete.count {
                    let end = min(offset + chunkSize, keysToDelete.count)
                    let slice = keysToDelete[offset..<end]
                    let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ",")
                    let binds = slice.map { SQLiteBind.text($0) }
                    try db.run("DELETE FROM translation_cache WHERE cache_key IN (\(placeholders))", binds)
                    offset = end
                }
            }
            lock.lock()
            cachedTranslationBytes = max(0, total)
            lock.unlock()
        } catch {
            lock.lock()
            cachedTranslationBytes = nil
            lock.unlock()
        }
        return keysToDelete.count
    }

    // MARK: - dictionary_cache

    public func dictionaryEntry(_ cacheKey: String) -> String? {
        db.query(
            "SELECT entry_json FROM dictionary_cache WHERE cache_key = ? LIMIT 1",
            [.text(cacheKey)]
        ).first?.string("entry_json")
    }

    public func dictionaryFetchedAt(_ cacheKey: String) -> Int? {
        db.query(
            "SELECT fetched_at_ms FROM dictionary_cache WHERE cache_key = ? LIMIT 1",
            [.text(cacheKey)]
        ).first?.int("fetched_at_ms")
    }

    public func putDictionaryEntry(cacheKey: String, entryJson: String, fetchedAtMs: Int) {
        db.execute(
            "INSERT INTO dictionary_cache (cache_key, entry_json, fetched_at_ms) VALUES (?, ?, ?) "
                + "ON CONFLICT(cache_key) DO UPDATE SET entry_json = excluded.entry_json, "
                + "fetched_at_ms = excluded.fetched_at_ms",
            [.text(cacheKey), .text(entryJson), .int(Int64(fetchedAtMs))]
        )
    }

    public func deleteDictionaryEntry(_ cacheKey: String) {
        db.execute("DELETE FROM dictionary_cache WHERE cache_key = ?", [.text(cacheKey)])
    }

    /// Most recent entries (`fetched_at_ms` descending). `prefix` restricts the
    /// result to matching cache keys; nil lists everything.
    public func recentDictionaryEntries(limit: Int = 200, prefix: String? = nil) -> [(String, String)] {
        let rows: [SQLiteRow]
        if let prefix {
            let escaped = prefix
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            rows = db.query(
                "SELECT cache_key, entry_json FROM dictionary_cache "
                    + "WHERE cache_key LIKE ? ESCAPE '\\' "
                    + "ORDER BY fetched_at_ms DESC LIMIT ?",
                [.text(escaped + "%"), .int(Int64(limit))]
            )
        } else {
            rows = db.query(
                "SELECT cache_key, entry_json FROM dictionary_cache ORDER BY fetched_at_ms DESC LIMIT ?",
                [.int(Int64(limit))]
            )
        }
        return rows.map { ($0.string("cache_key") ?? "", $0.string("entry_json") ?? "") }
    }

    public func dictionaryCount() -> Int {
        db.query("SELECT count(*) AS c FROM dictionary_cache").first?.int("c") ?? 0
    }
}
