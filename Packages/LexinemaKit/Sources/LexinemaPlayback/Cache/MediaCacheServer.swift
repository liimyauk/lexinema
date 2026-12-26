import CryptoKit
import Darwin
import Foundation
import LexinemaCore
import LexinemaSources

/// Streaming HTTP response returned by `StreamHTTPTransport`.
public struct StreamHTTPResponse: Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: AsyncThrowingStream<Data, Error>

    public init(
        statusCode: Int,
        headers: [String: String] = [:],
        body: AsyncThrowingStream<Data, Error>
    ) {
        self.statusCode = statusCode
        var normalized: [String: String] = [:]
        normalized.reserveCapacity(headers.count)
        for (k, v) in headers {
            normalized[k.lowercased()] = v
        }
        self.headers = normalized
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

/// Injectable streaming HTTP client used by `MediaCacheServer` (never auto-follows redirects).
public protocol StreamHTTPTransport: Sendable {
    func stream(_ request: HTTPRequest) async throws -> StreamHTTPResponse
}

/// Adapter turning an existing buffered `HTTPTransport` into a `StreamHTTPTransport`.
public struct BufferedStreamHTTPTransport: StreamHTTPTransport {
    public let inner: any HTTPTransport

    public init(inner: any HTTPTransport) {
        self.inner = inner
    }

    public func stream(_ request: HTTPRequest) async throws -> StreamHTTPResponse {
        let response = try await inner.send(request)
        let data = response.body
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            if !data.isEmpty {
                continuation.yield(data)
            }
            continuation.finish()
        }
        return StreamHTTPResponse(statusCode: response.statusCode, headers: response.headers, body: stream)
    }
}

/// Redirect-suppressing `URLSession` streaming transport backed by `URLSessionDataDelegate`
/// with persistent keep-alive connections, default `User-Agent`, optional direct-CDN session,
/// and high/low watermark backpressure (`> 4 MiB` suspend, `< 1 MiB` resume).
public final class URLSessionStreamHTTPTransport: StreamHTTPTransport, @unchecked Sendable {
    public static let defaultMaxConnectionsPerHost = 6
    public static let highWaterBytes = 4 * 1024 * 1024
    public static let lowWaterBytes = 1 * 1024 * 1024

    private let session: URLSession
    private let directSession: URLSession?
    private let delegate: StreamSessionDelegate
    private let defaultUserAgent: String

    public init(
        httpMaximumConnectionsPerHost: Int = defaultMaxConnectionsPerHost,
        defaultUserAgent: String = LexinemaHTTP.defaultUserAgent,
        enableDirectCDNSession: Bool = false
    ) {
        let maxConns = max(1, httpMaximumConnectionsPerHost)
        self.defaultUserAgent = defaultUserAgent
        let delegate = StreamSessionDelegate()
        self.delegate = delegate

        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = maxConns
        config.timeoutIntervalForRequest = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)

        if enableDirectCDNSession {
            let directConfig = URLSessionConfiguration.ephemeral
            directConfig.httpMaximumConnectionsPerHost = maxConns
            directConfig.timeoutIntervalForRequest = 30
            directConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
            directConfig.connectionProxyDictionary = [:]
            self.directSession = URLSession(configuration: directConfig, delegate: delegate, delegateQueue: nil)
        } else {
            self.directSession = nil
        }
    }

    public func stream(_ request: HTTPRequest) async throws -> StreamHTTPResponse {
        try await stream(request, bypassProxy: false)
    }

    public func stream(_ request: HTTPRequest, bypassProxy: Bool) async throws -> StreamHTTPResponse {
        var urlRequest = request.toURLRequest()
        urlRequest.timeoutInterval = request.timeout ?? 30
        let hasUA = request.headers.keys.contains { $0.lowercased() == "user-agent" }
        if !hasUA && !defaultUserAgent.isEmpty {
            urlRequest.setValue(defaultUserAgent, forHTTPHeaderField: "User-Agent")
        }

        let targetSession = (bypassProxy ? directSession : nil) ?? session
        let task = targetSession.dataTask(with: urlRequest)
        let state = StreamTaskState(
            task: task,
            highWaterBytes: Self.highWaterBytes,
            lowWaterBytes: Self.lowWaterBytes
        )
        let taskID = task.taskIdentifier

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.setHeaderContinuation(continuation)
                delegate.register(state: state, for: taskID)
                task.resume()
            }
        } onCancel: {
            state.cancelIfActive()
        }
    }

    deinit {
        session.invalidateAndCancel()
        directSession?.invalidateAndCancel()
    }
}

private final class StreamTaskState: @unchecked Sendable {
    private let lock = NSLock()
    let task: URLSessionDataTask
    private let highWaterBytes: Int
    private let lowWaterBytes: Int

    private var headerContinuation: CheckedContinuation<StreamHTTPResponse, Error>?
    private var chunkWaiter: CheckedContinuation<Data?, Error>?
    private var queue: [Data] = []
    private var headIndex = 0
    private var bufferedBytes = 0
    private var suspended = false
    private var headersDelivered = false
    private var finished = false
    private var suppressedRedirect = false
    private var completionError: Error?

    init(task: URLSessionDataTask, highWaterBytes: Int, lowWaterBytes: Int) {
        self.task = task
        self.highWaterBytes = max(64 * 1024, highWaterBytes)
        self.lowWaterBytes = max(16 * 1024, min(lowWaterBytes, self.highWaterBytes / 2))
    }

    func setHeaderContinuation(_ continuation: CheckedContinuation<StreamHTTPResponse, Error>) {
        lock.withLock {
            headerContinuation = continuation
        }
    }

    func markRedirectSuppressed() {
        lock.withLock {
            suppressedRedirect = true
        }
    }

    func cancelIfActive() {
        let shouldCancel = lock.withLock { () -> Bool in
            guard !finished else { return false }
            if suspended {
                suspended = false
                task.resume()
            }
            return true
        }
        if shouldCancel {
            task.cancel()
        }
    }

    func handleResponse(_ response: URLResponse) {
        let http = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        if let http {
            headers.reserveCapacity(http.allHeaderFields.count)
            for (k, v) in http.allHeaderFields {
                headers["\(k)".lowercased()] = "\(v)"
            }
        }
        let status = http?.statusCode ?? 0

        final class StreamCancellationToken: Sendable {
            let owner: StreamTaskState
            init(owner: StreamTaskState) { self.owner = owner }
            deinit { owner.cancelIfActive() }
        }
        let token = StreamCancellationToken(owner: self)
        let bodyStream = AsyncThrowingStream<Data, Error>(unfolding: {
            try await withTaskCancellationHandler {
                try await token.owner.nextChunk()
            } onCancel: {
                token.owner.cancelIfActive()
            }
        })

        let headerCont = lock.withLock { () -> CheckedContinuation<StreamHTTPResponse, Error>? in
            guard !headersDelivered else { return nil }
            headersDelivered = true
            let cont = headerContinuation
            headerContinuation = nil
            return cont
        }

        headerCont?.resume(returning: StreamHTTPResponse(statusCode: status, headers: headers, body: bodyStream))
    }

    func handleData(_ data: Data) {
        guard !data.isEmpty else { return }
        var waiterToResume: CheckedContinuation<Data?, Error>?
        var shouldSuspend = false
        lock.withLock {
            guard !finished else { return }
            if let waiter = chunkWaiter {
                chunkWaiter = nil
                waiterToResume = waiter
            } else {
                queue.append(data)
                bufferedBytes += data.count
                if !suspended && bufferedBytes > highWaterBytes {
                    suspended = true
                    shouldSuspend = true
                }
            }
        }
        if shouldSuspend {
            task.suspend()
        }
        waiterToResume?.resume(returning: data)
    }

    func handleCompletion(error: Error?) {
        let (headerCont, waiter, finalError) = lock.withLock {
            () -> (CheckedContinuation<StreamHTTPResponse, Error>?, CheckedContinuation<Data?, Error>?, Error?) in
            guard !finished else { return (nil, nil, nil) }
            finished = true
            suspended = false
            let isRedirectCancel: Bool
            if suppressedRedirect, let urlErr = error as? URLError, urlErr.code == .cancelled {
                isRedirectCancel = true
            } else {
                isRedirectCancel = false
            }
            let effectiveError: Error? = isRedirectCancel ? nil : error
            completionError = effectiveError
            let hc = headerContinuation
            let cw = chunkWaiter
            headerContinuation = nil
            chunkWaiter = nil
            return (hc, cw, effectiveError)
        }

        if let headerCont {
            if let finalError {
                headerCont.resume(throwing: finalError)
            } else {
                let empty = AsyncThrowingStream<Data, Error> { $0.finish() }
                headerCont.resume(returning: StreamHTTPResponse(statusCode: 0, headers: [:], body: empty))
            }
        }
        if let waiter {
            if let finalError {
                waiter.resume(throwing: finalError)
            } else {
                waiter.resume(returning: nil)
            }
        }
    }

