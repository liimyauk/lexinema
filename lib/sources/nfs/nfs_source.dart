import 'package:path/path.dart' as p;

import '../../services/logging/app_log.dart';
import '../media_source.dart';
import '../remote_files/bridge/file_bridge_server.dart';
import 'nfs_client.dart';
import 'nfs_file_reader.dart';
import 'onc_rpc.dart';

/// NFS 媒体源 —— 对应原版 `sources/nfs/nfs_source.dart`。
///
/// NFS 不是 mpv 能直连的协议，因此 [openEntry] 必须经**文件桥**转成本地 HTTP
/// （见 `sources/remote_files/bridge/`）。配置约定：
/// - `config.address`：`host`（可带 `:port`，端口仅用于 rpcbind，默认 111）；
/// - `extra['export']`：导出路径（默认 `/`）；
/// - `extra['uid']` / `extra['gid']`：AUTH_SYS 身份（默认 0）。
class NfsSource extends MediaSource {
  NfsSource(
    this.config, {
    NfsClient? client,
    this.bridge,
    this.log,
    this.subsystem = 'lexinema.source.nfs',
  }) : _client = client;

  @override
  final SourceConfig config;

  final AppLog? log;
  final String subsystem;
  final FileBridgeServer? bridge;

  NfsClient? _client;

  /// 路径 → 文件句柄缓存（根为 ''）。
  final Map<String, NfsFileHandle> _handles = {};

  bool _mounted = false;
  int? _rtmax;
  bool _fsinfoTried = false;

  int _effectiveChunkSize() {
    const maxChunk = 1 << 20;
    final rtmax = _rtmax;
    if (rtmax != null && rtmax > 0 && rtmax < maxChunk) return rtmax;
    return maxChunk;
  }

  String get host {
    final raw = config.address.trim();
    final colon = raw.lastIndexOf(':');
    if (colon > 0 && !raw.contains('[')) return raw.substring(0, colon);
    return raw;
  }

  int get rpcbindPort {
    final raw = config.address.trim();
    final colon = raw.lastIndexOf(':');
    if (colon > 0) {
      final port = int.tryParse(raw.substring(colon + 1));
      if (port != null) return port;
    }
    return 111;
  }

  String get exportPath {
    final value = (config.extra['export'] ?? '/').toString();
    return value.isEmpty ? '/' : value;
  }

  RpcSysAuth get sysAuth => RpcSysAuth(
        stamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        machineName: 'lexinema',
        uid: int.tryParse('${config.extra['uid'] ?? 0}') ?? 0,
        gid: int.tryParse('${config.extra['gid'] ?? 0}') ?? 0,
      );

  Future<NfsClient> _ensureClient() async {
    final existing = _client;
    if (existing != null) return existing;
    final portmapperTransport =
        await TcpRpcTransport.connect(host, rpcbindPort);
    final int mountPort;
    final int nfsPort;
    try {
      final portmapper = RpcPortMapper(
        client: OncRpcClient(
          transport: portmapperTransport,
          authFlavor: RpcAuthFlavor.none,
          sysAuth: sysAuth,
        ),
      );
      mountPort =
          await portmapper.tcpPort(RpcProgram.mountd, NfsClient.mountVersion);
      nfsPort = await portmapper.tcpPort(RpcProgram.nfs, NfsClient.nfsVersion);
    } finally {
      try {
        await portmapperTransport.close();
      } catch (_) {}
    }
    if (mountPort == 0 || nfsPort == 0) {
      throw NfsException('NFS/mountd 未在 $host 上注册（mount=$mountPort nfs=$nfsPort）');
    }
    final nfsTransport = await TcpRpcTransport.connect(host, nfsPort);
    final TcpRpcTransport mountTransport;
    try {
      mountTransport = await TcpRpcTransport.connect(host, mountPort);
    } catch (_) {
      try {
        await nfsTransport.close();
      } catch (_) {}
      rethrow;
    }
    return _client = NfsClient(
      nfsRpc: OncRpcClient(
        transport: nfsTransport,
        sysAuth: sysAuth,
      ),
      mountRpc: OncRpcClient(
        transport: mountTransport,
        sysAuth: sysAuth,
      ),
    );
  }

  Future<void> _ensureMounted() async {
    if (_mounted) return;
    final client = await _ensureClient();
    _handles[''] = await client.mount(exportPath);
    _mounted = true;
    log?.info(subsystem, 'mount=$exportPath');
  }

  /// 把逻辑路径解析成 NFS 文件句柄（逐段 LOOKUP）。
  Future<NfsFileHandle> handleFor(String path) async {
    await _ensureMounted();
    final normalized = _normalize(path);
    final cached = _handles[normalized];
    if (cached != null) return cached;
    var current = _handles['']!;
    var prefix = '';
    for (final segment in normalized.split('/').where((s) => s.isNotEmpty)) {
      final client = await _ensureClient();
      final result = await client.lookup(current, segment);
      current = result.handle;
      prefix = prefix.isEmpty ? segment : '$prefix/$segment';
      _handles[prefix] = current;
    }
    _handles[normalized] = current;
    return current;
  }

  @override
  Future<List<RemoteEntry>> list(String path) async {
    await _ensureMounted();
    final client = await _ensureClient();
    final dir = await handleFor(path);
    final listing = await client.readdirplus(dir);
    final base = _normalize(path);
    final entries = <RemoteEntry>[];
    for (final entry in listing.entries) {
      if (entry.name == '.' || entry.name == '..') continue;
      final full = base.isEmpty ? entry.name : '$base/${entry.name}';
      if (entry.handle != null) _handles[full] = entry.handle!;
      entries.add(RemoteEntry(
        path: full,
        name: entry.name,
        isDir: entry.isDirectory,
        size: entry.isDirectory ? null : entry.attributes?.size,
      ));
    }
    entries.sort((a, b) {
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return entries;
  }

  @override
  Future<StreamTarget> openEntry(RemoteEntry entry) async {
    final client = await _ensureClient();
    final handle = await handleFor(entry.path);
    if (!_fsinfoTried) {
      _fsinfoTried = true;
      final rootHandle = _handles[''] ?? handle;
      try {
        final info = await client.fsinfo(rootHandle);
        if (info.rtmax > 0) _rtmax = info.rtmax;
      } catch (_) {
        // 服务端不支持或测试 mock 未实现 FSINFO 时退回默认块大小。
      }
    }
    final reader = NfsFileReader(
      client: client,
      handle: handle,
      chunkSize: _effectiveChunkSize(),
    );
    final server = bridge;
    if (server == null) {
      throw const NfsException('NFS 播放需要文件桥（FileBridgeServer）');
    }
    if (!server.running) await server.start();
    final url = server.register(
      reader,
      name: p.basename(entry.path),
      contentType: null,
    );
    log?.info(subsystem, 'bridged ${entry.path}');
    return StreamTarget(url: url);
  }

  /// 关闭到服务端的连接。
  Future<void> close() async {
    final client = _client;
    _client = null;
    _mounted = false;
    _rtmax = null;
    _fsinfoTried = false;
    _handles.clear();
    if (client == null) return;
    try {
      await client.nfsRpc.transport.close();
    } catch (_) {
      log?.warn(subsystem, 'Failed to close the NFS connection');
    }
    try {
      await client.mountRpc?.transport.close();
    } catch (_) {
      log?.warn(subsystem, 'Failed to close the NFS mount connection');
    }
  }

  static String _normalize(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return '';
    return p.posix.normalize(trimmed.replaceAll('\\', '/')).replaceFirst(
          RegExp(r'^/+'),
          '',
        );
  }
}
