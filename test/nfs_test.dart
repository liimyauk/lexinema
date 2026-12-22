import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/sources/nfs/nfs_client.dart';
import 'package:lexinema/sources/nfs/nfs_file_reader.dart';
import 'package:lexinema/sources/nfs/onc_rpc.dart';
import 'package:lexinema/sources/nfs/xdr.dart';

/// P2 收尾：NFS（原版 `sources/nfs/`，自研 ONC RPC/XDR）。
///
/// 覆盖：XDR 编解码（RFC 4506）、RPC CALL/REPLY 头与 xid（RFC 5531）、
/// portmapper GETPORT、NFSv3 只读子集（RFC 1813：GETATTR/LOOKUP/READDIRPLUS/
/// READ/FSSTAT）、MOUNT v3 MNT、`NfsFileReader`。
void main() {
  Uint8List bytesOf(List<int> l) => Uint8List.fromList(l);
  String hex(List<int> l) =>
      l.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  group('XDR（RFC 4506）', () {
    test('整数大端、4 字节对齐', () {
      final w = XdrWriter()..u32(0x01020304);
      expect(hex(w.takeBytes()), '01020304');

      final w2 = XdrWriter()
        ..u32(1)
        ..u32(2);
      expect(hex(w2.takeBytes()), '0000000100000002');

      final w3 = XdrWriter()..i32(-1);
      expect(hex(w3.takeBytes()), 'ffffffff');
    });

    test('u64 高字在前（大端 64 位）', () {
      final w = XdrWriter()..u64(1);
      expect(hex(w.takeBytes()), '0000000000000001');

      final w2 = XdrWriter()..u64(0x0123456789ABCDEF);
      expect(hex(w2.takeBytes()), '0123456789abcdef');
    });

    test('boolean 是 0/1 的 u32', () {
      final w = XdrWriter()
        ..boolean(true)
        ..boolean(false);
      expect(hex(w.takeBytes()), '0000000100000000');
    });

    test('变长 opaque / string 补零到 4 的倍数', () {
      final w = XdrWriter()..opaque([0xAA, 0xBB, 0xCC]);
      // 长度 3 + 数据 3 + 补 1 字节。
      expect(hex(w.takeBytes()), '00000003aabbcc00');

      final w2 = XdrWriter()..opaque([1, 2, 3, 4]);
      expect(hex(w2.takeBytes()), '0000000401020304');

      final w3 = XdrWriter()..string('abc');
      expect(hex(w3.takeBytes()), '0000000361626300');
    });

    test('定长 opaque 补零、无长度前缀', () {
      final w = XdrWriter()..fixedOpaque([0xDE, 0xAD]);
      expect(hex(w.takeBytes()), 'dead0000');
    });

    test('变长数组：长度前缀 + 逐元素', () {
      final w = XdrWriter();
      w.array<int>([10, 20], (v) => w.u32(v));
      expect(hex(w.takeBytes()), '000000020000000a00000014');
    });

    test('读取器往返（含中文文件名）', () {
      final w = XdrWriter()
        ..u32(7)
        ..string('电影.mkv')
        ..u64(0x1122334455667788)
        ..boolean(true)
        ..opaque([1, 2]);
      final r = XdrReader(bytesOf(w.takeBytes()));
      expect(r.u32(), 7);
      expect(r.string(), '电影.mkv');
      expect(r.u64(), 0x1122334455667788);
      expect(r.boolean(), isTrue);
      expect(r.opaque(), [1, 2]);
      expect(r.atEnd, isTrue);
    });

    test('i32 负数往返', () {
      final w = XdrWriter()..i32(-12345);
      final r = XdrReader(bytesOf(w.takeBytes()));
      expect(r.i32(), -12345);
    });

    test('数据不足抛 XdrException', () {
      final r = XdrReader(bytesOf([0, 0, 0]));
      expect(() => r.u32(), throwsA(isA<XdrException>()));
    });
  });

  group('ONC RPC（RFC 5531）', () {
    /// 假 RPC 服务器：解析 CALL 头，回 xid 匹配的 REPLY。
    ///
    /// 记录 [program]/[procedure]/[credFlavor] 与原始参数区供断言。
    MemoryRpcTransport fakeServer({
      void Function(XdrReader callArgs, XdrWriter reply)? onCall,
      int acceptStat = 0,
      int? replyStat,
      int? forceXid,
    }) {
      final state = FakeRpcState();
      FakeRpcState.last = state;
      final transport = MemoryRpcTransport((request) async {
        final r = XdrReader(bytesOf(request));
        final xid = r.u32();
        expect(r.u32(), 0, reason: 'msg_type = CALL');
        expect(r.u32(), 2, reason: 'rpcvers = 2');
        state.program = r.u32();
        state.version = r.u32();
        state.procedure = r.u32();
        state.credFlavor = r.u32();
        state.cred = r.opaque();
        state.verifierFlavor = r.u32();
        r.opaque(); // verifier
        state.args = r.rest().toList();

        final out = XdrWriter()
          ..u32(forceXid ?? xid)
          ..u32(1); // msg_type = REPLY
        if (replyStat != null) {
          out.u32(replyStat);
          if (replyStat == 1) out.u32(0); // reject_stat = RPC_MISMATCH
        } else {
          out.u32(0); // reply_stat = MSG_ACCEPTED
          out.u32(0); // verifier flavor (AUTH_NULL)
          out.opaque(const []);
          out.u32(acceptStat);
          if (acceptStat == 0) {
            final w = XdrWriter();
            onCall?.call(XdrReader(bytesOf(state.args!)), w);
            out.fixedOpaque(w.takeBytes());
          }
        }
        return out.takeBytes();
      });
      state.transport = transport;
      return transport;
    }

    test('CALL 头结构 + REPLY 解析（xid 匹配、越过全部头、xid 自增）', () async {
      final transport = fakeServer(onCall: (_, reply) => reply.u32(2049));
      final client = OncRpcClient(
        transport: transport,
        authFlavor: RpcAuthFlavor.none,
        xidSeed: 100,
      );
      final reader = await client.call(RpcProgram.portmap, 2, 3);
      expect(reader.u32(), 2049);
      expect(client.lastXid, 101, reason: 'xid 自增');
      expect(transport.requests.single.length % 4, 0,
          reason: 'XDR 编码 4 字节对齐');
    });

    test('xid 不匹配报错', () async {
      final transport = fakeServer(forceXid: 999);
      final client = OncRpcClient(transport: transport);
      await expectLater(
        client.call(RpcProgram.nfs, 3, 0),
        throwsA(isA<RpcException>()
            .having((e) => e.message, 'message', contains('xid 不匹配'))),
      );
    });

    test('MSG_DENIED 报错', () async {
      final transport = fakeServer(replyStat: 1);
      final client = OncRpcClient(transport: transport);
      await expectLater(
        client.call(RpcProgram.nfs, 3, 0),
        throwsA(isA<RpcException>()
            .having((e) => e.message, 'message', contains('RPC 被拒绝'))),
      );
    });

    test('accept_stat != 0 报错', () async {
      final transport = fakeServer(acceptStat: 2);
      final client = OncRpcClient(transport: transport);
      await expectLater(
        client.call(RpcProgram.nfs, 3, 0),
        throwsA(isA<RpcException>()
            .having((e) => e.message, 'message', contains('accept_stat=2'))),
      );
    });

    test('AUTH_SYS 凭据：stamp/machine/uid/gid/gids 逐字段', () async {
      final transport = fakeServer();
      final client = OncRpcClient(
        transport: transport,
        authFlavor: RpcAuthFlavor.unix,
        sysAuth: const RpcSysAuth(
          stamp: 1234,
          machineName: 'lexinema',
          uid: 501,
          gid: 20,
          gids: [20, 0],
        ),
      );
      await client.call(RpcProgram.mountd, 3, 1);

      final state = FakeRpcState.last;
      expect(state.credFlavor, 1, reason: 'AUTH_SYS = 1');
      final cr = XdrReader(bytesOf(state.cred!));
      expect(cr.u32(), 1234);
      expect(cr.string(), 'lexinema');
      expect(cr.u32(), 501);
      expect(cr.u32(), 20);
      expect(cr.array(cr.u32), [20, 0]);
      // verifier 是 AUTH_NULL + 空 body。
      expect(state.verifierFlavor, 0);
    });

    test('portmapper GETPORT：程序号/过程号/参数与结果', () async {
      final transport = fakeServer(onCall: (args, reply) {
        expect(args.u32(), RpcProgram.nfs);
        expect(args.u32(), 3);
        expect(args.u32(), 6, reason: 'proto = TCP');
        expect(args.u32(), 0);
        reply.u32(2049);
      });
      final portClient = RpcPortMapper(
        client: OncRpcClient(transport: transport),
      );
      expect(await portClient.tcpPort(RpcProgram.nfs, 3), 2049);
      expect(FakeRpcState.last.procedure, 3, reason: 'GETPORT');
      expect(FakeRpcState.last.program, RpcProgram.portmap);
    });
  });

  group('NFSv3 客户端（RFC 1813）', () {
    void writeFattr(XdrWriter w,
        {int type = NfsFileType.regular,
        int mode = 420,
        int size = 4096,
        int fileId = 7}) {
      w
        ..u32(type)
        ..u32(mode)
        ..u32(1) // nlink
        ..u32(501) // uid
        ..u32(20) // gid
        ..u64(size)
        ..u64(size) // used
        ..u32(0)
        ..u32(0)
        ..u64(0xF51D) // fsid
        ..u64(fileId)
        ..u32(1700000000)
        ..u32(0)
        ..u32(1700000100) // mtime s
        ..u32(500) // mtime ns
        ..u32(1700000200)
        ..u32(0);
    }

    /// 通用 NFS 服务器桩：按过程号出数。
    MemoryRpcTransport nfsServer(
        XdrWriter Function(int procedure, XdrReader args) onProc) {
      return MemoryRpcTransport((request) async {
        final r = XdrReader(bytesOf(request));
        final xid = r.u32();
        r.u32(); // msg_type
        r.u32(); // rpcvers
        final program = r.u32();
        final version = r.u32();
        final procedure = r.u32();
        r.u32(); // cred flavor
        r.opaque();
        r.u32(); // verifier
        r.opaque();
        final out = XdrWriter()
          ..u32(xid)
          ..u32(1)
          ..u32(0)
          ..u32(0)
          ..opaque(const [])
          ..u32(0);
        out.fixedOpaque(onProc(procedure, r).takeBytes());
        expect(program, RpcProgram.nfs, reason: 'NFS 客户端只打 NFS 程序');
        expect(version, 3);
        return out.takeBytes();
      });
    }

    test('NULL 探活打到 proc 0', () async {
      var proc = -1;
      final transport = nfsServer((p, _) {
        proc = p;
        return XdrWriter();
      });
      final client = NfsClient(nfsRpc: OncRpcClient(transport: transport));
      await client.null_();
      expect(proc, NfsClient.procNull);
    });

    test('GETATTR：解析 fattr3 全字段', () async {
      final transport = nfsServer((p, args) {
        expect(p, NfsClient.procGetattr);
        expect(args.opaque(), [1, 2, 3, 4]);
        final out = XdrWriter()..u32(0)..boolean(true);
        writeFattr(out, size: 1048576, fileId: 42);
        return out;
      });
      final client = NfsClient(nfsRpc: OncRpcClient(transport: transport));
      final attrs = await client.getattr(NfsFileHandle(bytesOf([1, 2, 3, 4])));
      expect(attrs.isRegular, isTrue);
      expect(attrs.size, 1048576);
      expect(attrs.fileId, 42);
      expect(attrs.mode, 420);
      expect(
        attrs.mtime,
        DateTime.fromMillisecondsSinceEpoch(
            1700000100 * 1000 + 500 ~/ 1000000,
            isUtc: true),
      );
    });

    test('GETATTR：属性缺席抛 NfsException', () async {
      final transport = nfsServer((p, args) {
        final out = XdrWriter()..u32(0)..boolean(false);
        return out;
      });
      final client = NfsClient(nfsRpc: OncRpcClient(transport: transport));
      await expectLater(
        client.getattr(NfsFileHandle(bytesOf([1]))),
        throwsA(isA<NfsException>()),
      );
    });

    test('非零状态抛 NfsException 且带状态码', () async {
      final transport = nfsServer((p, args) => XdrWriter()..u32(2));
      final client = NfsClient(nfsRpc: OncRpcClient(transport: transport));
      await expectLater(
        client.getattr(NfsFileHandle(bytesOf([1]))),
        throwsA(isA<NfsException>()
            .having((e) => e.status, 'status', 2)
            .having((e) => e.message, 'message', contains('2'))),
      );
    });

    test('LOOKUP：句柄 + 双 post_op_attr', () async {
      final transport = nfsServer((p, args) {
        expect(args.opaque(), [9]);
        expect(args.string(), 'a.mkv');
        final out = XdrWriter()
          ..u32(0) // status
          ..opaque([0xAA, 0xBB, 0xCC, 0xDD])
          ..boolean(true);
        writeFattr(out, size: 777);
        out.boolean(true);
        writeFattr(out, type: NfsFileType.directory, size: 512);
        return out;
      });
      final client = NfsClient(nfsRpc: OncRpcClient(transport: transport));
      final result = await client.lookup(NfsFileHandle(bytesOf([9])), 'a.mkv');
      expect(result.handle.bytes, [0xAA, 0xBB, 0xCC, 0xDD]);
      expect(result.attributes!.size, 777);
      expect(result.dirAttributes!.isDirectory, isTrue);
    });

    test('READDIRPLUS：条目名/cookie/句柄/属性，boolean(false) 终止', () async {
      final transport = nfsServer((p, args) {
        expect(p, NfsClient.procReaddirplus);
        args.opaque(); // dir handle
        expect(args.u64(), 0, reason: 'cookie 从 0 开始');
        expect(args.fixedOpaque(8), List<int>.filled(8, 0),
            reason: 'RFC 1813 cookieverf3 固定 8 字节');
        expect(args.u32(), 8192, reason: 'dircount');
        expect(args.u32(), 32768, reason: 'maxcount');
        final out = XdrWriter()
          ..u32(0) // status
          ..boolean(true);
        writeFattr(out, type: NfsFileType.directory);
        // cookieverf 是定长 opaque[8]，无长度前缀（RFC 1813 READDIRPLUS3resok）。
        out.fixedOpaque(const [1, 2, 3, 4, 5, 6, 7, 8]);
        // 条目 1：目录（带属性与句柄）。
        out
          ..boolean(true)
          ..u64(1)
          ..string('movies')
          ..u64(100)
          ..boolean(true);
        writeFattr(out, type: NfsFileType.directory, fileId: 1);
        out
          ..boolean(true)
          ..opaque([0x11, 0x22]);
        // 条目 2：文件（属性与句柄缺席）。
        out
          ..boolean(true)
          ..u64(2)
          ..string('film.mkv')
          ..u64(101)
          ..boolean(false)
          ..boolean(false);
        out.boolean(false); // 列表终止
        return out;
      });
      final client = NfsClient(nfsRpc: OncRpcClient(transport: transport));
      final listing = await client.readdirplus(NfsFileHandle(bytesOf([5])));
      expect(listing.entries.map((e) => e.name), ['movies', 'film.mkv']);
      expect(listing.entries[0].cookie, 100);
      expect(listing.entries[0].isDirectory, isTrue);
      expect(listing.entries[0].handle!.bytes, [0x11, 0x22]);
      expect(listing.entries[1].attributes, isNull);
      expect(listing.entries[1].handle, isNull);
      expect(listing.dirAttributes!.isDirectory, isTrue);
    });

    test('READ：数据 + eof 标志 + 请求参数', () async {
      final transport = nfsServer((p, args) {
        expect(p, NfsClient.procRead);
        args.opaque();
        expect(args.u64(), 4096, reason: 'offset');
        expect(args.u32(), 5, reason: 'count');
        final out = XdrWriter()
          ..u32(0)
          ..boolean(false)
          ..u32(5)
          ..boolean(true)
          ..opaque([9, 8, 7, 6, 5]);
        return out;
      });
      final client = NfsClient(nfsRpc: OncRpcClient(transport: transport));
      final result = await client.read(NfsFileHandle(bytesOf([1])),
          offset: 4096, count: 5);
      expect(result.data, [9, 8, 7, 6, 5]);
      expect(result.eof, isTrue);
      expect(result.count, 5);
    });

    test('FSSTAT：容量字段', () async {
      final transport = nfsServer((p, args) {
        expect(p, NfsClient.procFsstat);
        final out = XdrWriter()
          ..u32(0)
          ..boolean(false)
          ..u64(1000)
          ..u64(600)
          ..u64(500)
          ..u64(100)
          ..u64(60)
          ..u64(50);
        return out;
      });
      final client = NfsClient(nfsRpc: OncRpcClient(transport: transport));
      final stat = await client.fsstat(NfsFileHandle(bytesOf([1])));
      expect(stat.totalBytes, 1000);
      expect(stat.freeBytes, 600);
      expect(stat.availableBytes, 500);
      expect(stat.totalFiles, 100);
      expect(stat.freeFiles, 60);
      expect(stat.availableFiles, 50);
    });

    test('MOUNT MNT：导出路径换根句柄；失败状态码抛错', () async {
      Uint8List mntReply(int xid, int status, List<int> handle) =>
          Uint8List.fromList((XdrWriter()
                ..u32(xid)
                ..u32(1)
                ..u32(0)
                ..u32(0)
                ..opaque(const [])
                ..u32(0)
                ..u32(status)
                ..opaque(handle)
                ..u32(0) // auth_flavors 数组
              )
              .takeBytes());

      String? exported;
      final okTransport = MemoryRpcTransport((request) async {
        final r = XdrReader(bytesOf(request));
        final xid = r.u32();
        r.u32();
        r.u32();
        expect(r.u32(), RpcProgram.mountd);
        expect(r.u32(), NfsClient.mountVersion);
        expect(r.u32(), NfsClient.mountMnt);
        r.u32();
        r.opaque();
        r.u32();
        r.opaque();
        exported = r.string();
        return mntReply(xid, 0, [13, 14, 15, 16]);
      });
      final client = NfsClient(
        nfsRpc: OncRpcClient(transport: MemoryRpcTransport((_) async => [])),
        mountRpc: OncRpcClient(transport: okTransport),
      );
      final handle = await client.mount('/export/media');
      expect(exported, '/export/media');
      expect(handle.bytes, [13, 14, 15, 16]);

      final denied = MemoryRpcTransport((request) async {
        final xid = XdrReader(bytesOf(request)).u32();
        return mntReply(xid, 13, const []);
      });
      final client2 = NfsClient(
        nfsRpc: OncRpcClient(transport: MemoryRpcTransport((_) async => [])),
        mountRpc: OncRpcClient(transport: denied),
      );
      await expectLater(
        client2.mount('/private'),
        throwsA(isA<NfsException>()
            .having((e) => e.message, 'message', contains('13'))),
      );
    });

    test('无 mountd 时 MOUNT 报错', () async {
      final client = NfsClient(
          nfsRpc: OncRpcClient(transport: MemoryRpcTransport((_) async => [])));
      await expectLater(client.mount('/x'), throwsA(isA<NfsException>()));
    });
  });

  group('NfsFileReader', () {
    test('length 走 GETATTR 并缓存；read 处理短读与 eof', () async {
      final fileData = List<int>.generate(300, (i) => i & 0xff);
      var getattrCalls = 0;
      final readRequests = <List<int>>[]; // (offset, count)

      final transport = MemoryRpcTransport((request) async {
        final r = XdrReader(bytesOf(request));
        final xid = r.u32();
        r.u32();
        r.u32();
        r.u32();
        r.u32();
        final procedure = r.u32();
        r.u32();
        r.opaque();
        r.u32();
        r.opaque();
        final out = XdrWriter()
          ..u32(xid)
          ..u32(1)
          ..u32(0)
          ..u32(0)
          ..opaque(const [])
          ..u32(0)
          ..u32(0); // status
        switch (procedure) {
          case NfsClient.procGetattr:
            getattrCalls++;
            out.boolean(true);
            writeAttrs(out, size: fileData.length);
          case NfsClient.procRead:
            r.opaque(); // handle
            final offset = r.u64();
            final count = r.u32();
            readRequests.add([offset, count]);
            final end = (offset + count).clamp(0, fileData.length);
            out
              ..boolean(false)
              ..u32(end - offset)
              ..boolean(end >= fileData.length)
              ..opaque(fileData.sublist(offset, end));
          default:
            throw StateError('unexpected procedure $procedure');
        }
        return out.takeBytes();
      });

      final client = NfsClient(nfsRpc: OncRpcClient(transport: transport));
      final file = NfsFileReader(
        client: client,
        handle: NfsFileHandle(Uint8List.fromList([1])),
        chunkSize: 256,
      );

      expect(await file.length(), 300);
      // length 已缓存：第二次不再 GETATTR。
      await file.length();
      expect(getattrCalls, 1);

      // 一次读 300：chunk 256 → 第二段只请求剩余 44 字节到 eof。
      final chunk = await file.read(0, 300);
      expect(chunk.length, 300);
      expect(chunk[0], 0);
      expect(chunk[255], 255);
      expect(chunk[299], 299 & 0xff);
      expect(readRequests, hasLength(2));
      expect(readRequests.first, [0, 256]);
      expect(readRequests.last, [256, 44]);
    });

    test('read 0 字节不发请求', () async {
      var calls = 0;
      final transport = MemoryRpcTransport((_) async {
        calls++;
        return [];
      });
      final client = NfsClient(nfsRpc: OncRpcClient(transport: transport));
      final file = NfsFileReader(
          client: client, handle: NfsFileHandle(Uint8List.fromList([1])));
      expect(await file.read(10, 0), isEmpty);
      expect(calls, 0);
    });
  });
}

/// RPC 桩的观测状态（fakeServer 借此把捕获结果传给断言）。
class FakeRpcState {
  static FakeRpcState last = FakeRpcState();

  RpcTransport? transport;
  int program = -1;
  int version = -1;
  int procedure = -1;
  int credFlavor = -1;
  int verifierFlavor = -1;
  List<int>? cred;
  List<int>? args;
}

void writeAttrs(XdrWriter w, {int size = 0}) {
  w
    ..u32(NfsFileType.regular)
    ..u32(420)
    ..u32(1)
    ..u32(501)
    ..u32(20)
    ..u64(size)
    ..u64(size)
    ..u32(0)
    ..u32(0)
    ..u64(1)
    ..u64(2)
    ..u32(0)
    ..u32(0)
    ..u32(0)
    ..u32(0)
    ..u32(0)
    ..u32(0);
}
