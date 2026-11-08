/// SMB2/3 客户端（纯 Dart）—— 对应原版 `sources/smb/smb_client.dart`。
///
/// 原版证据：`package:smb_connect/src/dialect_version.dart`、`NTLMSSP_VERSION`、
/// `SmbTransport cant send request`、`Logon failure: ...`、`Unknown dialect`、
/// `Missing preauthIntegrityHash for SMB 3.1`、`Failed to close the SMB connection`
/// —— 即**不挂载**，走 SMB2/3 原生报文的纯 Dart 实现（对比克隆 P1 的
/// `mount_smbfs` 挂载桥，这是本阶段替换掉的 D2 差异）。
///
/// 本文件包含三层：
/// 1. [Ntlm]：NTLMv2 认证原语（MD4/HMAC-MD5，含已知测试向量）；
/// 2. SMB2 报文编解码（NEGOTIATE / SESSION_SETUP / TREE_CONNECT / CREATE /
///    READ / CLOSE / QUERY_DIRECTORY）；
/// 3. [SmbClient]：把上述报文按顺序串成会话（transport 可注入，便于测试）。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

// ---------------------------------------------------------------------------
// 1. NTLM
// ---------------------------------------------------------------------------

/// NTLMv2 认证原语。
///
/// 只用 `package:crypto` 提供的 MD5/HMAC-SHA256，MD4 与 NTLMv2 组合按 MS-NLMP
/// 自行实现（`crypto` 不含 MD4）。
abstract final class Ntlm {
  static const List<int> signature = [0x4E, 0x54, 0x4C, 0x4D, 0x53, 0x53, 0x50, 0x00]; // "NTLMSSP\0"

  static const int typeNegotiate = 1;
  static const int typeChallenge = 2;
  static const int typeAuthenticate = 3;

  /// 协商标志（MS-NLMP 2.2.2.5 的子集）。
  static const int flagUnicode = 0x00000001;
  static const int flagRequestTarget = 0x00000004;
  static const int flagNtlm = 0x00000200;
  static const int flagAlwaysSign = 0x00008000;
  static const int flagExtendedSessionSecurity = 0x00080000;
  static const int flagTargetInfo = 0x00800000;
  static const int flagNtlmv2 = 0x00080000 | 0x00800000 | 0x00000200;
  static const int flag128 = 0x20000000;
  static const int flag56 = 0x80000000;
  static const int flagVersion = 0x02000000;

  /// NT 哈希 = MD4(UTF-16LE(password))。
  static Uint8List ntHash(String password) =>
      md4(_utf16le(password));

  /// NTLMv2 哈希 = HMAC-MD5(NT哈希, UTF-16LE(UPPER(user) + domain))。
  static Uint8List ntlmV2Hash(String user, String domain, Uint8List ntHashBytes) {
    final key = _utf16le(user.toUpperCase() + domain);
    return Uint8List.fromList(
      crypto.Hmac(crypto.md5, ntHashBytes).convert(key).bytes,
    );
  }

  /// 构造 NTLMv2 的 `blob`（含目标信息）。
  static Uint8List v2Blob({
    required List<int> targetInfo,
    required int timestamp,
    required List<int> clientChallenge,
  }) {
    final out = BytesBuilder()
      ..add([0x01, 0x01, 0x00, 0x00]) // blob signature
      ..add([0x00, 0x00, 0x00, 0x00]) // reserved
      ..add(_le64(timestamp))
      ..add(clientChallenge)
      ..add([0x00, 0x00, 0x00, 0x00]) // unknown
      ..add(targetInfo)
      ..add([0x00, 0x00, 0x00, 0x00]); // terminator
    return out.takeBytes();
  }

  /// NTProofStr = HMAC-MD5(NTLMv2哈希, serverChallenge + blob)。
  static Uint8List ntProofStr(
    Uint8List v2Hash,
    List<int> serverChallenge,
    List<int> blob,
  ) {
    final message = BytesBuilder()
      ..add(serverChallenge)
      ..add(blob);
    return Uint8List.fromList(
      crypto.Hmac(crypto.md5, v2Hash).convert(message.takeBytes()).bytes,
    );
  }

  /// NTLMv2 响应 = NTProofStr + blob。
  static Uint8List v2Response({
    required String user,
    required String domain,
    required String password,
    required List<int> serverChallenge,
    required List<int> targetInfo,
    required List<int> clientChallenge,
    int? timestamp,
  }) {
    final hash = ntlmV2Hash(user, domain, ntHash(password));
    final blob = v2Blob(
      targetInfo: targetInfo,
      timestamp: timestamp ?? DateTime.now().toUtc().millisecondsSinceEpoch * 10000,
      clientChallenge: clientChallenge,
    );
    final proof = ntProofStr(hash, serverChallenge, blob);
    return Uint8List.fromList([...proof, ...blob]);
  }

  /// 会话基密钥 = HMAC-MD5(NTLMv2哈希, NTProofStr)。
  static Uint8List sessionBaseKey(Uint8List v2Hash, Uint8List proof) =>
      Uint8List.fromList(crypto.Hmac(crypto.md5, v2Hash).convert(proof).bytes);

  /// 构造 NTLMSSP type 1（Negotiate）报文。
  static Uint8List type1({
    String domain = '',
    String workstation = '',
    int flags = flagUnicode |
        flagRequestTarget |
        flagNtlm |
        flagAlwaysSign |
        flagExtendedSessionSecurity |
        flagTargetInfo |
        flag128 |
        flag56 |
        flagVersion,
  }) {
    final domainBytes = _utf16le(domain);
    final workstationBytes = _utf16le(workstation);
    const fixed = 32; // signature(8)+type(4)+flags(4)+domain(8)+ws(8)
    final domainOffset = fixed;
    final workstationOffset = domainOffset + domainBytes.length;
    final out = BytesBuilder()
      ..add(signature)
      ..add(_le32(typeNegotiate))
      ..add(_le32(flags))
      ..add(_securityBuffer(domainBytes.length, domainOffset))
      ..add(_securityBuffer(workstationBytes.length, workstationOffset))
      ..add(domainBytes)
      ..add(workstationBytes);
    return out.takeBytes();
  }

