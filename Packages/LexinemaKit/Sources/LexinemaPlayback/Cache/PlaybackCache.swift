import Foundation
import LexinemaCore

/// Facade coordinating `BlockStore` and `MediaCacheServer` (port of `lib/playback/cache/playback_cache.dart`).
public final class PlaybackCache: @unchecked Sendable {
    public static let mpvRoute = MediaCacheServer.mpvRoute
    public static let mediaRoute = MediaCacheServer.mediaRoute
    public static let directoryName = "playbackCache"
    public static let defaultMaxBytes = 32 * 1024 * 1024 * 1024
    public static let subsystem = "lexinema.playback"

    private let lock = NSLock()
    private var _store: BlockStore?
    private var _server: MediaCacheServer?
    private var _warmupTask: Task<Void, Never>?
    private var _policy = MpvCachePolicy(mode: .followLearning, learningMode: false)
    private let log: AppLog?

    public init(
        store: BlockStore? = nil,
        server: MediaCacheServer? = nil,
        log: AppLog? = nil
    ) {
        self._store = store
        self._server = server
        self.log = log
    }

    public var store: BlockStore? { lock.withLock { _store } }
    public var server: MediaCacheServer? { lock.withLock { _server } }
    public var isRunning: Bool { lock.withLock { _server?.isRunning ?? false } }
    public var origin: String { lock.withLock { _server?.origin ?? "" } }
    /// Total upstream bytes fetched through the active cache proxy (O(1) counter for speed sampling).
    public var fetchedBytes: Int64 { Int64(lock.withLock { _server?.fetchedBytes ?? 0 }) }

    public var policy: MpvCachePolicy {
        get { lock.withLock { _policy } }
        set { lock.withLock { _policy = newValue } }
    }

