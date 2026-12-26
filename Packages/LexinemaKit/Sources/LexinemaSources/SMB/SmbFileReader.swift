import Foundation

/// Random-access `RemoteFileReader` backed by `SmbClient.read`.
public final class SmbFileReader: RemoteFileReader, Sendable {
    public let client: SmbClient
    public let fileId: Smb2FileId
    public let size: Int64
    /// Per-request read size (clamped to server `maxReadSize`, default 1 MiB).
    public let chunkSize: Int
    public var contentType: String? { nil }

    public init(
        client: SmbClient,
        fileId: Smb2FileId,
        size: Int64,
        chunkSize: Int = 1 << 20
    ) {
        self.client = client
        self.fileId = fileId
        self.size = size
        self.chunkSize = max(1, chunkSize)
    }

    public func length() async throws -> Int64 {
        size
    }

    public func read(offset: Int64, length: Int) async throws -> Data {
        guard length > 0, offset >= 0 else { return Data() }
        var out = Data()
        out.reserveCapacity(length)
        var position = UInt64(offset)
        var remaining = length
        while remaining > 0 {
            let count = min(remaining, chunkSize)
            let result = try await client.readData(fileId: fileId, offset: position, length: UInt32(count))
            if result.data.isEmpty { break }
            out.append(result.data)
            position += UInt64(result.data.count)
            remaining -= result.data.count
            if result.dataRemaining == 0 && result.data.count < count {
                break
            }
        }
        return out
    }

    public func close() async {
        try? await client.closeHandle(fileId)
    }
}