  /// 解析 NTLMSSP type 2（Challenge）。
  static NtlmChallenge parseType2(List<int> message) {
    if (message.length < 32 || !_hasSignature(message)) {
      throw const SmbException('Invalid MIC sequence, expect NTLMSSP');
    }
    final type = _ru32(message, 8);
    if (type != typeChallenge) {
      throw SmbException('不是 NTLMSSP challenge（type=$type）');
    }
    final flags = _ru32(message, 20);
    final challenge = Uint8List.fromList(message.sublist(24, 32));
    var targetName = '';
    var targetInfo = <int>[];
    if (message.length >= 48) {
      final targetLen = _ru16(message, 12);
      final targetOffset = _ru32(message, 16);
      if (targetOffset + targetLen <= message.length) {
        targetName = _utf16leDecode(message.sublist(targetOffset, targetOffset + targetLen));
      }
      if (message.length >= 48) {
        final infoLen = _ru16(message, 40);
        final infoOffset = _ru32(message, 44);
        if (infoOffset + infoLen <= message.length) {
          targetInfo = message.sublist(infoOffset, infoOffset + infoLen);
        }
      }
    }
    return NtlmChallenge(
      targetName: targetName,
      flags: flags,
      serverChallenge: challenge,
      targetInfo: targetInfo,
    );
  }

  /// 构造 NTLMSSP type 3（Authenticate）。
  static Uint8List type3({
    required NtlmChallenge challenge,
    required String user,
    required String domain,
    required String password,
    required List<int> clientChallenge,
    int? timestamp,
  }) {
    final v2Hash = ntlmV2Hash(user, domain, ntHash(password));
    final response = v2Response(
      user: user,
      domain: domain,
      password: password,
      serverChallenge: challenge.serverChallenge,
      targetInfo: challenge.targetInfo,
      clientChallenge: clientChallenge,
      timestamp: timestamp,
    );
    final proof = Uint8List.fromList(response.sublist(0, 16));
    final key = sessionBaseKey(v2Hash, proof);
    if (key.isEmpty) {
      throw const SmbException('Failed to establish session with SMB server');
    }

    final lmResponse = Uint8List(24); // LMv2 留空（NT 优先）
    final ntResponse = response;
    final domainBytes = _utf16le(domain);
    final userBytes = _utf16le(user);
    final workstationBytes = _utf16le('');
    final sessionKey = Uint8List(0);

    // MS-NLMP：AUTHENTICATE 固定段 64 字节（signature+type+6 buffer+flags），
    // 声明 NEGOTIATE_VERSION 时其后还有 8 字节版本结构，负载从其后开始。
    final flags = challenge.flags;
    final versionPad = (flags & flagVersion) != 0 ? 8 : 0;
    final fixed = 64 + versionPad;
    final versionBytes = List<int>.filled(versionPad, 0);
    var offset = fixed;
    final lmOffset = offset;
    offset += lmResponse.length;
    final ntOffset = offset;
    offset += ntResponse.length;
    final domainOffset = offset;
    offset += domainBytes.length;
    final userOffset = offset;
    offset += userBytes.length;
    final workstationOffset = offset;
    offset += workstationBytes.length;
    final sessionKeyOffset = offset;

    final out = BytesBuilder()
      ..add(signature)
      ..add(_le32(typeAuthenticate))
      ..add(_securityBuffer(lmResponse.length, lmOffset))
      ..add(_securityBuffer(ntResponse.length, ntOffset))
      ..add(_securityBuffer(domainBytes.length, domainOffset))
      ..add(_securityBuffer(userBytes.length, userOffset))
      ..add(_securityBuffer(workstationBytes.length, workstationOffset))
      ..add(_securityBuffer(sessionKey.length, sessionKeyOffset))
      ..add(_le32(flags))
      ..add(versionBytes)
      ..add(lmResponse)
      ..add(ntResponse)
      ..add(domainBytes)
      ..add(userBytes)
      ..add(workstationBytes)
      ..add(sessionKey);
    return out.takeBytes();
  }

  // ---- 内部小工具 ----

  static bool _hasSignature(List<int> bytes) {
    if (bytes.length < 8) return false;
    for (var i = 0; i < 8; i++) {
      if (bytes[i] != signature[i]) return false;
    }
    return true;
  }

  static List<int> _securityBuffer(int length, int offset) =>
      [..._le16(length), ..._le16(length), ..._le32(offset)];

  static List<int> _le16(int v) => [v & 0xff, (v >> 8) & 0xff];
  static List<int> _le32(int v) =>
      [v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff];
  static List<int> _le64(int v) => [
        for (var i = 0; i < 8; i++) (v >> (8 * i)) & 0xff,
      ];

