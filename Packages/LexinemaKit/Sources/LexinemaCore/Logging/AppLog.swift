import Foundation

/// Log level. The in-line level column is fixed at 5 chars
/// (`DEBUG` / `INFO ` / `WARN ` / `ERROR`).
public enum LogLevel: String, Sendable, CaseIterable {
    case debug
    case info
    case warn
    case error

    /// Uppercase, left-aligned to 5 columns.
    public var column: String {
        let name = rawValue.uppercased()
        return name.count >= 5 ? name : name + String(repeating: " ", count: 5 - name.count)
    }
}

/// Application log — port of `services/logging/app_log.dart`.
///
/// Line format (measured on the original, character-aligned):
/// ```
/// 2026-10-16T08:58:31.232+08:00 INFO  [lexinema.app] Session started os=macos osVersion=… locale=zh-Hans-CN mode=release
/// ```
/// i.e. `local time (ms + zone offset) LEVEL(5 cols) [subsystem] message`.
public final class AppLog: @unchecked Sendable {
    /// The subsystem namespace prefix.
    public static let namespace = "lexinema"

    /// The contract's full subsystem list (`contract/log_subsystems.txt`).
    ///
    /// The static extraction missed `lexinema.source.emby` (it only lists
    /// `lexinema.source.jellyfin`), but the original dynamic log evidence has
    /// `WARN  [lexinema.source.emby] source=0 POST Users/AuthenticateByName 401 (1019 ms)`:
    /// Emby and Jellyfin each use their own subsystem.
    public static let subsystems: [String] = [
        "lexinema.app",
        "lexinema.db",
        "lexinema.learning",
        "lexinema.media",
        "lexinema.net",
        "lexinema.open_files",
        "lexinema.playback",
        "lexinema.playback.mpv",
        "lexinema.playback.native",
        "lexinema.playback.preview",
        "lexinema.scrape",
        "lexinema.scraper",
        "lexinema.source.bridge",
        "lexinema.source.emby",
        "lexinema.source.ftp",
        "lexinema.source.jellyfin",
        "lexinema.source.local",
        "lexinema.source.nfs",
        "lexinema.source.plex",
        "lexinema.source.smb",
        "lexinema.source.webdav",
        "lexinema.sources",
        "lexinema.sqlite",
        "lexinema.subtitles",
        "lexinema.sync",
        "lexinema.telemetry",
        "lexinema.update",
        "lexinema.window",
    ]

    /// Process-wide default instance (set by `start(_:)`).
    public static let shared = AppLogInstance()

    public let sink: LogFileSink
    private let redactor: LogRedactor
    private let clock: @Sendable () -> Date

    public init(
        sink: LogFileSink,
        redactor: LogRedactor? = nil,
        clock: (@Sendable () -> Date)? = nil
    ) {
        self.sink = sink
        self.redactor = redactor ?? LogRedactor()
        self.clock = clock ?? { Date() }
    }

    /// Media source subsystem: `source=<id>` lines use `lexinema.source.<type>`.
    public static func source(_ type: String) -> String { "\(namespace).source.\(type)" }

    /// Whether `start(_:)` has installed the shared instance.
    public static var isStarted: Bool { shared.instance != nil }

    /// Create and start a log at `<support>/logs`; prunes old files.
    @discardableResult
    public static func start(
        supportDirectory: URL,
        clock: (@Sendable () -> Date)? = nil,
        maxFileBytes: Int? = nil
    ) -> AppLog {
        let log = AppLog(
            sink: LogFileSink(
                directory: supportDirectory.appendingPathComponent("logs"),
                maxFileBytes: maxFileBytes ?? 8 * 1024 * 1024,
                clock: clock
            ),
            clock: clock
        )
        shared.instance = log
        log.sink.prune()
        return log
    }

    /// Write without an instance (silently dropped when not started).
    public static func write(_ level: LogLevel, _ subsystem: String, _ message: String) {
        shared.instance?.log(level, subsystem, message)
    }

    public static func i(_ subsystem: String, _ message: String) { write(.info, subsystem, message) }
    public static func w(_ subsystem: String, _ message: String) { write(.warn, subsystem, message) }
    public static func e(_ subsystem: String, _ message: String) { write(.error, subsystem, message) }
    public static func d(_ subsystem: String, _ message: String) { write(.debug, subsystem, message) }

    public func log(_ level: LogLevel, _ subsystem: String, _ message: String) {
        sink.write(format(level, subsystem, message))
    }

    public func info(_ subsystem: String, _ message: String) { log(.info, subsystem, message) }
    public func warn(_ subsystem: String, _ message: String) { log(.warn, subsystem, message) }
    public func error(_ subsystem: String, _ message: String) { log(.error, subsystem, message) }
    public func debug(_ subsystem: String, _ message: String) { log(.debug, subsystem, message) }

    /// Build one line (trailing newline included; message is redacted first).
    public func format(_ level: LogLevel, _ subsystem: String, _ message: String) -> String {
        let tag = subsystem.hasPrefix("\(Self.namespace).") ? subsystem : "\(Self.namespace).\(subsystem)"
        return "\(Self.formatTimestamp(clock())) \(level.column) [\(tag)] \(redactor.redact(message))\n"
    }

    /// Level column: left-aligned 5 columns followed by one space (`INFO  [` / `ERROR [`).
    public static func levelColumn(_ level: LogLevel) -> String { level.column }

    /// `2026-10-16T08:58:31.232+08:00` (local time).
    ///
    /// `Date` stores seconds as a `Double`, so the nanosecond component can be
    /// a hair below the exact millisecond (e.g. `.231999993` for a `232 ms`
    /// date); the millisecond is therefore rounded to the nearest integer.
    public static func formatTimestamp(_ time: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: time)
        let millisecond = min(999, Int((Double(c.nanosecond ?? 0) / 1_000_000.0).rounded()))
        let offsetSeconds = timeZone.secondsFromGMT(for: time)
        let sign = offsetSeconds < 0 ? "-" : "+"
        let absSeconds = abs(offsetSeconds)
        let offsetHours = absSeconds / 3600
        let offsetMinutes = (absSeconds % 3600) / 60
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%03d%@%02d:%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0,
            millisecond, sign, offsetHours, offsetMinutes
        )
    }

    /// Open the log directory; logs the original sentence on failure.
    @discardableResult
    public func openLogFolder() -> Bool {
        let ok = sink.openInFileManager()
        if !ok {
            warn("lexinema.app", "Could not open the log folder: \(sink.directory.path)")
        }
        return ok
    }

    public func flush() {
        sink.flush()
    }

    public func dispose() {
        sink.close()
        if AppLog.shared.instance === self { AppLog.shared.instance = nil }
    }
}

/// Holds the process-wide `AppLog` behind a lock so `AppLog.i`/`AppLog.shared`
/// stay race-free under Swift 6 concurrency.
public final class AppLogInstance: @unchecked Sendable {
    private let lock = NSLock()
    private var _instance: AppLog?

    init() {}

    public var instance: AppLog? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _instance
        }
        set {
            lock.lock()
            _instance = newValue
            lock.unlock()
        }
    }
}
