import XCTest
import LexinemaCore
@testable import LexinemaSources

final class NfsTests: XCTestCase {
    // MARK: - XDR (RFC 4506)

    func testXdrBigEndianAlignmentAndPadding() throws {
        var w = XdrWriter()
        w.u32(0x0102_0304)
        XCTAssertEqual(hexString(w.bytes), "01020304")

        var w2 = XdrWriter()
        w2.u64(0x0123_4567_89AB_CDEF)
        XCTAssertEqual(hexString(w2.bytes), "0123456789abcdef")

        var w3 = XdrWriter()
        w3.boolean(true)
        w3.boolean(false)
        XCTAssertEqual(hexString(w3.bytes), "0000000100000000")

        var w4 = XdrWriter()
        w4.opaque([0xAA, 0xBB, 0xCC])
        XCTAssertEqual(hexString(w4.bytes), "00000003aabbcc00")

        var w5 = XdrWriter()
        w5.fixedOpaque([0xDE, 0xAD])
        XCTAssertEqual(hexString(w5.bytes), "dead0000")

        var w6 = XdrWriter()
        w6.string("abc")
        XCTAssertEqual(hexString(w6.bytes), "0000000361626300")

        var w7 = XdrWriter()
        w7.array([10, 20]) { writer, v in writer.u32(UInt32(v)) }
        XCTAssertEqual(hexString(w7.bytes), "000000020000000a00000014")
    }

    func testXdrRoundTripIncludingChineseAndNegativeI32() throws {
        var w = XdrWriter()
        w.i32(-12345)
        w.string("电影.mkv")
        w.u64(0x1122_3344_5566_7788)
        w.boolean(true)
        w.opaque([1, 2])

        var r = XdrReader(w.bytes)
        XCTAssertEqual(try r.i32(), -12345)
        XCTAssertEqual(try r.string(), "电影.mkv")
        XCTAssertEqual(try r.u64(), 0x1122_3344_5566_7788)
        XCTAssertTrue(try r.boolean())
        XCTAssertEqual(try r.opaque(), [1, 2])
        XCTAssertTrue(r.atEnd)
    }

    func testXdrUnderrunThrows() {
        var r = XdrReader([0, 0, 0])
        XCTAssertThrowsError(try r.u32()) { err in
            XCTAssertTrue(err is XdrException)
        }
    }

    // MARK: - ONC-RPC Record Marking & Portmapper

    func testRpcRecordMarkingFrameAndUnframe() throws {
        let payload: [UInt8] = [1, 2, 3, 4, 5]
        let framed = Array(TcpRpcTransport.frame(payload))
        XCTAssertEqual(framed.count, 9)
        XCTAssertEqual(framed[0], 0x80)
        XCTAssertEqual(framed[3], 5)
        let unframed = try TcpRpcTransport.unframe(framed)
        XCTAssertEqual(unframed, payload)

        // Multi-fragment record
        var multi: [UInt8] = [0x00, 0x00, 0x00, 0x02, 0xAA, 0xBB]
        multi.append(contentsOf: [0x80, 0x00, 0x00, 0x03, 0xCC, 0xDD, 0xEE])
        XCTAssertEqual(try TcpRpcTransport.unframe(multi), [0xAA, 0xBB, 0xCC, 0xDD, 0xEE])
    }

    func testRpcPortMapperAndErrors() async throws {
        let pmapTransport = MemoryRpcTransport { req in
            var r = XdrReader(req)
            let xid = try r.u32()
            XCTAssertEqual(try r.u32(), 0) // CALL
            XCTAssertEqual(try r.u32(), 2) // rpcvers
            let prog = try r.u32()
            let vers = try r.u32()
            let proc = try r.u32()
            XCTAssertEqual(prog, RpcProgram.portmap)
            XCTAssertEqual(vers, 2)
            XCTAssertEqual(proc, 3) // GETPORT
            _ = try r.u32(); _ = try r.opaque() // cred
            _ = try r.u32(); _ = try r.opaque() // verf
            let targetProg = try r.u32()
            _ = try r.u32() // target vers
            let proto = try r.u32()
            XCTAssertEqual(proto, 6) // TCP

            var w = XdrWriter()
            w.u32(xid); w.u32(1); w.u32(0) // REPLY ACCEPTED
            w.u32(0); w.opaque([]) // verf
            w.u32(0) // SUCCESS
            w.u32(targetProg == RpcProgram.nfs ? 2049 : 20048)
            return w.bytes
        }
        let pmap = RpcPortMapper(client: OncRpcClient(transport: pmapTransport, authFlavor: .none, xidSeed: 100))
        let nfsPort = try await pmap.tcpPort(program: RpcProgram.nfs, version: 3)
        let mountPort = try await pmap.tcpPort(program: RpcProgram.mountd, version: 3)
        XCTAssertEqual(nfsPort, 2049)
        XCTAssertEqual(mountPort, 20048)

        // XID mismatch throws RpcException.
        let badXidTransport = MemoryRpcTransport { _ in
            var w = XdrWriter()
            w.u32(9999); w.u32(1); w.u32(0); w.u32(0); w.opaque([]); w.u32(0)
            return w.bytes
        }
        let badClient = OncRpcClient(transport: badXidTransport, authFlavor: .none, xidSeed: 1)
        do {
            _ = try await badClient.call(program: RpcProgram.nfs, version: 3, procedure: 0)
            XCTFail("Expected XID mismatch")
        } catch let err as RpcException {
            XCTAssertTrue(err.message.contains("XID mismatch"))
        }

        // RPC denied throws RpcException.
        let deniedTransport = MemoryRpcTransport { req in
            var r = XdrReader(req)
            let xid = try r.u32()
            var w = XdrWriter()
            w.u32(xid); w.u32(1); w.u32(1); w.u32(0) // DENIED
            return w.bytes
        }
        let deniedClient = OncRpcClient(transport: deniedTransport, authFlavor: .none, xidSeed: 10)
        do {
            _ = try await deniedClient.call(program: RpcProgram.nfs, version: 3, procedure: 0)
            XCTFail("Expected RPC denied")
        } catch let err as RpcException {
            XCTAssertTrue(err.message.contains("denied"))
        }
    }

