import Foundation
import Network

/// Standard ONC RPC program numbers.
public enum RpcProgram {
    public static let portmap: UInt32 = 100_000
    public static let nfs: UInt32 = 100_003
    public static let mountd: UInt32 = 100_005
}

/// RPC authentication flavor.
public enum RpcAuthFlavor: UInt32, Sendable, Equatable {
    case none = 0
    case unix = 1
    case short = 2
    case dh = 3
}

/// AUTH_SYS credential payload.
public struct RpcSysAuth: Sendable, Equatable {
    public let stamp: UInt32
    public let machineName: String
    public let uid: UInt32
    public let gid: UInt32
    public let gids: [UInt32]

    public init(
        stamp: UInt32,
        machineName: String,
        uid: UInt32,
        gid: UInt32,
        gids: [UInt32] = []
    ) {
        self.stamp = stamp
        self.machineName = machineName
        self.uid = uid
        self.gid = gid
        self.gids = gids
    }
}

public struct RpcException: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { "RpcException: \(message)" }
}

/// Transport sending one complete RPC record and receiving one reply record (without framing markers).
public protocol RpcTransport: Sendable {
    func exchange(_ request: [UInt8]) async throws -> [UInt8]
    func exchangeData(_ request: Data) async throws -> Data
    func close() async
}

public extension RpcTransport {
    func exchangeData(_ request: Data) async throws -> Data {
        Data(try await exchange(Array(request)))
    }
}

