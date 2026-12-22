import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:webdav_client/webdav_client.dart' as webdav;

import 'media_source.dart';

/// WebDAV 源。对应 sources/webdav/webdav_client.dart。
/// WebDAV 是 HTTP 系协议,上游 URL 可直接交给缓存代理服务器。
class WebDavSource extends MediaSource {
  WebDavSource(this.config) {
    _client = webdav.newClient(
      _normalizeBase(config.address),
      user: config.username,
      password: config.password,
    );
  }

  @override
  final SourceConfig config;
  late final webdav.Client _client;

  String _normalizeBase(String raw) {
    var base = raw.trim();
    if (!base.startsWith('http://') && !base.startsWith('https://')) {
      base = 'http://$base';
    }
    return base.endsWith('/') ? base.substring(0, base.length - 1) : base;
  }

  @override
  Future<List<RemoteEntry>> list(String path) async {
    final remote = path.isEmpty ? '/' : path;
    final files = await _client.readDir(remote);
    final entries = <RemoteEntry>[];
    for (final f in files) {
      final fp = f.path ?? '';
      final name = f.name ?? p.basename(fp);
      if (name == '.' || name == '..' || name.isEmpty) continue;
      entries.add(RemoteEntry(
        path: fp,
        name: name,
        isDir: f.isDir ?? false,
        size: f.size,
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
    final baseUri = Uri.parse(_normalizeBase(config.address));
    final baseSegs = baseUri.pathSegments.where((s) => s.isNotEmpty).toList();
    final entrySegs = entry.path.split('/').where((s) => s.isNotEmpty).toList();
    final startsWithBase = baseSegs.isNotEmpty &&
        entrySegs.length >= baseSegs.length &&
        List<bool>.generate(
          baseSegs.length,
          (i) => entrySegs[i] == baseSegs[i],
        ).every((m) => m);
    final mergedSegs = startsWithBase ? entrySegs : [...baseSegs, ...entrySegs];
    final hasAuth = config.username.isNotEmpty || config.password.isNotEmpty;
    return StreamTarget(
      url: baseUri.replace(pathSegments: mergedSegs).toString(),
      headers: hasAuth
          ? {
              'Authorization':
                  'Basic ${base64Encode(utf8.encode('${config.username}:${config.password}'))}',
            }
          : const {},
    );
  }
}
