import Foundation

/// NFSv3 opaque file handle (up to 64 bytes).
public struct NfsFileHandle: Sendable, Equatable, Hashable {
    public let bytes: [UInt8]

    public init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }
}

public enum NfsFileType {
    public static let regular: UInt32 = 1
    public static let directory: UInt32 = 2
    public static let blockDevice: UInt32 = 3
    public static let charDevice: UInt32 = 4
    public static let symlink: UInt32 = 5
    public static let socket: UInt32 = 6
    public static let fifo: UInt32 = 7
}

public struct NfsAttributes: Sendable, Equatable {
    public let type: UInt32
    public let mode: UInt32
    public let nlink: UInt32
    public let uid: UInt32
    public let gid: UInt32
    public let size: UInt64
    public let used: UInt64
    public let rdevMajor: UInt32
    public let rdevMinor: UInt32
    public let fsid: UInt64
    public let fileId: UInt64
    public let atimeSeconds: UInt32
    public let atimeNanos: UInt32
    public let mtimeSeconds: UInt32
    public let mtimeNanos: UInt32
    public let ctimeSeconds: UInt32
    public let ctimeNanos: UInt32

    public var isDirectory: Bool { type == NfsFileType.directory }
    public var isRegular: Bool { type == NfsFileType.regular }
    public var mtime: Date {
        Date(timeIntervalSince1970: Double(mtimeSeconds) + Double(mtimeNanos) / 1_000_000_000.0)
    }
}

public struct NfsLookupResult: Sendable, Equatable {
    public let handle: NfsFileHandle
    public let attributes: NfsAttributes?
    public let dirAttributes: NfsAttributes?
}

public struct NfsDirectoryEntry: Sendable, Equatable {
    public let name: String
    public let fileId: UInt64
    public let cookie: UInt64
    public let attributes: NfsAttributes?
    public let handle: NfsFileHandle?

    public var isDirectory: Bool { attributes?.isDirectory ?? false }
}

public struct NfsDirectoryListing: Sendable, Equatable {
    public let entries: [NfsDirectoryEntry]
    public let dirAttributes: NfsAttributes?
}

public struct NfsReadResult: Sendable, Equatable {
    public let data: [UInt8]
    public let eof: Bool
    public let count: UInt32
    public let attributes: NfsAttributes?
}

public struct NfsFsStat: Sendable, Equatable {
    public let totalBytes: UInt64
    public let freeBytes: UInt64
    public let availableBytes: UInt64
    public let totalFiles: UInt64
    public let freeFiles: UInt64
    public let availableFiles: UInt64
}

public struct NfsFsInfo: Sendable, Equatable {
    public let rtmax: UInt32
    public let rtpref: UInt32
    public let rtmult: UInt32
    public let wtmax: UInt32
    public let wtpref: UInt32
    public let wtmult: UInt32
    public let dtpref: UInt32
    public let maxFileSize: UInt64
}

public struct NfsException: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public let status: UInt32?

    public init(_ message: String, status: UInt32? = nil) {
        self.message = message
        self.status = status
    }

    public var description: String { "NfsException: \(message)" }
}

/// NFSv3 + MOUNTv3 client (RFC 1813 read-only media subset).
public final class NfsClient: Sendable {
    public let nfsRpc: OncRpcClient
    public let mountRpc: OncRpcClient?

    public static let nfsVersion: UInt32 = 3
    public static let mountVersion: UInt32 = 3

    // NFSv3 procedure numbers
    public static let procNull: UInt32 = 0
    public static let procGetattr: UInt32 = 1
    public static let procLookup: UInt32 = 3
    public static let procRead: UInt32 = 6
    public static let procReaddirplus: UInt32 = 17
    public static let procFsstat: UInt32 = 18
    public static let procFsinfo: UInt32 = 19

    // MOUNTv3 procedure numbers
    public static let mountNull: UInt32 = 0
    public static let mountMnt: UInt32 = 1

    public init(nfsRpc: OncRpcClient, mountRpc: OncRpcClient? = nil) {
        self.nfsRpc = nfsRpc
        self.mountRpc = mountRpc
    }

    public func null() async throws {
        _ = try await call(Self.procNull)
    }

    public func getattr(_ handle: NfsFileHandle) async throws -> NfsAttributes {
        var reader = try await call(Self.procGetattr) { w in
            w.opaque(handle.bytes)
        }
        try Self.checkStatus(&reader)
        return try Self.readPostOpAttr(&reader)
    }

    public func lookup(dir: NfsFileHandle, name: String) async throws -> NfsLookupResult {
        var reader = try await call(Self.procLookup) { w in
            w.opaque(dir.bytes)
            w.string(name)
        }
        try Self.checkStatus(&reader)
        let handle = NfsFileHandle(try reader.opaque())
        let objAttrs = try Self.readPostOpAttrOrNull(&reader)
        let dirAttrs = try Self.readPostOpAttrOrNull(&reader)
        return NfsLookupResult(handle: handle, attributes: objAttrs, dirAttributes: dirAttrs)
    }