/// TCP ONC-RPC transport using RFC 5531 Record Marking (`NWConnection`).
public actor TcpRpcTransport: RpcTransport {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var buffer = Data()
    private var bufferOffset = 0
    private var started = false
    private var closed = false

    public init(host: String, port: Int) {
        let nwHost = NWEndpoint.Host(host)
        let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? NWEndpoint.Port(rawValue: 111)!
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        self.connection = NWConnection(host: nwHost, port: nwPort, using: NWParameters(tls: nil, tcp: tcp))
        self.queue = DispatchQueue(label: "lexinema.rpc.\(UUID().uuidString)")
    }

    private func ensureConnected() async throws {
        if started { return }
        started = true
        let conn = self.connection
        let q = self.queue
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            final class Box: @unchecked Sendable {
                private let lock = NSLock()
                private var done = false
                func run(_ fn: () -> Void) {
                    lock.lock(); defer { lock.unlock() }
                    guard !done else { return }
                    done = true
                    fn()
                }
            }
            let box = Box()
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: box.run { cont.resume() }
                case .failed(let e): box.run { cont.resume(throwing: RpcException("RPC connect failed: \(e)")) }
                case .cancelled: box.run { cont.resume(throwing: RpcException("RPC connection cancelled")) }
                default: break
                }
            }
            conn.start(queue: q)
        }
    }

    public func exchange(_ request: [UInt8]) async throws -> [UInt8] {
        Array(try await exchangeData(Data(request)))
    }

    public func exchangeData(_ request: Data) async throws -> Data {
        try await ensureConnected()
        try await sendAll(Self.frameData(request))
        return try await readRecordData()
    }

    public func close() async {
        guard !closed else { return }
        closed = true
        connection.cancel()
    }

    /// Wraps a payload in a single final RFC 5531 record-marking fragment.
    public static func frame(_ payload: [UInt8]) -> Data {
        let marker = UInt32(0x8000_0000) | UInt32(payload.count)
        var out = Data(capacity: 4 + payload.count)
        out.append(UInt8((marker >> 24) & 0xFF))
        out.append(UInt8((marker >> 16) & 0xFF))
        out.append(UInt8((marker >> 8) & 0xFF))
        out.append(UInt8(marker & 0xFF))
        out.append(contentsOf: payload)
        return out
    }

    /// Wraps a `Data` payload in a single final RFC 5531 record-marking fragment.
    private static func frameData(_ payload: Data) -> Data {
        let marker = UInt32(0x8000_0000) | UInt32(payload.count)
        var out = Data(capacity: 4 + payload.count)
        out.append(UInt8((marker >> 24) & 0xFF))
        out.append(UInt8((marker >> 16) & 0xFF))
        out.append(UInt8((marker >> 8) & 0xFF))
        out.append(UInt8(marker & 0xFF))
        out.append(payload)
        return out
    }

    /// Parses one or more RFC 5531 record-marking fragments from raw bytes.
    public static func unframe(_ framed: [UInt8]) throws -> [UInt8] {
        var offset = 0
        var out: [UInt8] = []
        while true {
            guard offset + 4 <= framed.count else {
                throw RpcException("Truncated RPC record marking header")
            }
            let marker = (UInt32(framed[offset]) << 24)
                | (UInt32(framed[offset + 1]) << 16)
                | (UInt32(framed[offset + 2]) << 8)
                | UInt32(framed[offset + 3])
            offset += 4
            let last = (marker & 0x8000_0000) != 0
            let length = Int(marker & 0x7FFF_FFFF)
            guard offset + length <= framed.count else {
                throw RpcException("Truncated RPC record fragment")
            }
            if length > 0 {
                out.append(contentsOf: framed[offset..<(offset + length)])
                offset += length
            }
            if last { break }
        }
        return out
    }

    private func readRecordData() async throws -> Data {
        var accumulated: Data?
        while true {
            let marker = try await readU32BE()
            let last = (marker & 0x8000_0000) != 0
            let length = Int(marker & 0x7FFF_FFFF)
            if length > 0 {
                let fragment = try await readExactData(length)
                if accumulated == nil && last {
                    return fragment
                }
                if accumulated == nil {
                    accumulated = fragment
                } else {
                    accumulated!.append(fragment)
                }
            }
            if last { return accumulated ?? Data() }
        }
    }

    private func ensureAvailable(_ count: Int) async throws {
        while (buffer.count - bufferOffset) < count {
            if bufferOffset > 0 {
                if bufferOffset == buffer.count {
                    buffer.removeAll(keepingCapacity: true)
                    bufferOffset = 0
                } else if bufferOffset >= 64 * 1024 {
                    buffer = Data(buffer[(buffer.startIndex + bufferOffset)...])
                    bufferOffset = 0
                }
            }
            let chunk = try await receiveChunk()
            guard let chunk, !chunk.isEmpty else {
                throw RpcException("Connection closed before full RPC reply was received")
            }
            buffer.append(chunk)
        }
    }

    private func readU32BE() async throws -> UInt32 {
        try await ensureAvailable(4)
        let i = buffer.startIndex + bufferOffset
        let marker = (UInt32(buffer[i]) << 24)
            | (UInt32(buffer[i + 1]) << 16)
            | (UInt32(buffer[i + 2]) << 8)
            | UInt32(buffer[i + 3])
        bufferOffset += 4
        if bufferOffset == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            bufferOffset = 0
        }
        return marker
    }

    private func sendAll(_ data: Data) async throws {
        let conn = self.connection
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: RpcException("RPC send error: \(error)"))
                } else {
                    cont.resume()
                }
            })
        }
    }

    private func readExactData(_ count: Int) async throws -> Data {
        guard count > 0 else { return Data() }
        try await ensureAvailable(count)
        let available = buffer.count - bufferOffset
        if bufferOffset == 0 && count == available {
            let out = buffer
            buffer = Data()
            return out
        }
        let start = buffer.startIndex + bufferOffset
        let out = buffer.subdata(in: start..<(start + count))
        bufferOffset += count
        if bufferOffset == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            bufferOffset = 0
        } else if bufferOffset >= 64 * 1024 {
            buffer = Data(buffer[(buffer.startIndex + bufferOffset)...])
            bufferOffset = 0
        }
        return out
    }

    private func receiveChunk() async throws -> Data? {
        let conn = self.connection
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data?, Error>) in
            conn.receive(minimumIncompleteLength: 1, maximumLength: 512 * 1024) { content, _, isComplete, error in
                if let error {
                    cont.resume(throwing: RpcException("RPC receive error: \(error)"))
                } else if content == nil && isComplete {
                    cont.resume(returning: nil)
                } else {
                    cont.resume(returning: content)
                }
            }
        }
    }
}

/// In-memory `RpcTransport` for offline unit tests.
public actor MemoryRpcTransport: RpcTransport {
    private let handler: @Sendable ([UInt8]) async throws -> [UInt8]
    private(set) public var callCount: Int = 0
    private(set) public var requests: [[UInt8]] = []
    private(set) public var closed: Bool = false

    public init(handler: @escaping @Sendable ([UInt8]) async throws -> [UInt8]) {
        self.handler = handler
    }

    public func exchange(_ request: [UInt8]) async throws -> [UInt8] {
        callCount += 1
        requests.append(request)
        return try await handler(request)
    }

    public func close() async {
        closed = true
    }
}

