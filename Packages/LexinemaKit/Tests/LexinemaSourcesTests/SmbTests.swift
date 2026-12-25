import XCTest
import CryptoKit
import LexinemaCore
@testable import LexinemaSources

final class SmbTests: XCTestCase {
    // MARK: - NTLM / MD4 Known Test Vectors

    func testMD4MatchesRFC1320Vectors() {
        XCTAssertEqual(hexString(NtlmAuth.md4(Array("".utf8))), "31d6cfe0d16ae931b73c59d7e0c089c0")
        XCTAssertEqual(hexString(NtlmAuth.md4(Array("a".utf8))), "bde52cb31de33e46245e05fbdbd6fb24")
        XCTAssertEqual(hexString(NtlmAuth.md4(Array("abc".utf8))), "a448017aaf21d8525fc10ae87aa6729d")
        XCTAssertEqual(hexString(NtlmAuth.md4(Array("message digest".utf8))), "d9130a8164549fe818874806e1c7014b")
        XCTAssertEqual(hexString(NtlmAuth.md4(Array("abcdefghijklmnopqrstuvwxyz".utf8))), "d79e1c308aa5bbcdeea8ed63df412da9")
        XCTAssertEqual(
            hexString(NtlmAuth.md4(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789".utf8))),
            "043f8582f241db351ce627e153e7f0e4"
        )
        XCTAssertEqual(
            hexString(NtlmAuth.md4(Array("12345678901234567890123456789012345678901234567890123456789012345678901234567890".utf8))),
            "e33b4ddc9c38f2199c3e7b164fcc0536"
        )
    }

    func testNTHashAndNTLMv2HashAndResponseAndSessionBaseKey() {
        // Known NT hashes for "" and "password".
        XCTAssertEqual(hexString(NtlmAuth.ntHash("")), "31d6cfe0d16ae931b73c59d7e0c089c0")
        XCTAssertEqual(hexString(NtlmAuth.ntHash("password")), "8846f7eaee8fb117ad06bdd830b7586c")

        let nt = NtlmAuth.ntHash("password")
        let v2Hash = NtlmAuth.ntlmV2Hash(user: "user", domain: "Domain", ntHash: nt)
        let expectedV2 = NtlmAuth.hmacMD5(key: nt, message: utf16LEBytes("USERDomain"))
        XCTAssertEqual(hexString(v2Hash), hexString(expectedV2))

        let serverChallenge = unhex("0123456789abcdef")
        let targetInfo = unhex("02000c0044004f004d00410049004e000000")
        let clientChallenge = unhex("f50036dccc9c4b05")
        let timestamp: UInt64 = 0x01D9_C7B3_F739_CAE2

        let response = NtlmAuth.v2Response(
            user: "user",
            domain: "Domain",
            password: "password",
            serverChallenge: serverChallenge,
            targetInfo: targetInfo,
            clientChallenge: clientChallenge,
            timestamp: timestamp
        )
        let proof = Array(response.prefix(16))
        let blob = Array(response.dropFirst(16))
        XCTAssertEqual(hexString(Array(blob.prefix(4))), "01010000")
        XCTAssertEqual(hexString(blob[16..<24].map { $0 }), "f50036dccc9c4b05")
        XCTAssertEqual(blob.count, 28 + targetInfo.count + 4)

        let expectedProof = NtlmAuth.hmacMD5(key: v2Hash, message: serverChallenge + blob)
        XCTAssertEqual(hexString(proof), hexString(expectedProof))

        let baseKey = NtlmAuth.sessionBaseKey(v2Hash: v2Hash, proof: proof)
        let expectedKey = NtlmAuth.hmacMD5(key: v2Hash, message: proof)
        XCTAssertEqual(hexString(baseKey), hexString(expectedKey))
    }

    func testNtlmType1ParseType2AndType3Layout() throws {
        let t1 = NtlmAuth.type1(domain: "DOM", workstation: "MAC")
        XCTAssertEqual(Array(t1.prefix(8)), NtlmAuth.signature)

        let targetNameBytes = utf16LEBytes("DOM")
        let targetInfo = unhex("0200060044004f004d000000")
        var t2: [UInt8] = []
        t2.append(contentsOf: NtlmAuth.signature)
        t2.append(contentsOf: NtlmAuth.le32(NtlmAuth.typeChallenge))
        t2.append(contentsOf: NtlmAuth.le16(UInt16(targetNameBytes.count)))
        t2.append(contentsOf: NtlmAuth.le16(UInt16(targetNameBytes.count)))
        t2.append(contentsOf: NtlmAuth.le32(48)) // targetName offset
        t2.append(contentsOf: NtlmAuth.le32(NtlmAuth.flagUnicode | NtlmAuth.flagTargetInfo | NtlmAuth.flagNtlm))
        t2.append(contentsOf: unhex("1122334455667788"))
        t2.append(contentsOf: [UInt8](repeating: 0, count: 8)) // reserved
        t2.append(contentsOf: NtlmAuth.le16(UInt16(targetInfo.count)))
        t2.append(contentsOf: NtlmAuth.le16(UInt16(targetInfo.count)))
        t2.append(contentsOf: NtlmAuth.le32(UInt32(48 + targetNameBytes.count)))
        t2.append(contentsOf: targetNameBytes)
        t2.append(contentsOf: targetInfo)

        let parsed = try NtlmAuth.parseType2(t2)
        XCTAssertEqual(parsed.targetName, "DOM")
        XCTAssertEqual(hexString(parsed.serverChallenge), "1122334455667788")
        XCTAssertEqual(parsed.targetInfo, targetInfo)
        XCTAssertTrue(parsed.supportsNtlmV2)

        let auth = try NtlmAuth.type3WithKey(
            challenge: parsed,
            user: "alice",
            domain: "DOM",
            password: "secret",
            clientChallenge: unhex("aabbccddeeff0011"),
            timestamp: 123456
        )
        XCTAssertEqual(Array(auth.message.prefix(8)), NtlmAuth.signature)
        XCTAssertEqual(auth.sessionBaseKey.count, 16)
    }

    // MARK: - AES-128-CMAC RFC 4493 Vectors & SP800-108 KDF

    func testAES128CMACMatchesRFC4493Vectors() {
        let key = unhex("2b7e151628aed2a6abf7158809cf4f3c")
        // Empty message
        XCTAssertEqual(hexString(SmbClient.aes128Cmac(key: key, message: [])), "bb1d6929e95937287fa37d129b756746")
        // 16 bytes
        let m16 = unhex("6bc1bee22e409f96e93d7e117393172a")
        XCTAssertEqual(hexString(SmbClient.aes128Cmac(key: key, message: m16)), "070a16b46b4d4144f79bdd9dd04a287c")
        // 40 bytes
        let m40 = unhex("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e5130c81c46a35ce411")
        XCTAssertEqual(hexString(SmbClient.aes128Cmac(key: key, message: m40)), "dfa66747de9ae63030ca32611497c827")

        let kdf = SmbClient.smb3Kdf(ki: key, label: Array("SMBSigningKey\0".utf8), context: [UInt8](repeating: 1, count: 64))
        XCTAssertEqual(kdf.count, 16)
    }

    // MARK: - SMB2 Wire Layout & Full Session Flow

    func testSmb2WireHeaderAndNegotiateLayout() throws {
        let negReq = Smb2Messages.negotiateRequest()
        XCTAssertEqual(negReq.count, 36 + SmbDialect.supported.count * 2)

        let header = Smb2Header(command: Smb2Command.read, status: Smb2Status.success, messageId: 42, treeId: 7, sessionId: 99)
        let encoded = header.encode()
        XCTAssertEqual(encoded.count, 64)
        let parsed = try Smb2Header.parse(encoded)
        XCTAssertEqual(parsed.command, Smb2Command.read)
        XCTAssertEqual(parsed.messageId, 42)
        XCTAssertEqual(parsed.treeId, 7)
        XCTAssertEqual(parsed.sessionId, 99)

        XCTAssertEqual(SmbDialect.name(SmbDialect.smb311), "SMB 3.1.1")
        XCTAssertEqual(SmbDialect.name(0x9999), "Unknown dialect")
    }

    func testSmbClientFullHandshake311SigningAndFileBridgePlayback() async throws {
        let filePayload = Data("SMB2/3 streaming test payload — hello world!".utf8)
        let fake = FakeSmbServer(dialect: SmbDialect.smb311, securityMode: 3, fileData: Array(filePayload))
        let transport = MemorySmbTransport { req in
            try await fake.handle(req)
        }

        let bridge = FileBridgeServer()
        defer { Task { await bridge.stop() } }

        let source = SmbSource(
            config: SourceConfig(
                id: "smb1",
                kind: .smb,
                name: "NAS SMB",
                address: "10.0.0.5",
                username: "alice",
                password: "secret",
                extra: ["share": "media", "domain": "WORKGROUP"]
            ),
            transportFactory: { transport },
            bridge: bridge
        )

        let entries = try await source.list("")
        XCTAssertEqual(entries.map(\.name), ["Shows", "movie.mkv"])
        XCTAssertTrue(entries[0].isDir)
        XCTAssertFalse(entries[1].isDir)
        XCTAssertEqual(entries[1].size, filePayload.count)

        let maybeClient = await source.client
        let client = try XCTUnwrap(maybeClient)
        let isSigned = await client.isSigned
        let neg = await client.negotiate
        let preauth = await client.preauthHash
        XCTAssertTrue(isSigned)
        XCTAssertEqual(neg?.dialect, SmbDialect.smb311)
        XCTAssertFalse(preauth.allSatisfy { $0 == 0 })

        // Verify SMB3 signing flag was applied to subsequent packets.
        let sawSignedPacket = await fake.sawSignedPacket
        XCTAssertTrue(sawSignedPacket)

        // Bridge playback via FileBridgeServer.
        let target = try await source.openEntry(entries[1])
        let url = try XCTUnwrap(target.url.flatMap(URL.init(string:)))
        let (downloaded, resp) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(downloaded, filePayload)

        // Range read over bridge.
        var req = URLRequest(url: url)
        req.setValue("bytes=7-15", forHTTPHeaderField: "Range")
        let (rangeData, rangeResp) = try await URLSession.shared.data(for: req)
        XCTAssertEqual((rangeResp as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(rangeData, filePayload.subdata(in: 7..<16))

        await source.close()
        let closed = await transport.closed
        XCTAssertTrue(closed)
    }

    func testSmbClientLogonFailureAndUnknownDialect() async throws {
        // Unknown dialect
        let badDialect = MemorySmbTransport { _ in
            let header = Smb2Header(command: Smb2Command.negotiate, flags: Smb2Header.flagServerToRedir)
            var body = Smb2Writer()
            body.u16(65)
            body.u16(0) // securityMode
            body.u16(0x9999) // unknown dialect
            body.zeros(58)
            return header.encode() + body.bytes
        }
        let c1 = SmbClient(transport: badDialect, host: "h", share: "s", username: "u", password: "p")
        do {
            try await c1.connect()
            XCTFail("Expected unknown dialect error")
        } catch let err as SmbException {
            XCTAssertTrue(err.message.contains("Unknown dialect"))
        }

        // STATUS_LOGON_FAILURE
        let fake = FakeSmbServer(dialect: SmbDialect.smb210, securityMode: 0, failAuth: true, fileData: [])
        let c2 = SmbClient(
            transport: MemorySmbTransport { try await fake.handle($0) },
            host: "h", share: "s", username: "bad", password: "pw"
        )
        do {
            try await c2.connect()
            XCTFail("Expected logon failure")
        } catch let err as SmbException {
            XCTAssertTrue(err.message.contains("Logon failure"))
        }
    }
}

// MARK: - Fake SMB2/3 Server

private actor FakeSmbServer {
    let dialect: UInt16
    let securityMode: UInt16
    let failAuth: Bool
    let fileData: [UInt8]
    private var setupStep = 0
    private(set) var sawSignedPacket = false

    init(dialect: UInt16, securityMode: UInt16, failAuth: Bool = false, fileData: [UInt8]) {
        self.dialect = dialect
        self.securityMode = securityMode
        self.failAuth = failAuth
        self.fileData = fileData
    }

    func handle(_ request: [UInt8]) throws -> [UInt8] {
        let header = try Smb2Header.parse(request)
        if (header.flags & Smb2Header.flagSigned) != 0 {
            sawSignedPacket = true
        }
        switch header.command {
        case Smb2Command.negotiate:
            var w = Smb2Writer()
            w.u16(65)
            w.u16(securityMode)
            w.u16(dialect)
            w.u16(0) // reserved
            w.zeros(16) // server guid
            w.u32(0) // capabilities
            w.u32(1 << 20) // maxTransact
            w.u32(1 << 20) // maxRead
            w.u32(1 << 20) // maxWrite
            w.zeros(16) // times
            w.u16(128) // secOffset
            w.u16(0) // secLen
            w.u32(0) // context offset
            let respHdr = Smb2Header(command: Smb2Command.negotiate, flags: Smb2Header.flagServerToRedir, messageId: header.messageId)
            return respHdr.encode() + w.bytes

        case Smb2Command.sessionSetup:
            setupStep += 1
            if setupStep == 1 {
                // Return NTLMSSP Type 2 challenge.
                let domBytes = utf16LEBytes("WORKGROUP")
                let infoBytes = unhex("02000400570047000000")
                var t2: [UInt8] = []
                t2.append(contentsOf: NtlmAuth.signature)
                t2.append(contentsOf: NtlmAuth.le32(NtlmAuth.typeChallenge))
                t2.append(contentsOf: NtlmAuth.le16(UInt16(domBytes.count)))
                t2.append(contentsOf: NtlmAuth.le16(UInt16(domBytes.count)))
                t2.append(contentsOf: NtlmAuth.le32(48))
                t2.append(contentsOf: NtlmAuth.le32(NtlmAuth.flagUnicode | NtlmAuth.flagTargetInfo | NtlmAuth.flagNtlm))
                t2.append(contentsOf: unhex("0102030405060708"))
                t2.append(contentsOf: [UInt8](repeating: 0, count: 8))
                t2.append(contentsOf: NtlmAuth.le16(UInt16(infoBytes.count)))
                t2.append(contentsOf: NtlmAuth.le16(UInt16(infoBytes.count)))
                t2.append(contentsOf: NtlmAuth.le32(UInt32(48 + domBytes.count)))
                t2.append(contentsOf: domBytes)
                t2.append(contentsOf: infoBytes)

                var w = Smb2Writer()
                w.u16(9)
                w.u16(0)
                w.u16(72) // sec offset
                w.u16(UInt16(t2.count))
                w.append(t2)
                let respHdr = Smb2Header(
                    command: Smb2Command.sessionSetup,
                    status: Smb2Status.moreProcessingRequired,
                    flags: Smb2Header.flagServerToRedir,
                    messageId: header.messageId,
                    sessionId: 0x1001
                )
                return respHdr.encode() + w.bytes
            }
            if failAuth {
                let respHdr = Smb2Header(
                    command: Smb2Command.sessionSetup,
                    status: Smb2Status.logonFailure,
                    flags: Smb2Header.flagServerToRedir,
                    messageId: header.messageId,
                    sessionId: 0x1001
                )
                return respHdr.encode()
            }
            var w = Smb2Writer()
            w.u16(9); w.u16(0); w.u16(72); w.u16(0)
            let respHdr = Smb2Header(command: Smb2Command.sessionSetup, flags: Smb2Header.flagServerToRedir, messageId: header.messageId, sessionId: 0x1001)
            return respHdr.encode() + w.bytes

        case Smb2Command.treeConnect:
            var w = Smb2Writer()
            w.u16(16); w.u8(1); w.u8(0); w.u32(0); w.u32(0); w.u32(0x001F_01FF)
            let respHdr = Smb2Header(command: Smb2Command.treeConnect, flags: Smb2Header.flagServerToRedir, messageId: header.messageId, treeId: 0x2002, sessionId: header.sessionId)
            return respHdr.encode() + w.bytes

        case Smb2Command.create:
            var w = Smb2Writer()
            w.u16(89)
            w.u8(0); w.u8(0)
            w.u32(1) // createAction
            w.zeros(40) // times + allocSize
            w.u64(UInt64(fileData.count)) // endOfFile @ 48
            w.u32(0x20) // attributes
            w.u32(0) // reserved2
            w.u64(11); w.u64(22) // persistent/volatile fileId
            w.zeros(8) // contexts
            let respHdr = Smb2Header(command: Smb2Command.create, flags: Smb2Header.flagServerToRedir, messageId: header.messageId, treeId: header.treeId, sessionId: header.sessionId)
            return respHdr.encode() + w.bytes

        case Smb2Command.queryDirectory:
            let entries: [(name: String, isDir: Bool, size: UInt64)] = [
                (".", true, 0),
                ("..", true, 0),
                ("Shows", true, 0),
                ("movie.mkv", false, UInt64(fileData.count)),
            ]
            var dirBuf: [UInt8] = []
            for (idx, item) in entries.enumerated() {
                let nameBytes = utf16LEBytes(item.name)
                let entryLen = 102 + nameBytes.count
                let paddedLen = (entryLen + 7) & ~7
                let nextOff = (idx == entries.count - 1) ? 0 : paddedLen
                var ew = Smb2Writer()
                ew.u32(UInt32(nextOff))
                ew.u32(0) // fileIndex
                ew.zeros(32) // 4 timestamps
                ew.u64(item.size) // EndOfFile @ 40
                ew.u64(item.size) // AllocationSize @ 48
                ew.u32(item.isDir ? 0x10 : 0x20) // FileAttributes @ 56
                ew.u32(UInt32(nameBytes.count)) // FileNameLength @ 60
                ew.u32(0) // EaSize @ 64
                ew.u8(0); ew.u8(0) // ShortNameLength + Reserved @ 68
                ew.zeros(24) // ShortName @ 70
                ew.u64(UInt64(idx + 1)) // FileId @ 94
                ew.append(nameBytes) // FileName @ 102
                if paddedLen > entryLen {
                    ew.zeros(paddedLen - entryLen)
                }
                dirBuf.append(contentsOf: ew.bytes)
            }
            var w = Smb2Writer()
            w.u16(9)
            w.u16(72) // outputBufferOffset (64 + 8)
            w.u32(UInt32(dirBuf.count))
            w.append(dirBuf)
            let respHdr = Smb2Header(command: Smb2Command.queryDirectory, flags: Smb2Header.flagServerToRedir, messageId: header.messageId, treeId: header.treeId, sessionId: header.sessionId)
            return respHdr.encode() + w.bytes

        case Smb2Command.read:
            let reqLen = Int(UInt32(request[64 + 4]) | (UInt32(request[64 + 5]) << 8) | (UInt32(request[64 + 6]) << 16) | (UInt32(request[64 + 7]) << 24))
            var reqOff: UInt64 = 0
            for i in 0..<8 { reqOff |= UInt64(request[64 + 8 + i]) << (8 * i) }
            let start = min(Int(reqOff), fileData.count)
            let end = min(start + reqLen, fileData.count)
            let slice = Array(fileData[start..<end])
            let remaining = UInt32(fileData.count - end)
            var w = Smb2Writer()
            w.u16(17)
            w.u8(80) // DataOffset (64 + 16)
            w.u8(0)
            w.u32(UInt32(slice.count))
            w.u32(remaining)
            w.u32(0)
            w.append(slice)
            let respHdr = Smb2Header(command: Smb2Command.read, flags: Smb2Header.flagServerToRedir, messageId: header.messageId, treeId: header.treeId, sessionId: header.sessionId)
            return respHdr.encode() + w.bytes

        default:
            let respHdr = Smb2Header(command: header.command, flags: Smb2Header.flagServerToRedir, messageId: header.messageId, treeId: header.treeId, sessionId: header.sessionId)
            return respHdr.encode()
        }
    }
}
