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
/// with persistent keep-alive connections and zero per-byte async iteration.
public final class URLSessionStreamHTTPTransport: StreamHTTPTransport, @unchecked Sendable {
    private let session: URLSession
    private let delegate: StreamSessionDelegate

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 16
        config.timeoutIntervalForRequest = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegate = StreamSessionDelegate()
        self.delegate = delegate
        self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    public func stream(_ request: HTTPRequest) async throws -> StreamHTTPResponse {
        var urlRequest = request.toURLRequest()
        urlRequest.timeoutInterval = request.timeout ?? 30
        let task = session.dataTask(with: urlRequest)
        let state = StreamTaskState(task: task)
        let taskID = task.taskIdentifier

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.setHeaderContinuation(continuation)
                delegate.register(state: state, for: taskID)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    deinit {
        session.invalidateAndCancel()
    }
}

private final class StreamTaskState: @unchecked Sendable {
    private let lock = NSLock()
    let task: URLSessionDataTask
    private var headerContinuation: CheckedContinuation<StreamHTTPResponse, Error>?
    private var bodyContinuation: AsyncThrowingStream<Data, Error>.Continuation?
    private var headersDelivered = false
    private var finished = false
    private var suppressedRedirect = false

    init(task: URLSessionDataTask) {
        self.task = task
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

        let taskRef = self.task
        var capturedBody: AsyncThrowingStream<Data, Error>.Continuation?
        let bodyStream = AsyncThrowingStream<Data, Error> { continuation in
            capturedBody = continuation
            continuation.onTermination = { @Sendable _ in
                taskRef.cancel()
            }
        }

        let headerCont = lock.withLock { () -> CheckedContinuation<StreamHTTPResponse, Error>? in
            guard !headersDelivered else { return nil }
            headersDelivered = true
            bodyContinuation = capturedBody
            let cont = headerContinuation
            headerContinuation = nil
            return cont
        }

        if let headerCont {
            headerCont.resume(returning: StreamHTTPResponse(statusCode: status, headers: headers, body: bodyStream))
        } else {
            capturedBody?.finish()
        }
    }

    func handleData(_ data: Data) {
        guard !data.isEmpty else { return }
        let cont = lock.withLock { finished ? nil : bodyContinuation }
        cont?.yield(data)
    }

