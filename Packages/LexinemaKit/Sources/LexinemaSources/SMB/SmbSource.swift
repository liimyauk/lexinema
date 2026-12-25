import Foundation
import LexinemaCore

/// Zero-mount pure Swift SMB2/3 media source (port of `lib/sources/smb/smb_source.dart`).
public actor SmbSource: MediaSource {
    public nonisolated let config: SourceConfig
    public nonisolated let log: AppLog?
    public nonisolated let subsystem: String
    private let bridge: FileBridgeServer?
    private let transportFactory: (@Sendable () async throws -> any SmbTransport)?
    private var activeClient: SmbClient?
    private var connected = false

    public init(
        config: SourceConfig,
        client: SmbClient? = nil,
        transportFactory: (@Sendable () async throws -> any SmbTransport)? = nil,
        bridge: FileBridgeServer? = nil,
        log: AppLog? = nil,
        subsystem: String = "lexinema.source.smb"
    ) {
        self.config = config
        self.activeClient = client
        self.transportFactory = transportFactory
        self.bridge = bridge
        self.log = log
        self.subsystem = subsystem
    }

    public nonisolated var host: String { config.address.trimmingCharacters(in: .whitespacesAndNewlines) }
    public nonisolated var share: String { config.extra["share"] ?? "share" }
    public nonisolated var domain: String { config.extra["domain"] ?? "" }
    public nonisolated var port: Int { Int(config.extra["port"] ?? "445") ?? 445 }

    public var client: SmbClient? { activeClient }

    private func ensureClient() async throws -> SmbClient {
        if let activeClient { return activeClient }
        let transport: any SmbTransport
        if let factory = transportFactory {
            transport = try await factory()
        } else {
            transport = TcpSmbTransport(host: host, port: port)
        }
        let created = SmbClient(
            transport: transport,
            host: host,
            share: share,
            username: config.username.isEmpty ? "guest" : config.username,
            password: config.password,
            domain: domain
        )
        activeClient = created
        return created
    }

    private func ensureConnected() async throws -> SmbClient {
        let client = try await ensureClient()
        if !connected {
            try await client.connect()
            connected = true
        }
        return client
    }

    public func list(_ path: String) async throws -> [RemoteEntry] {
        let client = try await ensureConnected()
        let normalized = Self.normalize(path)
        let created = try await client.open(
            normalized,
            desiredAccess: Smb2Access.fileListDirectory,
            shareAccess: Smb2Share.read | Smb2Share.write,
            createDisposition: Smb2Disposition.open,
            createOptions: Smb2CreateOptions.directoryFile
        )
        defer {
            Task { try? await client.closeHandle(created.fileId) }
        }
        let entries = try await client.queryDirectory(fileId: created.fileId)
        return entries.map { e in
            RemoteEntry(
                path: normalized.isEmpty ? e.name : "\(normalized)/\(e.name)",
                name: e.name,
                isDir: e.isDirectory,
                size: e.isDirectory ? nil : Int(e.size)
            )
        }
    }

    public func openEntry(_ entry: RemoteEntry) async throws -> StreamTarget {
        guard let server = bridge else {
            throw SmbException("SMB playback requires a FileBridgeServer")
        }
        let client = try await ensureConnected()
        let normalized = Self.normalize(entry.path)
        let created = try await client.open(
            normalized,
            desiredAccess: Smb2Access.genericRead,
            shareAccess: Smb2Share.read,
            createDisposition: Smb2Disposition.open,
            createOptions: Smb2CreateOptions.nonDirectoryFile
        )
        if !(await server.isRunning) {
            do {
                try await server.start()
            } catch {
                try? await client.closeHandle(created.fileId)
                throw error
            }
        }
        let negotiatedMax = Int(await client.negotiate?.maxReadSize ?? 0)
        let maxChunk = 1 << 20
        let chunkSize = (negotiatedMax > 0 && negotiatedMax < maxChunk) ? negotiatedMax : maxChunk
        let reader = SmbFileReader(
            client: client,
            fileId: created.fileId,
            size: Int64(created.endOfFile),
            chunkSize: chunkSize
        )
        let name = URL(fileURLWithPath: entry.path).lastPathComponent
        let url = await server.register(reader, name: name)
        log?.info(subsystem, "bridged \(entry.path)")
        return StreamTarget(url: url)
    }

    public func close() async {
        guard let client = activeClient else { return }
        activeClient = nil
        connected = false
        do {
            try await client.disconnectTree()
        } catch {
            log?.warn(subsystem, "Failed to close the SMB connection")
        }
        do {
            try await client.logoff()
        } catch {
            log?.warn(subsystem, "Failed to close the SMB connection")
        }
        await client.transport.close()
    }

    private static func normalize(_ path: String) -> String {
        var out = path.replacingOccurrences(of: "\\", with: "/")
        while out.hasPrefix("/") {
            out.removeFirst()
        }
        return out
    }
}