  static int _ru16(List<int> b, int o) => b[o] | (b[o + 1] << 8);
  static int _ru32(List<int> b, int o) =>
      b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24);

  static Uint8List _utf16le(String s) {
    final out = Uint8List(s.length * 2);
    for (var i = 0; i < s.length; i++) {
      final code = s.codeUnitAt(i);
      out[i * 2] = code & 0xff;
      out[i * 2 + 1] = (code >> 8) & 0xff;
    }
    return out;
  }

  static String _utf16leDecode(List<int> bytes) {
    final codes = <int>[];
    for (var i = 0; i + 1 < bytes.length; i += 2) {
      codes.add(bytes[i] | (bytes[i + 1] << 8));
    }
    return String.fromCharCodes(codes);
  }

  /// MD4（RFC 1320）——NTLM 的 NT 哈希需要它，`crypto` 未提供。
  static Uint8List md4(List<int> input) {
    final ml = input.length * 8;
    final padded = <int>[...input, 0x80];
    while (padded.length % 64 != 56) {
      padded.add(0);
    }
    for (var i = 0; i < 8; i++) {
      padded.add((ml >> (8 * i)) & 0xff);
    }

    var a = 0x67452301;
    var b = 0xefcdab89;
    var c = 0x98badcfe;
    var d = 0x10325476;

    int f(int x, int y, int z) => (x & y) | (~x & z);
    int g(int x, int y, int z) => (x & y) | (x & z) | (y & z);
    int h(int x, int y, int z) => x ^ y ^ z;
    // 先截到 32 位再移位：入参是未掩码的三数之和，右移会把进位带进循环。
    int rotl(int x, int n) {
      x &= 0xFFFFFFFF;
      return ((x << n) | (x >> (32 - n))) & 0xFFFFFFFF;
    }

    for (var chunk = 0; chunk < padded.length; chunk += 64) {
      final x = List<int>.generate(
        16,
        (j) =>
            padded[chunk + j * 4] |
            (padded[chunk + j * 4 + 1] << 8) |
            (padded[chunk + j * 4 + 2] << 16) |
            (padded[chunk + j * 4 + 3] << 24),
      );
      final aa = a, bb = b, cc = c, dd = d;

      // Round 1
      const s1 = [3, 7, 11, 19];
      for (var i = 0; i < 16; i++) {
        final k = i;
        switch (i % 4) {
          case 0:
            a = rotl(a + f(b, c, d) + x[k], s1[0]);
          case 1:
            d = rotl(d + f(a, b, c) + x[k], s1[1]);
          case 2:
            c = rotl(c + f(d, a, b) + x[k], s1[2]);
          default:
            b = rotl(b + f(c, d, a) + x[k], s1[3]);
        }
      }

      // Round 2
      const order2 = [0, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15];
      const s2 = [3, 5, 9, 13];
      for (var i = 0; i < 16; i++) {
        final k = order2[i];
        switch (i % 4) {
          case 0:
            a = rotl(a + g(b, c, d) + x[k] + 0x5A827999, s2[0]);
          case 1:
            d = rotl(d + g(a, b, c) + x[k] + 0x5A827999, s2[1]);
          case 2:
            c = rotl(c + g(d, a, b) + x[k] + 0x5A827999, s2[2]);
          default:
            b = rotl(b + g(c, d, a) + x[k] + 0x5A827999, s2[3]);
        }
      }

      // Round 3
      const order3 = [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15];
      const s3 = [3, 9, 11, 15];
      for (var i = 0; i < 16; i++) {
        final k = order3[i];
        switch (i % 4) {
          case 0:
            a = rotl(a + h(b, c, d) + x[k] + 0x6ED9EBA1, s3[0]);
          case 1:
            d = rotl(d + h(a, b, c) + x[k] + 0x6ED9EBA1, s3[1]);
          case 2:
            c = rotl(c + h(d, a, b) + x[k] + 0x6ED9EBA1, s3[2]);
          default:
            b = rotl(b + h(c, d, a) + x[k] + 0x6ED9EBA1, s3[3]);
        }
      }

      a = (a + aa) & 0xFFFFFFFF;
      b = (b + bb) & 0xFFFFFFFF;
      c = (c + cc) & 0xFFFFFFFF;
      d = (d + dd) & 0xFFFFFFFF;
    }

    return Uint8List.fromList([..._le32(a), ..._le32(b), ..._le32(c), ..._le32(d)]);
  }
}

/// NTLMSSP type 2 的解析结果。
class NtlmChallenge {
  const NtlmChallenge({
    required this.targetName,
    required this.flags,
    required this.serverChallenge,
    required this.targetInfo,
  });

  final String targetName;
  final int flags;
  final Uint8List serverChallenge;
  final List<int> targetInfo;

  bool get supportsNtlmV2 =>
      (flags & Ntlm.flagNtlmv2) == Ntlm.flagNtlmv2 ||
      (flags & Ntlm.flagTargetInfo) != 0;
}

// ---------------------------------------------------------------------------
// 2. SMB2 报文
// ---------------------------------------------------------------------------

/// SMB2 命令号。
abstract final class Smb2Command {
  static const int negotiate = 0x0000;
  static const int sessionSetup = 0x0001;
  static const int logoff = 0x0002;
  static const int treeConnect = 0x0003;
  static const int treeDisconnect = 0x0004;
  static const int create = 0x0005;
  static const int close = 0x0006;
  static const int read = 0x0008;
  static const int write = 0x0009;
  static const int queryDirectory = 0x000E;
}

/// SMB2 方言。
abstract final class SmbDialect {
  static const int smb202 = 0x0202;
  static const int smb210 = 0x0210;
  static const int smb300 = 0x0300;
  static const int smb302 = 0x0302;
  static const int smb311 = 0x0311;

  static const List<int> supported = [smb202, smb210, smb300, smb302, smb311];

  static String name(int dialect) => switch (dialect) {
        smb202 => 'SMB 2.0.2',
        smb210 => 'SMB 2.1',
        smb300 => 'SMB 3.0',
        smb302 => 'SMB 3.0.2',
        smb311 => 'SMB 3.1.1',
        _ => 'Unknown dialect',
      };
}

/// SMB2 状态码。
abstract final class Smb2Status {
  static const int success = 0x00000000;
  static const int moreProcessingRequired = 0xC0000016;
  static const int logonFailure = 0xC000006D;
  static const int statusNotFound = 0xC0000034;
  static const int statusEndOfFile = 0xC0000011;
  static const int noMoreFiles = 0x80000006;

  static String describe(int status) => switch (status) {
        success => 'SUCCESS',
        moreProcessingRequired => 'STATUS_MORE_PROCESSING_REQUIRED',
        logonFailure => 'STATUS_LOGON_FAILURE',
        statusNotFound => 'STATUS_OBJECT_NAME_NOT_FOUND',
        statusEndOfFile => 'STATUS_END_OF_FILE',
        noMoreFiles => 'STATUS_NO_MORE_FILES',
        _ => '0x${status.toRadixString(16).padLeft(8, '0')}',
      };
}

/// SMB2 头（64 字节）。
class Smb2Header {
  Smb2Header({
    required this.command,
    this.status = 0,
    this.flags = 0,
    this.messageId = 0,
    this.treeId = 0,
    this.sessionId = 0,
    this.creditRequest = 1,
    this.signature,
  });

