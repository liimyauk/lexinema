import XCTest
import LexinemaCore
@testable import LexinemaSources

final class FileBridgeTests: XCTestCase {
    // MARK: - FileBridge unit tests

    func testBridgeTokenFormatAndUnregister() async throws {
        let bridge = FileBridge()
        let reader = MemoryRemoteFileReader(data: Data("hello".utf8))
        let route = await bridge.register(reader, name: "test.mp4", contentType: "video/mp4")
        XCTAssertTrue(route.hasPrefix("/bridge/"))
        let token = String(route.dropFirst("/bridge/".count))
        XCTAssertEqual(token.count, 32)
        XCTAssertTrue(token.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        let hasBefore = await bridge.has(token)
        let countBefore = await bridge.entryCount
        XCTAssertTrue(hasBefore)
        XCTAssertEqual(countBefore, 1)

        await bridge.unregister(token)
        let hasAfter = await bridge.has(token)
        let closed = await reader.closed
        XCTAssertFalse(hasAfter)
        XCTAssertTrue(closed)
    }

    func testBridgeMethodNotAllowedAndEmptyFile() async throws {
        let bridge = FileBridge()
        let reader = MemoryRemoteFileReader(data: Data())
        let route = await bridge.register(reader, contentType: "application/octet-stream")
        let token = String(route.dropFirst("/bridge/".count))

        let post = try await bridge.handle(token: token, method: "POST")
        XCTAssertEqual(post.statusCode, 405)
        XCTAssertEqual(post.headers["Allow"], "GET, HEAD")

        let empty = try await bridge.handle(token: token, method: "GET")
        XCTAssertEqual(empty.statusCode, 200)
        XCTAssertEqual(empty.headers["Content-Length"], "0")
        let emptyData = try await empty.readAll()
        XCTAssertTrue(emptyData.isEmpty)

        // Unsatisfiable range on empty file
        let badRange = try await bridge.handle(token: token, method: "GET", rangeHeader: "bytes=0-10")
        XCTAssertEqual(badRange.statusCode, 416)
        XCTAssertEqual(badRange.headers["Content-Range"], "bytes */0")
    }

    func testBridgeRangeEdgeCasesAndHeaderSanitization() async throws {
        let payload = Data((0..<100).map { UInt8($0) })
        let bridge = FileBridge()
        let route = await bridge.register(
            MemoryRemoteFileReader(data: payload),
            name: "bad\r\n\"name.mkv"
        )
        let token = String(route.dropFirst("/bridge/".count))

        // Open-ended range
        let open = try await bridge.handle(token: token, method: "GET", rangeHeader: "bytes=90-")
        XCTAssertEqual(open.statusCode, 206)
        XCTAssertEqual(open.headers["Content-Range"], "bytes 90-99/100")
        let openData = try await open.readAll()
        XCTAssertEqual(openData, payload.subdata(in: 90..<100))
        XCTAssertEqual(open.headers["Content-Disposition"], "inline; filename=\"bad___name.mkv\"")

        // Inverted range -> 416
        let inverted = try await bridge.handle(token: token, method: "GET", rangeHeader: "bytes=50-10")
        XCTAssertEqual(inverted.statusCode, 416)

        // Malformed range -> ignored, returns 200 full
        let malformed = try await bridge.handle(token: token, method: "GET", rangeHeader: "items=0-5")
        XCTAssertEqual(malformed.statusCode, 200)
        let fullData = try await malformed.readAll()
        XCTAssertEqual(fullData, payload)
    }

    // MARK: - FileBridgeServer real loopback TCP/HTTP tests

    func testFileBridgeServerLoopbackFullRangeHead404416AndLargeStream() async throws {
        let (log, logDir) = try makeTempLog()
        defer { try? FileManager.default.removeItem(at: logDir) }

        let server = FileBridgeServer(log: log)
        try await server.start()
        defer { Task { await server.stop() } }

        let running = await server.isRunning
        let port = await server.port
        XCTAssertTrue(running)
        XCTAssertGreaterThan(port, 0)

        // 2.5 MiB deterministic payload spanning 3 x 1 MiB chunks.
        let totalSize = (2 * 1024 * 1024) + 512 * 1024
        var bytes = [UInt8](repeating: 0, count: totalSize)
        for i in 0..<totalSize {
            bytes[i] = UInt8((i * 31 + 17) & 0xFF)
        }
        let payload = Data(bytes)
        let reader = MemoryRemoteFileReader(data: payload, contentType: "video/mp4")
        let urlString = await server.register(reader, name: "large.mp4", contentType: "video/mp4")
        let url = URL(string: urlString)!

        // 1. GET full large file (> 1 MiB multi-chunk streaming).
        let (fullData, fullResp) = try await URLSession.shared.data(from: url)
        let fullHTTP = try XCTUnwrap(fullResp as? HTTPURLResponse)
        XCTAssertEqual(fullHTTP.statusCode, 200)
        XCTAssertEqual(fullHTTP.value(forHTTPHeaderField: "Accept-Ranges"), "bytes")
        XCTAssertEqual(fullHTTP.value(forHTTPHeaderField: "Content-Type"), "video/mp4")
        XCTAssertEqual(fullHTTP.value(forHTTPHeaderField: "Content-Length"), "\(totalSize)")
        XCTAssertEqual(fullData, payload)

        // Verify chunked reading occurred in 1 MiB slices (3 calls).
        let calls = await reader.readCalls
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(calls[0].length, 1024 * 1024)
        XCTAssertEqual(calls[1].length, 1024 * 1024)
        XCTAssertEqual(calls[2].length, 512 * 1024)

        // 2. Range: bytes=0-1023 -> 206 Partial Content.
        var rangeReq = URLRequest(url: url)
        rangeReq.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        let (rangeData, rangeResp) = try await URLSession.shared.data(for: rangeReq)
        let rangeHTTP = try XCTUnwrap(rangeResp as? HTTPURLResponse)
        XCTAssertEqual(rangeHTTP.statusCode, 206)
        XCTAssertEqual(rangeHTTP.value(forHTTPHeaderField: "Content-Range"), "bytes 0-1023/\(totalSize)")
        XCTAssertEqual(rangeData, payload.subdata(in: 0..<1024))

        // 3. Suffix Range: bytes=-256.
        var suffixReq = URLRequest(url: url)
        suffixReq.setValue("bytes=-256", forHTTPHeaderField: "Range")
        let (suffixData, suffixResp) = try await URLSession.shared.data(for: suffixReq)
        let suffixHTTP = try XCTUnwrap(suffixResp as? HTTPURLResponse)
        XCTAssertEqual(suffixHTTP.statusCode, 206)
        XCTAssertEqual(suffixHTTP.value(forHTTPHeaderField: "Content-Range"), "bytes \(totalSize - 256)-\(totalSize - 1)/\(totalSize)")
        XCTAssertEqual(suffixData, payload.subdata(in: (totalSize - 256)..<totalSize))

        // 4. Out-of-bounds Range -> 416.
        var oobReq = URLRequest(url: url)
        oobReq.setValue("bytes=\(totalSize + 10)-\(totalSize + 20)", forHTTPHeaderField: "Range")
        let (_, oobResp) = try await URLSession.shared.data(for: oobReq)
        let oobHTTP = try XCTUnwrap(oobResp as? HTTPURLResponse)
        XCTAssertEqual(oobHTTP.statusCode, 416)
        XCTAssertEqual(oobHTTP.value(forHTTPHeaderField: "Content-Range"), "bytes */\(totalSize)")

        // 5. HEAD request returns headers with empty body.
        var headReq = URLRequest(url: url)
        headReq.httpMethod = "HEAD"
        let (headData, headResp) = try await URLSession.shared.data(for: headReq)
        let headHTTP = try XCTUnwrap(headResp as? HTTPURLResponse)
        XCTAssertEqual(headHTTP.statusCode, 200)
        XCTAssertEqual(headHTTP.value(forHTTPHeaderField: "Content-Length"), "\(totalSize)")
        XCTAssertTrue(headData.isEmpty)

        // 6. Invalid token -> 404 with contract text.
        let badURL = URL(string: "\(await server.baseUrl)/bridge/deadbeef00000000deadbeef00000000")!
        let (badData, badResp) = try await URLSession.shared.data(from: badURL)
        let badHTTP = try XCTUnwrap(badResp as? HTTPURLResponse)
        XCTAssertEqual(badHTTP.statusCode, 404)
        XCTAssertEqual(String(data: badData, encoding: .utf8), "The file bridge is unavailable")

        // 7. Concurrent requests.
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for i in 0..<8 {
                let start = i * 4096
                let end = start + 2047
                group.addTask {
                    var req = URLRequest(url: url)
                    req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
                    let (d, r) = try await URLSession.shared.data(for: req)
                    return (r as? HTTPURLResponse)?.statusCode == 206 && d == payload.subdata(in: start..<(end + 1))
                }
            }
            for try await ok in group {
                XCTAssertTrue(ok)
            }
        }

        // 8. Unregister returns 404 and closes reader.
        await server.unregister(urlString)
        let isClosed = await reader.closed
        XCTAssertTrue(isClosed)
        let (unregData, unregResp) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((unregResp as? HTTPURLResponse)?.statusCode, 404)
        XCTAssertEqual(String(data: unregData, encoding: .utf8), "The file bridge is unavailable")

        // 9. Verify log line.
        let logs = readAllLogText(in: logDir)
        XCTAssertTrue(logs.contains("[lexinema.source.bridge] File bridge started"))
        XCTAssertTrue(logs.contains("The file bridge is unavailable"))

        await server.stop()
        let stillRunning = await server.isRunning
        XCTAssertFalse(stillRunning)
    }

