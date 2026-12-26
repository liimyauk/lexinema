import Foundation
import CryptoKit
import Network
import Security
import LexinemaCore

// MARK: - SMB2/3 constants & models

public enum Smb2Command {
    public static let negotiate: UInt16 = 0x0000
    public static let sessionSetup: UInt16 = 0x0001
    public static let logoff: UInt16 = 0x0002
    public static let treeConnect: UInt16 = 0x0003
    public static let treeDisconnect: UInt16 = 0x0004
    public static let create: UInt16 = 0x0005
    public static let close: UInt16 = 0x0006
    public static let read: UInt16 = 0x0008
    public static let write: UInt16 = 0x0009
    public static let queryDirectory: UInt16 = 0x000E
}

public enum SmbDialect {
    public static let smb202: UInt16 = 0x0202
    public static let smb210: UInt16 = 0x0210
    public static let smb300: UInt16 = 0x0300
    public static let smb302: UInt16 = 0x0302
    public static let smb311: UInt16 = 0x0311

    public static let supported: [UInt16] = [smb202, smb210, smb300, smb302, smb311]

    public static func name(_ dialect: UInt16) -> String {
        switch dialect {
        case smb202: return "SMB 2.0.2"
        case smb210: return "SMB 2.1"
        case smb300: return "SMB 3.0"
        case smb302: return "SMB 3.0.2"
        case smb311: return "SMB 3.1.1"
        default: return "Unknown dialect"
        }
    }
}

public enum Smb2Status {
    public static let success: UInt32 = 0x0000_0000
    public static let moreProcessingRequired: UInt32 = 0xC000_0016
    public static let logonFailure: UInt32 = 0xC000_006D
    public static let statusNotFound: UInt32 = 0xC000_0034
    public static let statusEndOfFile: UInt32 = 0xC000_0011
    public static let noMoreFiles: UInt32 = 0x8000_0006

    public static func describe(_ status: UInt32) -> String {
        switch status {
        case success: return "SUCCESS"
        case moreProcessingRequired: return "STATUS_MORE_PROCESSING_REQUIRED"
        case logonFailure: return "STATUS_LOGON_FAILURE"
        case statusNotFound: return "STATUS_OBJECT_NAME_NOT_FOUND"
        case statusEndOfFile: return "STATUS_END_OF_FILE"
        case noMoreFiles: return "STATUS_NO_MORE_FILES"
        default: return String(format: "0x%08x", status)
        }
    }
}

public enum Smb2Access {
    public static let genericRead: UInt32 = 0x8000_0000
    public static let genericWrite: UInt32 = 0x4000_0000
    public static let fileReadData: UInt32 = 0x0000_0001
    public static let fileListDirectory: UInt32 = 0x0000_0001
}

public enum Smb2Share {
    public static let read: UInt32 = 0x0000_0001
    public static let write: UInt32 = 0x0000_0002
    public static let delete: UInt32 = 0x0000_0004
}

public enum Smb2Disposition {
    public static let open: UInt32 = 0x0000_0001
    public static let create: UInt32 = 0x0000_0002
    public static let openIf: UInt32 = 0x0000_0003
}

public enum Smb2CreateOptions {
    public static let directoryFile: UInt32 = 0x0000_0001
    public static let nonDirectoryFile: UInt32 = 0x0000_0040
}

public enum Smb2Capabilities {
    public static let largeMtu: UInt32 = 0x0000_0004
}

public struct Smb2FileId: Sendable, Equatable, Hashable {
    public let persistent: UInt64
    public let volatile: UInt64

    public init(persistent: UInt64, volatile: UInt64) {
        self.persistent = persistent
        self.volatile = volatile
    }

    public func encode() -> [UInt8] {
        NtlmAuth.le64(persistent) + NtlmAuth.le64(volatile)
    }
}

public struct Smb2NegotiateResult: Sendable, Equatable {
    public let dialect: UInt16
    public let securityMode: UInt16
    public let capabilities: UInt32
    public let maxReadSize: UInt32
    public let maxWriteSize: UInt32
    public let securityBlob: [UInt8]

    public var dialectName: String { SmbDialect.name(dialect) }
    public var requiresSigning: Bool { (securityMode & 1) != 0 }
}

public struct Smb2SessionSetupResult: Sendable, Equatable {
    public let sessionFlags: UInt16
    public let token: [UInt8]
}

public struct Smb2TreeConnectResult: Sendable, Equatable {
    public let shareType: UInt8
    public let shareFlags: UInt32
    public let capabilities: UInt32
    public let maximalAccess: UInt32
}

public struct Smb2CreateResult: Sendable, Equatable {
    public let oplockLevel: UInt8
    public let createAction: UInt32
    public let endOfFile: UInt64
    public let fileAttributes: UInt32
    public let persistentFileId: UInt64
    public let volatileFileId: UInt64

    public var fileId: Smb2FileId {
        Smb2FileId(persistent: persistentFileId, volatile: volatileFileId)
    }
}

public struct Smb2ReadResult: Sendable, Equatable {
    public let data: [UInt8]
    public let dataRemaining: UInt32
    public let dataLength: UInt32

    public var isEmpty: Bool { data.isEmpty }
}

public struct SmbDirectoryEntry: Sendable, Equatable {
    public let name: String
    public let isDirectory: Bool
    public let size: UInt64
    public let attributes: UInt32

    public init(name: String, isDirectory: Bool, size: UInt64, attributes: UInt32) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.attributes = attributes
    }
}

