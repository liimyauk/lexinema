import Foundation
import LexinemaCore

/// Image cache — port of `services/image_cache_service.dart`.
///
/// On-disk contract (measured on the original's support directory):
/// * directory `lexinemaImageCache/`, file names are **UUID v1** + extension
///   (`1bb6ee90-c848-11f1-abea-77f53e5ccf78.png`: the `11f1` segment marks v1);
/// * index database `lexinemaImageCache.db` (`user_version = 3`, `cacheObject`);
/// * limit from `settings.imageCache.maxBytes`; over the limit the
///   least-recently-touched objects are evicted.
public final class ImageCacheService: @unchecked Sendable {
    public static let dirName = "lexinemaImageCache"
    public static let defaultMaxBytes = SettingsStore.defaultImageCacheMaxBytes
    /// Number of dirty read-hit timestamps buffered before a batched DB transaction flush.
    public static let dirtyTouchFlushThreshold = 32

    public let supportDir: URL
    public let settings: SettingsStore?
    public let maxBytes: Int
    private let clock: @Sendable () -> Date
    private let random: @Sendable () -> UInt64
    private let log: DbLog?
    private let lock = NSLock()
    private var databaseHandle: ImageCacheDatabase?
    private var metaByKey: [String: ImageCacheMeta] = [:]
    private var cachedTotalBytes: Int = 0
    private var dirtyTouches: [Int: Int] = [:]

    public init(
        supportDir: URL,
        settings: SettingsStore? = nil,
        maxBytes: Int = ImageCacheService.defaultMaxBytes,
        clock: (@Sendable () -> Date)? = nil,
        random: (@Sendable () -> UInt64)? = nil,
        log: DbLog? = nil
    ) {
        self.supportDir = supportDir
        self.settings = settings
        self.maxBytes = maxBytes
        self.clock = clock ?? { Date() }
        self.random = random ?? { UInt64.random(in: 0..<UInt64.max) }
        self.log = log
    }

    /// The cache directory (`<support>/lexinemaImageCache`).
    public var directory: URL {
        supportDir.appendingPathComponent(Self.dirName, isDirectory: true)
    }

    /// Effective limit: `settings.imageCache.maxBytes` wins when set.
    public var effectiveMaxBytes: Int {
        settings?.imageCacheMaxBytes ?? maxBytes
    }

    /// The open cache database (must call `open()` first).
    public var database: ImageCacheDatabase {
        get throws {
            lock.lock()
            let handle = databaseHandle
            lock.unlock()
            guard let handle else { throw ImageCacheError.notOpened }
            return handle
        }
    }

    public func open() throws {
        let dir = directory
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let db = try ImageCacheDatabase.open(
            supportDir.appendingPathComponent(ImageCacheDatabase.dbFileName).path,
            log: log
        )
        let rows = db.allMetaRows()
        var index: [String: ImageCacheMeta] = [:]
        index.reserveCapacity(rows.count)
        var total = 0
        for row in rows {
            if let existing = index[row.key] {
                if row.touched >= existing.touched {
                    total -= existing.length
                    index[row.key] = row
                    total += row.length
                }
            } else {
                index[row.key] = row
                total += row.length
            }
        }
        db.touchOverlay = { [weak self] in
            guard let self else { return [:] }
            self.lock.lock()
            let snapshot = self.dirtyTouches
            self.lock.unlock()
            return snapshot
        }
        lock.lock()
        databaseHandle = db
        metaByKey = index
        cachedTotalBytes = max(0, total)
        dirtyTouches.removeAll()
        lock.unlock()
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return databaseHandle == nil ? 0 : metaByKey.count
    }

