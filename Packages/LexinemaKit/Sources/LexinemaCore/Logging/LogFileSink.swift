import Foundation

/// Per-day log file sink — port of `services/logging/log_file_sink.dart`.
///
/// On-disk contract (measured on the original):
/// * directory: `<Application Support>/logs/`
/// * name: `lexinema-YYYY-MM-DD.log`
/// * rotation: `lexinema-YYYY-MM-DD.<n>.log` (regex
///   `^lexinema-(\d{4})-(\d{2})-(\d{2})(?:\.(\d+))?\.log$`)
///
/// Writes are direct appends (`FileHandle.write` is unbuffered) so a freshly
/// written line is immediately visible to snapshots / diffs; the whole sink is
/// serialised behind one lock so concurrent callers cannot interleave or tear
/// a line. `flush()` exists for parity with the original API.
public final class LogFileSink: @unchecked Sendable {
    public let directory: URL
    /// Single-file size cap; exceeding it rotates to `.1.log`, `.2.log`…
    public let maxFileBytes: Int
    /// Total kept log files (days + rotations); the oldest are deleted first.
    public let maxFiles: Int

    private let clock: @Sendable () -> Date
    private let lock = NSLock()
    private var handle: FileHandle?
    private var handlePath: String?
    private var dirCreated = false
    private var activeDayKey = -1
    private var activeFileName = ""
    private var activeFileURL: URL?
    private var currentFileBytes = 0

    /// The original log file name regex (contract).
    public static let fileNameRegex = try! NSRegularExpression(
        pattern: #"^lexinema-(\d{4})-(\d{2})-(\d{2})(?:\.(\d+))?\.log$"#
    )

    public init(
        directory: URL,
        maxFileBytes: Int = 8 * 1024 * 1024,
        maxFiles: Int = 14,
        clock: (@Sendable () -> Date)? = nil
    ) {
        self.directory = directory
        self.maxFileBytes = maxFileBytes
        self.maxFiles = maxFiles
        self.clock = clock ?? { Date() }
    }

    deinit {
        try? handle?.close()
    }

    // MARK: - Naming

    /// Whether a file name matches the contract regex.
    public static func fileNamePattern(_ name: String) -> Bool {
        parseLogName(name) != nil
    }

    /// Parse "date + rotation index" from a file name; nil when invalid.
    /// The base file has index 0; `.<n>.log` files carry `n`.
    public static func parseLogName(_ name: String) -> (day: Date, index: Int)? {
        let ns = name as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = fileNameRegex.firstMatch(in: name, options: [], range: range) else {
            return nil
        }
        func group(_ i: Int) -> String {
            let r = match.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
        guard let year = Int(group(1)), let month = Int(group(2)), let day = Int(group(3)) else {
            return nil
        }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.timeZone = TimeZone(secondsFromGMT: 0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let date = calendar.date(from: components) else { return nil }
        let index = Int(group(4)) ?? 0
        return (date, index)
    }

    /// Today's base file name, e.g. `lexinema-2026-10-16.log`.
    public func baseFileName(_ now: Date? = nil) -> String {
        Self.baseFileName(now ?? clock())
    }

    static func baseFileName(_ date: Date) -> String {
        let info = localDayInfo(date)
        return info.fileName
    }

    private static func localDayInfo(_ date: Date) -> (dayKey: Int, fileName: String) {
        var sec = time_t(floor(date.timeIntervalSince1970))
        var tmValue = tm()
        localtime_r(&sec, &tmValue)
        let year = Int(tmValue.tm_year + 1900)
        let month = Int(tmValue.tm_mon + 1)
        let day = Int(tmValue.tm_mday)
        let dayKey = year * 10_000 + month * 100 + day
        if (0...9999).contains(year) {
            let bytes: [UInt8] = [
                0x6C, 0x65, 0x78, 0x69, 0x6E, 0x65, 0x6D, 0x61, 0x2D, // "lexinema-"
                0x30 &+ UInt8((year / 1000) % 10),
                0x30 &+ UInt8((year / 100) % 10),
                0x30 &+ UInt8((year / 10) % 10),
                0x30 &+ UInt8(year % 10),
                0x2D, // '-'
                0x30 &+ UInt8((month / 10) % 10),
                0x30 &+ UInt8(month % 10),
                0x2D, // '-'
                0x30 &+ UInt8((day / 10) % 10),
                0x30 &+ UInt8(day % 10),
                0x2E, 0x6C, 0x6F, 0x67 // ".log"
            ]
            return (dayKey, String(decoding: bytes, as: UTF8.self))
        }
        return (dayKey, String(format: "lexinema-%04d-%02d-%02d.log", year, month, day))
    }

    /// The file the next line goes to (crosses days as needed).
    public func currentFile() -> URL {
        lock.lock()
        defer { lock.unlock() }
        return currentFileLocked(forceStat: true)
    }

    private func currentFileLocked(forceStat: Bool = false) -> URL {
        let info = Self.localDayInfo(clock())
        let needsDir = !dirCreated
        if needsDir {
            createDirectoryIfNeededLocked()
        }
        let dayChanged = activeDayKey != info.dayKey || activeFileURL == nil
        let file: URL
        if dayChanged {
            activeDayKey = info.dayKey
            activeFileName = info.fileName
            file = directory.appendingPathComponent(info.fileName)
            activeFileURL = file
            currentFileBytes = Self.fileSize(atPath: file.path)
            if handlePath != file.path {
                try? handle?.close()
                handle = nil
                handlePath = nil
            }
        } else {
            file = activeFileURL!
            if forceStat || handle == nil {
                currentFileBytes = Self.fileSize(atPath: file.path)
            }
        }
        if currentFileBytes >= maxFileBytes {
            rotateLocked(name: activeFileName)
            // After rotation, the next write creates a fresh base file at size 0.
            currentFileBytes = 0
        }
        return file
    }

    private static func fileSize(atPath path: String) -> Int {
        var st = stat()
        if stat(path, &st) == 0 {
            return Int(st.st_size)
        }
        return 0
    }

    // MARK: - Writing

    /// Append one line (it already carries its newline).
    public func write(_ line: String) {
        let data = Data(line.utf8)
        lock.lock()
        defer { lock.unlock() }
        let file = currentFileLocked(forceStat: false)
        let handle = handleLocked(for: file)
        handle.write(data)
        currentFileBytes += data.count
        // `FileHandle.write` is unbuffered so the bytes are on disk immediately.
    }

    /// Wait for pending writes; nothing is buffered, kept for parity.
    public func flush() {
        lock.lock()
        defer { lock.unlock() }
        try? handleLocked(for: currentFileLocked(forceStat: true)).synchronize()
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        try? handle?.close()
        handle = nil
        handlePath = nil
        dirCreated = false
        activeDayKey = -1
        activeFileName = ""
        activeFileURL = nil
        currentFileBytes = 0
    }

    // MARK: - Listing / pruning

    /// All valid log files, ordered by date then rotation index (oldest first).
    ///
    /// Not mtime based: two rotations inside the same second can share an
    /// mtime, which makes the order unstable and would prune the wrong file.
    public func listLogs() -> [URL] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return []
        }
        return names
            .filter { Self.parseLogName($0) != nil }
            .sorted { lhs, rhs in
                let left = Self.parseLogName(lhs)!
                let right = Self.parseLogName(rhs)!
                if left.day != right.day { return left.day < right.day }
                // The current day's base file (index 0) is the newest, so it
                // sorts after every `.n.log` of the same day.
                let baseRank = 1 << 30
                let leftRank = left.index == 0 ? baseRank : left.index
                let rightRank = right.index == 0 ? baseRank : right.index
                return leftRank < rightRank
            }
            .map { directory.appendingPathComponent($0) }
    }

