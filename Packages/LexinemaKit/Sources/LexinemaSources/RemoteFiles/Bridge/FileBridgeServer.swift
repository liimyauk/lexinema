import Foundation
import Darwin
import LexinemaCore

/// Local loopback HTTP/1.1 file bridge server (port of `file_bridge_server.dart`).
///
/// Binds to `127.0.0.1:0` using POSIX TCP sockets for instant deterministic startup,
/// concurrent client handling, streaming `Content-Length` / `Range` / `HEAD` support,
/// and clean teardown on `stop()`.
public actor FileBridgeServer {
    public static let subsystem = "lexinema.source.bridge"
    public static let unavailableMessage = FileBridge.unavailableMessage
    public static let routePrefix = "/bridge/"

    public let bridge: FileBridge
    private let log: AppLog?

    private var listenFD: Int32 = -1
    private var acceptQueue: DispatchQueue?
    private var acceptSource: DispatchSourceRead?
    private var boundPort: Int = 0

    /// Dedicated non-cooperative concurrent queue for all blocking POSIX socket I/O.
    private static let clientIOQueue = DispatchQueue(
        label: "lexinema.filebridge.client-io",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private static let socketTimeoutSeconds = 15

    public init(log: AppLog? = nil, bridge: FileBridge = FileBridge()) {
        self.log = log
        self.bridge = bridge
    }

    public var isRunning: Bool { listenFD >= 0 }
    public var port: Int { boundPort }
    public var baseUrl: String { "http://127.0.0.1:\(boundPort)" }

    /// Starts listening on `127.0.0.1:0` and logs `File bridge started`.
    public func start() throws {
        guard listenFD < 0 else { return }

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw FileBridgeError("socket() failed: errno=\(errno)")
        }

        var reuse: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw FileBridgeError("bind(127.0.0.1:0) failed: errno=\(err)")
        }

        guard Darwin.listen(fd, 64) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw FileBridgeError("listen() failed: errno=\(err)")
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
            throw FileBridgeError("getsockname() failed: errno=\(err)")
        }

        self.boundPort = Int(UInt16(bigEndian: assigned.sin_port))
        self.listenFD = fd

        // Non-blocking accept loop driven by DispatchSourceRead.
        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let queue = DispatchQueue(label: "lexinema.filebridge.accept.\(boundPort)")
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        let bridgeRef = self.bridge
        let logRef = self.log
        source.setEventHandler {
            while true {
                var clientAddr = sockaddr_in()
                var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        Darwin.accept(fd, sockPtr, &clientLen)
                    }
                }
                if clientFD < 0 {
                    break
                }
                // Clear O_NONBLOCK if inherited from listening socket (BSD/macOS behavior).
                let clientFlags = Darwin.fcntl(clientFD, F_GETFL, 0)
                if clientFlags >= 0 && (clientFlags & O_NONBLOCK) != 0 {
                    _ = Darwin.fcntl(clientFD, F_SETFL, clientFlags & ~O_NONBLOCK)
                }
                var noPipe: Int32 = 1
                _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noPipe, socklen_t(MemoryLayout<Int32>.size))
                Self.clientIOQueue.async {
                    Self.handleClientBlocking(clientFD: clientFD, bridge: bridgeRef, log: logRef)
                }
            }
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        self.acceptQueue = queue
        self.acceptSource = source
        source.resume()

        log?.info(Self.subsystem, "File bridge started")
    }

    /// Stops accepting connections and closes all registered readers.
    public func stop() async {
        if let source = acceptSource {
            acceptSource = nil
            listenFD = -1
            boundPort = 0
            acceptQueue = nil
            source.cancel()
        } else if listenFD >= 0 {
            Darwin.close(listenFD)
            listenFD = -1
            boundPort = 0
        }
        await bridge.closeAll()
    }

    /// Registers a `RemoteFileReader` and returns the full local loopback URL.
    public func register(
        _ reader: any RemoteFileReader,
        name: String? = nil,
        contentType: String? = nil
    ) async -> String {
        let route = await bridge.register(reader, name: name, contentType: contentType)
        return "\(baseUrl)\(route)"
    }

    /// Unregisters a URL or token and closes its reader.
    public func unregister(_ urlOrToken: String) async {
        if let url = URL(string: urlOrToken), url.path.hasPrefix(Self.routePrefix) {
            await bridge.unregister(String(url.path.dropFirst(Self.routePrefix.count)))
        } else {
            await bridge.unregister(urlOrToken)
        }
    }

    // MARK: - HTTP/1.1 connection handling (dedicated non-cooperative queue)

    private static func handleClientBlocking(clientFD: Int32, bridge: FileBridge, log: AppLog?) {
        defer { Darwin.close(clientFD) }

        // Bound both receive (idle keep-alive) and send (stalled client) waits on this worker thread.
        var tv = timeval(tv_sec: socketTimeoutSeconds, tv_usec: 0)
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var readBuffer = Data()

        while true {
            guard let rawRequest = readHTTPRequestHeader(fd: clientFD, buffer: &readBuffer) else { return }
            guard let parsed = parseHTTPRequest(rawRequest) else {
                _ = writeTextResponse(fd: clientFD, status: 400, reason: "Bad Request", text: "Bad Request", keepAlive: false)
                return
            }

            let clientWantsKeepAlive = shouldKeepAlive(
                httpVersion: parsed.httpVersion,
                connectionHeader: parsed.headers["connection"]
            )

            let path = parsed.path
            guard path.hasPrefix(routePrefix) else {
                guard writeTextResponse(fd: clientFD, status: 404, reason: "Not Found", text: unavailableMessage, keepAlive: clientWantsKeepAlive),
                      clientWantsKeepAlive else {
                    return
                }
                continue
            }
            let token = String(path.dropFirst(routePrefix.count))

            let response: FileBridgeResponse
            do {
                response = try waitAsyncThrowing {
                    try await bridge.handle(
                        token: token,
                        method: parsed.method,
                        rangeHeader: parsed.headers["range"]
                    )
                }
            } catch {
                log?.warn(subsystem, "Bridge request failed: \(error)")
                _ = writeTextResponse(fd: clientFD, status: 500, reason: "Internal Server Error", text: "Internal Server Error", keepAlive: false)
                return
            }

            if response.unavailable {
                log?.warn(subsystem, "\(unavailableMessage) (token=\(token))")
                guard writeTextResponse(fd: clientFD, status: 404, reason: "Not Found", text: unavailableMessage, keepAlive: clientWantsKeepAlive),
                      clientWantsKeepAlive else {
                    return
                }
                continue
            }

            let expectedLength = contentLength(from: response.headers)
            let canKeepAlive = clientWantsKeepAlive && expectedLength != nil

            let reason = httpReasonPhrase(response.statusCode)
            var head = "HTTP/1.1 \(response.statusCode) \(reason)\r\n"
            for (k, v) in response.headers.sorted(by: { $0.key < $1.key }) where k.lowercased() != "connection" {
                head += "\(k): \(v)\r\n"
            }
            head += canKeepAlive ? "Connection: keep-alive\r\n\r\n" : "Connection: close\r\n\r\n"

            guard writeAll(fd: clientFD, data: Data(head.utf8)) else { return }

            if parsed.method != "HEAD", let body = response.body {
                let puller = SingleTaskStreamPuller(stream: body)
                var bytesSent: Int64 = 0
                var writeOK = true
                var streamError: Error?
                streamLoop: while true {
                    switch waitAsyncValue({ await puller.next() }) {
                    case .chunk(let chunk):
                        if !writeAll(fd: clientFD, data: chunk) {
                            writeOK = false
                            break streamLoop
                        }
                        bytesSent += Int64(chunk.count)
                    case .finished:
                        break streamLoop
                    case .failed(let error):
                        streamError = error
                        break streamLoop
                    }
                }
                if !writeOK {
                    waitAsyncValue { await puller.close() }
                    return
                }
                if let streamError {
                    log?.warn(subsystem, "Bridge request failed: \(streamError)")
                    return
                }
                if let expected = expectedLength, bytesSent != expected {
                    return
                }
            }

            if !canKeepAlive {
                return
            }
        }
    }

    private static func readHTTPRequestHeader(fd: Int32, buffer: inout Data) -> Data? {
        var temp = [UInt8](repeating: 0, count: 4096)
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
        let maxHeaderBytes = 64 * 1024

        if let range = buffer.range(of: separator) {
            let header = buffer.subdata(in: 0..<range.upperBound)
            if range.upperBound == buffer.count {
                buffer.removeAll(keepingCapacity: true)
            } else {
                buffer.removeSubrange(0..<range.upperBound)
            }
            return header
        }

        while buffer.count < maxHeaderBytes {
            let n = Darwin.recv(fd, &temp, temp.count, 0)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 {
                return nil
            }
            buffer.append(contentsOf: temp[0..<n])
            if let range = buffer.range(of: separator) {
                let header = buffer.subdata(in: 0..<range.upperBound)
                if range.upperBound == buffer.count {
                    buffer.removeAll(keepingCapacity: true)
                } else {
                    buffer.removeSubrange(0..<range.upperBound)
                }
                return header
            }
        }
        return nil
    }

    private struct ParsedRequest {
        let method: String
        let path: String
        let httpVersion: String
        let headers: [String: String]
    }

    private static func parseHTTPRequest(_ data: Data) -> ParsedRequest? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let httpVersion = parts.count >= 3 ? String(parts[2]).uppercased() : "HTTP/1.0"
        let path: String
        if let q = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<q])
        } else {
            path = rawTarget
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        return ParsedRequest(method: method, path: path, httpVersion: httpVersion, headers: headers)
    }

    private static func shouldKeepAlive(httpVersion: String, connectionHeader: String?) -> Bool {
        if let connectionHeader {
            let tokens = connectionHeader
                .lowercased()
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if tokens.contains("close") { return false }
            if tokens.contains("keep-alive") { return true }
        }
        return httpVersion == "HTTP/1.1"
    }

    private static func contentLength(from headers: [String: String]) -> Int64? {
        for (k, v) in headers where k.lowercased() == "content-length" {
            return Int64(v.trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    @discardableResult
    private static func writeTextResponse(
        fd: Int32,
        status: Int,
        reason: String,
        text: String,
        keepAlive: Bool
    ) -> Bool {
        let body = Data(text.utf8)
        let connection = keepAlive ? "keep-alive" : "close"
        let head = "HTTP/1.1 \(status) \(reason)\r\n"
            + "Content-Type: text/plain; charset=utf-8\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Connection: \(connection)\r\n\r\n"
        return writeAll(fd: fd, data: Data(head.utf8)) && writeAll(fd: fd, data: body)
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

    private static func httpReasonPhrase(_ code: Int) -> String {
        switch code {
        case 200: return "OK"
        case 206: return "Partial Content"
        case 400: return "Bad Request"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 416: return "Range Not Satisfiable"
        case 500: return "Internal Server Error"
        default: return "Status"
        }
    }

    // MARK: - Blocking worker <-> Swift Concurrency bridge

    private final class AsyncResultBox<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T?
        func set(_ newValue: T) {
            lock.lock()
            value = newValue
            lock.unlock()
        }
        func get() -> T? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    /// Safe to call ONLY from `clientIOQueue` (dedicated non-cooperative threads).
    private static func waitAsyncThrowing<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) throws -> T {
        let sem = DispatchSemaphore(value: 0)
        let box = AsyncResultBox<Result<T, Error>>()
        Task.detached(priority: .userInitiated) {
            do {
                box.set(.success(try await operation()))
            } catch {
                box.set(.failure(error))
            }
            sem.signal()
        }
        sem.wait()
        guard let result = box.get() else {
            throw FileBridgeError("Async bridge returned no result")
        }
        return try result.get()
    }

    /// Safe to call ONLY from `clientIOQueue` (dedicated non-cooperative threads).
    private static func waitAsyncValue<T: Sendable>(
        _ operation: @escaping @Sendable () async -> T
    ) -> T {
        let sem = DispatchSemaphore(value: 0)
        let box = AsyncResultBox<T>()
        Task.detached(priority: .userInitiated) {
            box.set(await operation())
            sem.signal()
        }
        sem.wait()
        return box.get()!
    }
}

/// Pulls chunks from an `AsyncThrowingStream` using a single cooperative task
/// without ever blocking a cooperative thread.
private actor SingleTaskStreamPuller {
    enum Item: Sendable {
        case chunk(Data)
        case finished
        case failed(Error)
    }

    private let stream: AsyncThrowingStream<Data, Error>
    private var task: Task<Void, Never>?
    private var nextRequested: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Item, Never>?
    private var closed = false

    init(stream: AsyncThrowingStream<Data, Error>) {
        self.stream = stream
    }

    func next() async -> Item {
        if closed { return .finished }
        if task == nil {
            let s = self.stream
            task = Task { [weak self] in
                await self?.pump(s)
            }
        }
        return await withCheckedContinuation { (cont: CheckedContinuation<Item, Never>) in
            if closed {
                cont.resume(returning: .finished)
                return
            }
            waiter = cont
            if let req = nextRequested {
                nextRequested = nil
                req.resume()
            }
        }
    }

    func close() {
        closed = true
        task?.cancel()
        task = nil
        if let req = nextRequested {
            nextRequested = nil
            req.resume()
        }
        if let w = waiter {
            waiter = nil
            w.resume(returning: .finished)
        }
    }

    private func pump(_ stream: AsyncThrowingStream<Data, Error>) async {
        do {
            for try await chunk in stream {
                if closed || Task.isCancelled { break }
                if let w = waiter {
                    waiter = nil
                    w.resume(returning: .chunk(chunk))
                }
                if closed || Task.isCancelled { break }
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    if closed || Task.isCancelled || waiter != nil {
                        cont.resume()
                    } else {
                        nextRequested = cont
                    }
                }
            }
            finish(item: .finished)
        } catch {
            finish(item: closed || Task.isCancelled ? .finished : .failed(error))
        }
    }

    private func finish(item: Item) {
        closed = true
        task = nil
        if let w = waiter {
            waiter = nil
            w.resume(returning: item)
        }
    }
}