    public var totalBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return databaseHandle == nil ? 0 : cachedTotalBytes
    }

    /// Read and touch (`touched` = the original's last access time).
    ///
    /// Hot path uses the in-memory index with zero SQLite queries; read-hit
    /// timestamps are debounced and flushed in a single transaction once
    /// `dirtyTouchFlushThreshold` is reached, or on `flushTouches()`/`close()`.
    public func get(_ key: String, touch: Bool = true) throws -> URL? {
        lock.lock()
        guard let db = databaseHandle else {
            lock.unlock()
            throw ImageCacheError.notOpened
        }
        guard let meta = metaByKey[key] else {
            lock.unlock()
            return nil
        }
        lock.unlock()

        let file = supportDir.appendingPathComponent(meta.relativePath)
        if !FileManager.default.fileExists(atPath: file.path) {
            // Row without a file: drop from memory index and DB, like the original.
            lock.lock()
            if let current = metaByKey[key], current.id == meta.id {
                metaByKey.removeValue(forKey: key)
                cachedTotalBytes = max(0, cachedTotalBytes - current.length)
                dirtyTouches.removeValue(forKey: current.id)
            }
            lock.unlock()
            db.removeByIds([meta.id])
            return nil
        }

        if touch {
            let nowMs = Int(clock().timeIntervalSince1970 * 1000)
            var shouldFlush = false
            lock.lock()
            if var current = metaByKey[key], current.id == meta.id {
                current.touched = nowMs
                metaByKey[key] = current
                dirtyTouches[meta.id] = nowMs
                shouldFlush = dirtyTouches.count >= Self.dirtyTouchFlushThreshold
            }
            lock.unlock()
            if shouldFlush {
                flushTouches()
            }
        }
        return file
    }

    /// Flush buffered read-hit `touched` timestamps in a single transaction.
    public func flushTouches() {
        lock.lock()
        guard let db = databaseHandle, !dirtyTouches.isEmpty else {
            lock.unlock()
            return
        }
        let snapshot = dirtyTouches
        lock.unlock()

        let updates = snapshot.map { (id: $0.key, touched: $0.value) }
        db.touchBatch(updates)

        lock.lock()
        for (id, flushedTimestamp) in snapshot {
            if dirtyTouches[id] == flushedTimestamp {
                dirtyTouches.removeValue(forKey: id)
            }
        }
        lock.unlock()
    }

    /// Store one image; returns the written file URL.
    @discardableResult
    public func put(
        _ bytes: Data,
        key: String,
        url: String = "",
        eTag: String? = nil,
        extension ext: String? = nil,
        validTillMs: Int? = nil
    ) throws -> URL {
        let dir = directory
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let db = try database
        let detectedExt = ext ?? Self.detectExtension(bytes)
        let name = UUIDv1.generate(time: clock(), random: random) + detectedExt
        let file = dir.appendingPathComponent(name)
        try bytes.write(to: file, options: .atomic)

        let relativePath = "\(Self.dirName)/\(name)"
        lock.lock()
        let previous = metaByKey[key]
        lock.unlock()
        if let existing = previous {
            // Key reuse: remove the old file so no orphan remains.
            let previousURL = supportDir.appendingPathComponent(existing.relativePath)
            if previousURL.path != file.path, FileManager.default.fileExists(atPath: previousURL.path) {
                try? FileManager.default.removeItem(at: previousURL)
            }
        }
        let nowMs = Int(clock().timeIntervalSince1970 * 1000)
        let newId = db.upsertReturningId(ImageCacheObject(
            url: url,
            key: key,
            relativePath: relativePath,
            eTag: eTag,
            validTill: validTillMs,
            touched: nowMs,
            length: bytes.count
        ))
        if let newId {
            lock.lock()
            let old = metaByKey.updateValue(
                ImageCacheMeta(
                    id: newId,
                    key: key,
                    relativePath: relativePath,
                    validTill: validTillMs,
                    touched: nowMs,
                    length: bytes.count
                ),
                forKey: key
            )
            if let old {
                cachedTotalBytes = max(0, cachedTotalBytes - old.length + bytes.count)
                if old.id != newId {
                    dirtyTouches.removeValue(forKey: old.id)
                }
            } else {
                cachedTotalBytes += bytes.count
            }
            dirtyTouches.removeValue(forKey: newId)
            lock.unlock()
        }
        try prune()
        return file
    }

    public func remove(_ key: String) throws {
        let db = try database
        lock.lock()
        let removed = metaByKey.removeValue(forKey: key)
        if let removed {
            cachedTotalBytes = max(0, cachedTotalBytes - removed.length)
            dirtyTouches.removeValue(forKey: removed.id)
        }
        lock.unlock()

        guard let meta = removed else { return }
        let file = supportDir.appendingPathComponent(meta.relativePath)
        if FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.removeItem(at: file)
        }
        db.removeByIds([meta.id])
    }

    /// Evict least-recently-touched objects over the limit; returns the count removed.
    @discardableResult
    public func prune(maxBytes: Int? = nil) throws -> Int {
        let db = try database
        let limit = maxBytes ?? effectiveMaxBytes

        lock.lock()
        if cachedTotalBytes <= limit {
            lock.unlock()
            return 0
        }
        let sorted = metaByKey.values.sorted {
            if $0.touched != $1.touched { return $0.touched < $1.touched }
            return $0.id < $1.id
        }
        var total = cachedTotalBytes
        lock.unlock()

        var evictedIds: [Int] = []
        var evictedEntries: [ImageCacheMeta] = []
        for meta in sorted {
            if total <= limit { break }
            let file = supportDir.appendingPathComponent(meta.relativePath)
            if FileManager.default.fileExists(atPath: file.path) {
                do {
                    try FileManager.default.removeItem(at: file)
                } catch {
                    continue
                }
            }
            evictedIds.append(meta.id)
            evictedEntries.append(meta)
            total -= meta.length
        }

        guard !evictedIds.isEmpty else { return 0 }
        lock.lock()
        for meta in evictedEntries {
            if let current = metaByKey[meta.key], current.id == meta.id {
                metaByKey.removeValue(forKey: meta.key)
                cachedTotalBytes = max(0, cachedTotalBytes - current.length)
                dirtyTouches.removeValue(forKey: current.id)
            }
        }
        lock.unlock()
        db.removeByIds(evictedIds)
        return evictedIds.count
    }

    /// Clear the whole cache (Settings "Clear image cache").
    public func clear() throws {
        let db = try database
        lock.lock()
        metaByKey.removeAll()
        dirtyTouches.removeAll()
        cachedTotalBytes = 0
        lock.unlock()

        db.removeAll()
        let dir = directory
        if let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
            for name in names {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }

    public func close() {
        flushTouches()
        lock.lock()
        let db = databaseHandle
        databaseHandle = nil
        metaByKey.removeAll()
        dirtyTouches.removeAll()
        cachedTotalBytes = 0
        lock.unlock()
        db?.close()
    }

    // MARK: - Extension sniffing

    /// Detect the extension from the file header (the original cache has
    /// `.png` and `.jpg` files).
    public static func detectExtension(_ bytes: Data) -> String {
        let b = [UInt8](bytes.prefix(12))
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return ".jpg" }
        if b.count >= 8, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return ".png" }
        if b.count >= 6, b[0] == 0x47, b[1] == 0x49, b[2] == 0x46 { return ".gif" }
        if b.count >= 12, b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 { return ".webp" }
        return ".jpg"
    }
}

