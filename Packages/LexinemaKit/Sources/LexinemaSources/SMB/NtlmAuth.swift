import Foundation
import CryptoKit

/// Parsed NTLMSSP Type 2 (Challenge) message.
public struct NtlmChallenge: Sendable, Equatable {
    public let targetName: String
    public let flags: UInt32
    public let serverChallenge: [UInt8]
    public let targetInfo: [UInt8]

    public init(
        targetName: String,
        flags: UInt32,
        serverChallenge: [UInt8],
        targetInfo: [UInt8]
    ) {
        self.targetName = targetName
        self.flags = flags
        self.serverChallenge = serverChallenge
        self.targetInfo = targetInfo
    }

    public var supportsNtlmV2: Bool {
        (flags & NtlmAuth.flagNtlmv2) == NtlmAuth.flagNtlmv2 || (flags & NtlmAuth.flagTargetInfo) != 0
    }
}

/// Pure Swift NTLMv2 authentication primitives (MS-NLMP + RFC 1320 MD4 + CryptoKit HMAC-MD5).
public enum NtlmAuth {
    public static let signature: [UInt8] = [0x4E, 0x54, 0x4C, 0x4D, 0x53, 0x53, 0x50, 0x00] // "NTLMSSP\0"

    public static let typeNegotiate: UInt32 = 1
    public static let typeChallenge: UInt32 = 2
    public static let typeAuthenticate: UInt32 = 3

    // Negotiation flags (MS-NLMP 2.2.2.5 subset)
    public static let flagUnicode: UInt32 = 0x0000_0001
    public static let flagRequestTarget: UInt32 = 0x0000_0004
    public static let flagNtlm: UInt32 = 0x0000_0200
    public static let flagAlwaysSign: UInt32 = 0x0000_8000
    public static let flagExtendedSessionSecurity: UInt32 = 0x0008_0000
    public static let flagTargetInfo: UInt32 = 0x0080_0000
    public static let flagNtlmv2: UInt32 = 0x0008_0000 | 0x0080_0000 | 0x0000_0200
    public static let flag128: UInt32 = 0x2000_0000
    public static let flag56: UInt32 = 0x8000_0000
    public static let flagVersion: UInt32 = 0x0200_0000

    private static let filetimeEpochOffset: UInt64 = 116_444_736_000_000_000

    /// NT Hash = MD4(UTF-16LE(password)).
    public static func ntHash(_ password: String) -> [UInt8] {
        md4(utf16LE(password))
    }

    /// NTLMv2 Hash = HMAC-MD5(ntHash, UTF-16LE(UPPER(user) + domain)).
    public static func ntlmV2Hash(user: String, domain: String, ntHash: [UInt8]) -> [UInt8] {
        let key = utf16LE(user.uppercased() + domain)
        return hmacMD5(key: ntHash, message: key)
    }

