import 'package:ftpconnect/ftpconnect.dart' as ftp;

import 'media_source.dart';

/// FTP 源。对应 sources/ftp/ftp_client.dart。
/// 注意:FTP 不是 HTTP 系协议,不走缓存代理;mpv(ffmpeg)原生支持 ftp://,
/// 直接把 ftp URL 交给播放器(与原版 mpv 行为一致)。
class FtpSource extends MediaSource {
  FtpSource(this.config);

  @override
  final SourceConfig config;

  String _ftpUrl(String path) {
    final rawHost = config.address.trim();
    final port = int.tryParse(config.extra['port']?.toString() ?? '') ?? 21;
    final auth = config.username.isEmpty
        ? ''
        : '${Uri.encodeComponent(config.username)}:'
            '${Uri.encodeComponent(config.password)}@';
    final hostPart = rawHost.contains(':') && !rawHost.startsWith('[')
        ? '[$rawHost]'
        : rawHost;
    final portPart = (port == 21 || port <= 0) ? '' : ':$port';
    final encodedPath = path
        .split('/')
        .where((s) => s.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    return 'ftp://$auth$hostPart$portPart/$encodedPath';
  }

  @override
  Future<List<RemoteEntry>> list(String path) async {
    final client = ftp.FTPConnect(
      config.address.trim(),
      port: int.tryParse(config.extra['port']?.toString() ?? '') ?? 21,
      user: config.username.isEmpty ? 'anonymous' : config.username,
      pass: config.password,
    );
    await client.connect();
    try {
      if (path.isNotEmpty) {
        await client.changeDirectory(path);
      }
      final entries = await client.listDirectoryContent();
      final out = entries.map<RemoteEntry>((e) {
        final name = e.name;
        return RemoteEntry(
          path: path.isEmpty ? '/$name' : '$path/$name',
          name: name,
          isDir: e.type == ftp.FTPEntryType.dir,
          size: e.size,
        );
      }).toList()
        ..sort((a, b) {
          if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
      return out;
    } finally {
      await client.disconnect();
    }
  }

  @override
  Future<StreamTarget> openEntry(RemoteEntry entry) async =>
      StreamTarget(url: _ftpUrl(entry.path));
}
