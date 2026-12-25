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
                Task.detached {
                    await Self.handleClient(clientFD: clientFD, bridge: bridgeRef, log: logRef)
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

    // MARK: - HTTP/1.1 connection handling

    private static func handleClient(clientFD: Int32, bridge: FileBridge, log: AppLog?) async {
        defer { Darwin.close(clientFD) }

        guard let rawRequest = readHTTPRequestHeader(fd: clientFD) else { return }
        guard let parsed = parseHTTPRequest(rawRequest) else {
            writeTextResponse(fd: clientFD, status: 400, reason: "Bad Request", text: "Bad Request")
            return
        }

        let path = parsed.path
        guard path.hasPrefix(routePrefix) else {
            writeTextResponse(fd: clientFD, status: 404, reason: "Not Found", text: unavailableMessage)
            return
        }
        let token = String(path.dropFirst(routePrefix.count))

        var headersSent = false
        do {
            let response = try await bridge.handle(
                token: token,
                method: parsed.method,
                rangeHeader: parsed.headers["range"]
            )
            if response.unavailable {
                log?.warn(subsystem, "\(unavailableMessage) (token=\(token))")
                writeTextResponse(fd: clientFD, status: 404, reason: "Not Found", text: unavailableMessage)
                return
            }

            let reason = httpReasonPhrase(response.statusCode)
            var head = "HTTP/1.1 \(response.statusCode) \(reason)\r\n"
            for (k, v) in response.headers.sorted(by: { $0.key < $1.key }) {
                head += "\(k): \(v)\r\n"
            }
            head += "Connection: close\r\n\r\n"

            guard writeAll(fd: clientFD, data: Data(head.utf8)) else { return }
            headersSent = true

            if parsed.method != "HEAD", let body = response.body {
                for try await chunk in body {
                    if !writeAll(fd: clientFD, data: chunk) {
                        break
                    }
                }
            }
        } catch {
            log?.warn(subsystem, "Bridge request failed: \(error)")
            if !headersSent {
                writeTextResponse(fd: clientFD, status: 500, reason: "Internal Server Error", text: "Internal Server Error")
            }
        }
    }

    private static func readHTTPRequestHeader(fd: Int32) -> Data? {
        var buffer = Data()
        var temp = [UInt8](repeating: 0, count: 4096)
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
        let maxHeaderBytes = 64 * 1024

        // Set a short receive timeout so abandoned sockets cannot hang forever.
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

    private struct ParsedRequest {
        let method: String
        let path: String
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
        return ParsedRequest(method: method, path: path, headers: headers)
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
}
