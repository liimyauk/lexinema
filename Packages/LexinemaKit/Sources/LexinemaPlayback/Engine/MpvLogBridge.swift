import Foundation
import LexinemaCore

/// One log event emitted by libmpv (`MPV_EVENT_LOG_MESSAGE`).
public struct MPVLogEvent: Sendable, Equatable {
    public let prefix: String
    public let level: String
    public let text: String

    public init(prefix: String, level: String, text: String) {
        self.prefix = prefix
        self.level = level
        self.text = text
    }

    /// Original line format: `[<prefix>] <level>: <text>`.
    public var formattedLine: String {
        "[\(prefix)] \(level): \(text)"
    }
}

/// Forwards libmpv log messages to `AppLog` under `lexinema.playback.mpv`.
///
/// Level mapping (matching `lib/playback/mpv_log_bridge.dart`):
/// - `fatal`, `error`, `warn` -> `.warn` (playback-non-fatal warnings)
/// - everything else -> `.debug`
public final class MpvLogBridge: Sendable {
    public static let defaultSubsystem = "lexinema.playback.mpv"

    public let subsystem: String
    private let log: AppLog?

    public init(subsystem: String = defaultSubsystem, log: AppLog? = nil) {
        self.subsystem = subsystem
        self.log = log
    }

    /// Formats a log event as `[<prefix>] <level>: <text>`.
    public static func formatLine(_ event: MPVLogEvent) -> String {
        event.formattedLine
    }

    /// Maps a libmpv log level string to `AppLog`'s `LogLevel`.
    public static func level(for mpvLevel: String) -> LogLevel {
        switch mpvLevel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "fatal", "error", "warn":
            return .warn
        default:
            return .debug
        }
    }

    /// Forwards a single log event into the configured `AppLog` (or `AppLog.shared`).
    public func forward(_ event: MPVLogEvent) {
        let trimmedText = event.text.trimmingCharacters(in: .newlines)
        guard !trimmedText.isEmpty else { return }
        let line = "[\(event.prefix)] \(event.level): \(trimmedText)"
        let mapped = Self.level(for: event.level)
        if let log {
            log.log(mapped, subsystem, line)
        } else {
            AppLog.write(mapped, subsystem, line)
        }
    }
}
