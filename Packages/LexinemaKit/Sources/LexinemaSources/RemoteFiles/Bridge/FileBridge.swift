import Foundation
import Security

/// Parsed response produced by `FileBridge.handle(...)`.
public struct FileBridgeResponse: Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: AsyncThrowingStream<Data, Error>?
    public let unavailable: Bool

    public init(
        statusCode: Int,
        headers: [String: String] = [:],
        body: AsyncThrowingStream<Data, Error>? = nil,
        unavailable: Bool = false
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
        self.unavailable = unavailable
    }

    /// 404 with contract message `The file bridge is unavailable`.
    public static func unavailableResponse() -> FileBridgeResponse {
        FileBridgeResponse(
            statusCode: 404,
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: singleChunkStream(Data(FileBridge.unavailableMessage.utf8)),
            unavailable: true
        )
    }

    public var isPartial: Bool { statusCode == 206 }

    /// Collects the entire body stream into memory (convenient for tests).
    public func readAll() async throws -> Data {
        guard let body else { return Data() }
        var out = Data()
        for try await chunk in body {
            out.append(chunk)
        }
        return out
    }

    static func emptyStream() -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    static func singleChunkStream(_ data: Data) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(data)
            continuation.finish()
        }
    }
}

/// Core file bridge registry & HTTP Range handler (port of `file_bridge.dart`).
///
/// Generates 32-char lowercase hex tokens routed under `/bridge/<token>` and streams
/// files in 1 MiB chunks without buffering entire files in memory.
public actor FileBridge {
    /// Contract error text verbatim.
    public static let unavailableMessage = "The file bridge is unavailable"
    /// Streaming chunk size: 1 MiB.
    public static let chunkSize = 1024 * 1024

    private struct Entry: Sendable {
        let reader: any RemoteFileReader
        let name: String?
        let contentType: String?
    }

    private struct ByteRange: Sendable, Equatable {
        let start: Int64
        let end: Int64
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    public var entryCount: Int { entries.count }

    /// Registers a `RemoteFileReader` and returns its relative route `/bridge/<32-hex-token>`.
    public func register(
        _ reader: any RemoteFileReader,
        name: String? = nil,
        contentType: String? = nil
    ) -> String {
        let token = Self.generateToken()
        entries[token] = Entry(
            reader: reader,
            name: name,
            contentType: contentType ?? reader.contentType
        )
        return "/bridge/\(token)"
    }

    public func has(_ token: String) -> Bool {
        entries[token] != nil
    }

    public func unregister(_ token: String) async {
        let cleaned = Self.stripPrefix(token)
        if let entry = entries.removeValue(forKey: cleaned) {
            await entry.reader.close()
        }
    }

    public func closeAll() async {
        let current = Array(entries.values)
        entries.removeAll()
        for entry in current {
            await entry.reader.close()
        }
    }

    /// Handles a single HTTP request targeting `token`.
    public func handle(
        token: String,
        method: String = "GET",
        rangeHeader: String? = nil
    ) async throws -> FileBridgeResponse {
        let upperMethod = method.uppercased()
        guard let entry = entries[token] else {
            return .unavailableResponse()
        }
        guard upperMethod == "GET" || upperMethod == "HEAD" else {
            return FileBridgeResponse(
                statusCode: 405,
                headers: ["Allow": "GET, HEAD", "Content-Length": "0"],
                body: FileBridgeResponse.emptyStream()
            )
        }

        let total = try await entry.reader.length()
        let parsed = Self.parseRange(rangeHeader, total: total)
        if parsed.unsatisfiable {
            return FileBridgeResponse(
                statusCode: 416,
                headers: [
                    "Accept-Ranges": "bytes",
                    "Content-Range": "bytes */\(max(0, total))",
                    "Content-Length": "0",
                ],
                body: FileBridgeResponse.emptyStream()
            )
        }

        if total <= 0 {
            var headers: [String: String] = [
                "Accept-Ranges": "bytes",
                "Content-Length": "0",
            ]
            if let contentType = entry.contentType {
                headers["Content-Type"] = contentType
            }
            return FileBridgeResponse(
                statusCode: 200,
                headers: headers,
                body: FileBridgeResponse.emptyStream()
            )
        }

        let range = parsed.range
        let start = range?.start ?? 0
        let end = range?.end ?? (total - 1)
        let length = end - start + 1

        var headers: [String: String] = [
            "Accept-Ranges": "bytes",
            "Content-Length": "\(length)",
        ]
        if let contentType = entry.contentType {
            headers["Content-Type"] = contentType
        }
        if let name = entry.name {
            headers["Content-Disposition"] = "inline; filename=\"\(Self.sanitizeHeaderFilename(name))\""
        }
        let statusCode = range != nil ? 206 : 200
        if range != nil {
            headers["Content-Range"] = "bytes \(start)-\(end)/\(total)"
        }

        if upperMethod == "HEAD" {
            return FileBridgeResponse(
                statusCode: statusCode,
                headers: headers,
                body: FileBridgeResponse.emptyStream()
            )
        }

        let stream = Self.makeReadStream(reader: entry.reader, start: start, length: length)
        return FileBridgeResponse(statusCode: statusCode, headers: headers, body: stream)
    }

    /// Streams `length` bytes starting at `start` in 1 MiB chunks using a bounded
    /// async prefetch buffer (max 3 x 1 MiB chunks in flight) with backpressure.
    private static func makeReadStream(
        reader: any RemoteFileReader,
        start: Int64,
        length: Int64
    ) -> AsyncThrowingStream<Data, Error> {
        let buffer = BoundedPrefetchBuffer(
            reader: reader,
            startOffset: start,
            totalLength: length,
            maxBufferedChunks: 3
        )
        final class StreamCancellationToken: Sendable {
            let buffer: BoundedPrefetchBuffer
            init(buffer: BoundedPrefetchBuffer) { self.buffer = buffer }
            deinit {
                let buffer = self.buffer
                Task { await buffer.cancel() }
            }
        }
        let token = StreamCancellationToken(buffer: buffer)
        return AsyncThrowingStream(unfolding: {
            try await withTaskCancellationHandler {
                try await token.buffer.next()
            } onCancel: {
                let buffer = token.buffer
                Task { await buffer.cancel() }
            }
        })
    }

    /// Parses `bytes=start-end`, `bytes=start-`, or suffix `bytes=-N`.
    /// Malformed syntax is ignored (returns 200 full body); out-of-bounds marks `unsatisfiable`.
    private static func parseRange(_ header: String?, total: Int64) -> (range: ByteRange?, unsatisfiable: Bool) {
        guard let header else { return (nil, false) }
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return (nil, false) }
        let spec = trimmed.dropFirst("bytes=".count)
        guard let dash = spec.firstIndex(of: "-"), !spec.contains(",") else {
            return (nil, false)
        }
        let startText = String(spec[..<dash])
        let endText = String(spec[spec.index(after: dash)...])
        if startText.isEmpty && endText.isEmpty {
            return (nil, false)
        }
        // Suffix range `bytes=-N`.
        if startText.isEmpty {
            guard endText.allSatisfy(\.isNumber), let suffix = Int64(endText) else {
                return (nil, false)
            }
            if suffix <= 0 || total <= 0 {
                return (nil, true)
            }
            let start = suffix >= total ? 0 : total - suffix
            return (ByteRange(start: start, end: total - 1), false)
        }
        guard startText.allSatisfy(\.isNumber), let start = Int64(startText) else {
            return (nil, false)
        }
        if total <= 0 || start >= total {
            return (nil, true)
        }
        if endText.isEmpty {
            return (ByteRange(start: start, end: total - 1), false)
        }
        guard endText.allSatisfy(\.isNumber), var end = Int64(endText) else {
            return (nil, false)
        }
        if end >= total { end = total - 1 }
        if end < start { return (nil, true) }
        return (ByteRange(start: start, end: end), false)
    }

    private static func sanitizeHeaderFilename(_ name: String) -> String {
        var out = ""
        out.reserveCapacity(name.count)
        for scalar in name.unicodeScalars {
            if scalar == "\r" || scalar == "\n" || scalar == "\"" {
                out.append("_")
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func stripPrefix(_ tokenOrPath: String) -> String {
        if tokenOrPath.hasPrefix(FileBridgeServer.routePrefix) {
            return String(tokenOrPath.dropFirst(FileBridgeServer.routePrefix.count))
        }
        return tokenOrPath
    }

    /// Generates a cryptographically random 32-character lowercase hex string.
    public static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for i in 0..<bytes.count {
                bytes[i] = UInt8.random(in: 0...255, using: &rng)
            }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// Bounded async producer-consumer buffer with backpressure for `FileBridge` streams.
/// Caps in-flight prefetched chunks (default 3 x 1 MiB) so paused or slow consumers
/// never cause unbounded memory growth.
private actor BoundedPrefetchBuffer {
    private let reader: any RemoteFileReader
    private let startOffset: Int64
    private let totalLength: Int64
    private let maxBufferedChunks: Int

    private var queue: [Data] = []
    private var finished = false
    private var failure: Error?
    private var cancelled = false
    private var started = false
    private var producerTask: Task<Void, Never>?

    private var consumerWaiter: CheckedContinuation<Data?, Error>?
    private var producerWaiter: CheckedContinuation<Void, Never>?

    init(
        reader: any RemoteFileReader,
        startOffset: Int64,
        totalLength: Int64,
        maxBufferedChunks: Int = 3
    ) {
        self.reader = reader
        self.startOffset = startOffset
        self.totalLength = totalLength
        self.maxBufferedChunks = max(1, maxBufferedChunks)
    }

    func next() async throws -> Data? {
        if cancelled { return nil }
        if !started {
            started = true
            producerTask = Task { [weak self] in
                await self?.runProducer()
            }
        }
        if !queue.isEmpty {
            let chunk = queue.removeFirst()
            if let waiter = producerWaiter {
                producerWaiter = nil
                waiter.resume()
            }
            return chunk
        }
        if let failure {
            self.failure = nil
            throw failure
        }
        if finished {
            return nil
        }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data?, Error>) in
            consumerWaiter = cont
        }
    }

    func cancel() {
        cancelled = true
        finished = true
        queue.removeAll()
        producerTask?.cancel()
        producerTask = nil
        if let waiter = producerWaiter {
            producerWaiter = nil
            waiter.resume()
        }
        if let waiter = consumerWaiter {
            consumerWaiter = nil
            waiter.resume(returning: nil)
        }
    }

    private func runProducer() async {
        var offset = startOffset
        var remaining = totalLength
        do {
            while remaining > 0 {
                if cancelled || Task.isCancelled { break }
                while queue.count >= maxBufferedChunks && !cancelled && !Task.isCancelled {
                    await withCheckedContinuation { cont in
                        producerWaiter = cont
                    }
                }
                if cancelled || Task.isCancelled { break }
                let want = Int(min(remaining, Int64(FileBridge.chunkSize)))
                let chunk = try await reader.read(offset: offset, length: want)
                if cancelled || Task.isCancelled { break }
                if chunk.isEmpty { break }
                offset += Int64(chunk.count)
                remaining -= Int64(chunk.count)
                if let waiter = consumerWaiter {
                    consumerWaiter = nil
                    waiter.resume(returning: chunk)
                } else {
                    queue.append(chunk)
                }
            }
            finishProducer(error: nil)
        } catch {
            if cancelled || Task.isCancelled {
                finishProducer(error: nil)
            } else {
                finishProducer(error: error)
            }
        }
    }

    private func finishProducer(error: Error?) {
        finished = true
        producerTask = nil
        if let error {
            if let waiter = consumerWaiter {
                consumerWaiter = nil
                waiter.resume(throwing: error)
            } else {
                failure = error
            }
        } else if let waiter = consumerWaiter {
            consumerWaiter = nil
            waiter.resume(returning: nil)
        }
    }
}