/// ONC RPC v2 client supporting `AUTH_NONE` and `AUTH_SYS` credentials.
public actor OncRpcClient {
    public let transport: any RpcTransport
    public let authFlavor: RpcAuthFlavor
    public let sysAuth: RpcSysAuth?
    private var xid: UInt32

    public static let msgCall: UInt32 = 0
    public static let msgReply: UInt32 = 1
    public static let msgAccepted: UInt32 = 0
    public static let msgDenied: UInt32 = 1
    public static let success: UInt32 = 0

    public init(
        transport: any RpcTransport,
        authFlavor: RpcAuthFlavor = .unix,
        sysAuth: RpcSysAuth? = nil,
        xidSeed: UInt32? = nil
    ) {
        self.transport = transport
        self.authFlavor = authFlavor
        self.sysAuth = sysAuth
        let seed = xidSeed ?? UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970 * 1000))
        self.xid = seed & 0x7FFF_FFFF
    }

    public var lastXid: UInt32 { xid }

    public func call(
        program: UInt32,
        version: UInt32,
        procedure: UInt32,
        args: [UInt8] = []
    ) async throws -> XdrReader {
        let currentXid = nextXid()
        var writer = XdrWriter()
        writer.u32(currentXid)
        writer.u32(Self.msgCall)
        writer.u32(2) // rpcvers
        writer.u32(program)
        writer.u32(version)
        writer.u32(procedure)
        writer.u32(authFlavor.rawValue)
        writer.opaque(authBody())
        writer.u32(RpcAuthFlavor.none.rawValue)
        writer.opaque([])
        if !args.isEmpty {
            writer.fixedOpaque(args)
        }

        let response = try await transport.exchangeData(Data(writer.bytes))
        var reader = XdrReader(data: response)
        let replyXid = try reader.u32()
        guard replyXid == currentXid else {
            throw RpcException("XID mismatch: expected \(currentXid), got \(replyXid)")
        }
        let type = try reader.u32()
        guard type == Self.msgReply else {
            throw RpcException("Not an RPC reply (msg_type=\(type))")
        }
        let stat = try reader.u32()
        if stat == Self.msgDenied {
            let rejectStat = try reader.u32()
            throw RpcException("RPC denied (reject_stat=\(rejectStat))")
        }
        guard stat == Self.msgAccepted else {
            throw RpcException("Unknown reply_stat=\(stat)")
        }
        // Verifier: flavor + body
        _ = try reader.u32()
        _ = try reader.opaque()
        let acceptStat = try reader.u32()
        guard acceptStat == Self.success else {
            throw RpcException("RPC accept_stat=\(acceptStat)")
        }
        return reader
    }

    private func nextXid() -> UInt32 {
        var next = (xid &+ 1) & 0x7FFF_FFFF
        if next == 0 { next = 1 }
        xid = next
        return next
    }

    private func authBody() -> [UInt8] {
        guard authFlavor == .unix, let auth = sysAuth else { return [] }
        var writer = XdrWriter()
        writer.u32(auth.stamp)
        writer.string(auth.machineName)
        writer.u32(auth.uid)
        writer.u32(auth.gid)
        writer.array(auth.gids) { w, g in w.u32(g) }
        return writer.bytes
    }
}

/// RPC Portmapper client (`program=100000`, `version=2`, `PMAPPROC_GETPORT=3`).
public struct RpcPortMapper: Sendable {
    public let client: OncRpcClient

    public init(client: OncRpcClient) {
        self.client = client
    }

    public func tcpPort(program: UInt32, version: UInt32) async throws -> Int {
        try await port(program: program, version: version, protocolNumber: 6)
    }

    public func port(program: UInt32, version: UInt32, protocolNumber: UInt32) async throws -> Int {
        var w = XdrWriter()
        w.u32(program)
        w.u32(version)
        w.u32(protocolNumber)
        w.u32(0)
        var reader = try await client.call(
            program: RpcProgram.portmap,
            version: 2,
            procedure: 3,
            args: w.bytes
        )
        return Int(try reader.u32())
    }
}
