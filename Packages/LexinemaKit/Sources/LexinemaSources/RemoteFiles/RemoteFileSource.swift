import Foundation
import LexinemaCore

/// Internal bridge source representing a remote file exposed via `FileBridgeServer`
/// (`source_type` wire value: `remote_files`).
public final class RemoteFileSource: MediaSource, Sendable {
    public let config: SourceConfig

    public init(config: SourceConfig) {
        self.config = config
    }

    public var bridgeBase: String {
        var value = config.address
        while value.hasSuffix("/") {
            value.removeLast()
        }
        return value
    }

    public func list(_ path: String) async throws -> [RemoteEntry] {
        []
    }

    public func openEntry(_ entry: RemoteEntry) async throws -> StreamTarget {
        let value = entry.path
        if value.hasPrefix("http://") || value.hasPrefix("https://") {
            return StreamTarget(url: value)
        }
        return StreamTarget(url: "\(bridgeBase)\(value)")
    }
}