    // MARK: - Full NFSv3 + MOUNTv3 + NfsSource + FileBridgeServer

    func testNfsSourceMountLookupReaddirplusFsinfoReadAndBridge() async throws {
        let fileContent = Data("NFSv3 streaming media test payload 1234567890!".utf8)
        let fake = FakeNfsServer(fileContent: Array(fileContent), rtmax: 16)
        let nfsTransport = MemoryRpcTransport { try await fake.handleNfs($0) }
        let mountTransport = MemoryRpcTransport { try await fake.handleMount($0) }

        let auth = RpcSysAuth(stamp: 1, machineName: "mac", uid: 501, gid: 20, gids: [20])
        let nfsClient = NfsClient(
            nfsRpc: OncRpcClient(transport: nfsTransport, authFlavor: .unix, sysAuth: auth, xidSeed: 1),
            mountRpc: OncRpcClient(transport: mountTransport, authFlavor: .unix, sysAuth: auth, xidSeed: 50)
        )

        // Direct NFS client checks.
        try await nfsClient.null()
        let rootFh = try await nfsClient.mount("/volume1/media")
        let fsstat = try await nfsClient.fsstat(handle: rootFh)
        XCTAssertEqual(fsstat.totalBytes, 1_000_000)

        let bridge = FileBridgeServer()
        defer { Task { await bridge.stop() } }

        let source = NfsSource(
            config: SourceConfig(
                id: "nfs1",
                kind: .nfs,
                name: "NAS NFS",
                address: "10.0.0.9:111",
                extra: ["export": "/volume1/media", "uid": "501", "gid": "20"]
            ),
            client: nfsClient,
            bridge: bridge
        )

        let entries = try await source.list("")
        XCTAssertEqual(entries.map(\.name), ["SubDir", "video.mkv"])
        XCTAssertTrue(entries[0].isDir)
        XCTAssertFalse(entries[1].isDir)
        XCTAssertEqual(entries[1].size, fileContent.count)

        // Handle caching: calling handleFor again should not trigger extra LOOKUP.
        let lookupsBefore = await fake.lookupCount
        _ = try await source.handleFor("video.mkv")
        let lookupsAfter = await fake.lookupCount
        XCTAssertEqual(lookupsAfter, lookupsBefore)

        // Open entry via FileBridgeServer; FSINFO rtmax=16 chunks the READs.
        let target = try await source.openEntry(entries[1])
        let url = try XCTUnwrap(target.url.flatMap(URL.init(string:)))
        let (downloaded, resp) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(downloaded, fileContent)
        let readCalls = await fake.readCount
        XCTAssertGreaterThanOrEqual(readCalls, 3)

        await source.close()
        let nfsClosed = await nfsTransport.closed
        let mountClosed = await mountTransport.closed
        XCTAssertTrue(nfsClosed)
        XCTAssertTrue(mountClosed)
    }
}

// MARK: - Fake NFSv3 / MOUNTv3 Server