    private func nextChunk() async throws -> Data? {
        var shouldResume = false
        enum Immediate {
            case chunk(Data)
            case end
            case failure(Error)
            case wait
        }

        let immediate: Immediate = lock.withLock {
            if headIndex < queue.count {
                let chunk = queue[headIndex]
                queue[headIndex] = Data()
                headIndex += 1
                bufferedBytes = max(0, bufferedBytes - chunk.count)
                if headIndex >= 32 && headIndex * 2 >= queue.count {
                    queue.removeFirst(headIndex)
                    headIndex = 0
                }
                if suspended && !finished && bufferedBytes < lowWaterBytes {
                    suspended = false
                    shouldResume = true
                }
                return .chunk(chunk)
            }
            if finished {
                if let err = completionError {
                    return .failure(err)
                }
                return .end
            }
            return .wait
        }

        if shouldResume {
            task.resume()
        }

        switch immediate {
        case .chunk(let data):
            return data
        case .end:
            return nil
        case .failure(let error):
            throw error
        case .wait:
            return try await withCheckedThrowingContinuation { continuation in
                var resumeNow: Immediate?
                var resumeTask = false
                lock.withLock {
                    if headIndex < queue.count {
                        let chunk = queue[headIndex]
                        queue[headIndex] = Data()
                        headIndex += 1
                        bufferedBytes = max(0, bufferedBytes - chunk.count)
                        if headIndex >= 32 && headIndex * 2 >= queue.count {
                            queue.removeFirst(headIndex)
                            headIndex = 0
                        }
                        if suspended && !finished && bufferedBytes < lowWaterBytes {
                            suspended = false
                            resumeTask = true
                        }
                        resumeNow = .chunk(chunk)
                    } else if finished {
                        if let err = completionError {
                            resumeNow = .failure(err)
                        } else {
                            resumeNow = .end
                        }
                    } else {
                        chunkWaiter = continuation
                    }
                }
                if resumeTask {
                    task.resume()
                }
                if let resumeNow {
                    switch resumeNow {
                    case .chunk(let data): continuation.resume(returning: data)
                    case .end: continuation.resume(returning: nil)
                    case .failure(let err): continuation.resume(throwing: err)
                    case .wait: break
                    }
                }
            }
        }
    }
}

private final class StreamSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var states: [Int: StreamTaskState] = [:]

    func register(state: StreamTaskState, for taskID: Int) {
        lock.withLock {
            states[taskID] = state
        }
    }

    private func state(for task: URLSessionTask) -> StreamTaskState? {
        lock.withLock { states[task.taskIdentifier] }
    }

    private func removeState(for task: URLSessionTask) -> StreamTaskState? {
        lock.withLock { states.removeValue(forKey: task.taskIdentifier) }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Suppress automatic redirect following so MediaCacheServer caches multi-hop 3xx targets itself.
        state(for: task)?.markRedirectSuppressed()
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        state(for: dataTask)?.handleResponse(response)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        state(for: dataTask)?.handleData(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        removeState(for: task)?.handleCompletion(error: error)
    }
}

/// One registered upstream entry (token -> upstream URL, headers, probed length, cached 302/307 redirect,
/// generation counter, and single-flight redirect resolution).
public final class MediaCacheEntry: @unchecked Sendable {
    public static let defaultRedirectTTL: TimeInterval = 1800

    public let token: String
    public let upstream: URL
    public let headers: [String: String]

    private let lock = NSLock()
    private var _totalLength: Int?
    private var _lengthProbe: Task<Int?, Never>?
    private var _resolved: URL?
    private var _resolvedExpiry: Date?
    private var _generation: UInt64 = 0
    private var _resolveTask: Task<URL?, Never>?
    private var _coldResolveInFlight = false
    private var _coldResolveCompleted = false
    private var _coldResolveWaiters: [CheckedContinuation<Void, Never>] = []
    private var _lastServedBlock: Int?

    public init(token: String, upstream: URL, headers: [String: String], totalLength: Int? = nil) {
        self.token = token
        self.upstream = upstream
        self.headers = headers
        self._totalLength = totalLength
    }

    public var totalLength: Int? {
        get { lock.withLock { _totalLength } }
        set { lock.withLock { _totalLength = newValue } }
    }

    public var generation: UInt64 {
        lock.withLock { _generation }
    }

    var lastServedBlock: Int? {
        get { lock.withLock { _lastServedBlock } }
        set { lock.withLock { _lastServedBlock = newValue } }
    }

    func activeLengthProbe() -> Task<Int?, Never>? {
        lock.withLock { _lengthProbe }
    }

    func setLengthProbe(_ task: Task<Int?, Never>?) {
        lock.withLock { _lengthProbe = task }
    }

    public var resolvedUpstream: URL? {
        lock.withLock {
            guard let uri = _resolved else { return nil }
            if let expiry = _resolvedExpiry, Date() > expiry {
                _resolved = nil
                _resolvedExpiry = nil
                return nil
            }
            return uri
        }
    }

    public func resolvedSnapshot() -> (url: URL?, generation: UInt64) {
        lock.withLock {
            guard let uri = _resolved else { return (nil, _generation) }
            if let expiry = _resolvedExpiry, Date() > expiry {
                _resolved = nil
                _resolvedExpiry = nil
                return (nil, _generation)
            }
            return (uri, _generation)
        }
    }

    public func invalidateResolved() {
        lock.withLock {
            _resolved = nil
            _resolvedExpiry = nil
            _coldResolveCompleted = false
            _generation &+= 1
        }
    }

    /// Atomically invalidates `_resolved` only if it still matches `expectedGeneration`.
    /// Returns true if this caller performed the invalidation.
    @discardableResult
    public func invalidateResolved(ifGeneration expectedGeneration: UInt64) -> Bool {
        lock.withLock {
            guard _generation == expectedGeneration else { return false }
            _resolved = nil
            _resolvedExpiry = nil
            _coldResolveCompleted = false
            _generation &+= 1
            return true
        }
    }

    /// Coordinates cold-start requests so only one caller probes `upstream` first while
    /// concurrent peers wait briefly. If the leader encounters a 3xx redirect, peers wake up
    /// and hit the cached CDN URL directly (1 Emby API call); if the upstream returns 200/206
    /// directly without redirecting, peers proceed straight to `upstream` with 0 extra requests.
    /// Returns `true` if this caller is the leader and MUST call `finishColdResolve()`.
    func beginOrAwaitColdResolve() async -> Bool {
        enum Decision {
            case leader
            case skip
            case wait
        }
        let decision: Decision = lock.withLock {
            if _resolved != nil || _coldResolveCompleted {
                return .skip
            }
            if _coldResolveInFlight {
                return .wait
            }
            _coldResolveInFlight = true
            return .leader
        }
        switch decision {
        case .leader:
            return true
        case .skip:
            return false
        case .wait:
            await withCheckedContinuation { continuation in
                let wakeNow = lock.withLock { () -> Bool in
                    if _resolved != nil || _coldResolveCompleted || !_coldResolveInFlight {
                        return true
                    }
                    _coldResolveWaiters.append(continuation)
                    return false
                }
                if wakeNow {
                    continuation.resume()
                }
            }
            return false
        }
    }

