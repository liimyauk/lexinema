import 'dart:io';

import 'package:path/path.dart' as p;

import 'media_source.dart';

class LocalSource extends MediaSource {
  LocalSource(this.config);

  @override
  final SourceConfig config;

  String get root => config.address;

  /// 同步列举：本地文件系统不需要流式；也保证在测试的 fake-async 环境
  /// （`testWidgets` 里真实 IO 的完成回调不会被派发）可用。
  @override
  Future<List<RemoteEntry>> list(String path) async {
    final dir = Directory(path.isEmpty ? root : path);
    final entries = <RemoteEntry>[];
    for (final e in dir.listSync(followLinks: false)) {
      final isDir = e is Directory;
      final stat = e.statSync();
      entries.add(RemoteEntry(
        path: e.path,
        name: p.basename(e.path),
        isDir: isDir,
        size: isDir ? null : stat.size,
      ));
    }
    entries.sort((a, b) {
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return entries;
  }

  @override
  Future<StreamTarget> openEntry(RemoteEntry entry) async =>
      StreamTarget(localPath: entry.path);
}
