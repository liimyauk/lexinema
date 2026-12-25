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
public actor BlockStore {
    public static let defaultBlockSize = 4 * 1024 * 1024

    public let directory: URL
    public let blockSize: Int

    private var indexedTokens: Set<String> = []
    private var knownBlocks: [String: Set<Int>] = [:]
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

    /// Scans the entry directory once and caches which block indices exist on disk.
    public func ensureIndex(token: String) {
        guard !indexedTokens.contains(token) else { return }
        indexedTokens.insert(token)
        var set = knownBlocks[token] ?? []
        let dir = entryDir(for: token)
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants]) {
            for item in items {
                let name = item.lastPathComponent
                guard name.hasSuffix(".blk") else { continue }
                let stem = name.dropLast(4)
                if let index = Int(stem) {
                    set.insert(index)
                }
            }
        }
        knownBlocks[token] = set
    }

    public func hasBlock(token: String, index: Int) -> Bool {
        knownBlocks[token]?.contains(index) ?? false
    }

    /// Reads an entire persisted block; returns nil when missing or unreadable.
    public func read(token: String, index: Int) -> Data? {
        let file = blockFile(for: token, index: index)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        guard let data = try? Data(contentsOf: file) else { return nil }
        knownBlocks[token, default: []].insert(index)
        return data
    }

    /// Atomically persists a block (`<file>.tmp` -> rename). Concurrent writes to the same block deduplicate.
    public func write(token: String, index: Int, data: Data) async {
        let key = "\(token)#\(index)"
        if let existing = inflightWrites[key] {
            await existing.value
            return
        }
        let dir = entryDir(for: token)
        let target = blockFile(for: token, index: index)
        let task = Task<Void, Never> {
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
            } catch {
                // Best-effort cache write; clean up stray temp file if present.
                try? fm.removeItem(at: target.appendingPathExtension("tmp"))
                return
            }
            self.markBlockPresent(token: token, index: index)
        }
        inflightWrites[key] = task
        await task.value
        inflightWrites.removeValue(forKey: key)
    }

    private func markBlockPresent(token: String, index: Int) {
        knownBlocks[token, default: []].insert(index)
    }

    /// Persists the probed total file length (`length.meta`).
    public func writeLength(token: String, totalLength: Int) {
        let dir = entryDir(for: token)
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
    }

    /// Reads previously persisted total file length (`length.meta`).
    public func readLength(token: String) -> Int? {
        let file = entryDir(for: token).appendingPathComponent("length.meta")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Total persisted `.blk` block count across all entries.
    public func blockCount() -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path),
              let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return 0
        }
        var count = 0
        for case let url as URL in enumerator {
            if url.pathExtension == "blk" { count += 1 }
        }
        return count
    }

    /// Total bytes occupied on disk inside `directory`.
    public func totalBytes() -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path),
              let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else {
            return 0
        }
        var total = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += values.fileSize ?? 0
        }
        return total
    }

    /// Clears all cached entries while keeping `directory`.
    public func clear() {
        indexedTokens.removeAll()
        knownBlocks.removeAll()
        let fm = FileManager.default
        if fm.fileExists(atPath: directory.path) {
            try? fm.removeItem(at: directory)
        }
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Removes one cached entry directory. Throws on OS deletion errors.
    public func remove(token: String) throws {
        let dir = entryDir(for: token)
        guard FileManager.default.fileExists(atPath: dir.path) else {
            indexedTokens.remove(token)
            knownBlocks.removeValue(forKey: token)
            return
        }
        if let customDeleter {
            try customDeleter(dir)
        } else {
            try FileManager.default.removeItem(at: dir)
        }
        indexedTokens.remove(token)
        knownBlocks.removeValue(forKey: token)
    }

    /// Lists non-empty entries sorted oldest-first by most recent modification time.
    public func entriesByAge() -> [BlockStoreEntry] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path),
              let topLevel = try? fm.contentsOfDirectory(
                at: directory,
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
    @discardableResult
    public func trimTo(
        maxBytes: Int,
        onDeleteFailed: (@Sendable (String, Error) -> Void)? = nil
    ) -> Int {
        let entries = entriesByAge()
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