public struct SmbException: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { "SmbException: \(message)" }
}

// MARK: - SMB2 Header & Wire Codec

public struct Smb2Header: Sendable, Equatable {
    public static let size = 64
    public static let protocolId: [UInt8] = [0xFE, 0x53, 0x4D, 0x42] // "\xFESMB"
    public static let flagServerToRedir: UInt32 = 0x0000_0001
    public static let flagSigned: UInt32 = 0x0000_0008

    public var command: UInt16
    public var status: UInt32
    public var flags: UInt32
    public var messageId: UInt64
    public var treeId: UInt32
    public var sessionId: UInt64
    public var creditCharge: UInt16
    public var creditRequest: UInt16
    public var signature: [UInt8]?

    public init(
        command: UInt16,
        status: UInt32 = 0,
        flags: UInt32 = 0,
        messageId: UInt64 = 0,
        treeId: UInt32 = 0,
        sessionId: UInt64 = 0,
        creditCharge: UInt16 = 1,
        creditRequest: UInt16 = 1,
        signature: [UInt8]? = nil
    ) {
        self.command = command
        self.status = status
        self.flags = flags
        self.messageId = messageId
        self.treeId = treeId
        self.sessionId = sessionId
        self.creditCharge = creditCharge
        self.creditRequest = creditRequest
        self.signature = signature
    }

    /// Computes MS-SMB2 §3.1.5.2 CreditCharge for a payload length (64 KiB units).
    public static func creditCharge(forByteLength length: Int) -> UInt16 {
        guard length > 0 else { return 1 }
        let units = (UInt64(length) + 65_535) / 65_536
        return UInt16(min(UInt64(UInt16.max), max(1, units)))
    }

    public var isResponse: Bool { (flags & Self.flagServerToRedir) != 0 }

    public func encode() -> [UInt8] {
        var out = [UInt8](repeating: 0, count: Self.size)
        out[0] = Self.protocolId[0]
        out[1] = Self.protocolId[1]
        out[2] = Self.protocolId[2]
        out[3] = Self.protocolId[3]
        writeU16(&out, 4, 64)
        writeU16(&out, 6, creditCharge)
        writeU32(&out, 8, status)
        writeU16(&out, 12, command)
        writeU16(&out, 14, creditRequest)
        writeU32(&out, 16, flags)
        writeU32(&out, 20, 0) // NextCommand
        writeU64(&out, 24, messageId)
        writeU32(&out, 32, 0) // Reserved / AsyncId
        writeU32(&out, 36, treeId)
        writeU64(&out, 40, sessionId)
        if let signature, signature.count == 16 {
            out.replaceSubrange(48..<64, with: signature)
        }
        return out
    }

    public static func parse(_ bytes: [UInt8]) throws -> Smb2Header {
        guard bytes.count >= size else {
            throw SmbException("SMB2 message too short")
        }
        guard bytes[0] == protocolId[0],
              bytes[1] == protocolId[1],
              bytes[2] == protocolId[2],
              bytes[3] == protocolId[3] else {
            throw SmbException("Invalid SMB2 protocol identifier")
        }
        let structureSize = readU16(bytes, 4)
        guard structureSize == 64 else {
            throw SmbException("Error structureSize should be 64, got \(structureSize)")
        }
        return Smb2Header(
            command: readU16(bytes, 12),
            status: readU32(bytes, 8),
            flags: readU32(bytes, 16),
            messageId: readU64(bytes, 24),
            treeId: readU32(bytes, 36),
            sessionId: readU64(bytes, 40),
            creditCharge: readU16(bytes, 6),
            creditRequest: readU16(bytes, 14),
            signature: Array(bytes[48..<64])
        )
    }

    public static func parse(_ data: Data) throws -> Smb2Header {
        guard data.count >= size else {
            throw SmbException("SMB2 message too short")
        }
        let b = data.startIndex
        guard data[b] == protocolId[0],
              data[b + 1] == protocolId[1],
              data[b + 2] == protocolId[2],
              data[b + 3] == protocolId[3] else {
            throw SmbException("Invalid SMB2 protocol identifier")
        }
        let structureSize = readU16Data(data, b + 4)
        guard structureSize == 64 else {
            throw SmbException("Error structureSize should be 64, got \(structureSize)")
        }
        return Smb2Header(
            command: readU16Data(data, b + 12),
            status: readU32Data(data, b + 8),
            flags: readU32Data(data, b + 16),
            messageId: readU64Data(data, b + 24),
            treeId: readU32Data(data, b + 36),
            sessionId: readU64Data(data, b + 40),
            creditCharge: readU16Data(data, b + 6),
            creditRequest: readU16Data(data, b + 14),
            signature: Array(data[(b + 48)..<(b + 64)])
        )
    }
}

public struct Smb2Writer {
    public private(set) var bytes: [UInt8] = []

    public init() {}

    public mutating func u8(_ v: UInt8) { bytes.append(v) }
    public mutating func u16(_ v: UInt16) { bytes.append(contentsOf: NtlmAuth.le16(v)) }
    public mutating func u32(_ v: UInt32) { bytes.append(contentsOf: NtlmAuth.le32(v)) }
    public mutating func u64(_ v: UInt64) { bytes.append(contentsOf: NtlmAuth.le64(v)) }
    public mutating func append(_ b: [UInt8]) { bytes.append(contentsOf: b) }
    public mutating func zeros(_ count: Int) { bytes.append(contentsOf: repeatElement(0, count: count)) }
    public mutating func utf16(_ s: String) { bytes.append(contentsOf: NtlmAuth.utf16LE(s)) }
}

