import Darwin
import Foundation
import LexinemaSources
import XCTest
@testable import LexinemaPlayback

/// Minimal POSIX loopback HTTP/1.1 upstream supporting `307` redirect, `Range` 206, and slow streaming responses.
private final class LoopbackUpstreamServer: @unchecked Sendable {
    let payload: Data
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private var queue: DispatchQueue?
    private(set) var port: Int = 0
    private(set) var redirectResponses = 0
    private(set) var rangeRequests = 0
    private(set) var slowStreamDisconnected = false
    var onSlowStreamDisconnect: (() -> Void)?

    init(payload: Data) {
        self.payload = payload
    }

    func start() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MediaCacheServerError("socket failed") }
        var reuse: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var noPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0, Darwin.listen(fd, 32) == 0 else {
            Darwin.close(fd)
            throw MediaCacheServerError("bind/listen failed")
        }

        var assigned = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &assigned) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        port = Int(UInt16(bigEndian: assigned.sin_port))
        listenFD = fd
        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let q = DispatchQueue(label: "lexinema.test.upstream.\(port)")
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: q)
        src.setEventHandler { [weak self] in
            while true {
                var cAddr = sockaddr_in()
                var cLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let cfd = withUnsafeMutablePointer(to: &cAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.accept(fd, $0, &cLen)
                    }
                }
                if cfd < 0 { break }
                let cf = Darwin.fcntl(cfd, F_GETFL, 0)
                if cf >= 0 && (cf & O_NONBLOCK) != 0 {
                    _ = Darwin.fcntl(cfd, F_SETFL, cf & ~O_NONBLOCK)
                }
                var np: Int32 = 1
                _ = Darwin.setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &np, socklen_t(MemoryLayout<Int32>.size))
                guard let self else {
                    Darwin.close(cfd)
                    continue
                }
                DispatchQueue.global().async { self.handle(fd: cfd) }
            }
        }
        src.setCancelHandler { Darwin.close(fd) }
        queue = q
        source = src
        src.resume()
    }

    func stop() {
        source?.cancel()
        source = nil
        queue = nil
        listenFD = -1
    }

    private func handle(fd: Int32) {
        defer { Darwin.close(fd) }
        var buf = [UInt8](repeating: 0, count: 8192)
        let n = Darwin.recv(fd, &buf, buf.count, 0)
        guard n > 0, let req = String(bytes: buf[0..<n], encoding: .utf8) else { return }
        let lines = req.components(separatedBy: "\r\n")
        guard let first = lines.first else { return }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return }
        let path = String(parts[1])

        if path.hasPrefix("/redirect/") {
            lock.lock(); redirectResponses += 1; lock.unlock()
            let head = "HTTP/1.1 307 Temporary Redirect\r\n"
                + "Location: http://127.0.0.1:\(port)/media/data.bin?X-Amz-Expires=600\r\n"
                + "Content-Length: 0\r\n"
                + "Connection: close\r\n\r\n"
            sendAll(fd: fd, data: Data(head.utf8))
            return
        }

        if path.hasPrefix("/slow-stream") {
            let chunk = Data(repeating: 0xAB, count: 4096)
            let head = "HTTP/1.1 200 OK\r\n"
                + "Content-Type: application/octet-stream\r\n"
                + "Content-Length: \(chunk.count * 200)\r\n"
                + "Connection: close\r\n\r\n"
            if !sendAllChecking(fd: fd, data: Data(head.utf8)) { return }
            for _ in 0..<200 {
                if !sendAllChecking(fd: fd, data: chunk) {
                    lock.lock()
                    slowStreamDisconnected = true
                    let cb = onSlowStreamDisconnect
                    lock.unlock()
                    cb?()
                    return
                }
                Thread.sleep(forTimeInterval: 0.025)
            }
            return
        }

        let rangeHeader = lines.first { $0.lowercased().hasPrefix("range:") }
            .map { $0.dropFirst(6).trimmingCharacters(in: .whitespaces) }
        let range = ByteRange.parse(rangeHeader)
        let total = payload.count
        if let range, let resolved = range.resolve(total: total) {
            lock.lock(); rangeRequests += 1; lock.unlock()
            let slice = payload.subdata(in: resolved.start..<(resolved.end + 1))
            let head = "HTTP/1.1 206 Partial Content\r\n"
                + "Accept-Ranges: bytes\r\n"
                + "Content-Range: \(ByteRange.contentRange(start: resolved.start, end: resolved.end, total: total))\r\n"
                + "Content-Length: \(slice.count)\r\n"
                + "Connection: close\r\n\r\n"
            sendAll(fd: fd, data: Data(head.utf8))
            sendAll(fd: fd, data: slice)
        } else {
            let head = "HTTP/1.1 200 OK\r\n"
                + "Accept-Ranges: bytes\r\n"
                + "Content-Length: \(total)\r\n"
                + "Connection: close\r\n\r\n"
            sendAll(fd: fd, data: Data(head.utf8))
            sendAll(fd: fd, data: payload)
        }
    }

    private func sendAll(fd: Int32, data: Data) {
        _ = sendAllChecking(fd: fd, data: data)
    }

    private func sendAllChecking(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return true }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(fd, base + sent, raw.count - sent, 0)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }
}