    func finishColdResolve() {
        let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            _coldResolveInFlight = false
            _coldResolveCompleted = true
            let pending = _coldResolveWaiters
            _coldResolveWaiters.removeAll()
            return pending
        }
        for w in waiters { w.resume() }
    }

    /// Single-flight redirect resolution so concurrent `runFill` calls hitting an expired or
    /// uncached redirect coalesce onto a single Emby/Alist/115 resolution call.
    func resolveSingleFlight(
        expectedGeneration: UInt64,
        resolver: @escaping @Sendable () async -> URL?
    ) async -> URL? {
        let existingTask: Task<URL?, Never>? = lock.withLock {
            if _resolved != nil,
               _generation > expectedGeneration,
               (_resolvedExpiry == nil || Date() <= _resolvedExpiry!) {
                return nil
            }
            return _resolveTask
        }
        if let existingTask {
            return await existingTask.value
        }

        let alreadyFresh: URL? = lock.withLock {
            guard let uri = _resolved,
                  _generation > expectedGeneration,
                  (_resolvedExpiry == nil || Date() <= _resolvedExpiry!) else {
                return nil
            }
            return uri
        }
        if let alreadyFresh { return alreadyFresh }

        let created = Task<URL?, Never> { [weak self] in
            let resolved = await resolver()
            self?.lock.withLock { self?._resolveTask = nil }
            return resolved
        }
        let taskToAwait = lock.withLock { () -> Task<URL?, Never> in
            if let existing = _resolveTask {
                return existing
            }
            _resolveTask = created
            return created
        }
        if taskToAwait != created {
            created.cancel()
        }
        return await taskToAwait.value
    }

    /// Parses redirect expiry from common cloud-drive / CDN query parameters, reserving a 60s safety margin.
    /// Defaults to 1800s when no explicit expiry parameter is present (relying on reactive 401/403/410 refresh).
    public func rememberRedirect(_ location: String, base: URL? = nil) {
        guard let target = URL(string: location, relativeTo: base ?? upstream)?.absoluteURL else {
            return
        }
        let ttl = Self.parseRedirectTTL(from: target)
        lock.withLock {
            _resolved = target
            _resolvedExpiry = Date().addingTimeInterval(ttl)
            _generation &+= 1
        }
    }

    public func setResolvedForTesting(_ url: URL, ttl: TimeInterval = 600) {
        lock.withLock {
            _resolved = url
            _resolvedExpiry = Date().addingTimeInterval(ttl)
            _generation &+= 1
        }
    }

    private static let safetyMargin: TimeInterval = 60

    private static func parseRedirectTTL(from url: URL) -> TimeInterval {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems,
              !items.isEmpty else {
            return defaultRedirectTTL
        }
        var lowerMap: [String: String] = [:]
        lowerMap.reserveCapacity(items.count)
        for item in items {
            if let val = item.value {
                lowerMap[item.name.lowercased()] = val
            }
        }
        let now = Date()

        // 1. AWS SigV4: X-Amz-Date (yyyyMMdd'T'HHmmss'Z') + X-Amz-Expires (seconds)
        if let amzExpStr = lowerMap["x-amz-expires"], let expSecs = Double(amzExpStr), expSecs > 0 {
            if let amzDateStr = lowerMap["x-amz-date"], let signedAt = parseCompactUTCDate(amzDateStr) {
                let remaining = signedAt.addingTimeInterval(expSecs).timeIntervalSince(now)
                return max(1, remaining - safetyMargin)
            }
            if expSecs > 120 {
                return expSecs - safetyMargin
            }
        }

        // 2. Unix timestamp or relative seconds params (OSS, Quark, 115, generic `e` / `expires`)
        for key in ["x-oss-expires", "expires", "t", "e"] {
            if let raw = lowerMap[key], let value = Double(raw), value > 0 {
                if let ttl = ttlFromNumericExpiry(value, now: now) {
                    return ttl
                }
            }
        }

        // 3. Alist: sign=<hash>:<unix_ts>
        if let sign = lowerMap["sign"], let colon = sign.lastIndex(of: ":") {
            let tsPart = sign[sign.index(after: colon)...]
            if let value = Double(tsPart), value > 1_000_000_000 {
                let remaining = Date(timeIntervalSince1970: value).timeIntervalSince(now)
                return max(1, remaining - safetyMargin)
            }
        }

        // 4. OneDrive / Azure SAS: se=<ISO-8601>
        if let se = lowerMap["se"], let expiryDate = parseISO8601(se) {
            let remaining = expiryDate.timeIntervalSince(now)
            return max(1, remaining - safetyMargin)
        }

        return defaultRedirectTTL
    }

    private static func ttlFromNumericExpiry(_ value: Double, now: Date) -> TimeInterval? {
        if value > 1_000_000_000 {
            let remaining = Date(timeIntervalSince1970: value).timeIntervalSince(now)
            return max(1, remaining - safetyMargin)
        }
        if value > 120 {
            return value - safetyMargin
        }
        return nil
    }

    private static let formatterLock = NSLock()
    private static let compactUTCFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return df
    }()
    private nonisolated(unsafe) static let isoFormatterWithFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private nonisolated(unsafe) static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static func parseCompactUTCDate(_ string: String) -> Date? {
        formatterLock.withLock {
            compactUTCFormatter.date(from: string)
        }
    }

    private static func parseISO8601(_ string: String) -> Date? {
        formatterLock.withLock {
            isoFormatterWithFractional.date(from: string) ?? isoFormatter.date(from: string)
        }
    }
}

private enum FillPriority: Int, Sendable {
    case prefetch = 0
    case foreground = 1
}

/// Thread-safe streaming block fill shared between one upstream connection and waiting clients.
final class BlockFill: @unchecked Sendable {
    let key: String
    let token: String
    let index: Int
    let start: Int
    let length: Int

    private let lock = NSLock()
    private let onChunk: (@Sendable (Int) -> Void)?

    private var _priority: FillPriority
    private var _activeReaders = 0
    private var chunks: [Data] = []
    private var offsets: [Int] = []
    private var _received = 0
    private var _done = false
    private var _cancelled = false
    private var _discarded = false
    private var waiters: [CheckedContinuation<Bool, Never>] = []
    private var completionWaiters: [CheckedContinuation<Void, Never>] = []

    fileprivate init(
        key: String,
        token: String,
        index: Int,
        start: Int,
        length: Int,
        priority: FillPriority,
        onChunk: (@Sendable (Int) -> Void)? = nil
    ) {
        self.key = key
        self.token = token
        self.index = index
        self.start = start
        self.length = length
        self._priority = priority
        self.onChunk = onChunk
    }

    fileprivate var priority: FillPriority { lock.withLock { _priority } }
    var activeReaders: Int { lock.withLock { _activeReaders } }
    var received: Int { lock.withLock { _received } }
    var isDone: Bool { lock.withLock { _done } }
    var isCancelled: Bool { lock.withLock { _cancelled } }

    func promoteToForeground() {
        lock.withLock { _priority = .foreground }
    }

    func beginRead() {
        lock.withLock { _activeReaders += 1 }
    }

    func endRead() {
        lock.withLock {
            _activeReaders = max(0, _activeReaders - 1)
            if _done && _activeReaders == 0 && !chunks.isEmpty {
                chunks.removeAll()
                offsets.removeAll()
            }
        }
    }

    func cancel() {
        lock.withLock { _cancelled = true }
        finish()
    }

    func discard() {
        lock.withLock {
            _discarded = true
            chunks.removeAll()
            offsets.removeAll()
            _received = 0
        }
    }

    func addChunk(_ data: Data) {
        guard !data.isEmpty else { return }
        let toSignal: [CheckedContinuation<Bool, Never>] = lock.withLock {
            guard !_done, !_cancelled else { return [] }
            offsets.append(_received)
            chunks.append(data)
            _received += data.count
            let pending = waiters
            waiters.removeAll(keepingCapacity: true)
            return pending
        }
        onChunk?(data.count)
        for waiter in toSignal {
            waiter.resume(returning: true)
        }
    }

    /// Returns a slice starting at `offset` (relative to block start) of up to `maxBytes`.
    func nextSlice(from offset: Int, maxBytes: Int) -> Data? {
        guard maxBytes > 0 else { return nil }
        return lock.withLock {
            guard !_discarded, offset >= 0, offset < _received else { return nil }
            let idx = chunkIndexLocked(for: offset)
            guard idx < chunks.count else { return nil }
            let chunk = chunks[idx]
            let localStart = offset - offsets[idx]
            guard localStart >= 0, localStart < chunk.count else { return nil }
            let take = min(chunk.count - localStart, maxBytes)
            let startIdx = chunk.index(chunk.startIndex, offsetBy: localStart)
            let endIdx = chunk.index(startIdx, offsetBy: take)
            return chunk[startIdx..<endIdx]
        }
    }

    /// Waits for new bytes or completion. Returns true when new data arrived, false if done.
    func waitForData() async -> Bool {
        await withCheckedContinuation { continuation in
            let immediate: Bool? = lock.withLock {
                if _done { return false }
                waiters.append(continuation)
                return nil
            }
            if let immediate {
                continuation.resume(returning: immediate)
            }
        }
    }

    /// Waits until the fill (including disk persistence) has completely finished.
    func waitForCompletion() async {
        await withCheckedContinuation { continuation in
            let alreadyDone = lock.withLock { () -> Bool in
                if _done { return true }
                completionWaiters.append(continuation)
                return false
            }
            if alreadyDone {
                continuation.resume()
            }
        }
    }

