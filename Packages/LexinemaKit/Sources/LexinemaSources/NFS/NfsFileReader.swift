import Foundation

/// Random-access `RemoteFileReader` backed by `NfsClient.read`.
public actor NfsFileReader: RemoteFileReader {
    public let client: NfsClient
    public let handle: NfsFileHandle
    public let chunkSize: Int
    public nonisolated var contentType: String? { nil }
    private var cachedLength: Int64?

    public init(
        client: NfsClient,
        handle: NfsFileHandle,
        chunkSize: Int = 1 << 20
    ) {
        self.client = client
        self.handle = handle
        self.chunkSize = max(1, chunkSize)
    }

    public func length() async throws -> Int64 {
        if let cachedLength { return cachedLength }
        let attrs = try await client.getattr(handle)
        let size = Int64(attrs.size)
        cachedLength = size
        return size
    }

    public func read(offset: Int64, length: Int) async throws -> Data {
        guard length > 0, offset >= 0 else { return Data() }
        var out = Data()
        out.reserveCapacity(length)
        var position = UInt64(offset)
        var remaining = length
        while remaining > 0 {
            let count = min(remaining, chunkSize)
            let result = try await client.read(handle: handle, offset: position, count: UInt32(count))
            if result.data.isEmpty { break }
            out.append(contentsOf: result.data)
            position += UInt64(result.data.count)
            remaining -= result.data.count
            if result.eof { break }
        }
        return out
    }

    public func close() async {
        // NFSv3 is stateless; no handle close RPC required.
    }
}