private func writeU16(_ buf: inout [UInt8], _ o: Int, _ v: UInt16) {
    buf[o] = UInt8(v & 0xFF)
    buf[o + 1] = UInt8((v >> 8) & 0xFF)
}

private func writeU32(_ buf: inout [UInt8], _ o: Int, _ v: UInt32) {
    buf[o] = UInt8(v & 0xFF)
    buf[o + 1] = UInt8((v >> 8) & 0xFF)
    buf[o + 2] = UInt8((v >> 16) & 0xFF)
    buf[o + 3] = UInt8((v >> 24) & 0xFF)
}

private func writeU64(_ buf: inout [UInt8], _ o: Int, _ v: UInt64) {
    for i in 0..<8 {
        buf[o + i] = UInt8((v >> (8 * i)) & 0xFF)
    }
}

private func readU16(_ b: [UInt8], _ o: Int) -> UInt16 {
    UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
}

private func readU32(_ b: [UInt8], _ o: Int) -> UInt32 {
    UInt32(b[o])
        | (UInt32(b[o + 1]) << 8)
        | (UInt32(b[o + 2]) << 16)
        | (UInt32(b[o + 3]) << 24)
}

private func readU64(_ b: [UInt8], _ o: Int) -> UInt64 {
    var result: UInt64 = 0
    for i in 0..<8 {
        result |= UInt64(b[o + i]) << (8 * i)
    }
    return result
}

private func readU16Data(_ d: Data, _ o: Int) -> UInt16 {
    UInt16(d[o]) | (UInt16(d[o + 1]) << 8)
}

private func readU32Data(_ d: Data, _ o: Int) -> UInt32 {
    UInt32(d[o])
        | (UInt32(d[o + 1]) << 8)
        | (UInt32(d[o + 2]) << 16)
        | (UInt32(d[o + 3]) << 24)
}

private func readU64Data(_ d: Data, _ o: Int) -> UInt64 {
    var result: UInt64 = 0
    for i in 0..<8 {
        result |= UInt64(d[o + i]) << (8 * i)
    }
    return result
}

private func bufferAt(_ body: [UInt8], wireOffset: Int, length: Int) -> [UInt8] {
    guard length > 0, wireOffset >= Smb2Header.size else { return [] }
    let start = wireOffset - Smb2Header.size
    guard start + length <= body.count else { return [] }
    return Array(body[start..<(start + length)])
}

public enum Smb2Messages {
    public static func negotiateRequest(dialects: [UInt16] = SmbDialect.supported) -> [UInt8] {
        var w = Smb2Writer()
        w.u16(36) // StructureSize
        w.u16(UInt16(dialects.count))
        w.u16(1) // SecurityMode: signing enabled
        w.u16(0) // Reserved
        w.u32(Smb2Capabilities.largeMtu) // Capabilities: SMB2_GLOBAL_CAP_LARGE_MTU
        w.zeros(16) // ClientGuid
        w.zeros(8) // ClientStartTime
        for d in dialects { w.u16(d) }
        return w.bytes
    }

    public static func parseNegotiate(_ body: [UInt8]) throws -> Smb2NegotiateResult {
        guard body.count >= 60 else {
            throw SmbException("NEGOTIATE response body too short")
        }
        let securityMode = readU16(body, 2)
        let dialect = readU16(body, 4)
        let capabilities = readU32(body, 24)
        let maxRead = readU32(body, 32)
        let maxWrite = readU32(body, 36)
        let secOffset = Int(readU16(body, 56))
        let secLength = Int(readU16(body, 58))
        let securityBlob = bufferAt(body, wireOffset: secOffset, length: secLength)
        return Smb2NegotiateResult(
            dialect: dialect,
            securityMode: securityMode,
            capabilities: capabilities,
            maxReadSize: maxRead,
            maxWriteSize: maxWrite,
            securityBlob: securityBlob
        )
    }

    public static func sessionSetupRequest(token: [UInt8]) -> [UInt8] {
        var w = Smb2Writer()
        w.u16(25) // StructureSize
        w.u8(0) // Flags
        w.u8(1) // SecurityMode: signing enabled
        w.u32(0) // Capabilities
        w.u32(0) // Channel
        w.u16(88) // SecurityBufferOffset (64 header + 24 fixed body)
        w.u16(UInt16(token.count))
        w.u64(0) // PreviousSessionId
        w.append(token)
        return w.bytes
    }

    public static func parseSessionSetup(_ body: [UInt8]) -> Smb2SessionSetupResult {
        guard body.count >= 8 else {
            return Smb2SessionSetupResult(sessionFlags: 0, token: [])
        }
        let sessionFlags = readU16(body, 2)
        let secOffset = Int(readU16(body, 4))
        let secLength = Int(readU16(body, 6))
        return Smb2SessionSetupResult(
            sessionFlags: sessionFlags,
            token: bufferAt(body, wireOffset: secOffset, length: secLength)
        )
    }

    public static func treeConnectRequest(uncPath: String) -> [UInt8] {
        let pathBytes = NtlmAuth.utf16LE(uncPath)
        var w = Smb2Writer()
        w.u16(9) // StructureSize
        w.u16(0) // Reserved
        w.u16(72) // PathOffset (64 header + 8 fixed body)
        w.u16(UInt16(pathBytes.count))
        w.append(pathBytes)
        return w.bytes
    }

