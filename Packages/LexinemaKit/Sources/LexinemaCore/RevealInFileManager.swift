import Foundation
import AppKit

/// Reveal a path in Finder — port of `services/reveal_in_file_manager.dart`.
///
/// Implementation: `NSWorkspace.shared.activateFileViewerSelecting([url])`
/// (the same "reveal" semantics as `/usr/bin/open -R`). Failures log the
/// original lines:
/// ```
/// WARN [lexinema.reveal] Failed to reveal file exitCode=<n>
/// WARN [lexinema.reveal] Failed to reveal file
/// ```
public struct RevealInFileManager: Sendable {
    public static let subsystem = "lexinema.reveal"

    public typealias RevealAction = @Sendable (URL) -> Bool

    private let log: AppLog?
    private let reveal: RevealAction

    /// - Parameter reveal: injectable action (defaults to
    ///   `NSWorkspace.shared.activateFileViewerSelecting([url])`).
    public init(log: AppLog? = nil, reveal: RevealAction? = nil) {
        self.log = log
        self.reveal = reveal ?? RevealInFileManager.activateInFinder
    }

    /// Reveal `path` in Finder. Failure is logged, never thrown.
    public func reveal(_ path: String) {
        let url = URL(fileURLWithPath: path)
        let ok = reveal(url)
        if !ok {
            log?.warn(Self.subsystem, "Failed to reveal file")
        }
    }

    /// Default action: `NSWorkspace.shared.activateFileViewerSelecting([url])`
    /// on the main actor returns `true` (the API returns no status).
    public static let activateInFinder: RevealAction = { url in
        if Thread.isMainThread {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return true
        }
        let semaphore = DispatchSemaphore(value: 0)
        var ok = true
        DispatchQueue.main.async {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            // The AppKit API has no failure return; a missing file is the only
            // realistic failure and `activateFileViewerSelecting` silently
            // ignores it, so reflect existence for callers.
            ok = FileManager.default.fileExists(atPath: url.path)
            semaphore.signal()
        }
        semaphore.wait()
        return ok
    }
}
