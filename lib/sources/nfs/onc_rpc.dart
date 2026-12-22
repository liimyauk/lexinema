/// ONC RPC（RFC 5531）—— 对应原版 `sources/nfs/onc_rpc.dart`。
///
/// 只实现 NFS 客户端需要的子集：TCP 传输 + 记录标记（record marking）+
/// AUTH_NULL/AUTH_SYS + CALL/REPLY 头解析。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'xdr.dart';

/// RPC 程序号。
abstract final class RpcProgram {
  static const int portmap = 100000; // rpcbind/portmapper
  static const int nfs = 100003;
  static const int mountd = 100005;
}

/// RPC 认证方式。
enum RpcAuthFlavor { none, unix, short, dh }

/// AUTH_SYS 凭据（uid/gid 映射）。
class RpcSysAuth {
  const RpcSysAuth({
    required this.stamp,
    required this.machineName,
    required this.uid,
    required this.gid,
    this.gids = const [],
  });

  final int stamp;
  final String machineName;
  final int uid;
  final int gid;
  final List<int> gids;
}

/// 传输层：一次 [exchange] 发一条 RPC 记录、收一条 RPC 回复。
abstract class RpcTransport {
  Future<List<int>> exchange(List<int> request);
  Future<void> close();
}

/// TCP 传输（记录标记：`u32` 高位置 1 表示最后一片）。
class TcpRpcTransport implements RpcTransport {
  TcpRpcTransport._(this._socket) {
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

  static Future<TcpRpcTransport> connect(
    String host,
    int port, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final socket = await Socket.connect(host, port, timeout: timeout);
    socket.setOption(SocketOption.tcpNoDelay, true);
    return TcpRpcTransport._(socket);
  }

  final Socket _socket;
  late final StreamSubscription<Uint8List> _sub;
  final ListQueue<Uint8List> _chunks = ListQueue<Uint8List>();
  int _chunkOffset = 0;
  int _bufferedLength = 0;
  Completer<void>? _waiter;
  Object? _error;
  bool _done = false;
  bool _closed = false;
  Future<void> _exchangeLock = Future<void>.value();

  void _onData(Uint8List chunk) {
    if (chunk.isEmpty) return;
    _chunks.addLast(chunk);
    _bufferedLength += chunk.length;
    _wake();
  }

  void _wake() {
    final waiter = _waiter;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  Future<void> _waitFor(int n) async {
    while (_bufferedLength < n) {
      if (_error != null) throw RpcException('传输错误：$_error');
      if (_done) throw const RpcException('连接在读完响应前被关闭');
      _waiter = Completer<void>();
      await _waiter!.future;
      _waiter = null;
    }
  }

  Future<Uint8List> _readExact(int n) async {
    if (n == 0) return Uint8List(0);
    await _waitFor(n);
    final first = _chunks.first;
    final firstAvail = first.length - _chunkOffset;
    if (_chunkOffset == 0 && firstAvail == n) {
      _chunks.removeFirst();
      _bufferedLength -= n;
      return first;
    }
    if (firstAvail >= n) {
      final out = Uint8List.sublistView(first, _chunkOffset, _chunkOffset + n);
      _chunkOffset += n;
      _bufferedLength -= n;
      if (_chunkOffset == first.length) {
        _chunks.removeFirst();
        _chunkOffset = 0;
      }
      return out;
    }
    final out = Uint8List(n);
    var written = 0;
    while (written < n) {
      final head = _chunks.first;
      final avail = head.length - _chunkOffset;
      final take = (n - written) < avail ? (n - written) : avail;
      out.setRange(written, written + take, head, _chunkOffset);
      written += take;
      _chunkOffset += take;
      _bufferedLength -= take;
      if (_chunkOffset == head.length) {
        _chunks.removeFirst();
        _chunkOffset = 0;
      }
    }
    return out;
  }

  @override
  Future<List<int>> exchange(List<int> request) {
    final prev = _exchangeLock;
    final done = Completer<void>();
    _exchangeLock = done.future;
    return prev.catchError((_) {}).then((_) async {
      try {
        _socket.add(_frame(request));
        await _socket.flush();
        return await _readRecord();
      } finally {
        done.complete();
      }
    });
  }

  Future<List<int>> _readRecord() async {
    final out = BytesBuilder();
    while (true) {
      final header = await _readExact(4);
      final marker = ByteData.sublistView(header).getUint32(0);
      final last = (marker & 0x80000000) != 0;
      final length = marker & 0x7FFFFFFF;
      if (length > 0) out.add(await _readExact(length));
      if (last) break;
    }
    return out.takeBytes();
  }

  /// 记录标记：单片，最高位置 1。
  static Uint8List _frame(List<int> payload) {
    final header = ByteData(4)..setUint32(0, (1 << 31) | payload.length);
    return (BytesBuilder(copy: false)
          ..add(header.buffer.asUint8List())
          ..add(payload))
        .takeBytes();
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _sub.cancel();
    await _socket.close();
  }
}

/// 内存传输（测试）或自定义传输。
class MemoryRpcTransport implements RpcTransport {
  MemoryRpcTransport(this.handler);

  /// 收到完整请求体，返回完整响应体（均不含记录标记）。
  final Future<List<int>> Function(List<int> request) handler;
  int callCount = 0;
  final requests = <List<int>>[];

  @override
  Future<List<int>> exchange(List<int> request) {
    callCount++;
    requests.add(request);
    return handler(request);
  }

  @override
  Future<void> close() async {}
}

/// RPC 调用错误。
class RpcException implements Exception {
  const RpcException(this.message);

  final String message;

  @override
  String toString() => 'RpcException: $message';
}

/// RPC 端口映射器（rpcbind/portmapper，程序号 100000，v2 过程 3 = GETPORT）。
///
/// NFS/mountd 通常随机端口，客户端先向 111 端口查程序端口再连。
class RpcPortMapper {
  RpcPortMapper({required this.client});

  /// 已连到 rpcbind（111 端口）的 RPC 客户端。
  final OncRpcClient client;

  /// 查 [program]/[version] 在 TCP（proto=6）上的端口。
  Future<int> tcpPort(int program, int version) =>
      port(program, version, 6);

  /// 查 [program]/[version] 在 [protocol]（6=TCP，17=UDP）上的端口。
  Future<int> port(int program, int version, int protocol) async {
    final reader = await client.call(
      RpcProgram.portmap,
      2,
      3, // GETPORT
      (w) {
        w.u32(program);
        w.u32(version);
        w.u32(protocol);
        w.u32(0);
      },
    );
    return reader.u32();
  }
}

/// ONC RPC 客户端。
class OncRpcClient {
  OncRpcClient({
    required this.transport,
    this.authFlavor = RpcAuthFlavor.unix,
    this.sysAuth,
    int? xidSeed,
  }) : _xid = (xidSeed ?? DateTime.now().millisecondsSinceEpoch) & 0x7FFFFFFF;

  final RpcTransport transport;
  final RpcAuthFlavor authFlavor;
  final RpcSysAuth? sysAuth;
  int _xid;

  static const int msgCall = 0;
  static const int msgReply = 1;
  static const int msgAccepted = 0;
  static const int msgDenied = 1;
  static const int success = 0;

  /// 最近一次调用的 xid（测试用）。
  int get lastXid => _xid;

  /// 发一次调用，返回结果区的读取器（已越过所有头）。
  Future<XdrReader> call(
    int program,
    int version,
    int procedure, [
    void Function(XdrWriter args)? writeArgs,
  ]) async {
    final xid = _nextXid();
    final writer = XdrWriter()
      ..u32(xid)
      ..u32(msgCall) // msg_type
      ..u32(2) // rpcvers
      ..u32(program)
      ..u32(version)
      ..u32(procedure)
      // cred / verifier 都是 opaque_auth = flavor(u32) + body(opaque<>，
      // 带 u32 长度前缀，RFC 5531 §5.1/§9）。
      ..u32(_flavorCode(authFlavor))
      ..opaque(_authBody())
      ..u32(0) // verifier flavor = AUTH_NULL
      ..opaque(const []);
    writeArgs?.call(writer);

    final response = await transport.exchange(writer.takeBytes());
    final reader = XdrReader(Uint8List.fromList(response));
    final replyXid = reader.u32();
    if (replyXid != xid) {
      throw RpcException('xid 不匹配：期望 $xid，收到 $replyXid');
    }
    final type = reader.u32();
    if (type != msgReply) {
      throw RpcException('不是 RPC 回复（msg_type=$type）');
    }
    final stat = reader.u32();
    if (stat == msgDenied) {
      final rejectStat = reader.u32();
      throw RpcException('RPC 被拒绝（reject_stat=$rejectStat）');
    }
    if (stat != msgAccepted) {
      throw RpcException('未知 reply_stat=$stat');
    }
    // 回复的 verifier：flavor + body
    reader.u32();
    reader.opaque();
    final acceptStat = reader.u32();
    if (acceptStat != success) {
      throw RpcException('RPC accept_stat=$acceptStat');
    }
    return reader;
  }

  int _nextXid() {
    var value = (_xid + 1) & 0x7FFFFFFF;
    if (value == 0) value = 1;
    return _xid = value;
  }

  static int _flavorCode(RpcAuthFlavor flavor) => switch (flavor) {
        RpcAuthFlavor.none => 0,
        RpcAuthFlavor.unix => 1,
        RpcAuthFlavor.short => 2,
        RpcAuthFlavor.dh => 3,
      };

  List<int> _authBody() {
    if (authFlavor != RpcAuthFlavor.unix || sysAuth == null) return const [];
    final auth = sysAuth!;
    final writer = XdrWriter()
      ..u32(auth.stamp)
      ..string(auth.machineName)
      ..u32(auth.uid)
      ..u32(auth.gid)
      ..u32(auth.gids.length);
    for (final gid in auth.gids) {
      writer.u32(gid);
    }
    return writer.takeBytes();
  }
}