/// Errors surfaced by ``ImageCacheService``.
public enum ImageCacheError: Error, Sendable, CustomStringConvertible {
    case notOpened

    public var description: String {
        switch self {
        case .notOpened: return "ImageCacheService.open() has not been called"
        }
    }
}

/// UUID v1 generator with the original's shape (timestamp + random node).
public enum UUIDv1 {
    /// Generate a UUID v1. `randomWord` supplies 64 random bits used for the
    /// clock sequence and node.
    public static func generate(time: Date, random: @Sendable () -> UInt64) -> String {
        // 100ns ticks from 1582-10-15T00:00:00Z to 1970-01-01T00:00:00Z.
        let gregorianOffsetMicroseconds: Int64 = 12_219_292_800_000_000
        let micros = Int64((time.timeIntervalSince1970 * 1_000_000).rounded())
        let timestamp = (micros + gregorianOffsetMicroseconds) * 10
        let timeLow = UInt32(truncatingIfNeeded: timestamp)
        let timeMid = UInt32((timestamp >> 32) & 0xFFFF)
        let timeHigh = UInt32(((timestamp >> 48) & 0x0FFF) | 0x1000)
        let rand = random()
        let clockSeq = UInt16(truncatingIfNeeded: (rand & 0x3FFF) | 0x8000)
        var nodeBytes: [UInt8] = (0..<6).map { index in
            UInt8((rand >> UInt64(16 + index * 8)) & 0xFF)
        }
        nodeBytes[0] |= 0x01 // multicast bit: random node, RFC 4122 §4.1.6
        let node = nodeBytes.map { String(format: "%02x", $0) }.joined()
        return String(
            format: "%08x-%04x-%04x-%04x-%@",
            timeLow, timeMid, timeHigh, clockSeq, node
        )
    }
}