    func handleCompletion(error: Error?) {
        let (headerCont, bodyCont, ignoreError) = lock.withLock {
            () -> (CheckedContinuation<StreamHTTPResponse, Error>?, AsyncThrowingStream<Data, Error>.Continuation?, Bool) in
            guard !finished else { return (nil, nil, true) }
            finished = true
            let hc = headerContinuation
            let bc = bodyContinuation
            headerContinuation = nil
            bodyContinuation = nil
            let isRedirectCancel: Bool
            if suppressedRedirect, let urlErr = error as? URLError, urlErr.code == .cancelled {
                isRedirectCancel = true
            } else {
                isRedirectCancel = false
            }
            return (hc, bc, isRedirectCancel)
        }

        if let headerCont {
            if let error, !ignoreError {
                headerCont.resume(throwing: error)
            } else {
                let empty = AsyncThrowingStream<Data, Error> { $0.finish() }
                headerCont.resume(returning: StreamHTTPResponse(statusCode: 0, headers: [:], body: empty))
            }
        }
        if let bodyCont {
            if let error, !ignoreError {
                bodyCont.finish(throwing: error)
            } else {
                bodyCont.finish()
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
        // Suppress automatic redirect following so MediaCacheServer caches 307/302 targets itself.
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

/// One registered upstream entry (token -> upstream URL, headers, probed length, cached 307 redirect).
public final class MediaCacheEntry: @unchecked Sendable {
    public let token: String
    public let upstream: URL
    public let headers: [String: String]

    private let lock = NSLock()
    private var _totalLength: Int?
    private var _lengthProbe: Task<Int?, Never>?
    private var _resolved: URL?
    private var _resolvedExpiry: Date?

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

    public func invalidateResolved() {
        lock.withLock {
            _resolved = nil
            _resolvedExpiry = nil
        }
    }

    public func rememberRedirect(_ location: String, base: URL? = nil) {
        guard let target = URL(string: location, relativeTo: base ?? upstream)?.absoluteURL else {
            return
        }
        var ttl: TimeInterval = 600
        if let components = URLComponents(url: target, resolvingAgainstBaseURL: true),
           let raw = components.queryItems?.first(where: { $0.name == "X-Amz-Expires" })?.value,
           let seconds = Int(raw), seconds > 120 {
            ttl = TimeInterval(seconds - 60)
        }
        lock.withLock {
            _resolved = target
            _resolvedExpiry = Date().addingTimeInterval(ttl)
        }
    }

    public func setResolvedForTesting(_ url: URL, ttl: TimeInterval = 600) {
        lock.withLock {
            _resolved = url
            _resolvedExpiry = Date().addingTimeInterval(ttl)
        }
    }
}

/// Thread-safe streaming block fill shared between one upstream connection and waiting clients.
final class BlockFill: @unchecked Sendable {
    let key: String
    let start: Int
    let length: Int

    private let lock = NSLock()
    private let onChunk: (@Sendable (Int) -> Void)?

    private var chunks: [Data] = []
    private var offsets: [Int] = []
    private var _received = 0
    private var _done = false
    private var _cancelled = false
    private var _discarded = false
    private var waiters: [CheckedContinuation<Bool, Never>] = []
    private var completionWaiters: [CheckedContinuation<Void, Never>] = []

    init(key: String, start: Int, length: Int, onChunk: (@Sendable (Int) -> Void)? = nil) {
        self.key = key
        self.start = start
        self.length = length
        self.onChunk = onChunk
    }

    var received: Int { lock.withLock { _received } }
    var isDone: Bool { lock.withLock { _done } }
    var isCancelled: Bool { lock.withLock { _cancelled } }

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

    func assembledBytes() -> Data {
        lock.withLock {
            guard !_discarded, _received > 0 else { return Data() }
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

/// Local loopback HTTP/1.1 block-caching proxy server (`127.0.0.1:0`).
///
/// Routes:
/// - `/lexinema_mpv_cache/<token>` — streaming block cache for libmpv / FFmpeg
/// - `/lexinema_media_cache/<token>` — whole-file / range cache for subtitles & indexing
public final class MediaCacheServer: @unchecked Sendable {
    public static let mpvRoute = "/lexinema_mpv_cache"
    public static let mediaRoute = "/lexinema_media_cache"
    public static let subsystem = "lexinema.playback"

    public let store: BlockStore
    public let transport: any StreamHTTPTransport
    public let prefetchBlocks: Int
    public let maxConcurrentFills: Int

    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var acceptQueue: DispatchQueue?
    private var acceptSource: DispatchSourceRead?
    private var boundPort = 0

    private var entries: [String: MediaCacheEntry] = [:]
    private var fills: [String: BlockFill] = [:]
    private var runs: [String: Task<Void, Never>] = [:]
    private var _activeFills = 0
    private var _maxObservedActiveFills = 0
    private var slotWaiters: [CheckedContinuation<Void, Never>] = []
    private var _fetchedBytes = 0

    private static let sensitiveHeaders: Set<String> = [
        "authorization",
        "x-emby-token",
        "x-mediabrowser-token",
        "x-plex-token",
        "cookie",
    ]

    public init(
        store: BlockStore,
        transport: (any StreamHTTPTransport)? = nil,
        prefetchBlocks: Int = 6,
        maxConcurrentFills: Int = 12
    ) {
        self.store = store
        self.transport = transport ?? URLSessionStreamHTTPTransport()
        self.prefetchBlocks = max(0, prefetchBlocks)
        self.maxConcurrentFills = max(1, maxConcurrentFills)
    }

    public var isRunning: Bool { lock.withLock { listenFD >= 0 } }
    public var port: Int { lock.withLock { boundPort } }
    public var origin: String { "http://127.0.0.1:\(port)" }
    public var entryCount: Int { lock.withLock { entries.count } }
    public var fetchedBytes: Int { lock.withLock { _fetchedBytes } }
    public var activeFillCount: Int { lock.withLock { _activeFills } }
    public var maxObservedActiveFills: Int { lock.withLock { _maxObservedActiveFills } }

    /// Computes a stable SHA-256 hex token from the upstream URL and sorted lowercased headers.
    public static func cacheToken(upstreamUrl: String, headers: [String: String] = [:]) -> String {
        var canonical = upstreamUrl
        for key in headers.keys.sorted(by: { $0.lowercased() < $1.lowercased() }) {
            canonical += "\n\(key.lowercased()):\(headers[key] ?? "")"
        }
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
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
                guard let server = self else {
                    Darwin.close(clientFD)
                    continue
                }
                Task.detached {
                    await server.handleClient(clientFD: clientFD)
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

    /// Cancels active fills, waits for pending disk persistence to complete, and closes the listener.
    public func stop() async {
        let (source, fd, activeFillList, pendingRuns, waitingSlots) = lock.withLock {
            () -> (DispatchSourceRead?, Int32, [BlockFill], [Task<Void, Never>], [CheckedContinuation<Void, Never>]) in
            let s = acceptSource
            let f = listenFD
            acceptSource = nil
            acceptQueue = nil
            listenFD = -1
            boundPort = 0
            let fl = Array(fills.values)
            fills.removeAll()
            let rl = Array(runs.values)
            let ws = slotWaiters
            slotWaiters.removeAll()
            return (s, f, fl, rl, ws)
        }

        for fill in activeFillList { fill.cancel() }
        for waiter in waitingSlots { waiter.resume() }
        for run in pendingRuns { await run.value }

        if let source {
            source.cancel()
        } else if fd >= 0 {
            Darwin.close(fd)
        }
    }

    /// Registers an upstream URL for `/lexinema_mpv_cache/<token>`.
    public func registerMpv(upstreamUrl: String, headers: [String: String] = [:]) -> URL {
        register(route: Self.mpvRoute, upstreamUrl: upstreamUrl, headers: headers)
    }

    /// Registers an upstream URL for `/lexinema_media_cache/<token>`.
    public func registerMedia(upstreamUrl: String, headers: [String: String] = [:]) -> URL {
        register(route: Self.mediaRoute, upstreamUrl: upstreamUrl, headers: headers)
    }

    /// Looks up a registered entry by token (primarily for diagnostics and tests).
    public func entry(for token: String) -> MediaCacheEntry? {
        lock.withLock { entries[token] }
    }

    /// Pre-warms length probing (`length.meta`), block 0, tail block (MKV Cues/SeekHead),
    /// and the sequential prefetch window. Returns once the total length probe completes.
    public func warm(upstreamUrl: String, headers: [String: String] = [:]) async {
        guard let url = URL(string: upstreamUrl) else { return }
        let token = Self.cacheToken(upstreamUrl: upstreamUrl, headers: headers)
        let entry = lock.withLock { () -> MediaCacheEntry in
            if let existing = entries[token] { return existing }
            let created = MediaCacheEntry(token: token, upstream: url, headers: headers)
            entries[token] = created
            return created
        }

        if let stored = await store.readLength(token: entry.token) {
            entry.totalLength = stored
        }
        await store.ensureIndex(token: entry.token)

        let total = await totalLength(for: entry)
        if let total {
            await store.writeLength(token: entry.token, totalLength: total)
        }

        if !(await store.hasBlock(token: entry.token, index: 0)) {
            _ = fillFor(entry: entry, index: 0)
        }
        if let total, total > store.blockSize {
            let last = (total - 1) / store.blockSize
            if !(await store.hasBlock(token: entry.token, index: last)) {
                _ = fillFor(entry: entry, index: last)
            }
        }
        await prefetchAhead(entry: entry, afterIndex: 0)
    }

    private func register(route: String, upstreamUrl: String, headers: [String: String]) -> URL {
        let token = Self.cacheToken(upstreamUrl: upstreamUrl, headers: headers)
        if let url = URL(string: upstreamUrl) {
            lock.withLock {
                if entries[token] == nil {
                    entries[token] = MediaCacheEntry(token: token, upstream: url, headers: headers)
                }
            }
        }
        return URL(string: "\(origin)\(route)/\(token)")!
    }

    // MARK: - HTTP/1.1 Connection Handler

    private func handleClient(clientFD: Int32) async {
        defer { Darwin.close(clientFD) }

        guard let rawHeader = Self.readHTTPHeader(fd: clientFD) else { return }
        guard let req = Self.parseHTTPRequest(rawHeader) else {
            Self.writeTextResponse(fd: clientFD, status: 400, reason: "Bad Request", text: "Bad Request")
            return
        }

        let parts = req.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 2 else {
            Self.writeTextResponse(fd: clientFD, status: 404, reason: "Not Found", text: "Not Found")
            return
        }
        let route = "/\(parts[0])"
        let token = String(parts[1])
        guard route == Self.mpvRoute || route == Self.mediaRoute,
              let entry = lock.withLock({ entries[token] }) else {
            Self.writeTextResponse(fd: clientFD, status: 404, reason: "Not Found", text: "Unknown cache entry")
            return
        }

        if req.method == "HEAD" {
            let total = await totalLength(for: entry)
            var head = "HTTP/1.1 200 OK\r\nAccept-Ranges: bytes\r\n"
            if let total {
                head += "Content-Length: \(total)\r\n"
            }
            head += "Connection: close\r\n\r\n"
            _ = Self.writeAll(fd: clientFD, data: Data(head.utf8))
            return
        }

        await serve(fd: clientFD, req: req, entry: entry)
    }

    private func serve(fd: Int32, req: ParsedHTTPRequest, entry: MediaCacheEntry) async {
        var headersSent = false
        let range = ByteRange.parse(req.headers["range"])
        let total = await totalLength(for: entry)

        guard let total else {
            let head = "HTTP/1.1 200 OK\r\nAccept-Ranges: bytes\r\nContent-Type: application/octet-stream\r\nConnection: close\r\n\r\n"
            guard Self.writeAll(fd: fd, data: Data(head.utf8)) else { return }
            headersSent = true
            _ = await pumpPassthrough(fd: fd, entry: entry, start: range?.start ?? 0)
            return
        }

        if total == 0 {
            if range != nil {
                let head = "HTTP/1.1 416 Range Not Satisfiable\r\nAccept-Ranges: bytes\r\nContent-Range: bytes */0\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                _ = Self.writeAll(fd: fd, data: Data(head.utf8))
            } else {
                let head = "HTTP/1.1 200 OK\r\nAccept-Ranges: bytes\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                _ = Self.writeAll(fd: fd, data: Data(head.utf8))
            }
            return
        }

        let resolved = range?.resolve(total: total)
        if range != nil && resolved == nil {
            let head = "HTTP/1.1 416 Range Not Satisfiable\r\nAccept-Ranges: bytes\r\nContent-Range: bytes */\(total)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            _ = Self.writeAll(fd: fd, data: Data(head.utf8))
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

        guard Self.writeAll(fd: fd, data: Data(head.utf8)) else { return }
        headersSent = true

        let ok = await pump(fd: fd, entry: entry, start: start, end: end)
        if !ok && !headersSent {
            Self.writeTextResponse(fd: fd, status: 500, reason: "Internal Server Error", text: "Internal Server Error")
        }
    }

    private func pump(fd: Int32, entry: MediaCacheEntry, start: Int, end: Int) async -> Bool {
        await store.ensureIndex(token: entry.token)
        var pos = start
        while pos <= end {
            let index = pos / store.blockSize
            let blockStart = index * store.blockSize
            if let cached = await store.read(token: entry.token, index: index), !cached.isEmpty {
                let from = pos - blockStart
                if from >= cached.count { break }
                var to = cached.count
                if end - pos + 1 < to - from {
                    to = from + (end - pos + 1)
                }
                let slice = cached[from..<to]
                guard Self.writeAll(fd: fd, data: slice) else { return false }
                pos = blockStart + to
                continue
            }

            let blockEnd = blockStart + store.blockSize - 1
            let wantTo = min(end, blockEnd)
            if wantTo >= blockEnd {
                await prefetchAhead(entry: entry, afterIndex: index)
            }
            let ok = await serveFromFill(fd: fd, entry: entry, index: index, from: pos, to: wantTo)
            if !ok { return false }
            pos = wantTo + 1
        }
        return pos > end
    }

    private func serveFromFill(
        fd: Int32,
        entry: MediaCacheEntry,
        index: Int,
        from: Int,
        to: Int
    ) async -> Bool {
        let blockStart = index * store.blockSize
        let fill = fillFor(entry: entry, index: index)
        var cursor = from
        while cursor <= to {
            if let slice = fill.nextSlice(from: cursor - blockStart, maxBytes: to - cursor + 1), !slice.isEmpty {
                guard Self.writeAll(fd: fd, data: slice) else { return false }
                cursor += slice.count
                continue
            }
            if fill.isDone { return cursor > to }
            let gotData = await fill.waitForData()
            if !gotData && fill.isDone { return cursor > to }
        }
        if isLastBlock(entry: entry, index: index) {
            await fill.waitForCompletion()
        }
        return true
    }

    private func isLastBlock(entry: MediaCacheEntry, index: Int) -> Bool {
        guard let total = entry.totalLength, total > 0 else { return false }
        return index == (total - 1) / store.blockSize
    }

    private func fillFor(entry: MediaCacheEntry, index: Int) -> BlockFill {
        let key = "\(entry.token)#\(index)"
        let (fill, isNew) = lock.withLock { () -> (BlockFill, Bool) in
            if let existing = fills[key] { return (existing, false) }
            let created = BlockFill(
                key: key,
                start: index * store.blockSize,
                length: store.blockSize,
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
        let removed = lock.withLock { fills.removeValue(forKey: fill.key) != nil }
        if removed {
            fill.finish()
        } else {
            fill.finish()
        }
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
                _ = fillFor(entry: entry, index: i)
            }
            started += 1
            i += 1
        }
    }

    private func runFill(fill: BlockFill, entry: MediaCacheEntry, index: Int) async {
        await acquireSlot()
        defer { releaseSlot() }

        let blockEnd = fill.start + fill.length - 1
        do {
            if fill.isCancelled {
                finishFill(fill)
                return
            }
            guard let response = await sendUpstream(entry: entry, range: "bytes=\(fill.start)-\(blockEnd)") else {
                fill.discard()
                await persistAndFinish(fill: fill, entry: entry, index: index)
                return
            }
            guard response.statusCode == 206 else {
                fill.discard()
                await persistAndFinish(fill: fill, entry: entry, index: index)
                return
            }
            for try await chunk in response.body {
                if fill.isCancelled { break }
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
        } catch {
            fill.discard()
        }

        await persistAndFinish(fill: fill, entry: entry, index: index)
    }

    private func persistAndFinish(fill: BlockFill, entry: MediaCacheEntry, index: Int) async {
        let payload = fill.assembledBytes()
        if !payload.isEmpty {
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

    private func acquireSlot() async {
        await withCheckedContinuation { continuation in
            let acquired = lock.withLock { () -> Bool in
                if _activeFills < maxConcurrentFills {
                    _activeFills += 1
                    if _activeFills > _maxObservedActiveFills {
                        _maxObservedActiveFills = _activeFills
                    }
                    return true
                }
                slotWaiters.append(continuation)
                return false
            }
            if acquired {
                continuation.resume()
            }
        }
    }

    private func releaseSlot() {
        let next: CheckedContinuation<Void, Never>? = lock.withLock {
            if let waiter = slotWaiters.first {
                slotWaiters.removeFirst()
                // Slot transfers directly to the waiter; _activeFills stays constant.
                return waiter
            }
            _activeFills = max(0, _activeFills - 1)
            return nil
        }
        next?.resume()
    }

    private func sendUpstream(
        entry: MediaCacheEntry,
        range: String,
        allowResolve: Bool = true
    ) async -> StreamHTTPResponse? {
        let target = entry.resolvedUpstream ?? entry.upstream
        let sameOrigin = Self.isSameOrigin(target, entry.upstream)
        var headers: [String: String] = ["Range": range]
        for (k, v) in entry.headers {
            if !sameOrigin && Self.sensitiveHeaders.contains(k.lowercased()) {
                continue
            }
            if headers[k] == nil {
                headers[k] = v
            }
        }

        do {
            let response = try await transport.stream(HTTPRequest(method: "GET", url: target, headers: headers))
            let code = response.statusCode
            let isRedirect = code == 307 || code == 308 || code == 301 || code == 302
            if isRedirect && allowResolve {
                guard let location = response.header("location"), !location.isEmpty else {
                    return nil
                }
                entry.rememberRedirect(location, base: target)
                return await sendUpstream(entry: entry, range: range, allowResolve: false)
            }
            if (code == 401 || code == 403) && allowResolve && entry.resolvedUpstream != nil {
                entry.invalidateResolved()
                return await sendUpstream(entry: entry, range: range, allowResolve: false)
            }
            return response
        } catch {
            return nil
        }
    }

    private func pumpPassthrough(fd: Int32, entry: MediaCacheEntry, start: Int) async -> Bool {
        guard let response = await sendUpstream(entry: entry, range: "bytes=\(start)-"),
              response.statusCode < 400 else {
            return false
        }
        do {
            for try await chunk in response.body {
                if !Self.writeAll(fd: fd, data: chunk) { return false }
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

    // MARK: - POSIX Socket Helpers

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

    private static func writeTextResponse(fd: Int32, status: Int, reason: String, text: String) {
        let body = Data(text.utf8)
        let head = "HTTP/1.1 \(status) \(reason)\r\n"
            + "Content-Type: text/plain; charset=utf-8\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Connection: close\r\n\r\n"
        _ = writeAll(fd: fd, data: Data(head.utf8))
        _ = writeAll(fd: fd, data: body)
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
