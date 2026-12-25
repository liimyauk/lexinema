import Foundation

/// Update phase — the original `UpdatePhase` state machine vocabulary.
///
/// The sequence was pinned by the real 1.0.0 → 1.1.1 hot update log:
/// ```
/// idle -> checking -> available build=3 delta=false
///     -> downloading build=3 delta=false bytes=0/28373577
///     -> verifying -> readyToInstall -> preparingToRestart
///     -> installing -> reconstructing
/// (new session) idle -> idle lastInstallation=installed
///     -> checking -> upToDate
/// ```
/// Error path from older evidence: `idle -> unsupported error=location`.
public enum UpdatePhase: String, Sendable, CaseIterable {
    case idle
    case checking
    case available
    case downloading
    case verifying
    case readyToInstall
    case preparingToRestart
    case installing
    case reconstructing
    case upToDate
    case unsupported
    case error
}

/// Conclusion of one "check for updates" pass.
public enum UpdateCheckOutcome: String, Sendable, CaseIterable {
    case upToDate
    case available
    case failed
}

/// Update service — port of `services/updates/update_service.dart`.
///
/// The original embeds Sparkle (`Sparkle.framework` + `SU*` defaults) and keeps
/// a Dart-side phase state machine that logs every transition. The native port
/// keeps the phase vocabulary, the log lines and the `updates.*` / `SU*` key
/// write timing and shape verbatim; feed checking and asset download are real
/// HTTP requests, while "installing" stays a shim (it never replaces the
/// running bundle — that is Sparkle's job in the original).
public final class UpdateService: @unchecked Sendable {
    public static let subsystem = "lexinema.update"

    /// Version shown in the About panel (the original 1.0.0 build=1).
    public static let displayVersion = "1.0.0"
    public static let displayBuild = 1

    /// Sparkle's release feed (the original updater's same-named repository constant).
    public static let defaultFeed = URL(string: "https://api.github.com/repos/lexinema-app/lexinema-releases/releases/latest")!

    /// Auto-check interval (Sparkle's default 24h; the measured `SULastCheckTime`
    /// vs `updates.lastCheck` gap matches a 24h period).
    public static let autoCheckInterval: TimeInterval = 24 * 60 * 60

    public let settings: SettingsStore
    public let log: AppLog?
    private let client: URLSession
    private let feed: URL
    private let bundlePath: String?
    private let stagingDirOverride: String?
    private let relaunch: (@Sendable () -> Void)?
    private let now: @Sendable () -> Date
    private let random: @Sendable () -> Int

    private let lock = NSLock()
    private var state = UpdateState()
    private var _onStateChanged: (@Sendable () -> Void)?

    /// Reactive change hook. Invoked whenever the phase, error, download bytes or
    /// release metadata change. Backed by a thread-safe getter/setter guarded by
    /// `lock`; the callback is always dispatched **outside** the lock so a
    /// subscriber may safely re-enter the service (e.g. read `phase` or start a
    /// download from the callback's own task).
    public var onStateChanged: (@Sendable () -> Void)? {
        get { withLock { _onStateChanged } }
        set { withLock { _onStateChanged = newValue } }
    }

    /// Snapshot read helper used by subscribers that want an atomic view.
    public func notifyStateChanged() {
        let handler: (@Sendable () -> Void)? = withLock { _onStateChanged }
        handler?()
    }

    public init(
        settings: SettingsStore,
        log: AppLog? = nil,
        client: URLSession? = nil,
        feed: URL? = nil,
        bundlePath: String? = nil,
        stagingDirOverride: String? = nil,
        relaunch: (@Sendable () -> Void)? = nil,
        now: (@Sendable () -> Date)? = nil,
        random: (@Sendable () -> Int)? = nil
    ) {
        self.settings = settings
        self.log = log
        self.client = client ?? .shared
        self.feed = feed ?? Self.defaultFeed
        self.bundlePath = bundlePath
        self.stagingDirOverride = stagingDirOverride
        self.relaunch = relaunch
        self.now = now ?? { Date() }
        self.random = random ?? { Int.random(in: 0..<(1 << 31)) }
    }

    /// Mutable state holding everything read/written under `lock`.
    private struct UpdateState {
        var phase: UpdatePhase = .idle
        var phaseError: String?
        var checking = false
        var latestVersion: String?
        var releaseNotes: String?
        var asset: UpdateAsset?
        var downloadedBytes = 0
        var totalBytes = 0
        var downloading = false
        var downloadError: String?
        var cancelRequested = false
        var downloadTask: Task<Void, Never>?
    }

    /// The asset chosen from the feed (download source).
    public struct UpdateAsset: Sendable, Equatable {
        public let name: String
        public let url: String
        public let size: Int
    }

    // MARK: - Observable state