    public func readdirplus(
        dir: NfsFileHandle,
        cookie: UInt64 = 0,
        cookieverf: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0],
        dirCount: UInt32 = 8192,
        maxCount: UInt32 = 32_768
    ) async throws -> NfsDirectoryListing {
        guard cookieverf.count == 8 else {
            throw NfsException("cookieverf must be 8 bytes")
        }
        var reader = try await call(Self.procReaddirplus) { w in
            w.opaque(dir.bytes)
            w.u64(cookie)
            w.fixedOpaque(cookieverf)
            w.u32(dirCount)
            w.u32(maxCount)
        }
        try Self.checkStatus(&reader)
        let dirAttrs = try Self.readPostOpAttrOrNull(&reader)
        _ = try reader.fixedOpaque(length: 8) // cookieverf
        var entries: [NfsDirectoryEntry] = []
        while try reader.boolean() {
            let fileId = try reader.u64()
            let name = try reader.string()
            let entryCookie = try reader.u64()
            let attrs = try Self.readPostOpAttrOrNull(&reader)
            let handle = try Self.readPostOpFh(&reader)
            entries.append(NfsDirectoryEntry(
                name: name,
                fileId: fileId,
                cookie: entryCookie,
                attributes: attrs,
                handle: handle
            ))
        }
        return NfsDirectoryListing(entries: entries, dirAttributes: dirAttrs)
    }

    public func read(
        handle: NfsFileHandle,
        offset: UInt64 = 0,
        count: UInt32 = 1 << 20
    ) async throws -> NfsReadResult {
        var reader = try await call(Self.procRead) { w in
            w.opaque(handle.bytes)
            w.u64(offset)
            w.u32(count)
        }
        try Self.checkStatus(&reader)
        let attrs = try Self.readPostOpAttrOrNull(&reader)
        let readCount = try reader.u32()
        let eof = try reader.boolean()
        let data = try reader.opaque()
        return NfsReadResult(data: data, eof: eof, count: readCount, attributes: attrs)
    }

    public func fsstat(handle: NfsFileHandle) async throws -> NfsFsStat {
        var reader = try await call(Self.procFsstat) { w in
            w.opaque(handle.bytes)
        }
        try Self.checkStatus(&reader)
        _ = try Self.readPostOpAttrOrNull(&reader)
        return NfsFsStat(
            totalBytes: try reader.u64(),
            freeBytes: try reader.u64(),
            availableBytes: try reader.u64(),
            totalFiles: try reader.u64(),
            freeFiles: try reader.u64(),
            availableFiles: try reader.u64()
        )
    }

    public func fsinfo(handle: NfsFileHandle) async throws -> NfsFsInfo {
        var reader = try await call(Self.procFsinfo) { w in
            w.opaque(handle.bytes)
        }
        try Self.checkStatus(&reader)
        _ = try Self.readPostOpAttrOrNull(&reader)
        return NfsFsInfo(
            rtmax: try reader.u32(),
            rtpref: try reader.u32(),
            rtmult: try reader.u32(),
            wtmax: try reader.u32(),
            wtpref: try reader.u32(),
            wtmult: try reader.u32(),
            dtpref: try reader.u32(),
            maxFileSize: try reader.u64()
        )
    }

    public func mount(_ exportPath: String) async throws -> NfsFileHandle {
        guard let mountRpc else {
            throw NfsException("mountd RPC client is required for MOUNT")
        }
        var w = XdrWriter()
        w.string(exportPath)
        var reader = try await mountRpc.call(
            program: RpcProgram.mountd,
            version: Self.mountVersion,
            procedure: Self.mountMnt,
            args: w.bytes
        )
        let status = try reader.u32()
        guard status == 0 else {
            throw NfsException("MOUNT failed with status \(status)", status: status)
        }
        return NfsFileHandle(try reader.opaque())
    }

    private func call(_ procedure: UInt32, writeArgs: ((inout XdrWriter) -> Void)? = nil) async throws -> XdrReader {
        var writer = XdrWriter()
        writeArgs?(&writer)
        return try await nfsRpc.call(
            program: RpcProgram.nfs,
            version: Self.nfsVersion,
            procedure: procedure,
            args: writer.bytes
        )
    }

    private static func checkStatus(_ reader: inout XdrReader) throws {
        let status = try reader.u32()
        guard status == 0 else {
            throw NfsException("NFS returned status \(status)", status: status)
        }
    }

    private static func readPostOpAttr(_ reader: inout XdrReader) throws -> NfsAttributes {
        guard let attrs = try readPostOpAttrOrNull(&reader) else {
            throw NfsException("Missing NFS file attributes")
        }
        return attrs
    }

    private static func readPostOpAttrOrNull(_ reader: inout XdrReader) throws -> NfsAttributes? {
        guard try reader.boolean() else { return nil }
        return NfsAttributes(
            type: try reader.u32(),
            mode: try reader.u32(),
            nlink: try reader.u32(),
            uid: try reader.u32(),
            gid: try reader.u32(),
            size: try reader.u64(),
            used: try reader.u64(),
            rdevMajor: try reader.u32(),
            rdevMinor: try reader.u32(),
            fsid: try reader.u64(),
            fileId: try reader.u64(),
            atimeSeconds: try reader.u32(),
            atimeNanos: try reader.u32(),
            mtimeSeconds: try reader.u32(),
            mtimeNanos: try reader.u32(),
            ctimeSeconds: try reader.u32(),
            ctimeNanos: try reader.u32()
        )
    }

    private static func readPostOpFh(_ reader: inout XdrReader) throws -> NfsFileHandle? {
        guard try reader.boolean() else { return nil }
        return NfsFileHandle(try reader.opaque())
    }
}
