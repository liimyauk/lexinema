import Foundation

/// Consumer-side HTTP Range client for reading from `FileBridgeServer` or any HTTP endpoint
/// (port of `lib/sources/remote_files/remote_file_client.dart`).
public final class RemoteFileClient: Sendable {
    private let transport: any HTTPTransport

    public init(transport: (any HTTPTransport)? = nil) {
        self.transport = transport ?? URLSessionHTTPTransport()
    }

    /// Probes content length via `HEAD`.
    public func length(url: URL, headers: [String: String] = [:]) async throws -> Int64? {
        let res = try await transport.head(url, headers: headers)
        guard let raw = res.header("content-length") else { return nil }
        return Int64(raw)
    }

    /// Reads `length` bytes starting at `offset` via HTTP `Range`.
    public func readRange(
        url: URL,
        offset: Int64,
        length: Int,
        headers: [String: String] = [:]
    ) async throws -> Data {
        var reqHeaders = headers
        reqHeaders["Range"] = "bytes=\(offset)-\(offset + Int64(length) - 1)"
        let res = try await transport.get(url, headers: reqHeaders)
        guard res.statusCode < 300 else {
            throw FileBridgeError("Range read failed HTTP \(res.statusCode): \(url)")
        }
        return res.body
    }
}