    func testRemoteFileClientAndHTTPRangeReaderAndRemoteFileSource() async throws {
        let serverData = Data("0123456789ABCDEF".utf8)
        let transport = MockHTTPTransport { req in
            if req.method == "HEAD" {
                return HTTPResponse(statusCode: 200, headers: ["Content-Length": "\(serverData.count)"])
            }
            if req.headers["Range"] == "bytes=4-7" {
                return HTTPResponse(statusCode: 206, body: serverData.subdata(in: 4..<8))
            }
            return HTTPResponse(statusCode: 416)
        }

        let client = RemoteFileClient(transport: transport)
        let url = URL(string: "http://127.0.0.1:9999/bridge/abc")!
        let len = try await client.length(url: url)
        XCTAssertEqual(len, 16)
        let slice = try await client.readRange(url: url, offset: 4, length: 4)
        XCTAssertEqual(String(data: slice, encoding: .utf8), "4567")

        let rangeReader = HTTPRangeFileReader(url: url, transport: transport)
        let readerLen = try await rangeReader.length()
        let readerSlice = try await rangeReader.read(offset: 4, length: 4)
        XCTAssertEqual(readerLen, 16)
        XCTAssertEqual(String(data: readerSlice, encoding: .utf8), "4567")

        let source = RemoteFileSource(config: SourceConfig(id: "rf", kind: .remoteFiles, name: "Bridge", address: "http://127.0.0.1:5000/"))
        let list = try await source.list("")
        XCTAssertTrue(list.isEmpty)
        let rel = try await source.openEntry(RemoteEntry(path: "/bridge/xyz", name: "a.mp4", isDir: false))
        XCTAssertEqual(rel.url, "http://127.0.0.1:5000/bridge/xyz")
        let abs = try await source.openEntry(RemoteEntry(path: "https://cdn.example/v.mp4", name: "v.mp4", isDir: false))
        XCTAssertEqual(abs.url, "https://cdn.example/v.mp4")
    }

