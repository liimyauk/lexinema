import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../db/database.dart';
import '../db/image_cache_database.dart';
import 'settings_store.dart';

/// 图片缓存 —— 对应原版 `services/image_cache_service.dart`。
///
/// 落盘契约（原版支持目录实测）：
/// * 目录 `lexinemaImageCache/`，实体文件名是 **UUID v1** + 扩展名
///   （实测 `1bb6ee90-c848-11f1-abea-77f53e5ccf78.png`：`11f1` 段说明是 v1）。
/// * 索引库 `lexinemaImageCache.db`（`user_version=3`，表 `cacheObject`）。
/// * 上限由 `settings.imageCache.maxBytes` 控制，超出后按 `touched` 最旧淘汰。
class ImageCacheService {
  ImageCacheService({
    required this.supportDir,
    this.settings,
    this.maxBytes = defaultMaxBytes,
    DateTime Function()? clock,
    Random? random,
    DbLog? log,
  })  : _clock = clock ?? DateTime.now,
        _random = random ?? Random.secure(),
        _log = log;

  static const String dirName = 'lexinemaImageCache';
  static const int defaultMaxBytes = SettingsStore.defaultImageCacheMaxBytes;

  final Directory supportDir;
  final SettingsStore? settings;
  final int maxBytes;
  final DateTime Function() _clock;
  final Random _random;
  final DbLog? _log;

  ImageCacheDatabase? _db;

  Directory get directory => Directory(p.join(supportDir.path, dirName));

  /// 生效上限：优先 `settings.imageCache.maxBytes`。
  int get effectiveMaxBytes => settings?.imageCacheMaxBytes ?? maxBytes;

  ImageCacheDatabase get database {
    final db = _db;
    if (db == null) {
      throw StateError('ImageCacheService.open() 尚未调用');
    }
    return db;
  }

  Future<void> open() async {
    final dir = directory;
    if (!await dir.exists()) await dir.create(recursive: true);
    _db = ImageCacheDatabase.open(
        p.join(supportDir.path, ImageCacheDatabase.dbFileName), log: _log);
  }

  int get count => database.count();

  int get totalBytes => database.totalBytes();

  /// 读取并触碰（`touched` = 原版的最后访问时间）。
  Future<File?> get(String key, {bool touch = true}) async {
    final object = database.find(key);
    if (object == null) return null;
    final file = File(p.join(supportDir.path, object.relativePath));
    if (!await file.exists()) {
      // 行还在、文件没了：按原版做法清掉该行。
      database.remove(key);
      return null;
    }
    if (touch) database.touch(key, _clock().millisecondsSinceEpoch);
    return file;
  }

  /// 写入一份图片，返回落盘文件。
  Future<File> put(
    Uint8List bytes, {
    required String key,
    String url = '',
    String? eTag,
    String? extension,
    int? validTillMs,
  }) async {
    final dir = directory;
    if (!await dir.exists()) await dir.create(recursive: true);
    final ext = extension ?? _detectExtension(bytes);
    final name = '${uuidV1(_clock(), _random)}$ext';
    final file = File(p.join(dir.path, name));
    await file.writeAsBytes(bytes, flush: false);

    final relativePath = p.join(dirName, name);
    final existing = database.find(key);
    if (existing != null) {
      // 键复用时删掉旧文件，避免残留孤儿。
      final previous = File(p.join(supportDir.path, existing.relativePath));
      if (previous.path != file.path && await previous.exists()) {
        try {
          await previous.delete();
        } on FileSystemException {
          // 忽略
        }
      }
    }
    database.upsert(ImageCacheObject(
      url: url,
      key: key,
      relativePath: relativePath,
      eTag: eTag,
      validTill: validTillMs,
      touched: _clock().millisecondsSinceEpoch,
      length: bytes.length,
    ));
    await prune();
    return file;
  }

  Future<void> remove(String key) async {
    final object = database.find(key);
    if (object == null) return;
    final file = File(p.join(supportDir.path, object.relativePath));
    if (await file.exists()) {
      try {
        await file.delete();
      } on FileSystemException {
        // 忽略
      }
    }
    database.remove(key);
  }

  /// 按上限淘汰最久未访问的对象。返回删除条数。
  Future<int> prune({int? maxBytes}) async {
    final limit = maxBytes ?? effectiveMaxBytes;
    var total = database.totalBytes();
    // 未超上限时直接短路，避免全表扫描 + 排序 cacheObject。
    if (total <= limit) return 0;
    var removed = 0;
    for (final object in database.oldestFirst()) {
      if (total <= limit) break;
      final file = File(p.join(supportDir.path, object.relativePath));
      if (await file.exists()) {
        try {
          await file.delete();
        } on FileSystemException {
          continue;
        }
      }
      database.remove(object.key ?? '');
      total -= object.length ?? 0;
      removed++;
    }
    return removed;
  }

  /// 清空整个缓存（设置页「清除图片缓存」）。
  Future<void> clear() async {
    for (final object in database.objects()) {
      final file = File(p.join(supportDir.path, object.relativePath));
      if (await file.exists()) {
        try {
          await file.delete();
        } on FileSystemException {
          // 忽略
        }
      }
      database.remove(object.key ?? '');
    }
  }

  void close() {
    _db?.close();
    _db = null;
  }

  // ---------- UUID v1 ----------

  /// 生成 UUID v1（时间戳 + 随机 node），与原版文件名同形态。
  static String uuidV1(DateTime time, Random random) {
    final utc = time.toUtc();
    // 1582-10-15 00:00:00 UTC 到 1970-01-01 的 100ns 计数。
    const gregorianOffsetUs = 12219292800000000;
    final timestamp = (utc.microsecondsSinceEpoch + gregorianOffsetUs) * 10;
    final timeLow = (timestamp & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
    final timeMid =
        ((timestamp >> 32) & 0xFFFF).toRadixString(16).padLeft(4, '0');
    final timeHigh =
        (((timestamp >> 48) & 0x0FFF) | 0x1000).toRadixString(16).padLeft(4, '0');
    final clockSeq =
        ((random.nextInt(1 << 14)) | 0x8000).toRadixString(16).padLeft(4, '0');
    final nodeBytes = List<int>.generate(6, (_) => random.nextInt(256));
    nodeBytes[0] |= 0x01; // 多播位：随机 node，RFC 4122 §4.1.6
    final node =
        nodeBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '$timeLow-$timeMid-$timeHigh-$clockSeq-$node';
  }

  /// 依文件头判扩展名（原版缓存里实测出现 `.png` 与 `.jpg`）。
  static String _detectExtension(Uint8List bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return '.jpg';
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return '.png';
    }
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46) {
      return '.gif';
    }
    if (bytes.length >= 12 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return '.webp';
    }
    return '.jpg';
  }
}