  static const int size = 64;
  static const List<int> protocolId = [0xFE, 0x53, 0x4D, 0x42]; // \xFESMB

  final int command;
  int status;
  int flags;
  int messageId;
  int treeId;
  int sessionId;
  int creditRequest;
  Uint8List? signature;

  static const int flagServerToRedir = 0x00000001;

  bool get isResponse => (flags & flagServerToRedir) != 0;

  Uint8List encode() {
    final out = Uint8List(size);
    final view = ByteData.sublistView(out);
    view.setUint8(0, protocolId[0]);
    view.setUint8(1, protocolId[1]);
    view.setUint8(2, protocolId[2]);
    view.setUint8(3, protocolId[3]);
    view.setUint16(4, 64, Endian.little); // StructureSize
    view.setUint16(6, 1, Endian.little); // CreditCharge
    view.setUint32(8, status, Endian.little);
    view.setUint16(12, command, Endian.little);
    view.setUint16(14, creditRequest, Endian.little);
    view.setUint32(16, flags, Endian.little);
    view.setUint32(20, 0, Endian.little); // NextCommand
    view.setUint64(24, messageId, Endian.little);
    view.setUint32(32, 0, Endian.little); // Reserved / AsyncId
    view.setUint32(36, treeId, Endian.little);
    view.setUint64(40, sessionId, Endian.little);
    if (signature != null && signature!.length == 16) {
      out.setRange(48, 64, signature!);
    }
    return out;
  }

  static Smb2Header parse(List<int> bytes) {
    if (bytes.length < size) {
      throw const SmbException('SMB2 报文过短');
    }
    final view = ByteData.sublistView(Uint8List.fromList(bytes.sublist(0, size)));
    if (view.getUint8(0) != protocolId[0] ||
        view.getUint8(1) != protocolId[1] ||
        view.getUint8(2) != protocolId[2] ||
        view.getUint8(3) != protocolId[3]) {
      throw const SmbException('无效的 SMB2 协议标识');
    }
    final structureSize = view.getUint16(4, Endian.little);
    if (structureSize != 64) {
      throw SmbException('Error structureSize should be 64, got $structureSize');
    }
    return Smb2Header(
      command: view.getUint16(12, Endian.little),
      status: view.getUint32(8, Endian.little),
      flags: view.getUint32(16, Endian.little),
      messageId: view.getUint64(24, Endian.little),
      treeId: view.getUint32(36, Endian.little),
      sessionId: view.getUint64(40, Endian.little),
      creditRequest: view.getUint16(14, Endian.little),
      signature: Uint8List.fromList(bytes.sublist(48, 64)),
    );
  }
}

/// SMB2 报文编码辅助（小端 + UTF-16LE）。
class Smb2Writer {
  final BytesBuilder _out = BytesBuilder();

  int get length => _out.length;

  void u8(int v) => _out.add([v & 0xff]);
  void u16(int v) => _out.add([v & 0xff, (v >> 8) & 0xff]);
  void u32(int v) =>
      _out.add([v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff]);
  void u64(int v) => _out.add([for (var i = 0; i < 8; i++) (v >> (8 * i)) & 0xff]);
  void bytes(List<int> b) => _out.add(b);
  void zeros(int n) => _out.add(List<int>.filled(n, 0));
  void utf16(String s) => _out.add(_utf16le(s));

  Uint8List takeBytes() => _out.takeBytes();

  static Uint8List _utf16le(String s) {
    final out = Uint8List(s.length * 2);
    for (var i = 0; i < s.length; i++) {
      out[i * 2] = s.codeUnitAt(i) & 0xff;
      out[i * 2 + 1] = (s.codeUnitAt(i) >> 8) & 0xff;
    }
    return out;
  }

  static String decodeUtf16(List<int> bytes) {
    final codes = <int>[];
    for (var i = 0; i + 1 < bytes.length; i += 2) {
      codes.add(bytes[i] | (bytes[i + 1] << 8));
    }
    return String.fromCharCodes(codes);
  }
}

/// SMB2 报文解码辅助。
class Smb2Reader {
  Smb2Reader(this.bytes);

  final Uint8List bytes;

  int u8(int o) => bytes[o];
  int u16(int o) => bytes[o] | (bytes[o + 1] << 8);
  int u32(int o) =>
      bytes[o] | (bytes[o + 1] << 8) | (bytes[o + 2] << 16) | (bytes[o + 3] << 24);
  int u64(int o) =>
      ByteData.sublistView(bytes, o, o + 8).getUint64(0, Endian.little);
}

/// 按 wire 偏移（相对 SMB2 头起始）取缓冲区。
///
/// 报文解析函数拿到的是**已剥掉 64 字节头**的 body，而 MS-SMB2 里的
/// `*Offset` 字段一律相对 SMB2 头起始，所以这里统一减去头长再切。
List<int> _bufferAt(Uint8List body, int wireOffset, int length) {
  if (length <= 0 || wireOffset < Smb2Header.size) return const [];
  final start = wireOffset - Smb2Header.size;
  if (start + length > body.length) return const [];
  return body.sublist(start, start + length);
}

/// SMB2 报文构造与解析（body 层）。
abstract final class Smb2Messages {
  /// NEGOTIATE 请求 body。
  static Uint8List negotiateRequest({List<int> dialects = SmbDialect.supported}) {
    // MS-SMB2 §2.2.3：StructureSize(2) + DialectCount(2) + SecurityMode(2) +
    // Reserved(2) + Capabilities(4) + ClientGuid(16) + ClientStartTime(8) = 36。
    final w = Smb2Writer()
      ..u16(36) // StructureSize
      ..u16(dialects.length)
      ..u16(1) // SecurityMode: signing enabled
      ..u16(0) // Reserved（u16，先前误写成 u32 使固定段变 38 字节）
      ..u32(0) // Capabilities
      ..zeros(16) // ClientGuid
      ..zeros(8); // ClientStartTime
    for (final d in dialects) {
      w.u16(d);
    }
    return w.takeBytes();
  }

