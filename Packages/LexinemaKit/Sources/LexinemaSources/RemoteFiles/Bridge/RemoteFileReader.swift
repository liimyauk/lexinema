import Foundation

/// Random-access remote file reader abstraction (port of `remote_file_reader.dart`).
///
/// SMB, NFS, and HTTP range readers implement this protocol; `FileBridgeServer`
/// exposes them as local HTTP endpoints for `libmpv`.
public protocol RemoteFileReader: Sendable {
    /// Total file size in bytes.
    func length() async throws -> Int64
    /// Read up to `length` bytes starting at `offset` (shorter result signals EOF).
    func read(offset: Int64, length: Int) async throws -> Data
    /// Release underlying handles/connections.
    func close() async
    /// Optional MIME type hint.
    var contentType: String? { get }
}

public extension RemoteFileReader {
    var contentType: String? { nil }
}

/// In-memory `RemoteFileReader` for unit tests and local fixtures.
public actor MemoryRemoteFileReader: RemoteFileReader {
    public let data: Data
    public nonisolated let contentType: String?
    private(set) public var closed = false
    private(set) public var readCalls: [(offset: Int64, length: Int)] = []

    public init(data: Data, contentType: String? = nil) {
        self.data = data
        self.contentType = contentType
    }

    public func length() async throws -> Int64 {
        Int64(data.count)
    }

    public func read(offset: Int64, length: Int) async throws -> Data {
        readCalls.append((offset: offset, length: length))
        guard length > 0, offset >= 0, offset < Int64(data.count) else {
            return Data()
        }
        let start = Int(offset)
        let end = min(data.count, start + length)
        return data.subdata(in: start..<end)
    }

    public func close() async {
        closed = true
    }
}

/// HTTP Range-backed `RemoteFileReader` (port of Dart `HttpRangeReader`).
public actor HTTPRangeFileReader: RemoteFileReader {
    public let url: URL
    public let headers: [String: String]
    public nonisolated let contentType: String?
    private let transport: any HTTPTransport
    private var cachedLength: Int64?

    public init(
        url: URL,
        headers: [String: String] = [:],
        transport: (any HTTPTransport)? = nil,
        contentType: String? = nil
    ) {
        self.url = url
        self.headers = headers
        self.transport = transport ?? URLSessionHTTPTransport()
        self.contentType = contentType
    }

    public func length() async throws -> Int64 {
        if let cachedLength { return cachedLength }
        let response = try await transport.head(url, headers: headers)
        guard let raw = response.header("content-length"),
              let parsed = Int64(raw) else {
            throw FileBridgeError("Remote did not return Content-Length: \(url)")
        }
        cachedLength = parsed
        return parsed
    }

    public func read(offset: Int64, length: Int) async throws -> Data {
        guard length > 0 else { return Data() }
        var reqHeaders = headers
        reqHeaders["Range"] = "bytes=\(offset)-\(offset + Int64(length) - 1)"
        let response = try await transport.get(url, headers: reqHeaders)
        guard response.statusCode < 300 else {
            throw FileBridgeError("Range read failed HTTP \(response.statusCode): \(url)")
        }
        return response.body
    }

    public func close() async {}
}

public struct FileBridgeError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { "FileBridgeError: \(message)" }
}