    public static func parseTreeConnect(_ body: [UInt8]) throws -> Smb2TreeConnectResult {
        guard body.count >= 16 else {
            throw SmbException("TREE_CONNECT response body too short")
        }
        return Smb2TreeConnectResult(
            shareType: body[2],
            shareFlags: readU32(body, 4),
            capabilities: readU32(body, 8),
            maximalAccess: readU32(body, 12)
        )
    }

    public static func createRequest(
        name: String,
        desiredAccess: UInt32 = Smb2Access.genericRead,
        fileAttributes: UInt32 = 0,
        shareAccess: UInt32 = Smb2Share.read | Smb2Share.delete,
        createDisposition: UInt32 = Smb2Disposition.open,
        createOptions: UInt32 = Smb2CreateOptions.nonDirectoryFile
    ) -> [UInt8] {
        let nameBytes = NtlmAuth.utf16LE(name)
        var w = Smb2Writer()
        w.u16(57) // StructureSize
        w.u8(0) // SecurityFlags
        w.u8(0) // RequestedOplockLevel
        w.u32(2) // ImpersonationLevel: Impersonation
        w.u64(0) // SmbCreateFlags
        w.u64(0) // Reserved
        w.u32(desiredAccess)
        w.u32(fileAttributes)
        w.u32(shareAccess)
        w.u32(createDisposition)
        w.u32(createOptions)
        w.u16(120) // NameOffset (64 header + 56 fixed body)
        w.u16(UInt16(nameBytes.count))
        w.u32(0) // CreateContextsOffset
        w.u32(0) // CreateContextsLength
        w.append(nameBytes)
        return w.bytes
    }

    public static func parseCreate(_ body: [UInt8]) throws -> Smb2CreateResult {
        guard body.count >= 80 else {
            throw SmbException("CREATE response body too short")
        }
        return Smb2CreateResult(
            oplockLevel: body[2],
            createAction: readU32(body, 4),
            endOfFile: readU64(body, 48),
            fileAttributes: readU32(body, 56),
            persistentFileId: readU64(body, 64),
            volatileFileId: readU64(body, 72)
        )
    }

    public static func readRequest(
        fileId: Smb2FileId,
        offset: UInt64,
        length: UInt32,
        minimumCount: UInt32 = 0
    ) -> [UInt8] {
        var w = Smb2Writer()
        w.u16(49) // StructureSize
        w.u8(0) // Padding
        w.u8(0) // Flags
        w.u32(length)
        w.u64(offset)
        w.append(fileId.encode())
        w.u32(minimumCount)
        w.u32(0) // Channel
        w.u32(0) // RemainingBytes
        w.u16(0) // ReadChannelInfoOffset
        w.u16(0) // ReadChannelInfoLength
        return w.bytes
    }

    public static func parseRead(_ body: [UInt8]) throws -> Smb2ReadResult {
        guard body.count >= 16 else {
            throw SmbException("READ response body too short")
        }
        let dataOffset = Int(body[2])
        let dataLength = readU32(body, 4)
        let dataRemaining = readU32(body, 8)
        let data = bufferAt(body, wireOffset: dataOffset, length: Int(dataLength))
        return Smb2ReadResult(data: data, dataRemaining: dataRemaining, dataLength: dataLength)
    }

    static func parseReadData(_ packet: Data) throws -> (data: Data, dataRemaining: UInt32, dataLength: UInt32) {
        let base = packet.startIndex
        let bodyCount = packet.count - Smb2Header.size
        guard bodyCount >= 16 else {
            throw SmbException("READ response body too short")
        }
        let bodyBase = base + Smb2Header.size
        let dataOffset = Int(packet[bodyBase + 2])
        let dataLength = readU32Data(packet, bodyBase + 4)
        let dataRemaining = readU32Data(packet, bodyBase + 8)
        let length = Int(dataLength)
        let slice: Data
        if length > 0 && dataOffset >= Smb2Header.size && dataOffset + length <= packet.count {
            slice = packet[(base + dataOffset)..<(base + dataOffset + length)]
        } else {
            slice = Data()
        }
        return (data: slice, dataRemaining: dataRemaining, dataLength: dataLength)
    }

    public static func queryDirectoryRequest(
        fileId: Smb2FileId,
        pattern: String = "*",
        outputBufferLength: UInt32 = 65_536,
        informationClass: UInt8 = 0x25 // FileIdBothDirectoryInformation
    ) -> [UInt8] {
        let nameBytes = NtlmAuth.utf16LE(pattern)
        var w = Smb2Writer()
        w.u16(33) // StructureSize
        w.u8(informationClass)
        w.u8(0) // Flags
        w.u32(0) // FileIndex
        w.append(fileId.encode())
        w.u16(96) // FileNameOffset (64 header + 32 fixed body)
        w.u16(UInt16(nameBytes.count))
        w.u32(outputBufferLength)
        w.append(nameBytes)
        return w.bytes
    }

    public static func parseQueryDirectory(_ body: [UInt8]) -> [SmbDirectoryEntry] {
        guard body.count >= 8 else { return [] }
        let outOffset = Int(readU16(body, 2))
        let outLength = Int(readU32(body, 4))
        let buffer = bufferAt(body, wireOffset: outOffset, length: outLength)
        guard !buffer.isEmpty else { return [] }

        var entries: [SmbDirectoryEntry] = []
        var offset = 0
        while offset + 102 <= buffer.count {
            let nextEntry = Int(readU32(buffer, offset))
            let size = readU64(buffer, offset + 40)
            let attributes = readU32(buffer, offset + 56)
            let nameLength = Int(readU32(buffer, offset + 60))
            let nameStart = offset + 102
            guard nameStart + nameLength <= buffer.count else { break }
            let name = NtlmAuth.utf16LEDecode(Array(buffer[nameStart..<(nameStart + nameLength)]))
            if name != "." && name != ".." {
                entries.append(SmbDirectoryEntry(
                    name: name,
                    isDirectory: (attributes & 0x10) != 0,
                    size: size,
                    attributes: attributes
                ))
            }
            if nextEntry == 0 { break }
            offset += nextEntry
        }
        return entries
    }