  /// NEGOTIATE 响应解析。
  static Smb2NegotiateResult parseNegotiate(Uint8List body) {
    final r = Smb2Reader(body);
    // MS-SMB2 §2.2.4：StructureSize(0) SecurityMode(2) DialectRevision(4)
    // Reserved(6) ServerGuid(8..23) Capabilities(24) MaxTransactSize(28)
    // MaxReadSize(32) MaxWriteSize(36) SystemTime(40) ServerStartTime(48)
    // SecurityBufferOffset(56) SecurityBufferLength(58) NegotiateContextOffset(60)。
    final securityMode = r.u16(2);
    final dialect = r.u16(4);
    final capabilities = r.u32(24);
    final maxRead = r.u32(32);
    final maxWrite = r.u32(36);
    final secLength = r.u16(58);
    final securityBlob = _bufferAt(body, r.u16(56), secLength);
    return Smb2NegotiateResult(
      dialect: dialect,
      securityMode: securityMode,
      capabilities: capabilities,
      maxReadSize: maxRead,
      maxWriteSize: maxWrite,
      securityBlob: securityBlob,
    );
  }

  /// SESSION_SETUP 请求 body（携带 NTLMSSP token 或空首包）。
  static Uint8List sessionSetupRequest(List<int> token) {
    final w = Smb2Writer()
      ..u16(25) // StructureSize
      ..u8(0) // Flags
      ..u8(1) // SecurityMode: signing enabled
      ..u32(0) // Capabilities
      ..u32(0) // Channel
      ..u16(88) // SecurityBufferOffset（头 64 + body 固定 24）
      ..u16(token.length)
      ..u64(0); // PreviousSessionId
    w.bytes(token);
    return w.takeBytes();
  }

  /// SESSION_SETUP 响应解析。
  ///
  /// 失败（如 LOGON_FAILURE）时服务器可能只回头不带 body，按「无 token」处理。
  static Smb2SessionSetupResult parseSessionSetup(Uint8List body) {
    if (body.length < 8) {
      return const Smb2SessionSetupResult(sessionFlags: 0, token: []);
    }
    final r = Smb2Reader(body);
    final sessionFlags = r.u16(2);
    final secLength = r.u16(6);
    final token = _bufferAt(body, r.u16(4), secLength);
    return Smb2SessionSetupResult(sessionFlags: sessionFlags, token: token);
  }

  /// TREE_CONNECT 请求 body（UNC 路径 `\\host\share`）。
  static Uint8List treeConnectRequest(String uncPath) {
    final path = Smb2Writer._utf16le(uncPath);
    final w = Smb2Writer()
      ..u16(9) // StructureSize
      ..u16(0) // Reserved
      ..u16(72) // PathOffset（头 64 + body 固定 8）
      ..u16(path.length)
      ..bytes(path);
    return w.takeBytes();
  }

  /// TREE_CONNECT 响应解析。
  static Smb2TreeConnectResult parseTreeConnect(Uint8List body) {
    final r = Smb2Reader(body);
    return Smb2TreeConnectResult(
      shareType: r.u8(2),
      shareFlags: r.u32(4),
      capabilities: r.u32(8),
      maximalAccess: r.u32(12),
    );
  }

  /// CREATE 请求 body（打开文件/目录）。
  static Uint8List createRequest(
    String name, {
    int desiredAccess = Smb2Access.genericRead,
    int fileAttributes = 0,
    int shareAccess = Smb2Share.read | Smb2Share.delete,
    int createDisposition = Smb2Disposition.open,
    int createOptions = Smb2CreateOptions.nonDirectoryFile,
  }) {
    final nameBytes = Smb2Writer._utf16le(name);
    final w = Smb2Writer()
      ..u16(57) // StructureSize
      ..u8(0) // SecurityFlags
      ..u8(0) // RequestedOplockLevel
      ..u32(2) // ImpersonationLevel: Impersonation
      ..u64(0) // SmbCreateFlags
      ..u64(0) // Reserved
      ..u32(desiredAccess)
      ..u32(fileAttributes)
      ..u32(shareAccess)
      ..u32(createDisposition)
      ..u32(createOptions)
      ..u16(120) // NameOffset（头 64 + body 固定 56）
      ..u16(nameBytes.length)
      ..u32(0) // CreateContextsOffset
      ..u32(0); // CreateContextsLength
    w.bytes(nameBytes);
    return w.takeBytes();
  }

  /// CREATE 响应解析。
  static Smb2CreateResult parseCreate(Uint8List body) {
    final r = Smb2Reader(body);
    return Smb2CreateResult(
      oplockLevel: r.u8(2),
      createAction: r.u32(4),
      endOfFile: r.u64(48),
      fileAttributes: r.u32(56),
      persistentFileId: r.u64(64),
      volatileFileId: r.u64(72),
    );
  }

  /// READ 请求 body。
  static Uint8List readRequest({
    required Smb2FileId fileId,
    required int offset,
    required int length,
    int minimumCount = 0,
  }) {
    final w = Smb2Writer()
      ..u16(49) // StructureSize
      ..u8(0) // Padding
      ..u8(0) // Flags
      ..u32(length)
      ..u64(offset)
      ..bytes(fileId.encode())
      ..u32(minimumCount)
      ..u32(0) // Channel
      ..u32(0) // RemainingBytes
      ..u16(0) // ReadChannelInfoOffset
      ..u16(0); // ReadChannelInfoLength
    return w.takeBytes();
  }

  /// READ 响应解析。
  static Smb2ReadResult parseRead(Uint8List body) {
    final r = Smb2Reader(body);
    final dataLength = r.u32(4);
    final dataRemaining = r.u32(8);
    final data = _bufferAt(body, r.u8(2), dataLength);
    return Smb2ReadResult(
      data: data,
      dataRemaining: dataRemaining,
      dataLength: dataLength,
    );
  }