final class MediaCacheLoopbackE2ETests: XCTestCase {
    func testURLSessionStreamHTTPTransportStreamsLargeChunks() async throws {
        var bytes = [UInt8](repeating: 0, count: 1_048_576)
        for i in 0..<bytes.count { bytes[i] = UInt8((i * 13) & 0xFF) }
        let payload = Data(bytes)

        let upstream = LoopbackUpstreamServer(payload: payload)
        try upstream.start()
        defer { upstream.stop() }

        let transport = URLSessionStreamHTTPTransport()
        let url = URL(string: "http://127.0.0.1:\(upstream.port)/media/large.bin")!
        let response = try await transport.stream(HTTPRequest(method: "GET", url: url))
        XCTAssertEqual(response.statusCode, 200)

        var received = Data()
        received.reserveCapacity(payload.count)
        var chunkCount = 0
        for try await chunk in response.body {
            chunkCount += 1
            received.append(chunk)
        }
        XCTAssertEqual(received, payload)
        // Must arrive as bulk Data chunks, never 1-byte iterations.
        XCTAssertLessThan(chunkCount, 1024, "Expected bulk Data chunks, got \(chunkCount)")
    }

    func testURLSessionStreamHTTPTransportSuppresses307AndReturnsLocation() async throws {
        let upstream = LoopbackUpstreamServer(payload: Data("hello".utf8))
        try upstream.start()
        defer { upstream.stop() }

        let transport = URLSessionStreamHTTPTransport()
        let url = URL(string: "http://127.0.0.1:\(upstream.port)/redirect/item.mkv")!
        let response = try await transport.stream(HTTPRequest(method: "GET", url: url))

        XCTAssertEqual(response.statusCode, 307)
        let location = try XCTUnwrap(response.header("location"))
        XCTAssertTrue(location.contains("/media/data.bin?X-Amz-Expires=600"))
        var drained = Data()
        for try await chunk in response.body {
            drained.append(chunk)
        }
        XCTAssertTrue(drained.isEmpty)
        XCTAssertEqual(upstream.redirectResponses, 1)
    }

    func testURLSessionStreamHTTPTransportCancelsUpstreamImmediately() async throws {
        let upstream = LoopbackUpstreamServer(payload: Data())
        let disconnected = expectation(description: "upstream socket disconnected after cancel")
        let fired = OnceFlag()
        upstream.onSlowStreamDisconnect = {
            if fired.set() { disconnected.fulfill() }
        }
        try upstream.start()
        defer { upstream.stop() }

        let transport = URLSessionStreamHTTPTransport()
        let url = URL(string: "http://127.0.0.1:\(upstream.port)/slow-stream")!
        let gotFirstChunk = expectation(description: "received first chunk")
        let consumer = Task {
            let response = try await transport.stream(HTTPRequest(method: "GET", url: url))
            XCTAssertEqual(response.statusCode, 200)
            for try await chunk in response.body {
                XCTAssertEqual(chunk.count, 4096)
                gotFirstChunk.fulfill()
                break
            }
        }
        await fulfillment(of: [gotFirstChunk], timeout: 3.0)
        consumer.cancel()
        _ = try? await consumer.value

        await fulfillment(of: [disconnected], timeout: 3.0)
    }

    func testRealURLSessionTransportWith307RedirectAndRange206() async throws {
        var bytes = [UInt8](repeating: 0, count: 12_000)
        for i in 0..<bytes.count { bytes[i] = UInt8((i * 7) & 0xFF) }
        let payload = Data(bytes)

        let upstream = LoopbackUpstreamServer(payload: payload)
        try upstream.start()
        defer { upstream.stop() }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_e2e_cache_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = BlockStore(directory: dir, blockSize: 4096)
        let server = MediaCacheServer(store: store, prefetchBlocks: 1, maxConcurrentFills: 4)
        try server.start()

        let proxiedURL = server.registerMpv(upstreamUrl: "http://127.0.0.1:\(upstream.port)/redirect/video.mkv")
        var req = URLRequest(url: proxiedURL)
        req.setValue("bytes=500-9500", forHTTPHeaderField: "Range")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let http = try XCTUnwrap(resp as? HTTPURLResponse)

        XCTAssertEqual(http.statusCode, 206)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Range"), "bytes 500-9500/12000")
        XCTAssertEqual(data, payload.subdata(in: 500..<9501))
        XCTAssertEqual(upstream.redirectResponses, 1)
        XCTAssertGreaterThanOrEqual(upstream.rangeRequests, 2)

        await server.stop()
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func set() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