    public static func closeRequest(_ fileId: Smb2FileId) -> [UInt8] {
        var w = Smb2Writer()
        w.u16(24) // StructureSize
        w.u16(0) // Flags
        w.u32(0) // Reserved
        w.append(fileId.encode())
        return w.bytes
    }
}

// MARK: - Transport

public protocol SmbTransport: Sendable {
    func exchange(_ request: [UInt8]) async throws -> [UInt8]
    func exchangeData(_ request: Data) async throws -> Data
    func close() async
}

public extension SmbTransport {
    func exchangeData(_ request: Data) async throws -> Data {
        Data(try await exchange(Array(request)))
    }
}

/// TCP SMB transport with 4-byte big-endian NetBIOS session service framing (`NWConnection`).
public actor TcpSmbTransport: SmbTransport {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var buffer = Data()
    private var bufferOffset = 0
    private var started = false

    public init(host: String, port: Int = 445) {
        let nwHost = NWEndpoint.Host(host)
        let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? NWEndpoint.Port(rawValue: 445)!
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        self.connection = NWConnection(host: nwHost, port: nwPort, using: params)
        self.queue = DispatchQueue(label: "lexinema.smb.\(UUID().uuidString)")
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
                case .failed(let e): box.run { cont.resume(throwing: SmbException("SMB connect failed: \(e)")) }
                case .cancelled: box.run { cont.resume(throwing: SmbException("SMB connection cancelled")) }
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
        let len = UInt32(request.count)
        var frame = Data(capacity: 4 + request.count)
        frame.append(contentsOf: [
            UInt8((len >> 24) & 0xFF),
            UInt8((len >> 16) & 0xFF),
            UInt8((len >> 8) & 0xFF),
            UInt8(len & 0xFF),
        ])
        frame.append(request)

        try await sendAll(frame)
        let respLen = try await readNetBiosLength()
        return try await readExactData(respLen)
    }

    public func close() async {
        connection.cancel()
    }

    private func sendAll(_ data: Data) async throws {
        let conn = self.connection
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: SmbException("SmbTransport cant send request: \(error)"))
                } else {
                    cont.resume()
                }
            })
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
                throw SmbException("Connection closed before full SMB response was received")
            }
            buffer.append(chunk)
        }
    }

    private func readNetBiosLength() async throws -> Int {
        try await ensureAvailable(4)
        let i = buffer.startIndex + bufferOffset
        let len = (Int(buffer[i]) << 24)
            | (Int(buffer[i + 1]) << 16)
            | (Int(buffer[i + 2]) << 8)
            | Int(buffer[i + 3])
        bufferOffset += 4
        if bufferOffset == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            bufferOffset = 0
        }
        return len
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
                    cont.resume(throwing: SmbException("SMB receive error: \(error)"))
                } else if content == nil && isComplete {
                    cont.resume(returning: nil)
                } else {
                    cont.resume(returning: content)
                }
            }
        }
    }
}

/// In-memory `SmbTransport` for offline unit tests.
public actor MemorySmbTransport: SmbTransport {
    private let handler: @Sendable ([UInt8]) async throws -> [UInt8]
    private(set) public var callCount: Int = 0
    private(set) public var closed: Bool = false

    public init(handler: @escaping @Sendable ([UInt8]) async throws -> [UInt8]) {
        self.handler = handler
    }

    public func exchange(_ request: [UInt8]) async throws -> [UInt8] {
        callCount += 1
        return try await handler(request)
    }

    public func close() async {
        closed = true
    }
}

// MARK: - SMB2/3 Client