  /// QUERY_DIRECTORY 请求 body（`FileIdBothDirectoryInformation` = 0x25）。
  static Uint8List queryDirectoryRequest({
    required Smb2FileId fileId,
    String pattern = '*',
    int outputBufferLength = 65536,
    int informationClass = 0x25,
  }) {
    final nameBytes = Smb2Writer._utf16le(pattern);
    final w = Smb2Writer()
      ..u16(33) // StructureSize
      ..u8(informationClass)
      ..u8(0) // Flags
      ..u32(0) // FileIndex
      ..bytes(fileId.encode())
      ..u16(96) // FileNameOffset（头 64 + body 固定 32）
      ..u16(nameBytes.length)
      ..u32(outputBufferLength);
    w.bytes(nameBytes);
    return w.takeBytes();
  }

  /// QUERY_DIRECTORY 响应解析（`FILE_ID_BOTH_DIR_INFORMATION` 链）。
  static List<SmbDirectoryEntry> parseQueryDirectory(Uint8List body) {
    final r = Smb2Reader(body);
    final outputLength = r.u32(4);
    final buffer = _bufferAt(body, r.u16(2), outputLength);
    if (buffer.isEmpty) return const [];
    final entries = <SmbDirectoryEntry>[];
    // MS-FSCC §2.4.14 `FILE_ID_BOTH_DIR_INFORMATION` 布局：
    // NextEntryOffset(0) FileIndex(4) Creation(8) LastAccess(16) LastWrite(24)
    // Change(32) EndOfFile(40) AllocationSize(48) FileAttributes(56)
    // FileNameLength(60) EaSize(64) ShortNameLength(68) Reserved(69)
    // ShortName(70, 24B) FileId(94, 8B) FileName(102, 变长)。
    var offset = 0;
    while (offset + 102 <= buffer.length) {
      final view = ByteData.sublistView(Uint8List.fromList(buffer));
      final nextEntry = view.getUint32(offset, Endian.little);
      final attributes = view.getUint32(offset + 56, Endian.little);
      final size = view.getUint64(offset + 40, Endian.little); // EndOfFile
      final nameLength = view.getUint32(offset + 60, Endian.little);
      final nameStart = offset + 102;
      if (nameStart + nameLength > buffer.length) break;
      final name = Smb2Writer.decodeUtf16(
        buffer.sublist(nameStart, nameStart + nameLength),
      );
      if (name != '.' && name != '..') {
        entries.add(SmbDirectoryEntry(
          name: name,
          isDirectory: (attributes & 0x10) != 0,
          size: size,
          attributes: attributes,
        ));
      }
      if (nextEntry == 0) break;
      offset += nextEntry;
    }
    return entries;
  }

  /// CLOSE 请求 body。
  static Uint8List closeRequest(Smb2FileId fileId) {
    final w = Smb2Writer()
      ..u16(24) // StructureSize
      ..u16(0) // Flags
      ..u32(0) // Reserved
      ..bytes(fileId.encode());
    return w.takeBytes();
  }
}

/// SMB2 访问掩码（子集）。
abstract final class Smb2Access {
  static const int genericRead = 0x80000000;
  static const int genericWrite = 0x40000000;
  static const int fileReadData = 0x00000001;
  static const int fileListDirectory = 0x00000001;
}

/// SMB2 共享模式。
abstract final class Smb2Share {
  static const int read = 0x00000001;
  static const int write = 0x00000002;
  static const int delete = 0x00000004;
}

/// SMB2 创建处置。
abstract final class Smb2Disposition {
  static const int open = 0x00000001;
  static const int create = 0x00000002;
  static const int openIf = 0x00000003;
}

/// SMB2 创建选项。
abstract final class Smb2CreateOptions {
  static const int directoryFile = 0x00000001;
  static const int nonDirectoryFile = 0x00000040;
}

/// 文件 id（持久 + 易变，各 8 字节）。
class Smb2FileId {
  const Smb2FileId(this.persistent, this.volatile_);

  final int persistent;
  final int volatile_;

  Uint8List encode() {
    final out = Uint8List(16);
    final view = ByteData.sublistView(out)
      ..setUint64(0, persistent, Endian.little)
      ..setUint64(8, volatile_, Endian.little);
    return view.buffer.asUint8List();
  }
}

/// NEGOTIATE 结果。
class Smb2NegotiateResult {
  const Smb2NegotiateResult({
    required this.dialect,
    required this.securityMode,
    required this.capabilities,
    required this.maxReadSize,
    required this.maxWriteSize,
    required this.securityBlob,
  });

  final int dialect;
  final int securityMode;
  final int capabilities;
  final int maxReadSize;
  final int maxWriteSize;
  final List<int> securityBlob;

  String get dialectName => SmbDialect.name(dialect);
  bool get requiresSigning => (securityMode & 1) != 0;
}

/// SESSION_SETUP 结果。
class Smb2SessionSetupResult {
  const Smb2SessionSetupResult({
    required this.sessionFlags,
    required this.token,
  });

  final int sessionFlags;
  final List<int> token;
}

/// TREE_CONNECT 结果。
class Smb2TreeConnectResult {
  const Smb2TreeConnectResult({
    required this.shareType,
    required this.shareFlags,
    required this.capabilities,
    required this.maximalAccess,
  });

  final int shareType;
  final int shareFlags;
  final int capabilities;
  final int maximalAccess;
}

/// CREATE 结果。
class Smb2CreateResult {
  const Smb2CreateResult({
    required this.oplockLevel,
    required this.createAction,
    required this.endOfFile,
    required this.fileAttributes,
    required this.persistentFileId,
    required this.volatileFileId,
  });

  final int oplockLevel;
  final int createAction;
  final int endOfFile;
  final int fileAttributes;
  final int persistentFileId;
  final int volatileFileId;

  Smb2FileId get fileId => Smb2FileId(persistentFileId, volatileFileId);
}

/// READ 结果。
class Smb2ReadResult {
  const Smb2ReadResult({
    required this.data,
    required this.dataRemaining,
    required this.dataLength,
  });

  final List<int> data;
  final int dataRemaining;
  final int dataLength;

  bool get isEmpty => data.isEmpty;
}