    /// Returns the assembled block bytes with zero copy when received as a single chunk.
    func assembledBytes() -> Data {
        lock.withLock {
            guard !_discarded, _received > 0 else { return Data() }
            if chunks.count == 1 {
                return chunks[0]
            }
            var out = Data()
            out.reserveCapacity(_received)
            for chunk in chunks {
                out.append(chunk)
            }
            return out
        }
    }

    func finish() {
        let (dataWaiters, doneWaiters) = lock.withLock { () -> ([CheckedContinuation<Bool, Never>], [CheckedContinuation<Void, Never>]) in
            guard !_done else { return ([], []) }
            _done = true
            if _activeReaders == 0 {
                chunks.removeAll()
                offsets.removeAll()
            }
            let dw = waiters
            let cw = completionWaiters
            waiters.removeAll()
            completionWaiters.removeAll()
            return (dw, cw)
        }
        for w in dataWaiters { w.resume(returning: false) }
        for w in doneWaiters { w.resume() }
    }

    private func chunkIndexLocked(for offset: Int) -> Int {
        var lo = 0
        var hi = offsets.count - 1
        var ans = offsets.count
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if offsets[mid] <= offset {
                ans = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return ans
    }
}

/// Per-host adaptive throttle state for 429/503 backpressure.
private struct HostThrottleState {
    var limit: Int
    var degradedUntil: Date
    var activeCount: Int
}

/// Local loopback HTTP/1.1 block-caching proxy server (`127.0.0.1:0`).
///
/// Routes:
/// - `/lexinema_mpv_cache/<token>` — streaming block cache for libmpv / FFmpeg
/// - `/lexinema_media_cache/<token>` — whole-file / range cache for subtitles & indexing
public final class MediaCacheServer: @unchecked Sendable {
    public static let mpvRoute = "/lexinema_mpv_cache"
    public static let mediaRoute = "/lexinema_media_cache"
    public static let subsystem = "lexinema.playback"
    public static let defaultMaxRedirects = 5
    public static let defaultReauthBudget = 1
    public static let defaultMaxRetries = 3

    public let store: BlockStore
    public let transport: any StreamHTTPTransport
    public let prefetchBlocks: Int
    public let maxConcurrentFills: Int
    private let maxPrefetchSlots: Int

    private let ioQueue = DispatchQueue(
        label: "lexinema.mediacache.io",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var acceptQueue: DispatchQueue?
    private var acceptSource: DispatchSourceRead?
    private var boundPort = 0

    private var entries: [String: MediaCacheEntry] = [:]
    private var fills: [String: BlockFill] = [:]
    private var runs: [String: Task<Void, Never>] = [:]
    private var _activeFills = 0
    private var _activePrefetchFills = 0
    private var _maxObservedActiveFills = 0
    private struct SlotWaiter {
        let host: String
        let continuation: CheckedContinuation<Void, Never>
    }

    private var foregroundWaiters: [SlotWaiter] = []
    private var prefetchWaiters: [SlotWaiter] = []
    private var hostStates: [String: HostThrottleState] = [:]
    private var _fetchedBytes = 0

    private static let sensitiveHeaders: Set<String> = [
        "authorization",
        "x-emby-token",
        "x-emby-authorization",
        "x-mediabrowser-token",
        "x-plex-token",
        "cookie",
    ]

    private static let volatileQueryParams: Set<String> = [
        "api_key",
        "playsessionid",
        "sign",
        "expires",
        "x-oss-expires",
        "t",
    ]

    private static let retryableStatusCodes: Set<Int> = [429, 502, 503, 504]

    public init(
        store: BlockStore,
        transport: (any StreamHTTPTransport)? = nil,
        prefetchBlocks: Int = 3,
        maxConcurrentFills: Int = 4
    ) {
        self.store = store
        self.transport = transport ?? URLSessionStreamHTTPTransport()
        self.prefetchBlocks = max(0, prefetchBlocks)
        self.maxConcurrentFills = max(1, maxConcurrentFills)
        self.maxPrefetchSlots = max(1, self.maxConcurrentFills / 2)
    }

    public var isRunning: Bool { lock.withLock { listenFD >= 0 } }
    public var port: Int { lock.withLock { boundPort } }
    public var origin: String { "http://127.0.0.1:\(port)" }
    public var entryCount: Int { lock.withLock { entries.count } }
    public var fetchedBytes: Int { lock.withLock { _fetchedBytes } }
    public var activeFillCount: Int { lock.withLock { _activeFills } }
    public var maxObservedActiveFills: Int { lock.withLock { _maxObservedActiveFills } }

    /// Computes a stable SHA-256 hex token.
    /// - When `cacheIdentity` is provided, hashes it directly for cross-session stability.
    /// - Otherwise strips volatile auth/signature query parameters and hashes the canonical URL + sorted headers.
    public static func cacheToken(
        upstreamUrl: String,
        headers: [String: String] = [:],
        cacheIdentity: String? = nil
    ) -> String {
        var canonical: String
        if let cacheIdentity, !cacheIdentity.isEmpty {
            canonical = "id:\(cacheIdentity)"
        } else {
            canonical = canonicalizeURLString(upstreamUrl)
            for key in headers.keys.sorted(by: { $0.lowercased() < $1.lowercased() }) {
                canonical += "\n\(key.lowercased()):\(headers[key] ?? "")"
            }
        }
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func canonicalizeURLString(_ raw: String) -> String {
        guard var components = URLComponents(string: raw),
              let items = components.queryItems, !items.isEmpty else {
            return raw
        }
        let filtered = items.filter { item in
            let lower = item.name.lowercased()
            if volatileQueryParams.contains(lower) { return false }
            if lower.hasPrefix("x-amz-") { return false }
            return true
        }.sorted { lhs, rhs in
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return (lhs.value ?? "") < (rhs.value ?? "")
        }
        components.queryItems = filtered.isEmpty ? nil : filtered
        return components.string ?? raw
    }

    /// Starts listening on `127.0.0.1:<port>` (0 = ephemeral).
    public func start(port requestedPort: UInt16 = 0) throws {
        let alreadyRunning = lock.withLock { listenFD >= 0 }
        guard !alreadyRunning else { return }

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw MediaCacheServerError("socket() failed: errno=\(errno)")
        }

        var reuse: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = requestedPort.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw MediaCacheServerError("bind(127.0.0.1:\(requestedPort)) failed: errno=\(err)")
        }

        guard Darwin.listen(fd, 64) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw MediaCacheServerError("listen() failed: errno=\(err)")
        }