/// Zero-mount pure Swift SMB2/3 client.
public actor SmbClient {
    public let transport: any SmbTransport
    public let host: String
    public let share: String
    public let username: String
    public let password: String
    public let domain: String

    private var messageId: UInt64 = 1
    private(set) public var sessionId: UInt64 = 0
    private(set) public var treeId: UInt32 = 0
    private(set) public var negotiate: Smb2NegotiateResult?
    private var signingKey: [UInt8]?
    private var cmacContext: Aes128CmacContext?
    private var hmacSigningKey: SymmetricKey?
    private(set) public var preauthHash = [UInt8](repeating: 0, count: 64)

    public var isSigned: Bool { signingKey != nil }

    public init(
        transport: any SmbTransport,
        host: String,
        share: String,
        username: String,
        password: String,
        domain: String = ""
    ) {
        self.transport = transport
        self.host = host
        self.share = share
        self.username = username
        self.password = password
        self.domain = domain
    }

    private func updatePreauthHash(_ packet: [UInt8]) {
        var buf = preauthHash
        buf.append(contentsOf: packet)
        preauthHash = Array(SHA512.hash(data: buf))
    }

    /// Runs `NEGOTIATE` -> `SESSION_SETUP` (NTLMv2) -> `TREE_CONNECT`.
    public func connect() async throws {
        preauthHash = [UInt8](repeating: 0, count: 64)

        let neg = try await sendWithHeader(
            command: Smb2Command.negotiate,
            body: Smb2Messages.negotiateRequest()
        )
        updatePreauthHash(neg.rawRequest)
        updatePreauthHash(neg.rawResponse)
        let negResult = try Smb2Messages.parseNegotiate(neg.body)
        negotiate = negResult
        guard SmbDialect.supported.contains(negResult.dialect) else {
            throw SmbException(String(format: "Unknown dialect 0x%04x", negResult.dialect))
        }

        // NTLMSSP Type 2 may come in NEGOTIATE or in SESSION_SETUP response.
        var type2 = Self.extractNtlmssp(from: negResult.securityBlob)
        if type2 == nil {
            let setup1 = try await sendWithHeader(
                command: Smb2Command.sessionSetup,
                body: Smb2Messages.sessionSetupRequest(
                    token: NtlmAuth.type1(domain: domain, workstation: host)
                ),
                allowStatus: [Smb2Status.success, Smb2Status.moreProcessingRequired]
            )
            updatePreauthHash(setup1.rawRequest)
            updatePreauthHash(setup1.rawResponse)
            sessionId = setup1.header.sessionId
            let setupResult = Smb2Messages.parseSessionSetup(setup1.body)
            type2 = Self.extractNtlmssp(from: setupResult.token)
        }
        guard let challengeBytes = type2 else {
            throw SmbException("\(failedToEstablishSession)\(host) (missing NTLMSSP challenge)")
        }
        let challenge = try NtlmAuth.parseType2(challengeBytes)
        let clientChallenge = Self.randomBytes(8)
        let effectiveDomain = domain.isEmpty ? challenge.targetName : domain
        let auth = try NtlmAuth.type3WithKey(
            challenge: challenge,
            user: username,
            domain: effectiveDomain,
            password: password,
            clientChallenge: clientChallenge
        )

        let authRes = try await sendWithHeader(
            command: Smb2Command.sessionSetup,
            body: Smb2Messages.sessionSetupRequest(token: auth.message),
            allowStatus: [Smb2Status.success]
        )
        updatePreauthHash(authRes.rawRequest)
        sessionId = authRes.header.sessionId
        _ = Smb2Messages.parseSessionSetup(authRes.body)

        // Signing key derivation (MS-SMB2 §3.1.4.2 / §3.2.5.3.1).
        if negResult.requiresSigning {
            let derived: [UInt8]
            if negResult.dialect >= SmbDialect.smb311 {
                derived = Self.smb3Kdf(
                    ki: auth.sessionBaseKey,
                    label: Array("SMBSigningKey\0".utf8),
                    context: preauthHash
                )
            } else if negResult.dialect >= SmbDialect.smb300 {
                derived = Self.smb3Kdf(
                    ki: auth.sessionBaseKey,
                    label: Array("SMB2AESCMAC\0".utf8),
                    context: Array("SmbSign\0".utf8)
                )
            } else {
                derived = auth.sessionBaseKey
            }
            signingKey = derived
            if negResult.dialect >= SmbDialect.smb300 && derived.count == 16 {
                cmacContext = Aes128CmacContext(key: derived)
                hmacSigningKey = nil
            } else {
                cmacContext = nil
                hmacSigningKey = SymmetricKey(data: derived)
            }
        }

        let treeRes = try await sendWithHeader(
            command: Smb2Command.treeConnect,
            body: Smb2Messages.treeConnectRequest(uncPath: "\\\\\(host)\\\(share)")
        )
        treeId = treeRes.header.treeId
        _ = try Smb2Messages.parseTreeConnect(treeRes.body)
    }

    public func open(
        _ path: String,
        desiredAccess: UInt32 = Smb2Access.genericRead,
        shareAccess: UInt32 = Smb2Share.read | Smb2Share.write | Smb2Share.delete,
        createDisposition: UInt32 = Smb2Disposition.open,
        createOptions: UInt32 = Smb2CreateOptions.nonDirectoryFile
    ) async throws -> Smb2CreateResult {
        let body = try await send(
            command: Smb2Command.create,
            body: Smb2Messages.createRequest(
                name: Self.windowsPath(path),
                desiredAccess: desiredAccess,
                shareAccess: shareAccess,
                createDisposition: createDisposition,
                createOptions: createOptions
            )
        )
        return try Smb2Messages.parseCreate(body)
    }

    public func read(
        fileId: Smb2FileId,
        offset: UInt64 = 0,
        length: UInt32 = 1 << 20
    ) async throws -> Smb2ReadResult {
        let result = try await readData(fileId: fileId, offset: offset, length: length)
        return Smb2ReadResult(data: Array(result.data), dataRemaining: result.dataRemaining, dataLength: result.dataLength)
    }

    /// Reads file bytes as a `Data` slice to minimize intermediate array copies on the hot path.
    public func readData(
        fileId: Smb2FileId,
        offset: UInt64 = 0,
        length: UInt32 = 1 << 20
    ) async throws -> (data: Data, dataRemaining: UInt32, dataLength: UInt32) {
        let charge = Smb2Header.creditCharge(forByteLength: Int(length))
        let res = try await sendRawData(
            command: Smb2Command.read,
            body: Smb2Messages.readRequest(fileId: fileId, offset: offset, length: length),
            creditCharge: charge,
            creditRequest: max(1, charge)
        )
        return try Smb2Messages.parseReadData(res.rawResponse)
    }

    public func queryDirectory(
        fileId: Smb2FileId,
        pattern: String = "*"
    ) async throws -> [SmbDirectoryEntry] {
        var all: [SmbDirectoryEntry] = []
        var seenNames: Set<String> = []
        let maxPages = 1024
        for _ in 0..<maxPages {
            let res = try await sendWithHeader(
                command: Smb2Command.queryDirectory,
                body: Smb2Messages.queryDirectoryRequest(fileId: fileId, pattern: pattern),
                allowStatus: [Smb2Status.success, Smb2Status.noMoreFiles]
            )
            if res.header.status == Smb2Status.noMoreFiles {
                break
            }
            let page = Smb2Messages.parseQueryDirectory(res.body)
            if page.isEmpty { break }
            var added = 0
            for entry in page where seenNames.insert(entry.name).inserted {
                all.append(entry)
                added += 1
            }
            // Guard against mock/buggy servers that repeat the same page without returning STATUS_NO_MORE_FILES.
            if added == 0 { break }
        }
        all.sort { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.lowercased() < b.name.lowercased()
        }
        return all
    }

    public func closeHandle(_ fileId: Smb2FileId) async throws {
        _ = try await send(command: Smb2Command.close, body: Smb2Messages.closeRequest(fileId))
    }

    public func disconnectTree() async throws {
        _ = try await send(command: Smb2Command.treeDisconnect, body: [])
    }

    public func logoff() async throws {
        _ = try await send(command: Smb2Command.logoff, body: [])
    }

    // MARK: - Packet exchange & signing

    private func send(
        command: UInt16,
        body: [UInt8],
        allowStatus: Set<UInt32> = [Smb2Status.success]
    ) async throws -> [UInt8] {
        try await sendWithHeader(command: command, body: body, allowStatus: allowStatus).body
    }

    private func sendWithHeader(
        command: UInt16,
        body: [UInt8],
        creditCharge: UInt16 = 1,
        creditRequest: UInt16 = 1,
        allowStatus: Set<UInt32> = [Smb2Status.success]
    ) async throws -> (header: Smb2Header, body: [UInt8], rawRequest: [UInt8], rawResponse: [UInt8]) {
        let res = try await sendRawData(
            command: command,
            body: body,
            creditCharge: creditCharge,
            creditRequest: creditRequest,
            allowStatus: allowStatus
        )
        let responseBytes = Array(res.rawResponse)
        let responseBody = Array(responseBytes.dropFirst(Smb2Header.size))
        return (res.header, responseBody, res.rawRequest, responseBytes)
    }

    private func sendRawData(
        command: UInt16,
        body: [UInt8],
        creditCharge: UInt16 = 1,
        creditRequest: UInt16 = 1,
        allowStatus: Set<UInt32> = [Smb2Status.success]
    ) async throws -> (header: Smb2Header, rawRequest: [UInt8], rawResponse: Data) {
        let header = Smb2Header(
            command: command,
            messageId: messageId,
            treeId: treeId,
            sessionId: sessionId,
            creditCharge: creditCharge,
            creditRequest: creditRequest
        )
        messageId += UInt64(max(1, creditCharge))

        var packet = header.encode() + body
        if let signingKey {
            packet = sign(packet, key: signingKey)
        }
        let responseData = try await transport.exchangeData(Data(packet))
        let responseHeader = try Smb2Header.parse(responseData)

        if !allowStatus.contains(responseHeader.status) {
            let detail = responseHeader.status == Smb2Status.logonFailure
                ? "Logon failure: unknown user name or bad password"
                : Smb2Status.describe(responseHeader.status)
            throw SmbException("SMB \(command) failed: \(detail)")
        }
        return (responseHeader, packet, responseData)
    }

    private func sign(_ message: [UInt8], key: [UInt8]) -> [UInt8] {
        let dialect = negotiate?.dialect ?? SmbDialect.smb210
        var unsigned = message
        let flags = readU32(unsigned, 16) | Smb2Header.flagSigned
        writeU32(&unsigned, 16, flags)
        for i in 48..<64 { unsigned[i] = 0 }

        let mac: [UInt8]
        if dialect >= SmbDialect.smb300 {
            if let cmacContext {
                mac = cmacContext.mac(unsigned)
            } else {
                mac = Self.aes128Cmac(key: key, message: unsigned)
            }
        } else {
            let symKey = hmacSigningKey ?? SymmetricKey(data: key)
            mac = Array(HMAC<SHA256>.authenticationCode(for: unsigned, using: symKey))
        }
        unsigned.replaceSubrange(48..<64, with: mac.prefix(16))
        return unsigned
    }

    /// NIST SP800-108 counter-mode KDF (HMAC-SHA256, L = 128 bits).
    public static func smb3Kdf(ki: [UInt8], label: [UInt8], context: [UInt8]) -> [UInt8] {
        var input: [UInt8] = [0, 0, 0, 1]
        input.append(contentsOf: label)
        input.append(0)
        input.append(contentsOf: context)
        input.append(contentsOf: [0, 0, 0, 0x80])
        let symKey = SymmetricKey(data: ki)
        let mac = HMAC<SHA256>.authenticationCode(for: input, using: symKey)
        return Array(mac.prefix(16))
    }

    /// RFC 4493 AES-128-CMAC for SMB 3.x signing.
    public static func aes128Cmac(key: [UInt8], message: [UInt8]) -> [UInt8] {
        precondition(key.count == 16, "AES-128-CMAC key must be 16 bytes")
        return Aes128CmacContext(key: key).mac(message)
    }

    fileprivate static func cmacSubkey(_ src: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 16)
        var carry: UInt8 = 0
        for i in stride(from: 15, through: 0, by: -1) {
            let b = src[i]
            out[i] = (b << 1) | carry
            carry = (b & 0x80) != 0 ? 1 : 0
        }
        if (src[0] & 0x80) != 0 {
            out[15] ^= 0x87
        }
        return out
    }

    private static func extractNtlmssp(from blob: [UInt8]) -> [UInt8]? {
        guard blob.count >= 8 else { return nil }
        for i in 0...(blob.count - 8) {
            var match = true
            for j in 0..<8 where blob[i + j] != NtlmAuth.signature[j] {
                match = false
                break
            }
            if match { return Array(blob[i...]) }
        }
        return nil
    }

    private static func windowsPath(_ path: String) -> String {
        var out = path.replacingOccurrences(of: "/", with: "\\")
        while out.hasPrefix("\\") {
            out.removeFirst()
        }
        return out
    }

    private static func randomBytes(_ count: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &out) != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for i in 0..<count { out[i] = UInt8.random(in: 0...255, using: &rng) }
        }
        return out
    }
}