/// 目录条目。
class SmbDirectoryEntry {
  const SmbDirectoryEntry({
    required this.name,
    required this.isDirectory,
    required this.size,
    required this.attributes,
  });

  final String name;
  final bool isDirectory;
  final int size;
  final int attributes;
}

/// SMB 错误。
class SmbException implements Exception {
  const SmbException(this.message);

  final String message;

  @override
  String toString() => 'SmbException: $message';
}

// ---------------------------------------------------------------------------
// 3. 客户端
// ---------------------------------------------------------------------------

/// SMB 传输抽象（`SmbTransport cant send request` 里的那一层）。
///
/// 生产实现在 TCP 上加 4 字节长度前缀（NetBIOS session service）；测试注入内存实现。
abstract class SmbTransport {
  /// 发一条 SMB2 报文，收回一条（均不含长度前缀）。
  Future<List<int>> exchange(List<int> request);
  Future<void> close();
}

/// TCP 传输（NetBIOS 会话服务：`u32` 大端长度前缀）。
class TcpSmbTransport implements SmbTransport {
  TcpSmbTransport._(this._socket) {
    _sub = _socket.listen(
      _onData,
      onError: (Object e) {
        _error = e;
        _wake();
      },
      onDone: () {
        _done = true;
        _wake();
      },
      cancelOnError: false,
    );
  }