    /// Builds the NTLMv2 client blob containing `targetInfo`.
    public static func v2Blob(
        targetInfo: [UInt8],
        timestamp: UInt64,
        clientChallenge: [UInt8]
    ) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(28 + targetInfo.count + 4)
        out.append(contentsOf: [0x01, 0x01, 0x00, 0x00]) // blob signature
        out.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // reserved
        out.append(contentsOf: le64(timestamp))
        out.append(contentsOf: clientChallenge)
        out.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // unknown
        out.append(contentsOf: targetInfo)
        out.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // terminator
        return out
    }

    /// NTProofStr = HMAC-MD5(v2Hash, serverChallenge + blob).
    public static func ntProofStr(
        v2Hash: [UInt8],
        serverChallenge: [UInt8],
        blob: [UInt8]
    ) -> [UInt8] {
        var message: [UInt8] = []
        message.reserveCapacity(serverChallenge.count + blob.count)
        message.append(contentsOf: serverChallenge)
        message.append(contentsOf: blob)
        return hmacMD5(key: v2Hash, message: message)
    }

    /// NTLMv2 Response = NTProofStr + blob.
    public static func v2Response(
        user: String,
        domain: String,
        password: String,
        serverChallenge: [UInt8],
        targetInfo: [UInt8],
        clientChallenge: [UInt8],
        timestamp: UInt64? = nil
    ) -> [UInt8] {
        let hash = ntlmV2Hash(user: user, domain: domain, ntHash: ntHash(password))
        let effectiveTimestamp = timestamp ?? (UInt64(max(0, Date().timeIntervalSince1970 * 1000)) * 10_000 + filetimeEpochOffset)
        let blob = v2Blob(targetInfo: targetInfo, timestamp: effectiveTimestamp, clientChallenge: clientChallenge)
        let proof = ntProofStr(v2Hash: hash, serverChallenge: serverChallenge, blob: blob)
        return proof + blob
    }

    /// SessionBaseKey = HMAC-MD5(v2Hash, NTProofStr).
    public static func sessionBaseKey(v2Hash: [UInt8], proof: [UInt8]) -> [UInt8] {
        hmacMD5(key: v2Hash, message: proof)
    }

    /// Constructs NTLMSSP Type 1 (Negotiate) message.
    public static func type1(
        domain: String = "",
        workstation: String = "",
        flags: UInt32 = flagUnicode
            | flagRequestTarget
            | flagNtlm
            | flagAlwaysSign
            | flagExtendedSessionSecurity
            | flagTargetInfo
            | flag128
            | flag56
            | flagVersion
    ) -> [UInt8] {
        let domainBytes = utf16LE(domain)
        let workstationBytes = utf16LE(workstation)
        let fixed: UInt32 = 32
        let domainOffset = fixed
        let workstationOffset = domainOffset + UInt32(domainBytes.count)

        var out: [UInt8] = []
        out.append(contentsOf: signature)
        out.append(contentsOf: le32(typeNegotiate))
        out.append(contentsOf: le32(flags))
        out.append(contentsOf: securityBuffer(length: domainBytes.count, offset: domainOffset))
        out.append(contentsOf: securityBuffer(length: workstationBytes.count, offset: workstationOffset))
        out.append(contentsOf: domainBytes)
        out.append(contentsOf: workstationBytes)
        return out
    }

    /// Parses NTLMSSP Type 2 (Challenge) message.
    public static func parseType2(_ message: [UInt8]) throws -> NtlmChallenge {
        guard message.count >= 32, hasSignature(message) else {
            throw SmbException("Invalid MIC sequence, expect NTLMSSP")
        }
        let type = ru32(message, 8)
        guard type == typeChallenge else {
            throw SmbException("Not an NTLMSSP challenge (type=\(type))")
        }
        let flags = ru32(message, 20)
        let serverChallenge = Array(message[24..<32])
        var targetName = ""
        var targetInfo: [UInt8] = []

        if message.count >= 48 {
            let targetLen = Int(ru16(message, 12))
            let targetOffset = Int(ru32(message, 16))
            if targetOffset + targetLen <= message.count {
                targetName = utf16LEDecode(Array(message[targetOffset..<(targetOffset + targetLen)]))
            }
            let infoLen = Int(ru16(message, 40))
            let infoOffset = Int(ru32(message, 44))
            if infoOffset + infoLen <= message.count {
                targetInfo = Array(message[infoOffset..<(infoOffset + infoLen)])
            }
        }

        return NtlmChallenge(
            targetName: targetName,
            flags: flags,
            serverChallenge: serverChallenge,
            targetInfo: targetInfo
        )
    }

    /// Constructs NTLMSSP Type 3 (Authenticate) message and returns the derived `sessionBaseKey`.
    public static func type3WithKey(
        challenge: NtlmChallenge,
        user: String,
        domain: String,
        password: String,
        clientChallenge: [UInt8],
        timestamp: UInt64? = nil
    ) throws -> (message: [UInt8], sessionBaseKey: [UInt8]) {
        let v2Hash = ntlmV2Hash(user: user, domain: domain, ntHash: ntHash(password))
        let ntResponse = v2Response(
            user: user,
            domain: domain,
            password: password,
            serverChallenge: challenge.serverChallenge,
            targetInfo: challenge.targetInfo,
            clientChallenge: clientChallenge,
            timestamp: timestamp
        )
        let proof = Array(ntResponse.prefix(16))
        let key = sessionBaseKey(v2Hash: v2Hash, proof: proof)
        guard !key.isEmpty else {
            throw SmbException("Failed to establish session with SMB server")
        }

        let lmResponse = [UInt8](repeating: 0, count: 24)
        let domainBytes = utf16LE(domain)
        let userBytes = utf16LE(user)
        let workstationBytes = utf16LE("")
        let sessionKey: [UInt8] = []

        let flags = challenge.flags
        let versionPad = (flags & flagVersion) != 0 ? 8 : 0
        let versionBytes = [UInt8](repeating: 0, count: versionPad)
        var offset = UInt32(64 + versionPad)

        let lmOffset = offset; offset += UInt32(lmResponse.count)
        let ntOffset = offset; offset += UInt32(ntResponse.count)
        let domainOffset = offset; offset += UInt32(domainBytes.count)
        let userOffset = offset; offset += UInt32(userBytes.count)
        let workstationOffset = offset; offset += UInt32(workstationBytes.count)
        let sessionKeyOffset = offset

        var out: [UInt8] = []
        out.append(contentsOf: signature)
        out.append(contentsOf: le32(typeAuthenticate))
        out.append(contentsOf: securityBuffer(length: lmResponse.count, offset: lmOffset))
        out.append(contentsOf: securityBuffer(length: ntResponse.count, offset: ntOffset))
        out.append(contentsOf: securityBuffer(length: domainBytes.count, offset: domainOffset))
        out.append(contentsOf: securityBuffer(length: userBytes.count, offset: userOffset))
        out.append(contentsOf: securityBuffer(length: workstationBytes.count, offset: workstationOffset))
        out.append(contentsOf: securityBuffer(length: sessionKey.count, offset: sessionKeyOffset))
        out.append(contentsOf: le32(flags))
        out.append(contentsOf: versionBytes)
        out.append(contentsOf: lmResponse)
        out.append(contentsOf: ntResponse)
        out.append(contentsOf: domainBytes)
        out.append(contentsOf: userBytes)
        out.append(contentsOf: workstationBytes)
        out.append(contentsOf: sessionKey)

        return (message: out, sessionBaseKey: key)
    }

    public static func type3(
        challenge: NtlmChallenge,
        user: String,
        domain: String,
        password: String,
        clientChallenge: [UInt8],
        timestamp: UInt64? = nil
    ) throws -> [UInt8] {
        try type3WithKey(
            challenge: challenge,
            user: user,
            domain: domain,
            password: password,
            clientChallenge: clientChallenge,
            timestamp: timestamp
        ).message
    }

    // MARK: - Crypto primitives

    /// HMAC-MD5 via Apple CryptoKit.
    public static func hmacMD5(key: [UInt8], message: [UInt8]) -> [UInt8] {
        let symKey = SymmetricKey(data: key)
        let code = HMAC<Insecure.MD5>.authenticationCode(for: message, using: symKey)
        return Array(code)
    }

    /// RFC 1320 MD4 message digest.
    public static func md4(_ input: [UInt8]) -> [UInt8] {
        let bitLength = UInt64(input.count) &* 8
        var padded = input
        padded.append(0x80)
        while padded.count % 64 != 56 {
            padded.append(0)
        }
        padded.append(contentsOf: le64(bitLength))

        var a: UInt32 = 0x6745_2301
        var b: UInt32 = 0xEFCD_AB89
        var c: UInt32 = 0x98BA_DCFE
        var d: UInt32 = 0x1032_5476

        @inline(__always) func f(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) | (~x & z) }
        @inline(__always) func g(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) | (x & z) | (y & z) }
        @inline(__always) func h(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { x ^ y ^ z }
        @inline(__always) func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }

        var x = [UInt32](repeating: 0, count: 16)
        var chunk = 0
        while chunk < padded.count {
            for j in 0..<16 {
                let o = chunk + j * 4
                x[j] = UInt32(padded[o])
                    | (UInt32(padded[o + 1]) << 8)
                    | (UInt32(padded[o + 2]) << 16)
                    | (UInt32(padded[o + 3]) << 24)
            }
            let aa = a, bb = b, cc = c, dd = d

            // Round 1
            let s1: [UInt32] = [3, 7, 11, 19]
            for i in 0..<16 {
                let k = i
                switch i % 4 {
                case 0: a = rotl(a &+ f(b, c, d) &+ x[k], s1[0])
                case 1: d = rotl(d &+ f(a, b, c) &+ x[k], s1[1])
                case 2: c = rotl(c &+ f(d, a, b) &+ x[k], s1[2])
                default: b = rotl(b &+ f(c, d, a) &+ x[k], s1[3])
                }
            }

            // Round 2
            let order2 = [0, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15]
            let s2: [UInt32] = [3, 5, 9, 13]
            for i in 0..<16 {
                let k = order2[i]
                switch i % 4 {
                case 0: a = rotl(a &+ g(b, c, d) &+ x[k] &+ 0x5A82_7999, s2[0])
                case 1: d = rotl(d &+ g(a, b, c) &+ x[k] &+ 0x5A82_7999, s2[1])
                case 2: c = rotl(c &+ g(d, a, b) &+ x[k] &+ 0x5A82_7999, s2[2])
                default: b = rotl(b &+ g(c, d, a) &+ x[k] &+ 0x5A82_7999, s2[3])
                }
            }

            // Round 3
            let order3 = [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15]
            let s3: [UInt32] = [3, 9, 11, 15]
            for i in 0..<16 {
                let k = order3[i]
                switch i % 4 {
                case 0: a = rotl(a &+ h(b, c, d) &+ x[k] &+ 0x6ED9_EBA1, s3[0])
                case 1: d = rotl(d &+ h(a, b, c) &+ x[k] &+ 0x6ED9_EBA1, s3[1])
                case 2: c = rotl(c &+ h(d, a, b) &+ x[k] &+ 0x6ED9_EBA1, s3[2])
                default: b = rotl(b &+ h(c, d, a) &+ x[k] &+ 0x6ED9_EBA1, s3[3])
                }
            }

            a &+= aa
            b &+= bb
            c &+= cc
            d &+= dd
            chunk += 64
        }

        return le32(a) + le32(b) + le32(c) + le32(d)
    }

    // MARK: - Helpers

    private static func hasSignature(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 8 else { return false }
        for i in 0..<8 where bytes[i] != signature[i] { return false }
        return true
    }

    private static func securityBuffer(length: Int, offset: UInt32) -> [UInt8] {
        le16(UInt16(length)) + le16(UInt16(length)) + le32(offset)
    }

    static func le16(_ v: UInt16) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]
    }

    static func le32(_ v: UInt32) -> [UInt8] {
        [
            UInt8(v & 0xFF),
            UInt8((v >> 8) & 0xFF),
            UInt8((v >> 16) & 0xFF),
            UInt8((v >> 24) & 0xFF),
        ]
    }

    static func le64(_ v: UInt64) -> [UInt8] {
        (0..<8).map { UInt8((v >> (8 * $0)) & 0xFF) }
    }

    private static func ru16(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
    }

    private static func ru32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o])
            | (UInt32(b[o + 1]) << 8)
            | (UInt32(b[o + 2]) << 16)
            | (UInt32(b[o + 3]) << 24)
    }

    public static func utf16LE(_ string: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(string.utf16.count * 2)
        for unit in string.utf16 {
            out.append(UInt8(unit & 0xFF))
            out.append(UInt8((unit >> 8) & 0xFF))
        }
        return out
    }

    public static func utf16LEDecode(_ bytes: [UInt8]) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var i = 0
        while i + 1 < bytes.count {
            units.append(UInt16(bytes[i]) | (UInt16(bytes[i + 1]) << 8))
            i += 2
        }
        return String(decoding: units, as: UTF16.self)
    }
}