// MARK: - Cached RFC 4493 AES-128-CMAC context & FIPS-197 block cipher

private struct Aes128CmacContext: Sendable {
    let aes: AES128
    let k1: [UInt8]
    let k2: [UInt8]

    init(key: [UInt8]) {
        let aes = AES128(key: key)
        var l = [UInt8](repeating: 0, count: 16)
        aes.encryptBlockInPlace(&l)
        let k1 = SmbClient.cmacSubkey(l)
        let k2 = SmbClient.cmacSubkey(k1)
        self.aes = aes
        self.k1 = k1
        self.k2 = k2
    }

    func mac(_ message: [UInt8]) -> [UInt8] {
        var n = (message.count + 15) / 16
        let complete: Bool
        if n == 0 {
            n = 1
            complete = false
        } else {
            complete = (message.count % 16) == 0
        }

        var state = [UInt8](repeating: 0, count: 16)
        for block in 0..<(n - 1) {
            let off = block * 16
            for i in 0..<16 { state[i] ^= message[off + i] }
            aes.encryptBlockInPlace(&state)
        }

        let lastStart = (n - 1) * 16
        let lastLen = message.count - lastStart
        if complete {
            for i in 0..<16 { state[i] ^= message[lastStart + i] ^ k1[i] }
        } else {
            for i in 0..<lastLen { state[i] ^= message[lastStart + i] }
            state[lastLen] ^= 0x80
            for i in 0..<16 { state[i] ^= k2[i] }
        }

        aes.encryptBlockInPlace(&state)
        return state
    }
}

