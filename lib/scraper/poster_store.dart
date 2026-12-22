/// 海报落盘 —— 对应原版 `scraper/poster_store.dart`。
///
/// 证据：AOT 串池 `metadata/posters`（目录名，尾随 `r` 为提取噪声）与
/// `poster_ref`（`media_entries` 列）。`poster_ref` 存**相对路径**
/// （`metadata/posters/<名>`），文件名按来源 URL 的稳定散列命名——重刮同一部
/// 剧不重复落盘（精确命名法原版不可见，D5）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

class PosterStore {
  PosterStore(this.supportDir, {http.Client? client})
      : _ownsClient = client == null,
        _client = client ?? http.Client();

  final Directory supportDir;
  final http.Client _client;
  final bool _ownsClient;
  int _tmpSeq = 0;
  final Set<String> _knownExisting = {};
  static const int _maxKnownExisting = 2048;

  static const String dirName = 'metadata/posters';

  void clearResolveCache() => _knownExisting.clear();

  void _rememberExisting(String path) {
    if (_knownExisting.length >= _maxKnownExisting) _knownExisting.clear();
    _knownExisting.add(path);
  }

  Directory get directory => Directory(p.join(supportDir.path, dirName));

  /// 关闭自建的 HTTP 客户端（注入外部 client 时不关闭）。
  void close() {
    if (_ownsClient) _client.close();
  }

  /// 下载 `url` 并落盘；返回 `poster_ref`（相对 supportDir 的路径）。
  /// 已有同名文件时直接复用（不重复下载）。
  Future<String?> save(String url) async {
    if (url.isEmpty) return null;
    final name = _fileNameFor(url);
    final file = File(p.join(directory.path, name));
    if (await file.exists()) {
      _rememberExisting(file.path);
      return p.join(dirName, name);
    }
    File? tmp;
    try {
      final response = await _client
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) return null;
      await directory.create(recursive: true);
      tmp = File(
        '${file.path}.${DateTime.now().microsecondsSinceEpoch}.${_tmpSeq++}.tmp',
      );
      await tmp.writeAsBytes(response.bodyBytes, flush: false);
      await tmp.rename(file.path);
      tmp = null;
      _rememberExisting(file.path);
      return p.join(dirName, name);
    } catch (_) {
      if (tmp != null) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
      }
      return null;
    }
  }

  /// `poster_ref` → 本地绝对路径（不存在返回 null）。
  File? resolve(String? posterRef) {
    if (posterRef == null || posterRef.isEmpty) return null;
    final file = File(
        p.isAbsolute(posterRef) ? posterRef : p.join(supportDir.path, posterRef));
    if (_knownExisting.contains(file.path)) return file;
    if (file.existsSync()) {
      _rememberExisting(file.path);
      return file;
    }
    return null;
  }

  /// 文件名：URL 散列 + 按内容嗅探的扩展名（默认 .jpg）。
  static String _fileNameFor(String url) {
    final hash = md5.convert(utf8.encode(url)).toString();
    return '$hash${_extensionOf(url)}';
  }

  static String _extensionOf(String url) {
    final path = Uri.parse(url).path.toLowerCase();
    for (final ext in const ['.jpg', '.jpeg', '.png', '.webp']) {
      if (path.endsWith(ext)) return ext;
    }
    return '.jpg';
  }
}