    public var phase: UpdatePhase { withLock { state.phase } }
    public var phaseError: String? { withLock { state.phaseError } }
    public var isChecking: Bool { withLock { state.checking } }
    public var latestVersion: String? { withLock { state.latestVersion } }
    public var releaseNotes: String? { withLock { state.releaseNotes } }
    public var downloadedBytes: Int { withLock { state.downloadedBytes } }
    public var totalBytes: Int { withLock { state.totalBytes } }
    public var downloadError: String? { withLock { state.downloadError } }
    public var asset: UpdateAsset? { withLock { state.asset } }

    /// Whether the install location is supported: launching from outside
    /// `/Applications` logs `Update phase idle -> unsupported error=location`
    /// (Sparkle's install-not-allowed semantics).
    public var locationSupported: Bool {
        let exe = bundlePath ?? Self.resolvedExecutablePath()
        guard let marker = exe.range(of: ".app/") else { return false }
        return exe[..<marker.upperBound].hasPrefix("/Applications/")
    }

    private static func resolvedExecutablePath() -> String {
        Bundle.main.executablePath ?? CommandLine.arguments.first ?? ""
    }

    // MARK: - Launch initialisation

    /// Launch sequence. Original order:
    /// ```
    /// [lexinema.update] Update phase idle -> unsupported error=location   (some sessions)
    /// [lexinema.update] Current version 1.0.0 build=1                     (every session)
    /// ```
    /// After a hot update finished `reconstructing` in the previous session the
    /// first line is `Update phase idle -> idle lastInstallation=installed`,
    /// then `updates.pendingBuild` is cleared.
    public func initialize() async {
        await ensureSparkleDefaults()
        if let pending = settings.updatesPendingBuild, !pending.isEmpty {
            log?.info(Self.subsystem, "Update phase idle -> idle lastInstallation=installed")
            await settings.setUpdatesPendingBuild(nil)
            cleanupStaging()
        }
        if !locationSupported {
            transition(.unsupported, error: "location")
        }
        log?.info(Self.subsystem, "Current version \(Self.displayVersion) build=\(Self.displayBuild)")

        // Auto check: switch on + 24h since last check. An unsupported location
        // only blocks install, not checking.
        if settings.updatesAutoCheck, autoCheckDue() {
            Task.detached { [weak self] in
                _ = await self?.checkForUpdates()
            }
        }
    }

    // MARK: - Check for updates