    /// Configures `<supportDir>/playbackCache` and starts the local cache HTTP proxy.
    @discardableResult
    public func configure(supportDir: URL) async -> Bool {
        if isRunning { return true }
        do {
            let dir = supportDir.appendingPathComponent(Self.directoryName, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let storeInstance = lock.withLock { _store } ?? BlockStore(directory: dir)
            let serverInstance = lock.withLock { _server } ?? MediaCacheServer(store: storeInstance)
            lock.withLock {
                _store = storeInstance
                _server = serverInstance
            }
            try serverInstance.start()
            Task { _ = await self.trim() }
            return true
        } catch {
            if let log {
                log.warn(Self.subsystem, playbackCacheConfigureFailedMessage)
            } else {
                AppLog.w(Self.subsystem, playbackCacheConfigureFailedMessage)
            }
            return false
        }
    }

    public func stop() async {
        let serverInstance = lock.withLock { _server }
        await serverInstance?.stop()
    }

    /// Resolves a `StreamTarget` into the URL passed to mpv and whether it uses the cache proxy.
    public func openMpv(_ target: StreamTarget, startOffset: Int64 = 0) -> (url: String, throughCache: Bool) {
        let rawUrl = target.url ?? target.localPath ?? ""
        let cacheable = isCacheableTarget(localPath: target.localPath, url: target.url)
        let (serverInstance, currentPolicy) = lock.withLock { (_server, _policy) }
        guard cacheable, let serverInstance, serverInstance.isRunning,
              currentPolicy.shouldCache(isRemote: true) else {
            return (url: rawUrl, throughCache: false)
        }
        let cacheId = target.cacheIdentity
        let knownLen = target.knownLength
        let local = serverInstance.registerMpv(
            upstreamUrl: rawUrl,
            headers: target.headers,
            cacheIdentity: cacheId,
            knownLength: knownLen
        )
        let warmTask = Task {
            await serverInstance.warm(
                upstreamUrl: rawUrl,
                headers: target.headers,
                cacheIdentity: cacheId,
                knownLength: knownLen,
                startOffset: startOffset
            )
        }
        lock.withLock { _warmupTask = warmTask }
        return (url: local.absoluteString, throughCache: true)
    }

    /// Awaits completion of the last `openMpv` total-length warmup probe.
    public var warmupReady: Void {
        get async {
            let task = lock.withLock { _warmupTask }
            await task?.value
        }
    }

    /// Triggers background warmup for a cacheable remote stream target.
    public func warm(_ target: StreamTarget, startOffset: Int64 = 0) {
        guard let url = target.url, !url.isEmpty,
              isCacheableTarget(localPath: target.localPath, url: url) else { return }
        let (serverInstance, currentPolicy) = lock.withLock { (_server, _policy) }
        guard let serverInstance, serverInstance.isRunning,
              currentPolicy.shouldCache(isRemote: true) else { return }
        let cacheId = target.cacheIdentity
        let knownLen = target.knownLength
        let warmTask = Task {
            await serverInstance.warm(
                upstreamUrl: url,
                headers: target.headers,
                cacheIdentity: cacheId,
                knownLength: knownLen,
                startOffset: startOffset
            )
        }
        lock.withLock { _warmupTask = warmTask }
    }

    /// Cancels all in-flight fills associated with `target` (e.g. on episode switch or stop).
    public func cancelFills(for target: StreamTarget) {
        guard let url = target.url, !url.isEmpty,
              let serverInstance = lock.withLock({ _server }) else { return }
        let token = MediaCacheServer.cacheToken(
            upstreamUrl: url,
            headers: target.headers,
            cacheIdentity: target.cacheIdentity
        )
        serverInstance.cancelFills(for: token)
    }

    /// Invalidates cached 302 redirect target for `target` so the next request re-resolves upstream.
    public func invalidateRedirect(for target: StreamTarget) {
        guard let url = target.url, !url.isEmpty,
              let serverInstance = lock.withLock({ _server }) else { return }
        let token = MediaCacheServer.cacheToken(
            upstreamUrl: url,
            headers: target.headers,
            cacheIdentity: target.cacheIdentity
        )
        serverInstance.invalidateResolved(for: token)
    }

    /// Registers a whole-file remote resource (e.g. subtitle file) on `/lexinema_media_cache/`.
    public func mediaUrl(_ url: String, headers: [String: String] = [:]) -> URL? {
        guard let serverInstance = lock.withLock({ _server }) else { return nil }
        return serverInstance.registerMedia(upstreamUrl: url, headers: headers)
    }

    /// Fetches a remote file through `/lexinema_media_cache/`. Returns nil when cache is inactive or fails.
    public func fetchThroughCache(_ url: String, headers: [String: String] = [:]) async -> Data? {
        guard let serverInstance = lock.withLock({ _server }), serverInstance.isRunning else {
            return nil
        }
        let local = serverInstance.registerMedia(upstreamUrl: url, headers: headers)
        var req = URLRequest(url: local)
        req.timeoutInterval = 30
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200 else {
            return nil
        }
        return data
    }

    /// Emits the contract log line `Opened media through the playback cache: <bool>`.
    public func logOpened(throughCache: Bool) {
        let line = openedThroughCacheLine(throughCache)
        if let log {
            log.info(Self.subsystem, line)
        } else {
            AppLog.i(Self.subsystem, line)
        }
    }

    @discardableResult
    public func trim(maxBytes: Int = defaultMaxBytes) async -> Int {
        guard let storeInstance = lock.withLock({ _store }) else { return 0 }
        let logRef = self.log
        return await storeInstance.trimTo(maxBytes: maxBytes) { _, error in
            let msg = "Failed to delete a playback cache session, retrying later: OS error \(error)"
            if let logRef {
                logRef.warn(Self.subsystem, msg)
            } else {
                AppLog.w(Self.subsystem, msg)
            }
        }
    }

    public func totalBytes() async -> Int {
        guard let storeInstance = lock.withLock({ _store }) else { return 0 }
        return await storeInstance.totalBytes()
    }

    public func blockCount() async -> Int {
        guard let storeInstance = lock.withLock({ _store }) else { return 0 }
        return await storeInstance.blockCount()
    }

    public func clear() async {
        guard let storeInstance = lock.withLock({ _store }) else { return }
        await storeInstance.clear()
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