        var assigned = sockaddr_in()
        var assignedLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &assigned) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd, sockPtr, &assignedLen)
            }
        }
        guard nameResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw MediaCacheServerError("getsockname() failed: errno=\(err)")
        }

        let actualPort = Int(UInt16(bigEndian: assigned.sin_port))
        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let queue = DispatchQueue(label: "lexinema.mediacache.accept.\(actualPort)")
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            while true {
                var clientAddr = sockaddr_in()
                var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        Darwin.accept(fd, sockPtr, &clientLen)
                    }
                }
                if clientFD < 0 { break }
                // Clear inherited O_NONBLOCK on BSD/macOS accepted sockets.
                let clientFlags = Darwin.fcntl(clientFD, F_GETFL, 0)
                if clientFlags >= 0 && (clientFlags & O_NONBLOCK) != 0 {
                    _ = Darwin.fcntl(clientFD, F_SETFL, clientFlags & ~O_NONBLOCK)
                }
                var noPipe: Int32 = 1
                _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noPipe, socklen_t(MemoryLayout<Int32>.size))
                var sndTimeout = timeval(tv_sec: 15, tv_usec: 0)
                _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &sndTimeout, socklen_t(MemoryLayout<timeval>.size))
                guard let server = self else {
                    Darwin.close(clientFD)
                    continue
                }
                // Run blocking header read on the dedicated non-cooperative I/O queue.
                server.ioQueue.async {
                    guard let rawHeader = Self.readHTTPHeader(fd: clientFD) else {
                        Darwin.close(clientFD)
                        return
                    }
                    Task {
                        await server.handleClient(clientFD: clientFD, rawHeader: rawHeader)
                    }
                }
            }
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }

        lock.withLock {
            self.listenFD = fd
            self.boundPort = actualPort
            self.acceptQueue = queue
            self.acceptSource = source
        }
        source.resume()
    }

    /// Cancels active fills and their tasks, wakes all slot waiters, waits for tasks to unwind, and closes listener.
    public func stop() async {
        let (source, fd, activeFillList, pendingRuns, fgWaiters, pfWaiters) = lock.withLock {
            () -> (
                DispatchSourceRead?,
                Int32,
                [BlockFill],
                [Task<Void, Never>],
                [SlotWaiter],
                [SlotWaiter]
            ) in
            let s = acceptSource
            let f = listenFD
            acceptSource = nil
            acceptQueue = nil
            listenFD = -1
            boundPort = 0
            let fl = Array(fills.values)
            fills.removeAll()
            let rl = Array(runs.values)
            let fw = foregroundWaiters
            let pw = prefetchWaiters
            foregroundWaiters.removeAll()
            prefetchWaiters.removeAll()
            return (s, f, fl, rl, fw, pw)
        }

        for fill in activeFillList { fill.cancel() }
        for run in pendingRuns { run.cancel() }
        for waiter in fgWaiters { waiter.continuation.resume() }
        for waiter in pfWaiters { waiter.continuation.resume() }
        for run in pendingRuns { await run.value }

        if let source {
            source.cancel()
        } else if fd >= 0 {
            Darwin.close(fd)
        }
    }

    /// Cancels all active fills for a given cache token (e.g., on episode switch or stop).
    public func cancelFills(for token: String) {
        let (matchingFills, matchingTasks) = lock.withLock { () -> ([BlockFill], [Task<Void, Never>]) in
            var fl: [BlockFill] = []
            var tl: [Task<Void, Never>] = []
            for (key, fill) in fills where fill.token == token {
                fl.append(fill)
                if let task = runs[key] {
                    tl.append(task)
                }
            }
            for fill in fl {
                fills.removeValue(forKey: fill.key)
            }
            return (fl, tl)
        }
        for fill in matchingFills { fill.cancel() }
        for task in matchingTasks { task.cancel() }
    }

    /// Invalidates cached 302/307 redirect for a token so the next request re-resolves upstream.
    public func invalidateResolved(for token: String) {
        lock.withLock { entries[token] }?.invalidateResolved()
    }

    /// Registers an upstream URL for `/lexinema_mpv_cache/<token>`.
    public func registerMpv(
        upstreamUrl: String,
        headers: [String: String] = [:],
        cacheIdentity: String? = nil,
        knownLength: Int64? = nil
    ) -> URL {
        register(
            route: Self.mpvRoute,
            upstreamUrl: upstreamUrl,
            headers: headers,
            cacheIdentity: cacheIdentity,
            knownLength: knownLength
        )
    }

    /// Registers an upstream URL for `/lexinema_media_cache/<token>`.
    public func registerMedia(
        upstreamUrl: String,
        headers: [String: String] = [:],
        cacheIdentity: String? = nil,
        knownLength: Int64? = nil
    ) -> URL {
        register(
            route: Self.mediaRoute,
            upstreamUrl: upstreamUrl,
            headers: headers,
            cacheIdentity: cacheIdentity,
            knownLength: knownLength
        )
    }

    /// Looks up a registered entry by token (primarily for diagnostics and tests).
    public func entry(for token: String) -> MediaCacheEntry? {
        lock.withLock { entries[token] }
    }

    /// Pre-warms length probing (`length.meta`, skipped when `knownLength > 0`), the starting block
    /// (block 0 or `startOffset`'s block), and the tail block (MKV Cues/SeekHead) without flooding
    /// blocks 1..N at t=0.
    public func warm(
        upstreamUrl: String,
        headers: [String: String] = [:],
        cacheIdentity: String? = nil,
        knownLength: Int64? = nil,
        startOffset: Int64 = 0
    ) async {
        guard let url = URL(string: upstreamUrl) else { return }
        let token = Self.cacheToken(upstreamUrl: upstreamUrl, headers: headers, cacheIdentity: cacheIdentity)
        let entry = lock.withLock { () -> MediaCacheEntry in
            if let existing = entries[token] {
                if let knownLength, knownLength > 0, existing.totalLength == nil {
                    existing.totalLength = Int(knownLength)
                }
                return existing
            }
            let initialLength = (knownLength.map { $0 > 0 ? Int($0) : nil }) ?? nil
            let created = MediaCacheEntry(token: token, upstream: url, headers: headers, totalLength: initialLength)
            entries[token] = created
            return created
        }

        if entry.totalLength == nil, let stored = await store.readLength(token: entry.token) {
            entry.totalLength = stored
        }
        await store.ensureIndex(token: entry.token)

        let total = await totalLength(for: entry)
        if let total {
            await store.writeLength(token: entry.token, totalLength: total)
        }

        let startBlock = startOffset > 0 ? Int(startOffset) / store.blockSize : 0
        if !(await store.hasBlock(token: entry.token, index: startBlock)) {
            _ = fillFor(entry: entry, index: startBlock, priority: .foreground)
        }
        if startBlock == 0, let total, total > store.blockSize {
            let last = (total - 1) / store.blockSize
            if !(await store.hasBlock(token: entry.token, index: last)) {
                _ = fillFor(entry: entry, index: last, priority: .foreground)
            }
        }
    }

    private func register(
        route: String,
        upstreamUrl: String,
        headers: [String: String],
        cacheIdentity: String?,
        knownLength: Int64?
    ) -> URL {
        let token = Self.cacheToken(upstreamUrl: upstreamUrl, headers: headers, cacheIdentity: cacheIdentity)
        if let url = URL(string: upstreamUrl) {
            lock.withLock {
                if let existing = entries[token] {
                    if let knownLength, knownLength > 0, existing.totalLength == nil {
                        existing.totalLength = Int(knownLength)
                    }
                } else {
                    let initialLength = (knownLength.map { $0 > 0 ? Int($0) : nil }) ?? nil
                    entries[token] = MediaCacheEntry(
                        token: token,
                        upstream: url,
                        headers: headers,
                        totalLength: initialLength
                    )
                }
            }
        }
        return URL(string: "\(origin)\(route)/\(token)")!
    }

    // MARK: - HTTP/1.1 Connection Handler

    private func handleClient(clientFD: Int32, rawHeader: Data) async {
        defer { Darwin.close(clientFD) }

        guard let req = Self.parseHTTPRequest(rawHeader) else {
            await writeTextResponse(fd: clientFD, status: 400, reason: "Bad Request", text: "Bad Request")
            return
        }

        let parts = req.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 2 else {
            await writeTextResponse(fd: clientFD, status: 404, reason: "Not Found", text: "Not Found")
            return
        }
        let route = "/\(parts[0])"
        let token = String(parts[1])
        guard route == Self.mpvRoute || route == Self.mediaRoute,
              let entry = lock.withLock({ entries[token] }) else {
            await writeTextResponse(fd: clientFD, status: 404, reason: "Not Found", text: "Unknown cache entry")
            return
        }

        if req.method == "HEAD" {
            let total = await totalLength(for: entry)
            var head = "HTTP/1.1 200 OK\r\nAccept-Ranges: bytes\r\n"
            if let total {
                head += "Content-Length: \(total)\r\n"
            }
            head += "Connection: close\r\n\r\n"
            _ = await writeAllAsync(fd: clientFD, data: Data(head.utf8))
            return
        }

        await serve(fd: clientFD, req: req, entry: entry)
    }

    private func serve(fd: Int32, req: ParsedHTTPRequest, entry: MediaCacheEntry) async {
        let range = ByteRange.parse(req.headers["range"])
        let total = await totalLength(for: entry)

        guard let total else {
            let head = "HTTP/1.1 200 OK\r\nAccept-Ranges: bytes\r\nContent-Type: application/octet-stream\r\nConnection: close\r\n\r\n"
            guard await writeAllAsync(fd: fd, data: Data(head.utf8)) else { return }
            _ = await pumpPassthrough(fd: fd, entry: entry, start: range?.start ?? 0)
            return
        }

        if total == 0 {
            if range != nil {
                let head = "HTTP/1.1 416 Range Not Satisfiable\r\nAccept-Ranges: bytes\r\nContent-Range: bytes */0\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                _ = await writeAllAsync(fd: fd, data: Data(head.utf8))
            } else {
                let head = "HTTP/1.1 200 OK\r\nAccept-Ranges: bytes\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                _ = await writeAllAsync(fd: fd, data: Data(head.utf8))
            }
            return
        }

        let resolved = range?.resolve(total: total)
        if range != nil && resolved == nil {
            let head = "HTTP/1.1 416 Range Not Satisfiable\r\nAccept-Ranges: bytes\r\nContent-Range: bytes */\(total)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            _ = await writeAllAsync(fd: fd, data: Data(head.utf8))
            return
        }

        let start = resolved?.start ?? 0
        let end = resolved?.end ?? (total - 1)
        let length = end - start + 1

        var head: String
        if range != nil {
            head = "HTTP/1.1 206 Partial Content\r\n"
            head += "Content-Range: \(ByteRange.contentRange(start: start, end: end, total: total))\r\n"
        } else {
            head = "HTTP/1.1 200 OK\r\n"
        }
        head += "Accept-Ranges: bytes\r\n"
        head += "Content-Type: application/octet-stream\r\n"
        head += "Content-Length: \(length)\r\n"
        head += "Connection: close\r\n\r\n"

        guard await writeAllAsync(fd: fd, data: Data(head.utf8)) else { return }
        _ = await pump(fd: fd, entry: entry, start: start, end: end)
    }

    private func pump(fd: Int32, entry: MediaCacheEntry, start: Int, end: Int) async -> Bool {
        await store.ensureIndex(token: entry.token)
        var pos = start
        while pos <= end {
            let index = pos / store.blockSize
            let blockStart = index * store.blockSize

            // Evict idle stale prefetch fills on large seek jumps.
            if let prev = entry.lastServedBlock, abs(index - prev) > prefetchBlocks + 2 {
                evictDistantPrefetchFills(for: entry.token, around: index)
            }
            entry.lastServedBlock = index

            let blockEnd = blockStart + store.blockSize - 1
            let wantTo = min(end, blockEnd)
            let fromInBlock = pos - blockStart
            let wantLen = wantTo - pos + 1

            // Fast path: pread exact range from disk without loading the full 4 MiB block.
            if await store.hasBlock(token: entry.token, index: index),
               let slice = store.readRange(token: entry.token, index: index, offset: fromInBlock, length: wantLen),
               !slice.isEmpty {
                guard await writeAllAsync(fd: fd, data: slice) else { return false }
                pos += slice.count
                if slice.count < wantLen { break }
                continue
            }

            // Serve current foreground block first, then schedule prefetch ahead.
            let fill = fillFor(entry: entry, index: index, priority: .foreground)
            if wantTo >= blockEnd {
                await prefetchAhead(entry: entry, afterIndex: index)
            }
            let ok = await serveFromFill(fd: fd, fill: fill, blockStart: blockStart, from: pos, to: wantTo)
            if !ok { return false }
            pos = wantTo + 1
        }
        return pos > end
    }

    private func serveFromFill(
        fd: Int32,
        fill: BlockFill,
        blockStart: Int,
        from: Int,
        to: Int
    ) async -> Bool {
        fill.beginRead()
        defer { fill.endRead() }

        var cursor = from
        while cursor <= to {
            if let slice = fill.nextSlice(from: cursor - blockStart, maxBytes: to - cursor + 1), !slice.isEmpty {
                guard await writeAllAsync(fd: fd, data: slice) else { return false }
                cursor += slice.count
                continue
            }
            if fill.isDone { return cursor > to }
            let gotData = await fill.waitForData()
            if !gotData && fill.isDone { return cursor > to }
        }
        return true
    }

    private func evictDistantPrefetchFills(for token: String, around targetIndex: Int) {
        let maxDistance = prefetchBlocks + 2
        let (toCancelFills, toCancelTasks) = lock.withLock { () -> ([BlockFill], [Task<Void, Never>]) in
            var fl: [BlockFill] = []
            var tl: [Task<Void, Never>] = []
            for (key, fill) in fills where fill.token == token {
                if abs(fill.index - targetIndex) > maxDistance && fill.activeReaders == 0 {
                    fl.append(fill)
                    if let task = runs[key] {
                        tl.append(task)
                    }
                }
            }
            for fill in fl {
                fills.removeValue(forKey: fill.key)
            }
            return (fl, tl)
        }
        for fill in toCancelFills { fill.cancel() }
        for task in toCancelTasks { task.cancel() }
    }

    private func fillFor(entry: MediaCacheEntry, index: Int, priority: FillPriority) -> BlockFill {
        let key = "\(entry.token)#\(index)"
        let (fill, isNew) = lock.withLock { () -> (BlockFill, Bool) in
            if let existing = fills[key] {
                if priority == .foreground {
                    existing.promoteToForeground()
                }
                return (existing, false)
            }
            let created = BlockFill(
                key: key,
                token: entry.token,
                index: index,
                start: index * store.blockSize,
                length: store.blockSize,
                priority: priority,
                onChunk: { [weak self] count in
                    self?.lock.withLock { self?._fetchedBytes += count }
                }
            )
            fills[key] = created
            return (created, true)
        }
        if isNew {
            let task = Task<Void, Never> { [weak self] in
                guard let self else {
                    fill.finish()
                    return
                }
                await self.runFill(fill: fill, entry: entry, index: index)
                self.lock.withLock { _ = self.runs.removeValue(forKey: key) }
            }
            lock.withLock { runs[key] = task }
        }
        return fill
    }

    private func finishFill(_ fill: BlockFill) {
        _ = lock.withLock { fills.removeValue(forKey: fill.key) }
        fill.finish()
    }

    private func prefetchAhead(entry: MediaCacheEntry, afterIndex index: Int) async {
        guard prefetchBlocks > 0 else { return }
        let total = entry.totalLength
        var started = 0
        var i = index + 1
        while started < prefetchBlocks {
            let blockStart = i * store.blockSize
            if let total, blockStart >= total { return }
            if await store.hasBlock(token: entry.token, index: i) {
                i += 1
                continue
            }
            let key = "\(entry.token)#\(i)"
            let alreadyFilling = lock.withLock { fills[key] != nil }
            if !alreadyFilling {
                _ = fillFor(entry: entry, index: i, priority: .prefetch)
            }
            started += 1
            i += 1
        }
    }

    private func runFill(fill: BlockFill, entry: MediaCacheEntry, index: Int) async {
        let blockEnd = fill.start + fill.length - 1
        let rangeHeader = "bytes=\(fill.start)-\(blockEnd)"
        var slotHeld = false
        var slotWasPrefetch = false
        var slotHost = ""
        defer {
            if slotHeld {
                releaseSlot(wasPrefetch: slotWasPrefetch, host: slotHost)
            }
        }

        for attempt in 0...Self.defaultMaxRetries {
            if fill.isCancelled || Task.isCancelled {
                fill.discard()
                finishFill(fill)
                return
            }

            let targetHost = (entry.resolvedUpstream ?? entry.upstream).host?.lowercased() ?? ""
            if !slotHeld {
                let wasPrefetch = await acquireSlot(priority: fill.priority, host: targetHost)
                slotHeld = true
                slotWasPrefetch = wasPrefetch
                slotHost = targetHost
                if fill.isCancelled || Task.isCancelled {
                    fill.discard()
                    finishFill(fill)
                    return
                }
            }

            let result = await sendUpstream(entry: entry, range: rangeHeader)
            guard let response = result else {
                if attempt < Self.defaultMaxRetries && !fill.isCancelled && !Task.isCancelled {
                    let delay = Self.backoffDelay(attempt: attempt, retryAfter: nil)
                    releaseSlot(wasPrefetch: slotWasPrefetch, host: slotHost)
                    slotHeld = false
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                fill.discard()
                await persistAndFinish(fill: fill, entry: entry, index: index)
                return
            }

            if Self.retryableStatusCodes.contains(response.statusCode) {
                noteHostThrottled(host: targetHost, statusCode: response.statusCode)
                if response.statusCode == 206 {
                    await Self.drainQuietly(response.body)
                } else if let lenStr = response.header("content-length"),
                          let len = Int(lenStr), len <= 16_384 {
                    await Self.drainQuietly(response.body)
                }
                if attempt < Self.defaultMaxRetries && !fill.isCancelled && !Task.isCancelled {
                    let delay = Self.backoffDelay(attempt: attempt, retryAfter: response.header("retry-after"))
                    // Release slot before sleeping so Retry-After never starves other requests.
                    releaseSlot(wasPrefetch: slotWasPrefetch, host: slotHost)
                    slotHeld = false
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                fill.discard()
                await persistAndFinish(fill: fill, entry: entry, index: index)
                return
            }

            guard response.statusCode == 206 else {
                if let lenStr = response.header("content-length"),
                   let len = Int(lenStr), len <= 16_384 {
                    await Self.drainQuietly(response.body)
                }
                fill.discard()
                await persistAndFinish(fill: fill, entry: entry, index: index)
                return
            }

            noteHostHealthy(host: targetHost)
            if entry.totalLength == nil,
               let total = ByteRange.parseContentRangeTotal(response.header("content-range")) {
                entry.totalLength = total
                await store.writeLength(token: entry.token, totalLength: total)
            }

            do {
                for try await chunk in response.body {
                    if fill.isCancelled || Task.isCancelled { break }
                    let remaining = fill.length - fill.received
                    if remaining <= 0 { break }
                    if chunk.count > remaining {
                        fill.addChunk(chunk.prefix(remaining))
                        break
                    } else {
                        fill.addChunk(chunk)
                    }
                    if fill.received >= fill.length { break }
                }
                break
            } catch {
                if attempt < Self.defaultMaxRetries && !fill.isCancelled && !Task.isCancelled && fill.received == 0 {
                    let delay = Self.backoffDelay(attempt: attempt, retryAfter: nil)
                    releaseSlot(wasPrefetch: slotWasPrefetch, host: slotHost)
                    slotHeld = false
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                fill.discard()
                break
            }
        }

        await persistAndFinish(fill: fill, entry: entry, index: index)
    }

    private func persistAndFinish(fill: BlockFill, entry: MediaCacheEntry, index: Int) async {
        let payload = fill.assembledBytes()
        if !payload.isEmpty && !fill.isCancelled {
            let isFull = payload.count >= store.blockSize
            let isTail: Bool
            if let total = entry.totalLength {
                isTail = fill.start + payload.count >= total
            } else {
                isTail = false
            }
            if isFull || isTail {
                await store.write(token: entry.token, index: index, data: payload)
            }
        }
        finishFill(fill)
    }

    // MARK: - Priority Slot Pool (with per-host adaptive throttle)

    private func canAdmitHostLocked(_ host: String, now: Date) -> Bool {
        guard !host.isEmpty, let state = hostStates[host] else { return true }
        let effectiveLimit = now < state.degradedUntil ? state.limit : maxConcurrentFills
        return state.activeCount < effectiveLimit
    }

    private func incrementHostActiveLocked(_ host: String) {
        guard !host.isEmpty else { return }
        if var state = hostStates[host] {
            state.activeCount += 1
            hostStates[host] = state
        } else {
            hostStates[host] = HostThrottleState(limit: maxConcurrentFills, degradedUntil: .distantPast, activeCount: 1)
        }
    }

    private func decrementHostActiveLocked(_ host: String) {
        guard !host.isEmpty, var state = hostStates[host] else { return }
        state.activeCount = max(0, state.activeCount - 1)
        if state.activeCount == 0 && Date() >= state.degradedUntil && state.limit >= maxConcurrentFills {
            hostStates.removeValue(forKey: host)
        } else {
            hostStates[host] = state
        }
    }

    private func acquireSlot(priority: FillPriority, host: String) async -> Bool {
        await withCheckedContinuation { continuation in
            let acquired = lock.withLock { () -> Bool in
                let now = Date()
                let canPrefetch = priority == .foreground || _activePrefetchFills < maxPrefetchSlots
                if _activeFills < maxConcurrentFills && canPrefetch && canAdmitHostLocked(host, now: now) {
                    _activeFills += 1
                    incrementHostActiveLocked(host)
                    if priority == .prefetch {
                        _activePrefetchFills += 1
                    }
                    if _activeFills > _maxObservedActiveFills {
                        _maxObservedActiveFills = _activeFills
                    }
                    return true
                }
                let waiter = SlotWaiter(host: host, continuation: continuation)
                if priority == .foreground {
                    foregroundWaiters.append(waiter)
                } else {
                    prefetchWaiters.append(waiter)
                }
                return false
            }
            if acquired {
                continuation.resume()
            }
        }
        return priority == .prefetch
    }

    private func releaseSlot(wasPrefetch: Bool, host: String) {
        let next: CheckedContinuation<Void, Never>? = lock.withLock {
            let now = Date()
            decrementHostActiveLocked(host)
            if wasPrefetch {
                _activePrefetchFills = max(0, _activePrefetchFills - 1)
            }
            if let idx = foregroundWaiters.firstIndex(where: { canAdmitHostLocked($0.host, now: now) }) {
                let waiter = foregroundWaiters.remove(at: idx)
                incrementHostActiveLocked(waiter.host)
                // Slot transfers directly to foreground waiter; _activeFills stays constant.
                return waiter.continuation
            }
            if _activePrefetchFills < maxPrefetchSlots,
               let idx = prefetchWaiters.firstIndex(where: { canAdmitHostLocked($0.host, now: now) }) {
                let waiter = prefetchWaiters.remove(at: idx)
                incrementHostActiveLocked(waiter.host)
                _activePrefetchFills += 1
                return waiter.continuation
            }
            _activeFills = max(0, _activeFills - 1)
            return nil
        }
        next?.resume()
    }

    // MARK: - Adaptive Per-Host Throttle & Backoff

    private func noteHostThrottled(host: String, statusCode: Int) {
        guard !host.isEmpty, statusCode == 429 || statusCode == 503 else { return }
        lock.withLock {
            let current = hostStates[host]?.limit ?? maxConcurrentFills
            let degraded = max(1, min(2, current - 1))
            hostStates[host] = HostThrottleState(
                limit: degraded,
                degradedUntil: Date().addingTimeInterval(30),
                activeCount: hostStates[host]?.activeCount ?? 0
            )
        }
    }

    private func noteHostHealthy(host: String) {
        guard !host.isEmpty else { return }
        lock.withLock {
            guard var state = hostStates[host] else { return }
            if Date() >= state.degradedUntil {
                state.limit = min(maxConcurrentFills, state.limit + 1)
                if state.limit >= maxConcurrentFills {
                    hostStates.removeValue(forKey: host)
                } else {
                    hostStates[host] = state
                }
            }
        }
    }

    private static func backoffDelay(attempt: Int, retryAfter: String?) -> TimeInterval {
        if let retryAfter = retryAfter?.trimmingCharacters(in: .whitespacesAndNewlines), !retryAfter.isEmpty {
            if let secs = Double(retryAfter), secs.isFinite, secs > 0 {
                return min(30.0, max(0.2, secs))
            }
        }
        let base = 0.5 * pow(2.0, Double(attempt))
        let jitter = Double.random(in: 0...0.2)
        return min(30.0, base + jitter)
    }

    // MARK: - Multi-Hop Redirect + Re-Auth + Single-Flight

    private func sendUpstream(
        entry: MediaCacheEntry,
        range: String,
        maxRedirects: Int = defaultMaxRedirects,
        reauthBudget: Int = defaultReauthBudget
    ) async -> StreamHTTPResponse? {
        var reauthRemaining = reauthBudget
        var redirectsUsed = 0
        var visited: Set<URL> = []
        var usingCachedRedirect = false

        var (currentURL, currentGeneration) = entry.resolvedSnapshot()
        var isColdLeader = false
        if currentURL == nil {
            isColdLeader = await entry.beginOrAwaitColdResolve()
            (currentURL, currentGeneration) = entry.resolvedSnapshot()
        }
        defer {
            if isColdLeader {
                entry.finishColdResolve()
            }
        }
        if currentURL != nil {
            usingCachedRedirect = true
        } else {
            currentURL = entry.upstream
        }

        while true {
            guard let target = currentURL else { return nil }
            let sameOrigin = Self.isSameOrigin(target, entry.upstream)
            var headers: [String: String] = ["Range": range]
            for (k, v) in entry.headers {
                let lower = k.lowercased()
                if !sameOrigin && Self.isSensitiveHeader(lower) {
                    continue
                }
                if headers[k] == nil {
                    headers[k] = v
                }
            }

            let response: StreamHTTPResponse
            do {
                if let urlTransport = transport as? URLSessionStreamHTTPTransport {
                    response = try await urlTransport.stream(
                        HTTPRequest(method: "GET", url: target, headers: headers),
                        bypassProxy: !sameOrigin
                    )
                } else {
                    response = try await transport.stream(
                        HTTPRequest(method: "GET", url: target, headers: headers)
                    )
                }
            } catch {
                return nil
            }

            let code = response.statusCode
            let isRedirect = code == 301 || code == 302 || code == 303 || code == 307 || code == 308
            if isRedirect {
                await Self.drainQuietly(response.body)
                guard redirectsUsed < maxRedirects,
                      let location = response.header("location"),
                      !location.isEmpty,
                      let nextURL = URL(string: location, relativeTo: target)?.absoluteURL else {
                    return nil
                }
                if visited.contains(nextURL) {
                    return nil
                }
                visited.insert(target)
                redirectsUsed += 1
                entry.rememberRedirect(location, base: target)
                currentURL = nextURL
                currentGeneration = entry.generation
                usingCachedRedirect = true
                continue
            }

            let isExpiredStatus = code == 401 || code == 403 || code == 410
                || (code == 404 && usingCachedRedirect && target != entry.upstream)
            if isExpiredStatus && reauthRemaining > 0 && usingCachedRedirect {
                await Self.drainQuietly(response.body)
                reauthRemaining -= 1
                redirectsUsed = 0
                visited.removeAll()
                let didInvalidate = entry.invalidateResolved(ifGeneration: currentGeneration)
                let refreshed: URL?
                if didInvalidate {
                    // Single-flight re-resolution starting from original upstream with full redirect budget.
                    refreshed = await entry.resolveSingleFlight(expectedGeneration: currentGeneration) { [weak self] in
                        guard let self else { return nil }
                        return await self.resolveRedirectChain(entry: entry, maxRedirects: maxRedirects)
                    }
                } else {
                    // Another concurrent fill invalidated this generation; await its single-flight resolution
                    // (or return immediately if it already published a newer URL).
                    refreshed = await entry.resolveSingleFlight(expectedGeneration: currentGeneration) {
                        entry.resolvedUpstream
                    }
                }
                if let refreshed {
                    currentURL = refreshed
                    currentGeneration = entry.generation
                    usingCachedRedirect = true
                } else {
                    let snap = entry.resolvedSnapshot()
                    currentURL = snap.url ?? entry.upstream
                    currentGeneration = snap.generation
                    usingCachedRedirect = (snap.url != nil)
                }
                continue
            }

            return response
        }
    }

    private func resolveRedirectChain(entry: MediaCacheEntry, maxRedirects: Int) async -> URL? {
        var current = entry.upstream
        var visited: Set<URL> = [current]
        for _ in 0..<maxRedirects {
            let sameOrigin = Self.isSameOrigin(current, entry.upstream)
            var headers: [String: String] = ["Range": "bytes=0-0"]
            for (k, v) in entry.headers {
                if !sameOrigin && Self.isSensitiveHeader(k.lowercased()) {
                    continue
                }
                if headers[k] == nil {
                    headers[k] = v
                }
            }
            let maybeResponse: StreamHTTPResponse?
            if let urlTransport = transport as? URLSessionStreamHTTPTransport {
                maybeResponse = try? await urlTransport.stream(
                    HTTPRequest(method: "GET", url: current, headers: headers),
                    bypassProxy: !sameOrigin
                )
            } else {
                maybeResponse = try? await transport.stream(
                    HTTPRequest(method: "GET", url: current, headers: headers)
                )
            }
            guard let response = maybeResponse else {
                return nil
            }
            let code = response.statusCode
            await Self.drainQuietly(response.body)
            let isRedirect = code == 301 || code == 302 || code == 303 || code == 307 || code == 308
            if isRedirect,
               let location = response.header("location"),
               !location.isEmpty,
               let next = URL(string: location, relativeTo: current)?.absoluteURL,
               !visited.contains(next) {
                visited.insert(next)
                entry.rememberRedirect(location, base: current)
                current = next
                continue
            }
            return current == entry.upstream ? nil : current
        }
        return nil
    }

    private static func isSensitiveHeader(_ lowercasedName: String) -> Bool {
        if sensitiveHeaders.contains(lowercasedName) { return true }
        if lowercasedName.hasPrefix("x-emby-") { return true }
        if lowercasedName.hasPrefix("x-mediabrowser-") { return true }
        return false
    }

    private static func drainQuietly(_ body: AsyncThrowingStream<Data, Error>) async {
        var drained = 0
        let maxDrainBytes = 256 * 1024
        do {
            for try await chunk in body {
                drained += chunk.count
                if drained > maxDrainBytes { break }
            }
        } catch {
            // Ignore drain errors.
        }
    }

    private func pumpPassthrough(fd: Int32, entry: MediaCacheEntry, start: Int) async -> Bool {
        guard let response = await sendUpstream(entry: entry, range: "bytes=\(start)-"),
              (200...299).contains(response.statusCode) else {
            return false
        }
        do {
            for try await chunk in response.body {
                if !(await writeAllAsync(fd: fd, data: chunk)) { return false }
                lock.withLock { _fetchedBytes += chunk.count }
            }
            return true
        } catch {
            return false
        }
    }

    private func totalLength(for entry: MediaCacheEntry) async -> Int? {
        if let known = entry.totalLength { return known }
        if let pending = entry.activeLengthProbe() {
            return await pending.value
        }
        let task = Task<Int?, Never> { [weak self] in
            guard let self else { return nil }
            let result = await self.probeLength(for: entry)
            entry.setLengthProbe(nil)
            return result
        }
        entry.setLengthProbe(task)
        return await task.value
    }

    private func probeLength(for entry: MediaCacheEntry) async -> Int? {
        guard let response = await sendUpstream(entry: entry, range: "bytes=0-0") else {
            return nil
        }
        if let total = ByteRange.parseContentRangeTotal(response.header("content-range")) {
            entry.totalLength = total
        } else if response.statusCode == 200,
                  let lenStr = response.header("content-length"),
                  let len = Int(lenStr) {
            entry.totalLength = len
        }
        // Only drain 206 (1-byte body) or small responses (<= 16 KiB) to preserve keep-alive.
        // Skip draining large/unknown-length 200 OK full-file bodies so the stream cancels instead
        // of downloading up to 256 KiB needlessly.
        if response.statusCode == 206 {
            await Self.drainQuietly(response.body)
        } else if let lenStr = response.header("content-length"),
                  let len = Int(lenStr), len <= 16_384 {
            await Self.drainQuietly(response.body)
        }
        return entry.totalLength
    }

    private static func isSameOrigin(_ a: URL, _ b: URL) -> Bool {
        func portOf(_ url: URL) -> Int {
            if let p = url.port { return p }
            return url.scheme?.lowercased() == "https" ? 443 : 80
        }
        return a.scheme?.lowercased() == b.scheme?.lowercased()
            && a.host?.lowercased() == b.host?.lowercased()
            && portOf(a) == portOf(b)
    }

    // MARK: - POSIX Socket Helpers (executed on dedicated non-cooperative ioQueue)

    private struct ParsedHTTPRequest {
        let method: String
        let path: String
        let headers: [String: String]
    }

    private static func readHTTPHeader(fd: Int32) -> Data? {
        var buffer = Data()
        var temp = [UInt8](repeating: 0, count: 4096)
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A])
        let maxHeaderBytes = 64 * 1024

        var tv = timeval(tv_sec: 10, tv_usec: 0)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        while buffer.count < maxHeaderBytes {
            let n = Darwin.recv(fd, &temp, temp.count, 0)
            if n <= 0 {
                return buffer.isEmpty ? nil : buffer
            }
            buffer.append(contentsOf: temp[0..<n])
            if let range = buffer.range(of: separator) {
                return buffer.subdata(in: 0..<range.upperBound)
            }
        }
        return nil
    }

    private static func parseHTTPRequest(_ data: Data) -> ParsedHTTPRequest? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let path = rawTarget.firstIndex(of: "?").map { String(rawTarget[..<$0]) } ?? rawTarget

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }
        return ParsedHTTPRequest(method: method, path: path, headers: headers)
    }

    private func writeTextResponse(fd: Int32, status: Int, reason: String, text: String) async {
        let body = Data(text.utf8)
        let head = "HTTP/1.1 \(status) \(reason)\r\n"
            + "Content-Type: text/plain; charset=utf-8\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Connection: close\r\n\r\n"
        _ = await writeAllAsync(fd: fd, data: Data(head.utf8))
        _ = await writeAllAsync(fd: fd, data: body)
    }

    private func writeAllAsync(fd: Int32, data: Data) async -> Bool {
        guard !data.isEmpty else { return true }
        return await withCheckedContinuation { continuation in
            ioQueue.async {
                let ok = Self.writeAll(fd: fd, data: data)
                continuation.resume(returning: ok)
            }
        }
    }

    private static func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return true
            }
            var sent = 0
            while sent < rawBuffer.count {
                let n = Darwin.send(fd, base + sent, rawBuffer.count - sent, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                sent += n
            }
            return true
        }
    }
}

public struct MediaCacheServerError: Error, Sendable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
