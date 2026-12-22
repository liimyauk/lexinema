import 'package:path/path.dart' as p;

import '../../services/logging/app_log.dart';
import '../media_source.dart';
import '../remote_files/bridge/file_bridge_server.dart';
import 'smb_client.dart';
import 'smb_file_reader.dart';

/// SMB 媒体源（纯 Dart SMB2/3）—— 对应原版 `sources/smb/smb_source.dart`。
///
/// **这是 P2 替换掉的 D2 差异**：克隆 P1 用 `mount_smbfs` 挂载桥，本阶段改为
/// 纯 Dart [SmbClient]（NTLMv2 + SMB2/3 报文），不再挂载、不再依赖系统 SMB 栈。
///
/// SMB 不是 mpv 能直连的协议，[openEntry] 经文件桥转成本地 HTTP。
/// 配置约定：
/// - `config.address`：主机；
/// - `extra['share']`：共享名（默认 `share`）；
/// - `extra['domain']`：Windows 域（默认空）；
/// - `extra['port']`：端口（默认 445）。
class SmbSource extends MediaSource {
  SmbSource(
    this.config, {
    SmbClient? client,
    SmbTransport Function()? transportFactory,
    this.bridge,
    this.log,
    this.subsystem = 'lexinema.source.smb',
  })  : _client = client,
        _transportFactory = transportFactory;

  @override
  final SourceConfig config;

  final AppLog? log;
  final String subsystem;
  final FileBridgeServer? bridge;
  final SmbTransport Function()? _transportFactory;

  SmbClient? _client;
  bool _connected = false;

  String get host => config.address.trim();
  String get share => (config.extra['share'] ?? 'share').toString();
  String get domain => (config.extra['domain'] ?? '').toString();
  int get port => int.tryParse('${config.extra['port'] ?? 445}') ?? 445;

  Future<SmbClient> _ensureClient() async {
    final existing = _client;
    if (existing != null) return existing;
    final transport = _transportFactory?.call() ??
        await TcpSmbTransport.connect(host, port: port);
    return _client = SmbClient(
      transport: transport,
      host: host,
      share: share,
      username: config.username.isEmpty ? 'guest' : config.username,
      password: config.password,
      domain: domain,
    );
  }

  /// 已连接的客户端（未连接时为 null）。
  SmbClient? get client => _client;

  Future<void> _ensureConnected() async {
    if (_connected) return;
    await (await _ensureClient()).connect();
    _connected = true;
  }

  @override
  Future<List<RemoteEntry>> list(String path) async {
    final client = await _ensureClient();
    await _ensureConnected();
    final normalized = _normalize(path);
    final created = await client.open(
      normalized.isEmpty ? '' : normalized,
      desiredAccess: Smb2Access.fileListDirectory,
      shareAccess: Smb2Share.read | Smb2Share.write,
      createDisposition: Smb2Disposition.open,
      createOptions: Smb2CreateOptions.directoryFile,
    );
    try {
      final entries = await client.queryDirectory(created.fileId);
      return entries
          .map((e) => RemoteEntry(
                path: normalized.isEmpty ? e.name : '$normalized/${e.name}',
                name: e.name,
                isDir: e.isDirectory,
                size: e.isDirectory ? null : e.size,
              ))
          .toList();
    } finally {
      await client.closeHandle(created.fileId);
    }
  }

  @override
  Future<StreamTarget> openEntry(RemoteEntry entry) async {
    final server = bridge;
    if (server == null) {
      throw const SmbException('SMB 播放需要文件桥（FileBridgeServer）');
    }
    final client = await _ensureClient();
    await _ensureConnected();
    final normalized = _normalize(entry.path);
    final created = await client.open(
      normalized,
      desiredAccess: Smb2Access.genericRead,
      shareAccess: Smb2Share.read,
      createDisposition: Smb2Disposition.open,
      createOptions: Smb2CreateOptions.nonDirectoryFile,
    );
    try {
      if (!server.running) await server.start();
    } catch (_) {
      try {
        await client.closeHandle(created.fileId);
      } catch (_) {}
      rethrow;
    }
    final size = created.endOfFile;
    final negotiatedMax = client.negotiate?.maxReadSize ?? 0;
    const maxChunk = 1 << 20;
    final chunkSize =
        negotiatedMax > 0 && negotiatedMax < maxChunk ? negotiatedMax : maxChunk;
    final reader = SmbFileReader(
      client: client,
      fileId: created.fileId,
      size: size,
      chunkSize: chunkSize,
    );
    final url = server.register(reader, name: p.basename(entry.path));
    log?.info(subsystem, 'bridged ${entry.path}');
    return StreamTarget(url: url);
  }

  /// 关闭到服务端的连接。
  Future<void> close() async {
    final client = _client;
    _client = null;
    _connected = false;
    if (client == null) return;
    try {
      try {
        await client.disconnectTree();
      } catch (_) {
        log?.warn(subsystem, 'Failed to close the SMB connection');
      }
      try {
        await client.logoff();
      } catch (_) {
        log?.warn(subsystem, 'Failed to close the SMB connection');
      }
    } finally {
      try {
        await client.transport.close();
      } catch (_) {
        log?.warn(subsystem, 'Failed to close the SMB connection');
      }
    }
  }

  static String _normalize(String path) =>
      path.replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');
}
