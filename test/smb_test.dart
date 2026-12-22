import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/sources/smb/smb_client.dart';

/// P2 收尾：纯 Dart SMB2/3（原版 `sources/smb/`，smb_connect 同构）。
///
/// 契约锚点：`Unknown dialect` / `Logon failure: …` /
/// `Failed to establish session with `（`contract/errors.txt`）。
///
/// 本文件同时锁定按 MS-SMB2 / MS-FSCC / MS-NLMP 修正过的四处布局：
/// 1. NEGOTIATE 请求固定段恰 36 字节（`Reserved` 是 u16）；
/// 2. NEGOTIATE 响应 `Capabilities@24` / `MaxReadSize@32` / `MaxWriteSize@36`；
/// 3. QUERY_DIRECTORY `FILE_ID_BOTH_DIR_INFORMATION`：`EndOfFile@40`、
///    `FileName@102`（`ShortName[12]`(24B) + `FileId`(8B) 之后）；
/// 4. 解析函数按「body 已剥 64 字节头」重定基（wire 的 `*Offset` 一律相对头起始）。
void main() {
  String hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  List<int> unhex(String s) => [
        for (var i = 0; i + 1 < s.length; i += 2)
          int.parse(s.substring(i, i + 2), radix: 16),
      ];

  Uint8List utf16le(String s) {
    final out = Uint8List(s.length * 2);
    for (var i = 0; i < s.length; i++) {
      out[i * 2] = s.codeUnitAt(i) & 0xff;
      out[i * 2 + 1] = s.codeUnitAt(i) >> 8;
    }
    return out;
  }

  group('NTLM 原语（MD4 / NT 哈希，外部已知向量）', () {
    test('MD4 对照 RFC 1320 测试套件（Appendix A.5 逐字）', () {
      expect(hex(Ntlm.md4(utf8.encode(''))),
          '31d6cfe0d16ae931b73c59d7e0c089c0');
      expect(hex(Ntlm.md4(utf8.encode('a'))),
          'bde52cb31de33e46245e05fbdbd6fb24');
      expect(hex(Ntlm.md4(utf8.encode('abc'))),
          'a448017aaf21d8525fc10ae87aa6729d');
      expect(hex(Ntlm.md4(utf8.encode('message digest'))),
          'd9130a8164549fe818874806e1c7014b');
      expect(hex(Ntlm.md4(utf8.encode('abcdefghijklmnopqrstuvwxyz'))),
          'd79e1c308aa5bbcdeea8ed63df412da9');
      expect(
        hex(Ntlm.md4(utf8.encode(
            'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'))),
        '043f8582f241db351ce627e153e7f0e4',
      );
      expect(
        hex(Ntlm.md4(utf8.encode('1234567890123456789012345678901234567890'
            '1234567890123456789012345678901234567890'))),
        'e33b4ddc9c38f2199c3e7b164fcc0536',
      );
    });

    test('NT 哈希 = MD4(UTF-16LE(password))', () {
      // 公开已知的 NTLM 哈希：空密码与 "password"。
      expect(hex(Ntlm.ntHash('')), '31d6cfe0d16ae931b73c59d7e0c089c0');
      expect(hex(Ntlm.ntHash('password')), '8846f7eaee8fb117ad06bdd830b7586c');
    });

    test('NTLMv2 哈希：用户名转大写、域保持原样（独立公式对拍）', () {
      final nt = Ntlm.ntHash('password');
      // 独立实现：HMAC-MD5(NT哈希, UTF-16LE(UPPER(user) + domain))。
      final expected = crypto.Hmac(crypto.md5, nt)
          .convert(utf16le('USER' 'Domain'))
          .bytes;
      expect(hex(Ntlm.ntlmV2Hash('user', 'Domain', nt)), hex(expected));
      // 域为空时退化为 HMAC-MD5(NT哈希, "USER")。
      final expectedNoDomain =
          crypto.Hmac(crypto.md5, nt).convert(utf16le('USER')).bytes;
      expect(hex(Ntlm.ntlmV2Hash('user', '', nt)), hex(expectedNoDomain));
      // 域不参与大写转换。
      final expectedMixed = crypto.Hmac(crypto.md5, nt)
          .convert(utf16le('USER' 'LiveDomain'))
          .bytes;
      expect(
          hex(Ntlm.ntlmV2Hash('user', 'LiveDomain', nt)), hex(expectedMixed));
    });

    test('v2Response：NTProofStr + blob 布局（MS-NLMP 2.2.2.9）', () {
      final serverChallenge = unhex('0123456789abcdef');
      final targetInfo = unhex('02000c0044004f004d00410049004e000000');
      const clientChallenge = 'f50036dccc9c4b05';
      const timestamp = 0x01D9C7B3F739CAE2;

      final response = Ntlm.v2Response(
        user: 'user',
        domain: 'Domain',
        password: 'password',
        serverChallenge: serverChallenge,
        targetInfo: targetInfo,
        clientChallenge: unhex(clientChallenge),
        timestamp: timestamp,
      );

      // 前 16 字节是 NTProofStr = HMAC-MD5(v2Hash, challenge + blob)。
      final blob = response.sublist(16);
      final v2Hash = Ntlm.ntlmV2Hash('user', 'Domain', Ntlm.ntHash('password'));
      final proof = crypto.Hmac(crypto.md5, v2Hash)
          .convert([...serverChallenge, ...blob])
          .bytes;
      expect(hex(response.sublist(0, 16)), hex(proof));

      // blob 布局：签名(4) 保留(4) 时间戳LE64(8) 客户端挑战(8) 保留(4)
      // 目标信息 终止符(4)。
      expect(hex(blob.sublist(0, 4)), '01010000');
      expect(hex(blob.sublist(4, 8)), '00000000');
      expect(
        hex(blob.sublist(8, 16)),
        hex([for (var i = 0; i < 8; i++) (timestamp >> (8 * i)) & 0xff]),
      );
      expect(hex(blob.sublist(16, 24)), clientChallenge);
      expect(hex(blob.sublist(24, 28)), '00000000');
      expect(hex(blob.sublist(28, 28 + targetInfo.length)), hex(targetInfo));
      expect(hex(blob.sublist(blob.length - 4)), '00000000');
      expect(blob.length, 28 + targetInfo.length + 4);
    });

    test('sessionBaseKey = HMAC-MD5(v2Hash, NTProofStr)', () {
      final v2Hash = Ntlm.ntlmV2Hash('user', 'Domain', Ntlm.ntHash('password'));
      final proof = Uint8List.fromList(unhex('68cd0ab851e51c96f7aa458d'));
      final expected = crypto.Hmac(crypto.md5, v2Hash).convert(proof).bytes;
      expect(hex(Ntlm.sessionBaseKey(v2Hash, proof)), hex(expected));
    });

    test('type3（Authenticate）：缓冲区 offset 与数据实际落点一致', () {
      final info = unhex('02000c0044004f004d00410049004e000000');
      Uint8List build(int flags) => Ntlm.type3(
            challenge: NtlmChallenge(
              targetName: 'Domain',
              flags: flags,
              serverChallenge: Uint8List.fromList(unhex('0123456789abcdef')),
              targetInfo: info,
            ),
            user: 'user',
            domain: 'Domain',
            password: 'password',
            clientChallenge: unhex('f50036dccc9c4b05'),
            timestamp: 0x01D9C7B3F739CAE2,
          );

      final ntLen = 16 + 28 + info.length + 4; // proof + blob
      final lmLen = 24;
      final domainLen = utf16le('Domain').length;
      final userLen = utf16le('user').length;

      // 不带 NEGOTIATE_VERSION：固定段 64，LM 响应紧跟其后。
      final plain = build(Ntlm.flagUnicode | Ntlm.flagTargetInfo);
      final pv = ByteData.sublistView(plain);
      expect(hex(plain.sublist(0, 8)), hex(Ntlm.signature));
      expect(pv.getUint32(8, Endian.little), Ntlm.typeAuthenticate);
      expect(pv.getUint16(12, Endian.little), lmLen);
      expect(pv.getUint32(16, Endian.little), 64, reason: 'LM offset');
      expect(plain.length, 64 + lmLen + ntLen + domainLen + userLen);
      // offset 字段与数据落点一致：NT 响应就在声明处。
      final ntOffset = pv.getUint32(24, Endian.little);
      final ntLength = pv.getUint16(20, Endian.little);
      expect(ntOffset, 64 + lmLen);
      expect(hex(plain.sublist(ntOffset, ntOffset + 16)),
          hex(plain.sublist(64 + lmLen, 64 + lmLen + 16)));
      expect(ntLength, ntLen);

      // 带 NEGOTIATE_VERSION：8 字节版本结构垫在 flags 之后。
      final withVersion =
          build(Ntlm.flagUnicode | Ntlm.flagTargetInfo | Ntlm.flagVersion);
      final wv = ByteData.sublistView(withVersion);
      expect(wv.getUint32(16, Endian.little), 72, reason: 'LM offset');
      expect(withVersion.length, plain.length + 8);
    });

    test('type3 的 NT 响应与 v2Response 一致', () {
      final info = unhex('02000c0044004f004d00410049004e000000');
      final type3 = Ntlm.type3(
        challenge: NtlmChallenge(
          targetName: 'Domain',
          flags: Ntlm.flagUnicode,
          serverChallenge: Uint8List.fromList(unhex('0123456789abcdef')),
          targetInfo: info,
        ),
        user: 'user',
        domain: 'Domain',
        password: 'password',
        clientChallenge: unhex('f50036dccc9c4b05'),
        timestamp: 0x01D9C7B3F739CAE2,
      );
      final tv = ByteData.sublistView(type3);
      final ntOffset = tv.getUint32(24, Endian.little);
      final ntLength = tv.getUint16(20, Endian.little);
      final expected = Ntlm.v2Response(
        user: 'user',
        domain: 'Domain',
        password: 'password',
        serverChallenge: unhex('0123456789abcdef'),
        targetInfo: info,
        clientChallenge: unhex('f50036dccc9c4b05'),
        timestamp: 0x01D9C7B3F739CAE2,
      );
      expect(hex(type3.sublist(ntOffset, ntOffset + ntLength)), hex(expected));
    });

    test('parseType2：challenge / flags / targetName / targetInfo', () {
      final info = unhex('02000c0044004f004d00410049004e000000');
      final targetNameBytes = utf16le('DOMAIN');
      final full = Uint8List(48 + targetNameBytes.length + info.length);
      full.setRange(0, 8, Ntlm.signature);
      ByteData.sublistView(full)
        ..setUint32(8, 2, Endian.little)
        ..setUint16(12, targetNameBytes.length, Endian.little)
        ..setUint16(14, targetNameBytes.length, Endian.little)
        ..setUint32(16, 48, Endian.little)
        ..setUint32(20, Ntlm.flagUnicode | Ntlm.flagTargetInfo, Endian.little)
        ..setUint32(24, 0x01234567, Endian.little)
        ..setUint32(28, 0x89abcdef, Endian.little)
        ..setUint16(40, info.length, Endian.little)
        ..setUint16(42, info.length, Endian.little)
        ..setUint32(44, 48 + targetNameBytes.length, Endian.little);
      full.setRange(48, 48 + targetNameBytes.length, targetNameBytes);
      full.setRange(48 + targetNameBytes.length, full.length, info);

      final parsed = Ntlm.parseType2(full);
      // 两个 u32 按 LE 写入，字节序为 67 45 23 01 ef cd ab 89。
      expect(parsed.serverChallenge, unhex('67452301efcdab89'));
      expect(parsed.targetName, 'DOMAIN');
      expect(parsed.targetInfo, info);
      expect(parsed.supportsNtlmV2, isTrue);
    });

    test('parseType2：非 NTLMSSP / 错误 type 抛错', () {
      expect(
          () => Ntlm.parseType2(Uint8List(32)), throwsA(isA<SmbException>()));
      final wrongType = Uint8List(32)
        ..setRange(0, 8, Ntlm.signature)
        ..[8] = 3;
      expect(
          () => Ntlm.parseType2(wrongType), throwsA(isA<SmbException>()));
    });
  });

  group('SMB2 报文布局（MS-SMB2 / MS-FSCC 对拍）', () {
    test('NEGOTIATE 请求：固定段 36 字节，第一个方言从 offset 36 开始', () {
      final body = Smb2Messages.negotiateRequest(
          dialects: [SmbDialect.smb202, SmbDialect.smb300, SmbDialect.smb311]);
      expect(body.length, 36 + 3 * 2);
      final view = ByteData.sublistView(body);
      expect(view.getUint16(0, Endian.little), 36, reason: 'StructureSize');
      expect(view.getUint16(2, Endian.little), 3, reason: 'DialectCount');
      expect(view.getUint16(4, Endian.little), 1, reason: 'SecurityMode');
      expect(view.getUint16(6, Endian.little), 0, reason: 'Reserved（u16）');
      expect(view.getUint32(8, Endian.little), 0, reason: 'Capabilities');
      expect(view.getUint16(36, Endian.little), SmbDialect.smb202,
          reason: '方言区起点 = 36');
      expect(view.getUint16(38, Endian.little), SmbDialect.smb300);
      expect(view.getUint16(40, Endian.little), SmbDialect.smb311);
    });

    test('NEGOTIATE 响应：Capabilities@24 / MaxRead@32 / MaxWrite@36，'
        'SecurityBufferOffset 按头相对寻址', () {
      // 手写 MS-SMB2 §2.2.4 布局：64 字节固定段 + security buffer。
      // wire 的 SecurityBufferOffset 相对 SMB2 头起始 = 64(头)+64(结构) = 128，
      // 即 blob 在 body 的 offset 64 处。
      final securityBlob = <int>[0x60, 0x2b, 0x06];
      final body = Uint8List(64 + securityBlob.length);
      ByteData.sublistView(body)
        ..setUint16(0, 0x41, Endian.little) // StructureSize = 65
        ..setUint16(2, 1, Endian.little) // SecurityMode: signing enabled
        ..setUint16(4, SmbDialect.smb311, Endian.little) // DialectRevision
        ..setUint16(6, 0, Endian.little) // Reserved
        ..setUint32(24, 0x0000000F, Endian.little) // Capabilities
        ..setUint32(28, 0x00AA0000, Endian.little) // MaxTransactSize
        ..setUint32(32, 0x00BB0000, Endian.little) // MaxReadSize
        ..setUint32(36, 0x00CC0000, Endian.little) // MaxWriteSize
        ..setUint16(56, 128, Endian.little) // SecurityBufferOffset
        ..setUint16(58, securityBlob.length, Endian.little);
      body.setRange(64, body.length, securityBlob);

      final parsed = Smb2Messages.parseNegotiate(body);
      expect(parsed.dialect, SmbDialect.smb311);
      expect(parsed.dialectName, 'SMB 3.1.1');
      expect(parsed.securityMode, 1);
      expect(parsed.requiresSigning, isTrue);
      expect(parsed.capabilities, 0x0000000F);
      expect(parsed.maxReadSize, 0x00BB0000);
      expect(parsed.maxWriteSize, 0x00CC0000);
      expect(parsed.securityBlob, securityBlob);
    });

    test('QUERY_DIRECTORY：EndOfFile@40 是 size，FileName@102 起步，条目链解析',
        () {
      Uint8List entry({
        required String name,
        required int endOfFile,
        required int allocationSize,
        required bool isDirectory,
        required int fileId,
        int nextEntry = 0,
      }) {
        final nameBytes = utf16le(name);
        final total = 102 + nameBytes.length;
        final padded = (total + 3) & ~3; // NextEntryOffset 4 字节对齐
        final out = Uint8List(padded);
        ByteData.sublistView(out)
          ..setUint32(0, nextEntry, Endian.little)
          ..setUint32(4, 0, Endian.little) // FileIndex
          ..setUint64(40, endOfFile, Endian.little) // EndOfFile
          ..setUint64(48, allocationSize, Endian.little) // AllocationSize
          ..setUint32(56, isDirectory ? 0x10 : 0x20, Endian.little)
          ..setUint32(60, nameBytes.length, Endian.little)
          ..setUint32(64, 0, Endian.little) // EaSize
          ..setUint8(68, 0) // ShortNameLength
          ..setUint8(69, 0) // Reserved
          ..setUint64(94, fileId, Endian.little); // FileId
        out.setRange(102, total, nameBytes);
        return out;
      }

      final first = entry(
        name: 'movie.mkv',
        endOfFile: 123456789,
        allocationSize: 123469824,
        isDirectory: false,
        fileId: 0xAABB,
        nextEntry: (102 + 18 + 3) & ~3,
      );
      final second = entry(
        name: ' subs',
        endOfFile: 5,
        allocationSize: 4096,
        isDirectory: true,
        fileId: 0xCCDD,
      );

      // OutputBufferOffset 相对 SMB2 头起始 = 64 + 8（固定段）= 72，
      // 即条目缓冲区从 body 的 offset 8 开始。
      final body = Uint8List(8 + first.length + second.length);
      ByteData.sublistView(body)
        ..setUint16(0, 0x30, Endian.little) // StructureSize = 48
        ..setUint16(2, 72, Endian.little) // OutputBufferOffset
        ..setUint32(4, first.length + second.length, Endian.little);
      body.setRange(8, 8 + first.length, first);
      body.setRange(8 + first.length, body.length, second);

      final entries = Smb2Messages.parseQueryDirectory(body);
      expect(entries, hasLength(2));
      expect(entries[0].name, 'movie.mkv');
      expect(entries[0].size, 123456789,
          reason: 'size 取 EndOfFile(+40)，不是 AllocationSize(+48)');
      expect(entries[0].isDirectory, isFalse);
      expect(entries[1].name, ' subs');
      expect(entries[1].isDirectory, isTrue);
      expect(entries[1].size, 5);
    });

    test('QUERY_DIRECTORY：`.` 与 `..` 不出现在结果里', () {
      expect(Smb2Messages.parseQueryDirectory(_queryDirectoryBody('.')),
          isEmpty);
      expect(Smb2Messages.parseQueryDirectory(_queryDirectoryBody('..')),
          isEmpty);
    });

    test('TREE_CONNECT 请求：UNC 路径 UTF-16LE，PathOffset=72', () {
      final body = Smb2Messages.treeConnectRequest(r'\\nas\media');
      final view = ByteData.sublistView(body);
      expect(view.getUint16(0, Endian.little), 9);
      expect(view.getUint16(4, Endian.little), 72, reason: 'PathOffset');
      expect(view.getUint16(6, Endian.little), 22, reason: '11 字符 × 2');
      expect(Smb2Writer.decodeUtf16(body.sublist(8)), r'\\nas\media');
    });

    test('CREATE 请求：NameOffset=120（64 头 + 56 固定段）', () {
      final body = Smb2Messages.createRequest('dir\\file.mkv');
      final view = ByteData.sublistView(body);
      expect(view.getUint16(0, Endian.little), 57);
      expect(view.getUint16(44, Endian.little), 120, reason: 'NameOffset');
      expect(view.getUint16(46, Endian.little), 24, reason: 'NameLength');
      expect(Smb2Writer.decodeUtf16(body.sublist(56)), 'dir\\file.mkv');
    });

    test('Smb2Header 往返与解析', () {
      final header = Smb2Header(
        command: Smb2Command.read,
        status: 0,
        flags: Smb2Header.flagServerToRedir,
        messageId: 42,
        treeId: 7,
        sessionId: 0x1122334455667788,
      );
      final parsed = Smb2Header.parse(header.encode());
      expect(parsed.command, Smb2Command.read);
      expect(parsed.isResponse, isTrue);
      expect(parsed.messageId, 42);
      expect(parsed.treeId, 7);
      expect(parsed.sessionId, 0x1122334455667788);

      expect(() => Smb2Header.parse(Uint8List(64)),
          throwsA(isA<SmbException>()));
    });

    test('SmbDialect.name 未知方言 → Unknown dialect（契约错误文案）', () {
      expect(SmbDialect.name(0x02ff), 'Unknown dialect');
      expect(SmbDialect.name(SmbDialect.smb202), 'SMB 2.0.2');
      expect(SmbDialect.name(SmbDialect.smb311), 'SMB 3.1.1');
    });
  });

  group('SmbClient 状态机（内存传输）', () {
    /// 构造一条 SMB2 响应（头 64 字节 + body）。
    Uint8List response({
      required int command,
      int status = Smb2Status.success,
      int messageId = 1,
      int treeId = 0,
      int sessionId = 0,
      List<int> body = const [],
    }) {
      final out = Uint8List(64 + body.length);
      ByteData.sublistView(out)
        ..setUint8(0, 0xFE)
        ..setUint8(1, 0x53)
        ..setUint8(2, 0x4D)
        ..setUint8(3, 0x42)
        ..setUint16(4, 64, Endian.little)
        ..setUint16(6, 1, Endian.little)
        ..setUint32(8, status, Endian.little)
        ..setUint16(12, command, Endian.little)
        ..setUint16(14, 1, Endian.little)
        ..setUint32(16, Smb2Header.flagServerToRedir, Endian.little)
        ..setUint64(24, messageId, Endian.little)
        ..setUint32(36, treeId, Endian.little)
        ..setUint64(40, sessionId, Endian.little);
      out.setRange(64, out.length, body);
      return out;
    }

    /// SESSION_SETUP 成功响应体（StructureSize=29，token 空）。
    Uint8List sessionSetupBody() {
      final body = Uint8List(8);
      ByteData.sublistView(body).setUint16(0, 29, Endian.little);
      return body;
    }

    /// TREE_CONNECT 成功响应体。
    Uint8List treeConnectBody() {
      final body = Uint8List(16);
      ByteData.sublistView(body)
        ..setUint16(0, 16, Endian.little)
        ..setUint8(2, 1) // disk share
        ..setUint32(12, 0x001F01FF, Endian.little); // maximalAccess
      return body;
    }

    /// CREATE 成功响应体（全零也满足 parseCreate 的读取）。
    Uint8List createBody() => Uint8List(80);

    /// NTLMSSP type2 包在 SPNEGO（`a1…30…a0…`）里的 NEGOTIATE 响应体。
    ///
    /// wire 约定：SecurityBufferOffset = 64(头) + 64(结构固定段) = 128，
    /// blob 在 body 的 offset 64 处。
    Uint8List negotiateBodyWithChallenge({required int securityMode}) {
      final type2 = Uint8List(48);
      type2.setRange(0, 8, Ntlm.signature);
      ByteData.sublistView(type2)
        ..setUint32(8, 2, Endian.little)
        ..setUint32(20, Ntlm.flagUnicode, Endian.little)
        ..setUint32(24, 0x11223344, Endian.little)
        ..setUint32(28, 0x55667788, Endian.little);
      final spnego = BytesBuilder()
        ..add([
          0xa1, type2.length + 3, 0x30, type2.length + 1, 0xa0, type2.length,
        ])
        ..add(type2);
      final blob = spnego.takeBytes();
      final body = Uint8List(64 + blob.length);
      ByteData.sublistView(body)
        ..setUint16(0, 0x41, Endian.little)
        ..setUint16(2, securityMode, Endian.little)
        ..setUint16(4, SmbDialect.smb311, Endian.little)
        ..setUint32(24, 0x0F, Endian.little)
        ..setUint32(32, 8388608, Endian.little) // MaxReadSize
        ..setUint32(36, 8388608, Endian.little) // MaxWriteSize
        ..setUint16(56, 128, Endian.little)
        ..setUint16(58, blob.length, Endian.little);
      body.setRange(64, body.length, blob);
      return body;
    }

    test('NEGOTIATE → SESSION_SETUP(type3) → TREE_CONNECT 全链', () async {
      final commands = <int>[];
      final bodies = <List<int>>[];
      var messageId = 0;
      final transport = MemorySmbTransport((request) async {
        final header = Smb2Header.parse(request);
        commands.add(header.command);
        bodies.add(request.sublist(64));
        messageId++;
        switch (header.command) {
          case Smb2Command.negotiate:
            return response(
              command: Smb2Command.negotiate,
              messageId: messageId,
              body: negotiateBodyWithChallenge(securityMode: 0),
            );
          case Smb2Command.sessionSetup:
            return response(
              command: Smb2Command.sessionSetup,
              messageId: messageId,
              sessionId: 0x0B00C0DE,
              body: sessionSetupBody(),
            );
          case Smb2Command.treeConnect:
            return response(
              command: Smb2Command.treeConnect,
              messageId: messageId,
              sessionId: 0x0B00C0DE,
              treeId: 0x77,
              body: treeConnectBody(),
            );
          default:
            throw StateError('unexpected command ${header.command}');
        }
      });

      final client = SmbClient(
        transport: transport,
        host: 'nas',
        share: 'media',
        username: 'user',
        password: 'password',
      );
      await client.connect();

      expect(commands, [
        Smb2Command.negotiate,
        Smb2Command.sessionSetup,
        Smb2Command.treeConnect,
      ]);
      expect(client.negotiate!.dialect, SmbDialect.smb311);
      expect(client.negotiate!.maxReadSize, 8388608);
      expect(client.sessionId, 0x0B00C0DE);
      expect(client.treeId, 0x77);
      // SESSION_SETUP 的 body 在固定段 24 字节后携带 NTLMSSP type3。
      final token = bodies[1].sublist(24);
      expect(hex(token.sublist(0, 8)), hex(Ntlm.signature));
      expect(
        ByteData.sublistView(Uint8List.fromList(token))
            .getUint32(8, Endian.little),
        Ntlm.typeAuthenticate,
      );
      // TREE_CONNECT 的 UNC 路径。
      expect(Smb2Writer.decodeUtf16(bodies[2].sublist(8)), r'\\nas\media');
      // 服务器未要求签名 → 不签名。
      expect(client.isSigned, isFalse);
    });

    test('服务器要求签名时，签名密钥建立后的请求带非零签名', () async {
      final packets = <int, List<int>>{};
      final transport = MemorySmbTransport((request) async {
        final header = Smb2Header.parse(request);
        packets[header.command] = request;
        switch (header.command) {
          case Smb2Command.negotiate:
            return response(
              command: Smb2Command.negotiate,
              body: negotiateBodyWithChallenge(securityMode: 1),
            );
          case Smb2Command.sessionSetup:
            return response(
              command: Smb2Command.sessionSetup,
              sessionId: 0x55,
              body: sessionSetupBody(),
            );
          case Smb2Command.treeConnect:
            return response(
              command: Smb2Command.treeConnect,
              sessionId: 0x55,
              treeId: 0x99,
              body: treeConnectBody(),
            );
          case Smb2Command.create:
            return response(
              command: Smb2Command.create,
              sessionId: 0x55,
              treeId: 0x99,
              body: createBody(),
            );
          default:
            throw StateError('unexpected');
        }
      });

      final client = SmbClient(
        transport: transport,
        host: 'nas',
        share: 'media',
        username: 'user',
        password: 'password',
      );
      await client.connect();
      expect(client.isSigned, isTrue, reason: 'SecurityMode=1 要求签名');

      bool signed(List<int>? packet) =>
          packet != null && packet.sublist(48, 64).any((b) => b != 0);
      // NEGOTIATE / SESSION_SETUP 时还没有会话密钥；TREE_CONNECT 起带签名且置位 SIGNED 标志。
      expect(signed(packets[Smb2Command.negotiate]), isFalse);
      expect(signed(packets[Smb2Command.sessionSetup]), isFalse);
      expect(signed(packets[Smb2Command.treeConnect]), isTrue);
      expect(
        Smb2Header.parse(packets[Smb2Command.treeConnect]!).flags &
            Smb2Header.flagSigned,
        Smb2Header.flagSigned,
      );

      // 后续请求同样签名，且签名随报文内容变化。
      await client.open('movie.mkv');
      expect(signed(packets[Smb2Command.create]), isTrue);
      expect(
        Smb2Header.parse(packets[Smb2Command.create]!).flags &
            Smb2Header.flagSigned,
        Smb2Header.flagSigned,
      );
      expect(
        packets[Smb2Command.treeConnect]!.sublist(48, 64).toString(),
        isNot(packets[Smb2Command.create]!.sublist(48, 64).toString()),
      );
    });

    test('RFC 4493 AES-128-CMAC 测试向量与 Ntlm.type3WithKey', () {
      final key = Uint8List.fromList(unhex('2b7e151628aed2a6abf7158809cf4f3c'));
      expect(
        hex(SmbClient.aes128Cmac(key, Uint8List(0))),
        'bb1d6929e95937287fa37d129b756746',
      );
      expect(
        hex(SmbClient.aes128Cmac(
          key,
          Uint8List.fromList(unhex('6bc1bee22e409f96e93d7e117393172a')),
        )),
        '070a16b46b4d4144f79bdd9dd04a287c',
      );
      expect(
        hex(SmbClient.aes128Cmac(
          key,
          Uint8List.fromList(unhex(
            '6bc1bee22e409f96e93d7e117393172a'
            'ae2d8a571e03ac9c9eb76fac45af8e51'
            '30c81c46a35ce411',
          )),
        )),
        'dfa66747de9ae63030ca32611497c827',
      );

      final challenge = NtlmChallenge(
        targetName: 'DOM',
        flags: Ntlm.flagUnicode,
        serverChallenge: Uint8List.fromList(unhex('0102030405060708')),
        targetInfo: const [],
      );
      final auth = Ntlm.type3WithKey(
        challenge: challenge,
        user: 'user',
        domain: 'DOM',
        password: 'pw',
        clientChallenge: unhex('1122334455667788'),
        timestamp: 132000000000000000,
      );
      expect(auth.sessionBaseKey, hasLength(16));
      final v2Hash = Ntlm.ntlmV2Hash('user', 'DOM', Ntlm.ntHash('pw'));
      final view = ByteData.sublistView(auth.message);
      final ntOffset = view.getUint32(24, Endian.little);
      final proof = Uint8List.fromList(
        auth.message.sublist(ntOffset, ntOffset + 16),
      );
      expect(hex(auth.sessionBaseKey), hex(Ntlm.sessionBaseKey(v2Hash, proof)));
    });

    test('会话建立失败：STATUS_LOGON_FAILURE → 契约文案', () async {
      final transport = MemorySmbTransport((request) async {
        final header = Smb2Header.parse(request);
        if (header.command == Smb2Command.negotiate) {
          return response(
            command: Smb2Command.negotiate,
            body: negotiateBodyWithChallenge(securityMode: 0),
          );
        }
        return response(
          command: Smb2Command.sessionSetup,
          status: Smb2Status.logonFailure,
        );
      });
      final client = SmbClient(
        transport: transport,
        host: 'nas',
        share: 'media',
        username: 'user',
        password: 'wrong',
      );
      await expectLater(
        client.connect(),
        throwsA(isA<SmbException>().having(
          (e) => e.message,
          'message',
          contains('Logon failure: unknown user name or bad password'),
        )),
      );
    });

    test('未知方言：Unknown dialect 0x…（契约错误文案）', () async {
      final transport = MemorySmbTransport((request) async {
        final body = Uint8List(64);
        ByteData.sublistView(body)
            .setUint16(4, 0x02FF, Endian.little); // DialectRevision
        return response(command: Smb2Command.negotiate, body: body);
      });
      final client = SmbClient(
        transport: transport,
        host: 'nas',
        share: 'media',
        username: 'user',
        password: 'password',
      );
      await expectLater(
        client.connect(),
        throwsA(isA<SmbException>().having(
          (e) => e.message,
          'message',
          contains('Unknown dialect'),
        )),
      );
    });

    test('没有 NTLMSSP challenge → Failed to establish session with …', () async {
      final transport = MemorySmbTransport((request) async {
        final header = Smb2Header.parse(request);
        if (header.command == Smb2Command.negotiate) {
          // 支持的方言但 securityBlob 为空 → 走 SESSION_SETUP；
          // 第二条也不给 challenge。
          final body = Uint8List(64);
          ByteData.sublistView(body)
              .setUint16(4, SmbDialect.smb210, Endian.little);
          return response(command: Smb2Command.negotiate, body: body);
        }
        return response(
          command: Smb2Command.sessionSetup,
          body: sessionSetupBody(),
        );
      });
      final client = SmbClient(
        transport: transport,
        host: 'nas',
        share: 'media',
        username: 'user',
        password: 'password',
      );
      await expectLater(
        client.connect(),
        throwsA(isA<SmbException>().having(
          (e) => e.message,
          'message',
          startsWith(failedToEstablishSession),
        )),
      );
    });

    test('READ：DataOffset 按头相对寻址，解析数据段与 dataRemaining', () async {
      final fileId = Smb2FileId(0xA1B2, 0xC3D4);
      final data = <int>[1, 2, 3, 4, 5];
      final transport = MemorySmbTransport((request) async {
        final header = Smb2Header.parse(request);
        expect(header.command, Smb2Command.read);
        // wire：DataOffset = 64（头） + 16（固定段） = 80，数据在 body offset 16。
        final body = Uint8List(16 + data.length);
        ByteData.sublistView(body)
          ..setUint16(0, 17, Endian.little) // StructureSize
          ..setUint8(2, 80) // DataOffset
          ..setUint32(4, data.length, Endian.little)
          ..setUint32(8, 95, Endian.little); // DataRemaining
        body.setRange(16, body.length, data);
        return response(command: Smb2Command.read, body: body);
      });
      final client = SmbClient(
        transport: transport,
        host: 'nas',
        share: 'media',
        username: 'user',
        password: 'password',
      );
      final result = await client.read(fileId, offset: 4096, length: 5);
      expect(result.data, data);
      expect(result.dataRemaining, 95);
      expect(result.isEmpty, isFalse);
    });
  });
}

/// 构造只含一个名字条目的 QUERY_DIRECTORY 响应（OutputBufferOffset=72）。
Uint8List _queryDirectoryBody(String name) {
  final nameBytes = Uint8List(name.length * 2);
  for (var i = 0; i < name.length; i++) {
    nameBytes[i * 2] = name.codeUnitAt(i) & 0xff;
    nameBytes[i * 2 + 1] = name.codeUnitAt(i) >> 8;
  }
  const fixed = 102;
  final total = fixed + nameBytes.length;
  final buffer = Uint8List((total + 3) & ~3);
  ByteData.sublistView(buffer)
    ..setUint32(0, 0, Endian.little)
    ..setUint64(40, 1, Endian.little)
    ..setUint32(56, 0x10, Endian.little)
    ..setUint32(60, nameBytes.length, Endian.little);
  buffer.setRange(fixed, total, nameBytes);

  final body = Uint8List(8 + buffer.length);
  ByteData.sublistView(body)
    ..setUint16(2, 72, Endian.little)
    ..setUint32(4, buffer.length, Endian.little);
  body.setRange(8, body.length, buffer);
  return body;
}
