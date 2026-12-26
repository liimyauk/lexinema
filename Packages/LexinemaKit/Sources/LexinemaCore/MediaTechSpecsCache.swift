import Foundation

/// Persistent sidecar cache for post-playback media technical specifications (C1).
///
/// Stores enriched specs in JSON without altering the SQLite v9 schema.
public actor MediaTechSpecsCache {
    public static let defaultMaxEntries = 2000
    public static let defaultSupportFolderName = "app.lexinema.lexinema"
    public static let defaultFileName = "media-tech-specs-cache.json"

    public static let shared = MediaTechSpecsCache()

    private struct CacheEntry: Codable {
        var specs: MediaTechSpecs
        var updatedAt: TimeInterval
    }

    private struct CachePayload: Codable {
        var version: Int = 1
        var entries: [String: CacheEntry] = [:]
    }

    public nonisolated let fileURL: URL
    public nonisolated let maxEntries: Int

    private var loaded = false
    private var dirty = false
    private var entries: [String: CacheEntry] = [:]
    private var lastTimestamp: TimeInterval = 0

    public init(
        fileURL: URL = MediaTechSpecsCache.defaultFileURL(),
        maxEntries: Int = MediaTechSpecsCache.defaultMaxEntries
    ) {
        self.fileURL = fileURL
        self.maxEntries = max(0, maxEntries)
    }

    public static func defaultFileURL() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent(defaultSupportFolderName, isDirectory: true)
            .appendingPathComponent(defaultFileName)
    }

    /// Stable key for remote server items/versions (Emby / Jellyfin / Plex).
    public static func remoteKey(sourceId: String, itemId: String, versionId: String?) -> String {
        if let v = versionId?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
            return "remote:\(sourceId):\(itemId):\(v)"
        }
        return "remote:\(sourceId):\(itemId)"
    }

    /// Stable key for local library items keyed by source id + remote key.
    public static func localKey(sourceId: String, remoteKey: String) -> String {
        "local:\(sourceId):\(remoteKey)"
    }

    public func specs(forKey key: String) -> MediaTechSpecs? {
        loadIfNeeded()
        return entries[key]?.specs
    }

    /// Stores non-empty specs merged with any existing entry (new non-empty fields win).
    /// Writes atomically to disk only when stored content actually changes.
    public func store(_ specs: MediaTechSpecs, forKey key: String) {
        guard !key.isEmpty, !specs.isEmpty else { return }
        loadIfNeeded()

        let existing = entries[key]
        let merged = specs.merged(fallback: existing?.specs)
        if let existing, existing.specs == merged {
            return
        }

        let ts = nextTimestamp()
        entries[key] = CacheEntry(specs: merged, updatedAt: ts)
        evictIfNeeded()
        dirty = true
        writeToDisk()
    }

    public func remove(forKey key: String) {
        loadIfNeeded()
        guard entries.removeValue(forKey: key) != nil else { return }
        dirty = true
        writeToDisk()
    }

    public func flush() {
        loadIfNeeded()
        guard dirty else { return }
        writeToDisk()
    }

    // MARK: - Persistence helpers

    private func nextTimestamp() -> TimeInterval {
        let now = Date().timeIntervalSince1970
        let ts = max(now, lastTimestamp + 0.000_001)
        lastTimestamp = ts
        return ts
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true

        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            entries = [:]
            return
        }
        do {
            let payload = try JSONDecoder().decode(CachePayload.self, from: data)
            entries = payload.entries
            lastTimestamp = entries.values.map(\.updatedAt).max() ?? 0
        } catch {
            entries = [:]
            lastTimestamp = 0
        }
    }

    private func evictIfNeeded() {
        guard maxEntries > 0, entries.count > maxEntries else { return }
        let overflow = entries.count - maxEntries
        let victims = entries
            .sorted { a, b in
                if a.value.updatedAt != b.value.updatedAt {
                    return a.value.updatedAt < b.value.updatedAt
                }
                return a.key < b.key
            }
            .prefix(overflow)
            .map(\.key)
        for key in victims {
            entries.removeValue(forKey: key)
        }
    }

    private func writeToDisk() {
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(CachePayload(version: 1, entries: entries))
            try data.write(to: fileURL, options: .atomic)
            dirty = false
        } catch {
            // Keep dirty = true so a subsequent flush/store can retry.
        }
    }
}
