import Foundation
import LexinemaCore

/// Local filesystem media source (port of `lib/sources/local_source.dart`).
///
/// Supports single directory (`config.address`) as well as multi-root lists
/// (`config.extra["local_paths_json"]`). Filters hidden items (leading dot),
/// sorting directories before files and alphabetically case-insensitively.
public final class LocalSource: MediaSource, Sendable {
    public let config: SourceConfig

    public init(config: SourceConfig) {
        self.config = config
    }

    /// Primary root directory path.
    public var root: String { config.address }

    /// Configured root paths (handles `local_paths_json` when present).
    public var rootPaths: [String] {
        if let raw = config.extra["local_paths_json"],
           !raw.isEmpty,
           let data = raw.data(using: .utf8),
           let list = try? JSONSerialization.jsonObject(with: data) as? [String],
           !list.isEmpty {
            return list
        }
        return config.address.isEmpty ? [] : [config.address]
    }

    public func list(_ path: String) async throws -> [RemoteEntry] {
        if path.isEmpty && rootPaths.count > 1 {
            return rootPaths.map { rootPath in
                let name = URL(fileURLWithPath: rootPath).lastPathComponent
                return RemoteEntry(
                    path: rootPath,
                    name: name.isEmpty ? rootPath : name,
                    isDir: true,
                    size: nil
                )
            }
            .sorted(by: Self.sortEntries)
        }

        let targetPath = path.isEmpty ? (rootPaths.first ?? root) : path
        let targetURL = URL(fileURLWithPath: targetPath)
        let fm = FileManager.default
        let contents = try fm.contentsOfDirectory(
            at: targetURL,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        )

        var entries: [RemoteEntry] = []
        entries.reserveCapacity(contents.count)
        for url in contents {
            let name = url.lastPathComponent
            if name.hasPrefix(".") { continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let isDir = values?.isDirectory ?? false
            let size = isDir ? nil : values?.fileSize
            entries.append(RemoteEntry(
                path: url.path,
                name: name,
                isDir: isDir,
                size: size
            ))
        }
        entries.sort(by: Self.sortEntries)
        return entries
    }

    public func openEntry(_ entry: RemoteEntry) async throws -> StreamTarget {
        StreamTarget(localPath: entry.path)
    }

    static func sortEntries(_ a: RemoteEntry, _ b: RemoteEntry) -> Bool {
        if a.isDir != b.isDir { return a.isDir }
        return a.name.lowercased() < b.name.lowercased()
    }
}