    /// "Check for updates" (About panel / auto check).
    ///
    /// Phase: `<current> -> checking -> upToDate|available|error`.
    /// After the check both `updates.lastCheck` (ISO-8601 UTC) and
    /// `SULastCheckTime` (Sparkle date form) are written at the same instant.
    ///
    /// Also records the feed's macOS `.dmg` asset (first asset whose name is
    /// `.dmg` and contains `macos`; otherwise the first `.dmg`).
    @discardableResult
    public func checkForUpdates() async -> UpdateCheckOutcome {
        let alreadyChecking: Bool = withLock {
            if state.checking { return true }
            state.checking = true
            return false
        }
        if alreadyChecking { return .failed }
        defer {
            withLock { state.checking = false }
            notifyStateChanged()
        }

        transition(.checking)

        let latest: String
        do {
            var request = URLRequest(url: feed)
            request.httpMethod = "GET"
            request.setValue("Lexinema/\(Self.displayVersion)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await client.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            let body = try JSONSerialization.jsonObject(with: data)
            let release = body as? [String: Any] ?? [:]
            latest = release["tag_name"] as? String ?? ""
            let notes = release["body"] as? String ?? ""
            let asset = Self.pickAsset(release["assets"] as? [Any])
            withLock {
                state.latestVersion = latest
                state.releaseNotes = notes
                state.asset = asset
            }
            notifyStateChanged()
        } catch {
            await recordCheck()
            transition(.error, error: "network")
            return .failed
        }

        await recordCheck()
        if Self.isNewer(latest, current: Self.displayVersion) {
            transition(.available, withBuild: true)
            // `updates.autoDownload`: checking an available update starts the download.
            if settings.updatesAutoDownload {
                Task.detached { [weak self] in
                    _ = await self?.downloadUpdate()
                }
            }
            return .available
        }
        transition(.upToDate)
        return .upToDate
    }

    // MARK: - Download

    /// "Download update" (update window button; `updates.autoDownload` path).
    ///
    /// Measured phase sequence:
    /// ```
    /// available -> downloading build=3 delta=false bytes=0/28373577
    /// downloading -> verifying build=3 delta=false bytes=x/y
    /// verifying -> readyToInstall -> preparingToRestart
    /// ```
    /// Downloads the feed asset to the staging directory with a size check;
    /// failure logs `downloading -> error error=network`.
    @discardableResult
    public func downloadUpdate() async -> Bool {
        let start: (asset: UpdateAsset, ok: Bool) = withLock {
            guard !state.downloading, let asset = state.asset else { return (UpdateAsset(name: "", url: "", size: 0), false) }
            state.downloading = true
            state.cancelRequested = false
            state.downloadError = nil
            state.downloadedBytes = 0
            state.totalBytes = asset.size
            return (asset, true)
        }
        guard start.ok else { return false }
        let asset = start.asset
        defer { withLock { state.downloading = false; state.downloadTask = nil } }

        transition(.downloading, withBuild: true, withBytes: true)
        let staged = stagedFileURL()

        do {
            guard let url = URL(string: asset.url) else { throw URLError(.badURL) }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            try FileManager.default.createDirectory(
                at: staged.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try? FileManager.default.removeItem(at: staged)
            guard FileManager.default.createFile(atPath: staged.path, contents: nil) else {
                throw URLError(.cannotWriteToFile)
            }
            let handle = try FileHandle(forWritingTo: staged)
            // Stream the body so cancellation can interrupt between chunks and
            // `downloadedBytes` mirrors real progress.
            let (stream, response) = try await client.bytes(for: request)
            if withLock({ state.cancelRequested }) { return false }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            let expected = asset.size
            let contentLength = http.expectedContentLength
            withLock {
                state.totalBytes = expected > 0 ? expected : Int(contentLength > 0 ? contentLength : 0)
            }
            notifyStateChanged()
            var received = 0
            var buffer = Data()
            buffer.reserveCapacity(64 * 1024)
            for try await byte in stream {
                if withLock({ state.cancelRequested }) {
                    try? handle.close()
                    try? FileManager.default.removeItem(at: staged)
                    return false
                }
                buffer.append(byte)
                received += 1
                if buffer.count >= 64 * 1024 {
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                    withLock { state.downloadedBytes = received }
                    notifyStateChanged()
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
            }
            try? handle.close()
            withLock { state.downloadedBytes = received }
            notifyStateChanged()
            if withLock({ state.cancelRequested }) {
                try? FileManager.default.removeItem(at: staged)
                return false
            }

            // Verify: byte count matches the feed asset.
            transition(.verifying, withBuild: true, withBytes: true)
            let actual = (try? FileManager.default.attributesOfItem(atPath: staged.path)[.size] as? NSNumber)?.intValue ?? 0
            if expected > 0 && actual != expected {
                try? FileManager.default.removeItem(at: staged)
                throw UpdateError.sizeMismatch(actual: actual, expected: expected)
            }
            transition(.readyToInstall, withBuild: true)
            return true
        } catch {
            if withLock({ state.cancelRequested }) {
                try? FileManager.default.removeItem(at: staged)
                return false
            }
            let text = "\(error)"
            withLock { state.downloadError = text }
            transition(.error, error: "network")
            return false
        }
    }

    /// Cancel a running download (update window "Cancel download").
    public func cancelDownload() {
        let downloadingPhase: Bool = withLock {
            guard state.phase == .downloading else { return false }
            state.cancelRequested = true
            state.downloadTask?.cancel()
            state.downloadTask = nil
            return true
        }
        if downloadingPhase {
            transition(.available, withBuild: true)
        }
    }

    // MARK: - Install (shim)

    /// "Install update" (update window confirmation).
    ///
    /// Measured phase sequence: `readyToInstall -> preparingToRestart ->
    /// installing -> reconstructing` (each with `build=N delta=false`), then a
    /// restart. The shim records `updates.pendingBuild` and calls the relaunch
    /// hook — it never replaces the running bundle.
    public func installUpdate() async {
        guard phase == .readyToInstall || phase == .available else { return }
        let build = buildTag()
        transition(.preparingToRestart, withBuild: true)
        transition(.installing, withBuild: true)
        transition(.reconstructing, withBuild: true)
        await settings.setUpdatesPendingBuild(build)
        relaunch?()
    }

    /// Auto-check switch: writes `updates.autoCheck` and mirrors it into
    /// Sparkle's `SUEnableAutomaticChecks`.
    public func setAutoCheck(_ value: Bool) async {
        await settings.setUpdatesAutoCheck(value)
        await settings.setSuEnableAutomaticChecks(value)
    }

    // MARK: - Version comparison

    /// Semantic version compare: `v1.2.3` → `[1,2,3]`, segment by segment.
    /// When either side is unparseable, any non-empty candidate that is not
    /// the current version counts as newer.
    public static func isNewer(_ candidate: String, current: String) -> Bool {
        guard let a = versionParts(candidate) else {
            let normalized = normalize(candidate)
            return !normalized.isEmpty && normalized != current
        }
        guard let b = versionParts(current) else {
            let normalized = normalize(candidate)
            return !normalized.isEmpty && normalized != current
        }
        for i in 0..<min(a.count, b.count) where a[i] != b[i] {
            return a[i] > b[i]
        }
        return a.count > b.count
    }

    private static func normalize(_ version: String) -> String {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    private static func versionParts(_ version: String) -> [Int]? {
        let normalized = normalize(version)
        if normalized.isEmpty { return nil }
        var out: [Int] = []
        for part in normalized.split(separator: ".", omittingEmptySubsequences: false) {
            guard let value = Int(part) else { return nil }
            out.append(value)
        }
        return out
    }

    // MARK: - Internal

    /// Pick the macOS asset from `assets[]`: first `.dmg` whose name contains
    /// `macos`, otherwise the first `.dmg`.
    private static func pickAsset(_ assets: [Any]?) -> UpdateAsset? {
        guard let assets else { return nil }
        var fallback: UpdateAsset?
        for entry in assets {
            guard let map = entry as? [String: Any] else { continue }
            let name = map["name"] as? String ?? ""
            let url = map["browser_download_url"] as? String ?? ""
            let size = (map["size"] as? NSNumber)?.intValue ?? 0
            if url.isEmpty { continue }
            let asset = UpdateAsset(name: name, url: url, size: size)
            if !name.hasSuffix(".dmg") { continue }
            if name.lowercased().contains("macos") { return asset }
            if fallback == nil { fallback = asset }
        }
        return fallback
    }

    /// The `build=N` number in log lines: feed tags like `v1.1.1+3` / `v1.1.1-3`
    /// use the suffix, otherwise the current build.
    private func buildTag() -> String {
        let tag = withLock { state.latestVersion } ?? ""
        if let match = Self.trailingBuildNumber(tag) { return match }
        return "\(Self.displayBuild)"
    }

    private static func trailingBuildNumber(_ tag: String) -> String? {
        // No leading `^`: the suffix is matched at the end of the tag
        // (`v1.1.1+3` → `3`); the first separator matching that suffix wins.
        let pattern = "[+._-](\\d+)$"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = tag as NSString
        guard let match = regex.firstMatch(in: tag, options: [], range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return ns.substring(with: match.range(at: 1))
    }

    private func stagingDirectory() -> URL {
        let base = stagingDirOverride ?? FileManager.default.temporaryDirectory.path + "/lexinema_update_staging"
        let dir = URL(fileURLWithPath: base)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func stagedFileURL() -> URL {
        stagingDirectory().appendingPathComponent("lexinema-\(buildTag()).dmg")
    }

    /// Clean up staging after `lastInstallation=installed`.
    private func cleanupStaging() {
        let dir = stagingDirectory()
        try? FileManager.default.removeItem(at: dir)
    }

    private func transition(
        _ to: UpdatePhase,
        error: String? = nil,
        withBuild: Bool = false,
        withBytes: Bool = false
    ) {
        let (from, changed): (UpdatePhase, Bool) = withLock {
            if state.phase == to && state.phaseError == error { return (state.phase, false) }
            let previous = state.phase
            state.phase = to
            state.phaseError = error
            return (previous, true)
        }
        if !changed { return }
        var line = "Update phase \(from.rawValue) -> \(to.rawValue)"
        if withBuild {
            line += " build=\(buildTag()) delta=false"
        }
        if withBytes {
            let (downloaded, total) = withLock { (state.downloadedBytes, state.totalBytes) }
            line += " bytes=\(downloaded)/\(total)"
        }
        if let error {
            line += " error=\(error)"
        }
        log?.info(Self.subsystem, line)
        notifyStateChanged()
    }

    private func autoCheckDue() -> Bool {
        guard let last = settings.updatesLastCheck else { return true }
        return now().timeIntervalSince(last) >= Self.autoCheckInterval
    }

    private func recordCheck() async {
        let current = now()
        await settings.setUpdatesLastCheck(current)
        await settings.setSuLastCheckTime(current)
    }

    /// Sparkle first-launch keys (write-if-missing: the original only writes once).
    private func ensureSparkleDefaults() async {
        if settings.suHasLaunchedBefore != nil { return }
        await settings.setSuHasLaunchedBefore(true)
        await settings.setSuEnableAutomaticChecks(settings.updatesAutoCheck)
        await settings.setSuSendProfileInfo(false)
        await settings.setSuUpdateGroupIdentifier(random())
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Errors thrown inside the download path.
    private enum UpdateError: Error, CustomStringConvertible {
        case sizeMismatch(actual: Int, expected: Int)
        var description: String {
            switch self {
            case let .sizeMismatch(actual, expected):
                return "size mismatch \(actual) != \(expected)"
            }
        }
    }
}