    func testFileBridgeServerMidStreamErrorDoesNotAppendHTTP500() async throws {
        let server = FileBridgeServer()
        try await server.start()
        defer { Task { await server.stop() } }

        let reader = ThrowingMidStreamReader(firstChunk: Data(repeating: 0x41, count: 1024 * 1024), totalLength: 2 * 1024 * 1024)
        let urlStr = await server.register(reader, name: "partial.mkv")
        let url = try XCTUnwrap(URL(string: urlStr))
        let port = await server.port

        // Raw POSIX TCP GET so we inspect the exact bytes received until EOF.
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(connected, 0)

        let rawReq = Data("GET \(url.path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n\r\n".utf8)
        rawReq.withUnsafeBytes { buf in
            _ = Darwin.send(fd, buf.baseAddress, buf.count, 0)
        }

        var received = Data()
        var temp = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = Darwin.recv(fd, &temp, temp.count, 0)
            if n <= 0 { break }
            received.append(contentsOf: temp[0..<n])
        }

        let headerEnd = try XCTUnwrap(received.range(of: Data("\r\n\r\n".utf8)))
        let headerText = String(data: received.subdata(in: 0..<headerEnd.lowerBound), encoding: .utf8) ?? ""
        let body = received.subdata(in: headerEnd.upperBound..<received.count)

        XCTAssertTrue(headerText.hasPrefix("HTTP/1.1 200 OK"))
        XCTAssertEqual(body.count, 1024 * 1024)
        XCTAssertNil(body.range(of: Data("HTTP/1.1 500".utf8)))
    }
}

private actor ThrowingMidStreamReader: RemoteFileReader {
    let firstChunk: Data
    let totalLength: Int64
    private var called = false

    init(firstChunk: Data, totalLength: Int64) {
        self.firstChunk = firstChunk
        self.totalLength = totalLength
    }

    func length() async throws -> Int64 { totalLength }

    func read(offset: Int64, length: Int) async throws -> Data {
        if !called {
            called = true
            return firstChunk
        }
        throw FileBridgeError("simulated mid-stream read failure")
    }

    func close() async {}
}