  static Future<TcpSmbTransport> connect(
    String host, {
    int port = 445,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final socket = await Socket.connect(host, port, timeout: timeout);
    socket.setOption(SocketOption.tcpNoDelay, true);
    return TcpSmbTransport._(socket);
  }

  final Socket _socket;
  late final StreamSubscription<Uint8List> _sub;
  final BytesBuilder _buffer = BytesBuilder();
  Completer<void>? _waiter;
  Object? _error;
  bool _done = false;

  void _onData(Uint8List chunk) {
    _buffer.add(chunk);
    _wake();
  }

  void _wake() {
    final waiter = _waiter;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  Future<void> _waitFor(int n) async {
    while (_buffer.length < n) {
      if (_error != null) throw SmbException('传输错误：$_error');
      if (_done) throw const SmbException('连接在读完响应前被关闭');
      _waiter = Completer<void>();
      await _waiter!.future;
      _waiter = null;
    }
  }

  Future<Uint8List> _readExact(int n) async {
    if (n == 0) return Uint8List(0);
    await _waitFor(n);
    final all = _buffer.takeBytes();
    final out = Uint8List.fromList(all.sublist(0, n));
    if (all.length > n) _buffer.add(all.sublist(n));
    return out;
  }

  @override
  Future<List<int>> exchange(List<int> request) async {
    final header = ByteData(4)..setUint32(0, request.length, Endian.big);
    _socket.add(header.buffer.asUint8List());
    _socket.add(request);
    await _socket.flush();
    final lengthBytes = await _readExact(4);
    final length = ByteData.sublistView(lengthBytes).getUint32(0, Endian.big);
    return _readExact(length);
  }

  @override
  Future<void> close() async {
    await _sub.cancel();
    await _socket.close();
  }
}

/// 内存传输（测试）。
class MemorySmbTransport implements SmbTransport {
  MemorySmbTransport(this.handler);

  final Future<List<int>> Function(List<int> request) handler;
  int callCount = 0;

  @override
  Future<List<int>> exchange(List<int> request) {
    callCount++;
    return handler(request);
  }

  @override
  Future<void> close() async {}
}

/// SMB2/3 客户端。
///
/// 会话状态机：NEGOTIATE → SESSION_SETUP(type1/type2/type3) → TREE_CONNECT，
/// 之后 [open]/[read]/[close]/[queryDirectory] 直接发对应命令。
class SmbClient {
  SmbClient({
    required this.transport,
    required this.host,
    required this.share,
    required this.username,
    required this.password,
    this.domain = '',
    this.clientGuid,
  });

  final SmbTransport transport;
  final String host;
  final String share;
  final String username;
  final String password;
  final String domain;
  final Uint8List? clientGuid;

  int _messageId = 1;
  int _sessionId = 0;
  int _treeId = 0;
  Smb2NegotiateResult? _negotiate;
  Uint8List? _signingKey;

  Smb2NegotiateResult? get negotiate => _negotiate;
  int get sessionId => _sessionId;
  int get treeId => _treeId;
  bool get isSigned => _signingKey != null;

  /// 走完 NEGOTIATE → SESSION_SETUP → TREE_CONNECT。
  Future<void> connect() async {
    final negBody = await _send(Smb2Command.negotiate,
        Smb2Messages.negotiateRequest());
    _negotiate = Smb2Messages.parseNegotiate(negBody);
    if (!SmbDialect.supported.contains(_negotiate!.dialect)) {
      throw SmbException('Unknown dialect 0x${_negotiate!.dialect.toRadixString(16)}');
    }

    // NTLMSSP type2 可能在 NEGOTIATE 的 securityBlob，也可能在 SESSION_SETUP 回复里。
    var type2 = _extractNtlmssp(_negotiate!.securityBlob);
    if (type2 == null) {
      final setupBody = await _send(
        Smb2Command.sessionSetup,
        Smb2Messages.sessionSetupRequest(Ntlm.type1(domain: domain, workstation: host)),
      );
      _sessionId = _lastHeader!.sessionId;
      final setup = Smb2Messages.parseSessionSetup(setupBody);
      type2 = _extractNtlmssp(setup.token);
    }
    if (type2 == null) {
      throw SmbException('$failedToEstablishSession$host（未收到 NTLMSSP challenge）');
    }
    final challenge = Ntlm.parseType2(type2);
    final clientChallenge = _randomBytes(8);
    final authenticate = Ntlm.type3(
      challenge: challenge,
      user: username,
      domain: domain.isEmpty ? challenge.targetName : domain,
      password: password,
      clientChallenge: clientChallenge,
    );

    final authBody = await _send(
      Smb2Command.sessionSetup,
      Smb2Messages.sessionSetupRequest(authenticate),
    );
    _sessionId = _lastHeader!.sessionId;
    Smb2Messages.parseSessionSetup(authBody);

    // 签名密钥：NTLMv2 的 SessionBaseKey（= HMAC-MD5(NTLMv2Hash, NTProofStr)）。
    final effectiveDomain = domain.isEmpty ? challenge.targetName : domain;
    final v2Hash = Ntlm.ntlmV2Hash(username, effectiveDomain, Ntlm.ntHash(password));
    final proof = Uint8List.fromList(authenticate.sublist(16, 32));
    final sessionKey = Ntlm.sessionBaseKey(v2Hash, proof);
    if (_negotiate!.requiresSigning) _signingKey = sessionKey;

    final treeBody = await _send(
      Smb2Command.treeConnect,
      Smb2Messages.treeConnectRequest('\\\\$host\\$share'),
    );
    _treeId = _lastHeader!.treeId;
    Smb2Messages.parseTreeConnect(treeBody);
  }

  /// 打开文件/目录。返回 CREATE 结果（含 16 字节 fileId 的两段）。
  Future<Smb2CreateResult> open(
    String path, {
    int desiredAccess = Smb2Access.genericRead,
    int shareAccess = Smb2Share.read | Smb2Share.write | Smb2Share.delete,
    int createDisposition = Smb2Disposition.open,
    int createOptions = Smb2CreateOptions.nonDirectoryFile,
  }) async {
    final body = await _send(
      Smb2Command.create,
      Smb2Messages.createRequest(
        _windowsPath(path),
        desiredAccess: desiredAccess,
        shareAccess: shareAccess,
        createDisposition: createDisposition,
        createOptions: createOptions,
      ),
    );
    return Smb2Messages.parseCreate(body);
  }

  /// 读一段。
  Future<Smb2ReadResult> read(
    Smb2FileId fileId, {
    int offset = 0,
    int length = 1 << 20,
  }) async {
    final body = await _send(
      Smb2Command.read,
      Smb2Messages.readRequest(fileId: fileId, offset: offset, length: length),
    );
    return Smb2Messages.parseRead(body);
  }

  /// 列目录（`FileIdBothDirectoryInformation`）。
  ///
  /// 单次请求即返回一页条目；分页（`STATUS_NO_MORE_FILES` 后再发）留给调用方
  /// 复用同一 `fileId` 继续查询，这里只取首页（与原版对普通媒体目录的行为一致）。
  Future<List<SmbDirectoryEntry>> queryDirectory(
    Smb2FileId fileId, {
    String pattern = '*',
  }) async {
    final List<int> body;
    try {
      body = await _send(
        Smb2Command.queryDirectory,
        Smb2Messages.queryDirectoryRequest(fileId: fileId, pattern: pattern),
        allowStatus: {Smb2Status.noMoreFiles},
      );
    } on SmbException {
      return const [];
    }
    final entries = Smb2Messages.parseQueryDirectory(Uint8List.fromList(body));
    entries.sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return entries;
  }

  /// 关闭句柄。
  Future<void> closeHandle(Smb2FileId fileId) async {
    await _send(Smb2Command.close, Smb2Messages.closeRequest(fileId));
  }

  Future<void> disconnectTree() async {
    await _send(Smb2Command.treeDisconnect, Uint8List(0));
  }

  Future<void> logoff() async {
    await _send(Smb2Command.logoff, Uint8List(0));
  }

  // ---- 内部 ----

  Smb2Header? _lastHeader;

  Future<Uint8List> _send(
    int command,
    Uint8List body, {
    Set<int> allowStatus = const {Smb2Status.success},
  }) async {
    final header = Smb2Header(
      command: command,
      messageId: _messageId++,
      sessionId: _sessionId,
      treeId: _treeId,
    );
    final packet = BytesBuilder()
      ..add(header.encode())
      ..add(body);
    var bytes = packet.takeBytes();
    final key = _signingKey;
    if (key != null) {
      bytes = _sign(bytes, key, header.messageId);
    }
    final response = await transport.exchange(bytes);
    final responseHeader = Smb2Header.parse(response);
    _lastHeader = responseHeader;
    final responseBody = Uint8List.fromList(response.sublist(Smb2Header.size));
    if (command != Smb2Command.sessionSetup &&
        !allowStatus.contains(responseHeader.status)) {
      final detail = responseHeader.status == Smb2Status.logonFailure
          ? 'Logon failure: unknown user name or bad password'
          : Smb2Status.describe(responseHeader.status);
      throw SmbException('SMB $command 失败：$detail');
    }
    return responseBody;
  }

  /// SMB3 用 HMAC-SHA256 截断 16 字节；SMB2.x 用 HMAC-MD5。
  Uint8List _sign(Uint8List message, Uint8List key, int messageId) {
    final dialect = _negotiate?.dialect ?? SmbDialect.smb210;
    final unsigned = Uint8List.fromList(message);
    for (var i = 48; i < 64; i++) {
      unsigned[i] = 0;
    }
    final mac = dialect >= SmbDialect.smb300
        ? crypto.Hmac(crypto.sha256, key).convert(unsigned).bytes
        : crypto.Hmac(crypto.md5, key).convert(unsigned).bytes;
    unsigned.setRange(48, 64, mac.sublist(0, 16));
    return unsigned;
  }

  /// 从 SPNEGO 数据里定位 NTLMSSP 消息。
  static List<int>? _extractNtlmssp(List<int> blob) {
    if (blob.isEmpty) return null;
    for (var i = 0; i + 8 <= blob.length; i++) {
      var match = true;
      for (var j = 0; j < 8; j++) {
        if (blob[i + j] != Ntlm.signature[j]) {
          match = false;
          break;
        }
      }
      if (match) return blob.sublist(i);
    }
    return null;
  }

  static String _windowsPath(String path) =>
      path.replaceAll('/', '\\').replaceFirst(RegExp(r'^\\+'), '');

  static Uint8List _randomBytes(int n) {
    final rng = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(n, (_) => rng.nextInt(256)),
    );
  }
}

/// `Failed to establish session with ` 文案（契约 `errors.txt`）。
const String failedToEstablishSession = 'Failed to establish session with ';
