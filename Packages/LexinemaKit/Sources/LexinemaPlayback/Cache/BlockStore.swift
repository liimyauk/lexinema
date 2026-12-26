import Darwin
import Foundation

/// Per-token cache usage summary used for LRU eviction.
public struct BlockStoreEntry: Sendable, Equatable {
    public let token: String
    public let bytes: Int
    public let accessed: Date

    public init(token: String, bytes: Int, accessed: Date) {
        self.token = token
        self.bytes = bytes
        self.accessed = accessed
    }
}

/// Actor-isolated fixed-block disk store (port of `lib/playback/cache/block_store.dart`).
///
/// Layout: `<directory>/<token>/000000.blk` (4 MiB default).
/// Writes are atomic (`<path>.tmp` -> rename) and single-flight deduplicated per block.
/// Metadata (`knownBlocks`, incremental `_trackedBytes` / `_trackedBlockCount`) stays in memory
/// while disk I/O runs off the actor executor via `Task.detached(priority: .utility)`.
public actor BlockStore {
    public static let defaultBlockSize = 4 * 1024 * 1024

    public let directory: URL
    public let blockSize: Int

    private var indexedTokens: Set<String> = []
    private var knownBlocks: [String: Set<Int>] = [:]
    private var knownBlockSizes: [String: [Int: Int]] = [:]
    private var _trackedBytes: Int = 0
    private var _trackedBlockCount: Int = 0
    private var scannedAll = false
    private var inflightWrites: [String: Task<Void, Never>] = [:]
    private var customDeleter: (@Sendable (URL) throws -> Void)?

    public init(
        directory: URL,
        blockSize: Int = defaultBlockSize,
        deleter: (@Sendable (URL) throws -> Void)? = nil
    ) {
        self.directory = directory
        self.blockSize = max(1, blockSize)
        self.customDeleter = deleter
    }

    public nonisolated func entryDir(for token: String) -> URL {
        directory.appendingPathComponent(token, isDirectory: true)
    }

    public nonisolated func blockFile(for token: String, index: Int) -> URL {
        entryDir(for: token).appendingPathComponent(String(format: "%06d.blk", index))
    }

    /// Scans the entry directory once (off the actor executor) and caches which block indices exist on disk.
    public func ensureIndex(token: String) async {
        guard !indexedTokens.contains(token) else { return }
        indexedTokens.insert(token)
        let dir = entryDir(for: token)
        let found: [(Int, Int)] = await Task.detached(priority: .utility) {
            let fm = FileManager.default
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsSubdirectoryDescendants]
            ) else {
                return []
            }
            var pairs: [(Int, Int)] = []
            for item in items {
                let name = item.lastPathComponent
                guard name.hasSuffix(".blk") else { continue }
                let stem = name.dropLast(4)
                if let index = Int(stem) {
                    let size = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    pairs.append((index, size))
                }
            }
            return pairs
        }.value
        for (index, size) in found {
            markBlockPresent(token: token, index: index, size: size)
        }
    }

    public func hasBlock(token: String, index: Int) -> Bool {
        knownBlocks[token]?.contains(index) ?? false
    }

    /// Reads a byte sub-range of a persisted block directly via `pread(2)` without loading the entire block.
    public nonisolated func readRange(token: String, index: Int, offset: Int, length: Int) -> Data? {
        guard offset >= 0, length > 0 else { return nil }
        let file = blockFile(for: token, index: index)
        let fd = Darwin.open(file.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var data = Data(count: length)
        let bytesRead: Int = data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
            var total = 0
            while total < length {
                let n = Darwin.pread(fd, base + total, length - total, off_t(offset + total))
                if n < 0 {
                    if errno == EINTR { continue }
                    return -1
                }
                if n == 0 { break }
                total += n
            }
            return total
        }
        guard bytesRead > 0 else { return nil }
        if bytesRead < length {
            data.count = bytesRead
        }
        return data
    }

    /// Reads an entire persisted block; returns nil when missing or unreadable.
    public func read(token: String, index: Int) -> Data? {
        let file = blockFile(for: token, index: index)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        guard let data = try? Data(contentsOf: file) else { return nil }
        markBlockPresent(token: token, index: index, size: data.count)
        return data
    }

    /// Atomically persists a block (`<file>.tmp` -> rename) off the actor executor.
    /// Concurrent writes to the same block deduplicate.
    public func write(token: String, index: Int, data: Data) async {
        let key = "\(token)#\(index)"
        if let existing = inflightWrites[key] {
            await existing.value
            return
        }
        let dir = entryDir(for: token)
        let target = blockFile(for: token, index: index)
        let byteCount = data.count
        let task = Task<Void, Never> {
            let ok = await Task.detached(priority: .utility) { () -> Bool in
                let fm = FileManager.default
                do {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    let tmp = target.appendingPathExtension("tmp")
                    try data.write(to: tmp, options: [])
                    if fm.fileExists(atPath: target.path) {
                        _ = try fm.replaceItemAt(target, withItemAt: tmp)
                    } else {
                        try fm.moveItem(at: tmp, to: target)
                    }
                    return true
                } catch {
                    try? fm.removeItem(at: target.appendingPathExtension("tmp"))
                    return false
                }
            }.value
            if ok {
                self.markBlockPresent(token: token, index: index, size: byteCount)
            }
        }
        inflightWrites[key] = task
        await task.value
        inflightWrites.removeValue(forKey: key)
    }

    private func markBlockPresent(token: String, index: Int, size: Int) {
        let inserted = knownBlocks[token, default: []].insert(index).inserted
        if inserted {
            _trackedBlockCount += 1
        }
        let prevSize = knownBlockSizes[token]?[index] ?? 0
        if size != prevSize {
            knownBlockSizes[token, default: [:]][index] = size
            _trackedBytes += (size - prevSize)
            if _trackedBytes < 0 { _trackedBytes = 0 }
        }
    }

    private func forgetTokenMetadata(_ token: String) {
        indexedTokens.remove(token)
        if let blocks = knownBlocks.removeValue(forKey: token) {
            _trackedBlockCount = max(0, _trackedBlockCount - blocks.count)
        }
        if let sizes = knownBlockSizes.removeValue(forKey: token) {
            let removedBytes = sizes.values.reduce(0, +)
            _trackedBytes = max(0, _trackedBytes - removedBytes)
        }
    }

    /// Persists the probed total file length (`length.meta`) off the actor executor.
    public func writeLength(token: String, totalLength: Int) async {
        let dir = entryDir(for: token)
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let file = dir.appendingPathComponent("length.meta")
                let tmp = file.appendingPathExtension("tmp")
                try Data(String(totalLength).utf8).write(to: tmp)
                if fm.fileExists(atPath: file.path) {
                    _ = try fm.replaceItemAt(file, withItemAt: tmp)
                } else {
                    try fm.moveItem(at: tmp, to: file)
                }
            } catch {
                // Non-fatal: length will be re-probed on next play.
            }
        }.value
    }

    /// Reads previously persisted total file length (`length.meta`).
    public func readLength(token: String) -> Int? {
        let file = entryDir(for: token).appendingPathComponent("length.meta")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Forces a fresh background disk rescan to synchronize incremental counters.
    public func rescan() async {
        let root = directory
        let scanned: (blocks: [String: Set<Int>], sizes: [String: [Int: Int]], count: Int, bytes: Int) =
            await Task.detached(priority: .utility) {
                let fm = FileManager.default
                guard fm.fileExists(atPath: root.path),
                      let topLevel = try? fm.contentsOfDirectory(
                        at: root,
                        includingPropertiesForKeys: [.isDirectoryKey],
                        options: [.skipsHiddenFiles]
                      ) else {
                    return ([:], [:], 0, 0)
                }
                var blocks: [String: Set<Int>] = [:]
                var sizes: [String: [Int: Int]] = [:]
                var count = 0
                var bytes = 0
                for entryURL in topLevel {
                    guard (try? entryURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                    let token = entryURL.lastPathComponent
                    guard let items = try? fm.contentsOfDirectory(
                        at: entryURL,
                        includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                        options: [.skipsSubdirectoryDescendants]
                    ) else { continue }
                    for url in items {
                        guard url.pathExtension == "blk",
                              let idx = Int(url.deletingPathExtension().lastPathComponent) else { continue }
                        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                        blocks[token, default: []].insert(idx)
                        sizes[token, default: [:]][idx] = size
                        count += 1
                        bytes += size
                    }
                }
                return (blocks, sizes, count, bytes)
            }.value

        knownBlocks = scanned.blocks
        knownBlockSizes = scanned.sizes
        indexedTokens = Set(scanned.blocks.keys)
        _trackedBlockCount = scanned.count
        _trackedBytes = scanned.bytes
        scannedAll = true
    }

    /// Total persisted `.blk` block count (O(1) cached metadata after initial scan).
    public func blockCount() async -> Int {
        if !scannedAll && _trackedBlockCount == 0 {
            await rescan()
        }
        return _trackedBlockCount
    }

    /// Total bytes occupied by persisted blocks (O(1) cached metadata after initial scan).
    public func totalBytes() async -> Int {
        if !scannedAll && _trackedBytes == 0 {
            await rescan()
        }
        return _trackedBytes
    }

    /// Clears all cached entries while keeping `directory`.
    public func clear() async {
        indexedTokens.removeAll()
        knownBlocks.removeAll()
        knownBlockSizes.removeAll()
        _trackedBlockCount = 0
        _trackedBytes = 0
        scannedAll = true
        let root = directory
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            if fm.fileExists(atPath: root.path) {
                try? fm.removeItem(at: root)
            }
            try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        }.value
    }

    /// Removes one cached entry directory. Throws on OS deletion errors.
    public func remove(token: String) throws {
        let dir = entryDir(for: token)
        guard FileManager.default.fileExists(atPath: dir.path) else {
            forgetTokenMetadata(token)
            return
        }
        if let customDeleter {
            try customDeleter(dir)
        } else {
            try FileManager.default.removeItem(at: dir)
        }
        forgetTokenMetadata(token)
    }

    /// Lists non-empty entries sorted oldest-first by most recent modification time.
    /// Directory enumeration runs off the actor executor.
    public func entriesByAge() async -> [BlockStoreEntry] {
        let root = directory
        return await Task.detached(priority: .utility) {
            Self.scanEntries(in: root)
        }.value
    }

    private static func scanEntries(in root: URL) -> [BlockStoreEntry] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path),
              let topLevel = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        var entries: [BlockStoreEntry] = []
        for entryURL in topLevel {
            guard let dirVals = try? entryURL.resourceValues(forKeys: [.isDirectoryKey]),
                  dirVals.isDirectory == true else { continue }
            guard let enumerator = fm.enumerator(
                at: entryURL,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
            ) else { continue }

            var bytes = 0
            var latest: Date?
            for case let fileURL as URL in enumerator {
                guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                      vals.isRegularFile == true else { continue }
                bytes += vals.fileSize ?? 0
                if let mtime = vals.contentModificationDate {
                    if latest == nil || mtime > latest! {
                        latest = mtime
                    }
                }
            }
            if bytes > 0 {
                entries.append(BlockStoreEntry(
                    token: entryURL.lastPathComponent,
                    bytes: bytes,
                    accessed: latest ?? Date(timeIntervalSince1970: 0)
                ))
            }
        }
        entries.sort { $0.accessed < $1.accessed }
        return entries
    }

    /// Evicts oldest entries until total disk usage is `<= maxBytes`.
    /// Directory scanning runs off the actor executor, then deletions synchronize metadata.
    @discardableResult
    public func trimTo(
        maxBytes: Int,
        onDeleteFailed: (@Sendable (String, Error) -> Void)? = nil
    ) async -> Int {
        let entries = await entriesByAge()
        var total = entries.reduce(0) { $0 + $1.bytes }
        var removed = 0
        for entry in entries {
            if total <= maxBytes { break }
            do {
                try remove(token: entry.token)
                total -= entry.bytes
                removed += 1
            } catch {
                onDeleteFailed?(entry.token, error)
            }
        }
        return removed
    }
}
