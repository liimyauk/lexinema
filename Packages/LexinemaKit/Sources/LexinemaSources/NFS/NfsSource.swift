import Foundation
import LexinemaCore

/// NFSv3 media source with handle caching and `FSINFO` `rtmax` negotiation.
/// Port of `lib/sources/nfs/nfs_source.dart`.
public actor NfsSource: MediaSource {
    public nonisolated let config: SourceConfig
    public nonisolated let log: AppLog?
    public nonisolated let subsystem: String
    private let bridge: FileBridgeServer?

    private static let maxCachedHandles = 512

    private var activeClient: NfsClient?
    private var handles: [String: NfsFileHandle] = [:]
    private var handleOrder: [String] = []
    private var mounted = false
    private var rtmax: Int?
    private var fsinfoTried = false

    public init(
        config: SourceConfig,
        client: NfsClient? = nil,
        bridge: FileBridgeServer? = nil,
        log: AppLog? = nil,
        subsystem: String = "lexinema.source.nfs"
    ) {
        self.config = config
        self.activeClient = client
        self.bridge = bridge
        self.log = log
        self.subsystem = subsystem
    }

    public nonisolated var host: String {
        let raw = config.address.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colon = raw.lastIndex(of: ":"), colon > raw.startIndex, !raw.contains("[") {
            return String(raw[..<colon])
        }
        return raw
    }

    public nonisolated var rpcbindPort: Int {
        let raw = config.address.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colon = raw.lastIndex(of: ":"), colon > raw.startIndex {
            if let port = Int(raw[raw.index(after: colon)...]), port > 0 {
                return port
            }
        }
        return 111
    }

    public nonisolated var exportPath: String {
        let value = config.extra["export"] ?? "/"
        return value.isEmpty ? "/" : value
    }

    public nonisolated var sysAuth: RpcSysAuth {
        RpcSysAuth(
            stamp: UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970)),
            machineName: "lexinema",
            uid: UInt32(config.extra["uid"] ?? "0") ?? 0,
            gid: UInt32(config.extra["gid"] ?? "0") ?? 0
        )
    }

    private func effectiveChunkSize() -> Int {
        let maxChunk = 1 << 20
        if let rtmax, rtmax > 0 && rtmax < maxChunk {
            return rtmax
        }
        return maxChunk
    }

    private func ensureClient() async throws -> NfsClient {
        if let activeClient { return activeClient }
        let pmapTransport = TcpRpcTransport(host: host, port: rpcbindPort)
        let mountPort: Int
        let nfsPort: Int
        do {
            let pmapClient = OncRpcClient(transport: pmapTransport, authFlavor: .none, sysAuth: sysAuth)
            let pmap = RpcPortMapper(client: pmapClient)
            mountPort = try await pmap.tcpPort(program: RpcProgram.mountd, version: NfsClient.mountVersion)
            nfsPort = try await pmap.tcpPort(program: RpcProgram.nfs, version: NfsClient.nfsVersion)
        } catch {
            await pmapTransport.close()
            throw error
        }
        await pmapTransport.close()

        guard mountPort > 0 && nfsPort > 0 else {
            throw NfsException("NFS/mountd not registered on \(host) (mount=\(mountPort) nfs=\(nfsPort))")
        }
        let nfsTransport = TcpRpcTransport(host: host, port: nfsPort)
        let mountTransport = TcpRpcTransport(host: host, port: mountPort)
        let created = NfsClient(
            nfsRpc: OncRpcClient(transport: nfsTransport, authFlavor: .unix, sysAuth: sysAuth),
            mountRpc: OncRpcClient(transport: mountTransport, authFlavor: .unix, sysAuth: sysAuth)
        )
        activeClient = created
        return created
    }

    private func ensureMounted() async throws -> NfsClient {
        let client = try await ensureClient()
        if !mounted {
            handles[""] = try await client.mount(exportPath)
            mounted = true
            log?.info(subsystem, "mount=\(exportPath)")
        }
        return client
    }

    private func cacheHandle(_ key: String, _ handle: NfsFileHandle) {
        if key.isEmpty {
            handles[""] = handle
            return
        }
        if handles[key] != nil {
            handles[key] = handle
            if let idx = handleOrder.firstIndex(of: key) {
                handleOrder.remove(at: idx)
            }
            handleOrder.append(key)
            return
        }
        handles[key] = handle
        handleOrder.append(key)
        while handleOrder.count > Self.maxCachedHandles {
            let oldest = handleOrder.removeFirst()
            handles.removeValue(forKey: oldest)
        }
    }

    private func touchHandle(_ key: String) {
        guard !key.isEmpty, let idx = handleOrder.firstIndex(of: key) else { return }
        handleOrder.remove(at: idx)
        handleOrder.append(key)
    }

    /// Resolves a logical path into an `NfsFileHandle` by walking `LOOKUP` segment-by-segment with caching.
    public func handleFor(_ path: String) async throws -> NfsFileHandle {
        let client = try await ensureMounted()
        let normalized = Self.normalize(path)
        if let cached = handles[normalized] {
            touchHandle(normalized)
            return cached
        }
        guard var current = handles[""] else {
            throw NfsException("Root handle missing after mount")
        }
        var prefix = ""
        for segment in normalized.split(separator: "/", omittingEmptySubsequences: true) {
            let seg = String(segment)
            let result = try await client.lookup(dir: current, name: seg)
            current = result.handle
            prefix = prefix.isEmpty ? seg : "\(prefix)/\(seg)"
            cacheHandle(prefix, current)
        }
        cacheHandle(normalized, current)
        return current
    }

    public func list(_ path: String) async throws -> [RemoteEntry] {
        let client = try await ensureMounted()
        let dir = try await handleFor(path)
        let listing = try await client.readdirplus(dir: dir)
        let base = Self.normalize(path)
        var entries: [RemoteEntry] = []
        for entry in listing.entries {
            if entry.name == "." || entry.name == ".." { continue }
            let full = base.isEmpty ? entry.name : "\(base)/\(entry.name)"
            if let fh = entry.handle {
                cacheHandle(full, fh)
            }
            entries.append(RemoteEntry(
                path: full,
                name: entry.name,
                isDir: entry.isDirectory,
                size: entry.isDirectory ? nil : entry.attributes.map { Int($0.size) }
            ))
        }
        entries.sort(by: LocalSource.sortEntries)
        return entries
    }

    public func openEntry(_ entry: RemoteEntry) async throws -> StreamTarget {
        let client = try await ensureMounted()
        let handle = try await handleFor(entry.path)
        if !fsinfoTried {
            fsinfoTried = true
            let rootHandle = handles[""] ?? handle
            if let info = try? await client.fsinfo(handle: rootHandle), info.rtmax > 0 {
                rtmax = Int(info.rtmax)
            }
        }
        guard let server = bridge else {
            throw NfsException("NFS playback requires a FileBridgeServer")
        }
        if !(await server.isRunning) {
            try await server.start()
        }
        let reader = NfsFileReader(
            client: client,
            handle: handle,
            chunkSize: effectiveChunkSize()
        )
        let name = URL(fileURLWithPath: entry.path).lastPathComponent
        let url = await server.register(reader, name: name)
        log?.info(subsystem, "bridged \(entry.path)")
        return StreamTarget(url: url)
    }

    public func close() async {
        guard let client = activeClient else { return }
        activeClient = nil
        mounted = false
        rtmax = nil
        fsinfoTried = false
        handles.removeAll()
        handleOrder.removeAll()
        await client.nfsRpc.transport.close()
        await client.mountRpc?.transport.close()
    }

    private static func normalize(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        let parts = trimmed
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
        var stack: [String] = []
        for part in parts {
            let s = String(part)
            if s == "." { continue }
            if s == ".." {
                if !stack.isEmpty { stack.removeLast() }
            } else {
                stack.append(s)
            }
        }
        return stack.joined(separator: "/")
    }
}