private struct AES128: Sendable {
    let roundKeys: [UInt8] // 176 bytes

    init(key: [UInt8]) {
        self.roundKeys = Self.expandKey(key)
    }

    private static let sbox: [UInt8] = [
        0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
        0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
        0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
        0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
        0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
        0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
        0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
        0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
        0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
        0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
        0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
        0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
        0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
        0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
        0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
        0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
    ]

    private static let rcon: [UInt8] = [
        0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36,
    ]

    private static func expandKey(_ key: [UInt8]) -> [UInt8] {
        var w = [UInt8](repeating: 0, count: 176)
        w.replaceSubrange(0..<16, with: key)
        var i = 16
        while i < 176 {
            var t0 = w[i - 4]
            var t1 = w[i - 3]
            var t2 = w[i - 2]
            var t3 = w[i - 1]
            if i % 16 == 0 {
                let tmp = t0
                t0 = sbox[Int(t1)] ^ rcon[i / 16]
                t1 = sbox[Int(t2)]
                t2 = sbox[Int(t3)]
                t3 = sbox[Int(tmp)]
            }
            w[i] = w[i - 16] ^ t0
            w[i + 1] = w[i - 15] ^ t1
            w[i + 2] = w[i - 14] ^ t2
            w[i + 3] = w[i - 13] ^ t3
            i += 4
        }
        return w
    }

    private static func xtime(_ a: UInt8) -> UInt8 {
        (a << 1) ^ ((a & 0x80) != 0 ? 0x1b : 0)
    }

    func encryptBlockInPlace(_ s: inout [UInt8]) {
        for i in 0..<16 { s[i] ^= roundKeys[i] }
        for round in 1...10 {
            for i in 0..<16 { s[i] = Self.sbox[Int(s[i])] }
            var t = s[1]; s[1] = s[5]; s[5] = s[9]; s[9] = s[13]; s[13] = t
            t = s[2]; s[2] = s[10]; s[10] = t
            t = s[6]; s[6] = s[14]; s[14] = t
            t = s[15]; s[15] = s[11]; s[11] = s[7]; s[7] = s[3]; s[3] = t

            if round < 10 {
                for c in stride(from: 0, to: 16, by: 4) {
                    let a0 = s[c], a1 = s[c + 1], a2 = s[c + 2], a3 = s[c + 3]
                    let x = a0 ^ a1 ^ a2 ^ a3
                    s[c] = a0 ^ x ^ Self.xtime(a0 ^ a1)
                    s[c + 1] = a1 ^ x ^ Self.xtime(a1 ^ a2)
                    s[c + 2] = a2 ^ x ^ Self.xtime(a2 ^ a3)
                    s[c + 3] = a3 ^ x ^ Self.xtime(a3 ^ a0)
                }
            }
            let rk = round * 16
            for i in 0..<16 { s[i] ^= roundKeys[rk + i] }
        }
    }
}