private actor FakeNfsServer {
    let rootHandle: [UInt8] = [1, 1, 1, 1]
    let subHandle: [UInt8] = [2, 2, 2, 2]
    let fileHandle: [UInt8] = [3, 3, 3, 3]
    let fileContent: [UInt8]
    let rtmax: UInt32
    private(set) var lookupCount = 0
    private(set) var readCount = 0

    init(fileContent: [UInt8], rtmax: UInt32) {
        self.fileContent = fileContent
        self.rtmax = rtmax
    }

    private func writeReplyHeader(_ w: inout XdrWriter, xid: UInt32) {
        w.u32(xid); w.u32(1); w.u32(0) // REPLY ACCEPTED
        w.u32(0); w.opaque([]) // verifier
        w.u32(0) // accept_stat SUCCESS
    }

    private func writeFattr(_ w: inout XdrWriter, isDir: Bool, size: UInt64, fileId: UInt64) {
        w.boolean(true)
        w.u32(isDir ? NfsFileType.directory : NfsFileType.regular)
        w.u32(isDir ? 0o755 : 0o644)
        w.u32(1); w.u32(0); w.u32(0)
        w.u64(size); w.u64(size)
        w.u32(0); w.u32(0)
        w.u64(1); w.u64(fileId)
        w.u32(0); w.u32(0); w.u32(0); w.u32(0); w.u32(0); w.u32(0)
    }

    func handleMount(_ req: [UInt8]) throws -> [UInt8] {
        var r = XdrReader(req)
        let xid = try r.u32()
        _ = try r.u32(); _ = try r.u32()
        _ = try r.u32(); _ = try r.u32(); _ = try r.u32()
        _ = try r.u32(); _ = try r.opaque()
        _ = try r.u32(); _ = try r.opaque()
        _ = try r.string() // export path

        var w = XdrWriter()
        writeReplyHeader(&w, xid: xid)
        w.u32(0) // MNT3_OK
        w.opaque(rootHandle)
        w.array([UInt32(1)]) { $0.u32($1) }
        return w.bytes
    }

    func handleNfs(_ req: [UInt8]) throws -> [UInt8] {
        var r = XdrReader(req)
        let xid = try r.u32()
        _ = try r.u32(); _ = try r.u32()
        _ = try r.u32(); _ = try r.u32()
        let proc = try r.u32()
        _ = try r.u32(); _ = try r.opaque()
        _ = try r.u32(); _ = try r.opaque()

        var w = XdrWriter()
        writeReplyHeader(&w, xid: xid)

        switch proc {
        case NfsClient.procNull:
            break
        case NfsClient.procGetattr:
            let fh = try r.opaque()
            w.u32(0)
            writeFattr(&w, isDir: fh != fileHandle, size: fh == fileHandle ? UInt64(fileContent.count) : 4096, fileId: 1)
        case NfsClient.procLookup:
            lookupCount += 1
            _ = try r.opaque()
            let name = try r.string()
            if name == "video.mkv" {
                w.u32(0)
                w.opaque(fileHandle)
                writeFattr(&w, isDir: false, size: UInt64(fileContent.count), fileId: 3)
                w.boolean(false)
            } else if name == "SubDir" {
                w.u32(0)
                w.opaque(subHandle)
                writeFattr(&w, isDir: true, size: 4096, fileId: 2)
                w.boolean(false)
            } else {
                w.u32(2) // NFS3ERR_NOENT
            }
        case NfsClient.procReaddirplus:
            w.u32(0)
            writeFattr(&w, isDir: true, size: 4096, fileId: 1)
            w.fixedOpaque([0, 0, 0, 0, 0, 0, 0, 0])
            // "."
            w.boolean(true); w.u64(1); w.string("."); w.u64(1); w.boolean(false); w.boolean(false)
            // "SubDir"
            w.boolean(true); w.u64(2); w.string("SubDir"); w.u64(2)
            writeFattr(&w, isDir: true, size: 4096, fileId: 2)
            w.boolean(true); w.opaque(subHandle)
            // "video.mkv"
            w.boolean(true); w.u64(3); w.string("video.mkv"); w.u64(3)
            writeFattr(&w, isDir: false, size: UInt64(fileContent.count), fileId: 3)
            w.boolean(true); w.opaque(fileHandle)
            w.boolean(false) // end of list
        case NfsClient.procRead:
            readCount += 1
            _ = try r.opaque()
            let offset = Int(try r.u64())
            let count = Int(try r.u32())
            let start = min(offset, fileContent.count)
            let end = min(start + count, fileContent.count)
            let slice = Array(fileContent[start..<end])
            w.u32(0)
            w.boolean(false)
            w.u32(UInt32(slice.count))
            w.boolean(end >= fileContent.count)
            w.opaque(slice)
        case NfsClient.procFsstat:
            w.u32(0); w.boolean(false)
            w.u64(1_000_000); w.u64(500_000); w.u64(500_000)
            w.u64(1000); w.u64(900); w.u64(900)
        case NfsClient.procFsinfo:
            w.u32(0); w.boolean(false)
            w.u32(rtmax); w.u32(rtmax); w.u32(4)
            w.u32(65536); w.u32(65536); w.u32(4)
            w.u32(4096); w.u64(1_000_000_000)
        default:
            w.u32(10004) // NFS3ERR_NOTSUPP
        }
        return w.bytes
    }
}