    /// Delete the oldest logs beyond `maxFiles` (including the file being
    /// written); returns the removed files.
    @discardableResult
    public func prune() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return pruneLocked(to: maxFiles)
    }

    private func pruneLocked(to keep: Int) -> [URL] {
        let files = listLogs()
        guard files.count > keep else { return [] }
        var removed: [URL] = []
        for file in files.prefix(max(0, files.count - keep)) {
            do {
                try FileManager.default.removeItem(at: file)
                removed.append(file)
            } catch {
                // Cleanup failures must not break the main flow.
            }
        }
        return removed
    }

    // MARK: - Finder

    /// Open the log directory in Finder.
    ///
    /// Returns false when the directory is missing; callers log the original
    /// sentence `Could not open the log folder: <path>`.
    public func openInFileManager() -> Bool {
        guard FileManager.default.fileExists(atPath: directory.path) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [directory.path]
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    // MARK: - Internal

    private func createDirectoryIfNeededLocked() {
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        dirCreated = true
    }

    private func handleLocked(for file: URL) -> FileHandle {
        if let handle, handlePath == file.path { return handle }
        try? handle?.close()
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
            currentFileBytes = 0
        }
        let next = (try? FileHandle(forWritingTo: file)) ?? FileHandle.nullDevice
        _ = try? next.seekToEnd()
        handle = next
        handlePath = file.path
        return next
    }

    /// Move the current file to `.<n>.log` where n = max existing + 1, then
    /// prune; the freshly created base file is counted in the total so only
    /// `maxFiles - 1` rotations survive.
    private func rotateLocked(name: String) {
        try? handle?.close()
        handle = nil
        handlePath = nil
        currentFileBytes = 0
        let base = (name as NSString).deletingPathExtension // lexinema-2026-10-16
        let next = nextRotationIndexLocked(base: base)
        let from = directory.appendingPathComponent(name)
        let to = directory.appendingPathComponent("\(base).\(next).log")
        try? FileManager.default.moveItem(at: from, to: to)
        _ = pruneLocked(to: max(0, maxFiles - 1))
    }

    private func nextRotationIndexLocked(base: String) -> Int {
        var maximum = 0
        for file in listLogs() {
            let name = file.lastPathComponent
            guard name.hasPrefix("\(base).") else { continue }
            if let parsed = Self.parseLogName(name), parsed.index > maximum {
                maximum = parsed.index
            }
        }
        return maximum + 1
    }
}
