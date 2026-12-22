import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// 分块磁盘存储 —— 对应原版 `playback/cache/block_store.dart`。
///
/// 落盘形态（原版目录 `playbackCache/`，每个媒体条目一个子目录）：
///
/// ```
/// <cacheDir>/<token>/000000.blk
/// <cacheDir>/<token>/000001.blk
/// ```
///
/// 块大小固定（[defaultBlockSize]，4 MiB），尾块可以短于整块；
/// 写盘先落 `.tmp` 再 rename，避免 mpv 读到半块。
class BlockStore {
  BlockStore({required this.directory, this.blockSize = defaultBlockSize});

  static const int defaultBlockSize = 4 * 1024 * 1024;

  /// 缓存根目录（`<support>/playbackCache`）。
  final Directory directory;

  /// 块大小（字节）。
  final int blockSize;

  final Map<String, Future<void>> _inflight = {};
  final Set<String> _indexedTokens = {};
  final Map<String, Set<int>> _knownBlocks = {};

  Directory entryDir(String token) => Directory(p.join(directory.path, token));

  File blockFile(String token, int index) =>
      File(p.join(entryDir(token).path, '${index.toString().padLeft(6, '0')}.blk'));

  /// 异步扫描一次目录构建内存块索引，避免热路径反复调用同步 `existsSync()`。
  Future<void> ensureIndex(String token) async {
    if (_indexedTokens.contains(token)) return;
    _indexedTokens.add(token);
    final dir = entryDir(token);
    final set = _knownBlocks.putIfAbsent(token, () => <int>{});
    if (!await dir.exists()) return;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (!name.endsWith('.blk')) continue;
        final index = int.tryParse(name.substring(0, name.length - 4));
        if (index != null) set.add(index);
      }
    } on FileSystemException {
      // 目录并发删除等异常忽略，不影响按需读盘回源。
    }
  }

  /// 内存查询某块是否已落盘（先调用 [ensureIndex]）。
  bool hasBlock(String token, int index) =>
      _knownBlocks[token]?.contains(index) ?? false;

  /// 读整块；不存在返回 null。
  Future<Uint8List?> read(String token, int index) async {
    final file = blockFile(token, index);
    if (!await file.exists()) return null;
    try {
      final data = await file.readAsBytes();
      _knownBlocks.putIfAbsent(token, () => <int>{}).add(index);
      return data;
    } on FileSystemException {
      return null;
    }
  }

  /// 写整块（原子替换）。同一块的并发写只有一次生效。
  Future<void> write(String token, int index, List<int> bytes) {
    final key = '$token#$index';
    final existing = _inflight[key];
    if (existing != null) return existing;
    final future = _write(key, token, index, bytes);
    _inflight[key] = future;
    return future;
  }

  Future<void> _write(
      String key, String token, int index, List<int> bytes) async {
    try {
      final dir = entryDir(token);
      if (!await dir.exists()) await dir.create(recursive: true);
      final target = blockFile(token, index);
      final tmp = File('${target.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: false);
      await tmp.rename(target.path);
      _knownBlocks.putIfAbsent(token, () => <int>{}).add(index);
    } finally {
      _inflight.remove(key);
    }
  }

  /// 已落盘块数（供测试与占用统计）。
  Future<int> blockCount() async {
    if (!await directory.exists()) return 0;
    var n = 0;
    await for (final e in directory.list(recursive: true, followLinks: false)) {
      if (e is File && e.path.endsWith('.blk')) n++;
    }
    return n;
  }

  /// 目录占用字节数。
  Future<int> totalBytes() async {
    if (!await directory.exists()) return 0;
    var total = 0;
    await for (final e in directory.list(recursive: true, followLinks: false)) {
      if (e is File) total += await e.length();
    }
    return total;
  }

  /// 清空缓存（保留根目录）。
  Future<void> clear() async {
    _indexedTokens.clear();
    _knownBlocks.clear();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
    await directory.create(recursive: true);
  }

  /// 删除单个条目的块（播放结束/切源时用）。
  Future<void> remove(String token) async {
    _indexedTokens.remove(token);
    _knownBlocks.remove(token);
    final dir = entryDir(token);
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  /// 各条目占用（token → 字节数 + 最近访问时刻）。
  Future<List<({String token, int bytes, DateTime accessed})>>
      entriesByAge() async {
    if (!await directory.exists()) return const [];
    final out = <({String token, int bytes, DateTime accessed})>[];
    await for (final e in directory.list(followLinks: false)) {
      if (e is! Directory) continue;
      var bytes = 0;
      DateTime? latest;
      await for (final f in e.list(recursive: true, followLinks: false)) {
        if (f is! File) continue;
        final stat = await f.stat();
        bytes += stat.size;
        if (latest == null || stat.modified.isAfter(latest)) {
          latest = stat.modified;
        }
      }
      if (bytes == 0) continue;
      out.add((
        token: p.basename(e.path),
        bytes: bytes,
        accessed: latest ?? DateTime.fromMillisecondsSinceEpoch(0),
      ));
    }
    out.sort((a, b) => a.accessed.compareTo(b.accessed));
    return out;
  }

  /// LRU 淘汰到 [maxBytes] 以下（最久未访问的先删）。
  ///
  /// 原版有这条路径（契约串 `Failed to delete a playback cache session,
  /// retrying later: OS error` 就是删除失败时落的）。删不掉的条目跳过并留日志，
  /// 下次启动再试，不阻塞播放。
  Future<int> trimTo(int maxBytes,
      {void Function(String token, Object error)? onDeleteFailed}) async {
    final entries = await entriesByAge();
    var total = entries.fold<int>(0, (sum, e) => sum + e.bytes);
    var removed = 0;
    for (final entry in entries) {
      if (total <= maxBytes) break;
      try {
        await remove(entry.token);
        total -= entry.bytes;
        removed++;
      } on Object catch (error) {
        onDeleteFailed?.call(entry.token, error);
      }
    }
    return removed;
  }
}
