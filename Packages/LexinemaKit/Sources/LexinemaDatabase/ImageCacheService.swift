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

    public let supportDir: URL
    public let settings: SettingsStore?
    public let maxBytes: Int
    private let clock: @Sendable () -> Date
    private let random: @Sendable () -> UInt64
    private let log: DbLog?
    private let lock = NSLock()
    private var databaseHandle: ImageCacheDatabase?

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
            guard let databaseHandle else { throw ImageCacheError.notOpened }
            return databaseHandle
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
        lock.lock()
        databaseHandle = db
        lock.unlock()
    }

    public var count: Int { (try? database.count()) ?? 0 }
    public var totalBytes: Int { (try? database.totalBytes()) ?? 0 }

    /// Read and touch (`touched` = the original's last access time).
    public func get(_ key: String, touch: Bool = true) throws -> URL? {
        let db = try database
        guard let object = db.find(key) else { return nil }
        let file = supportDir.appendingPathComponent(object.relativePath)
        if !FileManager.default.fileExists(atPath: file.path) {
            // Row without a file: drop the row, like the original.
            db.remove(key)
            return nil
        }
        if touch {
            db.touch(key, touchedMs: Int(clock().timeIntervalSince1970 * 1000))
        }
        return file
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
        if let existing = db.find(key) {
            // Key reuse: remove the old file so no orphan remains.
            let previous = supportDir.appendingPathComponent(existing.relativePath)
            if previous.path != file.path, FileManager.default.fileExists(atPath: previous.path) {
                try? FileManager.default.removeItem(at: previous)
            }
        }
        db.upsert(ImageCacheObject(
            url: url,
            key: key,
            relativePath: relativePath,
            eTag: eTag,
            validTill: validTillMs,
            touched: Int(clock().timeIntervalSince1970 * 1000),
            length: bytes.count
        ))
        try prune()
        return file
    }

    public func remove(_ key: String) throws {
        let db = try database
        guard let object = db.find(key) else { return }
        let file = supportDir.appendingPathComponent(object.relativePath)
        if FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.removeItem(at: file)
        }
        db.remove(key)
    }

    /// Evict least-recently-touched objects over the limit; returns the count removed.
    @discardableResult
    public func prune(maxBytes: Int? = nil) throws -> Int {
        let db = try database
        let limit = maxBytes ?? effectiveMaxBytes
        var total = db.totalBytes()
        // Short-circuit when under the limit (avoids a full scan + sort).
        if total <= limit { return 0 }
        var removed = 0
        for object in db.oldestFirst() {
            if total <= limit { break }
            let file = supportDir.appendingPathComponent(object.relativePath)
            if FileManager.default.fileExists(atPath: file.path) {
                do {
                    try FileManager.default.removeItem(at: file)
                } catch {
                    continue
                }
            }
            db.remove(object.key ?? "")
            total -= object.length ?? 0
            removed += 1
        }
        return removed
    }

    /// Clear the whole cache (Settings "Clear image cache").
    public func clear() throws {
        let db = try database
        for object in db.objects() {
            let file = supportDir.appendingPathComponent(object.relativePath)
            if FileManager.default.fileExists(atPath: file.path) {
                try? FileManager.default.removeItem(at: file)
            }
            db.remove(object.key ?? "")
        }
    }

    public func close() {
        lock.lock()
        databaseHandle?.close()
        databaseHandle = nil
        lock.unlock()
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
