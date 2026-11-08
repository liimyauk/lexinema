import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'database.dart';
import 'tables.dart';

/// 图片缓存库 `lexinemaImageCache.db` —— 对应原版 `services/image_cache_service.dart`
/// 背后的 sqflite 库（`flutter_cache_manager` 的 `cacheObject` 表）。
///
/// 与原版的一致性口径：
/// * 文件名 `lexinemaImageCache.db`，`user_version = 3`（实测）。
/// * 表 DDL 逐字复刻（见 [imageCacheObjectTable]）。
/// * 实体文件落在同目录的 `lexinemaImageCache/<uuid>.<ext>`，行里存 `relativePath`。
class ImageCacheDatabase {
  ImageCacheDatabase._(this.raw, this.path);

  final Database raw;
  final String path;

  static const String dbFileName = 'lexinemaImageCache.db';

  static ImageCacheDatabase open(String path, {DbLog? log}) {
    final file = File(path);
    final fresh = !file.existsSync() || file.lengthSync() == 0;
    final parent = file.parent;
    if (!parent.existsSync()) parent.createSync(recursive: true);

    final db = sqlite3.open(path);
    try {
      db.execute('PRAGMA journal_mode = delete');
      final version =
          (db.select('PRAGMA user_version').first.values.first as int?) ?? 0;
      if (fresh) {
        db.execute(imageCacheObjectTable);
        db.execute('PRAGMA user_version = $lexinemaImageCacheSchemaVersion');
      } else if (version != lexinemaImageCacheSchemaVersion) {
        // 缓存库可丢弃：与原版一致，版本不符即重建空库。
        db.execute('DROP TABLE IF EXISTS cacheObject');
        db.execute(imageCacheObjectTable);
        db.execute('PRAGMA user_version = $lexinemaImageCacheSchemaVersion');
      }
      log?.call(
          'lexinema.media',
          'Opened image cache at v$lexinemaImageCacheSchemaVersion objects='
              '${db.select('SELECT count(*) AS c FROM cacheObject').first['c']}',
          DbEvent.opened);
      return ImageCacheDatabase._(db, path);
    } catch (_) {
      db.dispose();
      rethrow;
    }
  }

  int get userVersion =>
      (raw.select('PRAGMA user_version').first.values.first as int?) ?? 0;

  int count() =>
      raw.select('SELECT count(*) AS c FROM cacheObject').first['c'] as int;

  int totalBytes() =>
      (raw.select('SELECT sum(length) AS s FROM cacheObject').first['s']
          as int?) ??
      0;

  /// 全部对象，按最近访问降序。
  List<ImageCacheObject> objects() => raw
      .select(
          'SELECT _id, url, key, relativePath, eTag, validTill, touched, length '
          'FROM cacheObject ORDER BY touched DESC')
      .map(ImageCacheObject.fromRow)
      .toList();

  ImageCacheObject? find(String key) {
    final rows = raw.select(
        'SELECT _id, url, key, relativePath, eTag, validTill, touched, length '
        'FROM cacheObject WHERE key = ? LIMIT 1',
        [key]);
    return rows.isEmpty ? null : ImageCacheObject.fromRow(rows.first);
  }

  /// 写入/更新一行（对应 flutter_cache_manager 的 `updateOrInsert`）。
  ///
  /// 原版 schema 里 `key` 上没有唯一索引（只有 `_id` 主键），因此这里先查后写。
  void upsert(ImageCacheObject object) {
    final existing = raw
        .select('SELECT _id FROM cacheObject WHERE key = ? LIMIT 1',
            [object.key])
        .toList();
    if (existing.isEmpty) {
      raw.execute(
        'INSERT INTO cacheObject (url, key, relativePath, eTag, validTill, touched, length) '
        'VALUES (?, ?, ?, ?, ?, ?, ?)',
        [
          object.url,
          object.key,
          object.relativePath,
          object.eTag,
          object.validTill,
          object.touched,
          object.length,
        ],
      );
    } else {
      raw.execute(
        'UPDATE cacheObject SET url = ?, relativePath = ?, eTag = ?, validTill = ?, '
        'touched = ?, length = ? WHERE _id = ?',
        [
          object.url,
          object.relativePath,
          object.eTag,
          object.validTill,
          object.touched,
          object.length,
          existing.first['_id'],
        ],
      );
    }
  }

  /// 触碰（更新 touched，相当于原版的 lastAccess）。
  void touch(String key, int touchedMs) {
    raw.execute('UPDATE cacheObject SET touched = ? WHERE key = ?',
        [touchedMs, key]);
  }

  void remove(String key) {
    raw.execute('DELETE FROM cacheObject WHERE key = ?', [key]);
  }

  /// 按「最久未访问」挑出可淘汰的行（LRU，原版按 touched 排序清理）。
  List<ImageCacheObject> oldestFirst() => raw
      .select(
          'SELECT _id, url, key, relativePath, eTag, validTill, touched, length '
          'FROM cacheObject ORDER BY touched ASC')
      .map(ImageCacheObject.fromRow)
      .toList();

  void close() => raw.dispose();
}

/// `cacheObject` 一行。
class ImageCacheObject {
  ImageCacheObject({
    this.id,
    this.url,
    this.key,
    required this.relativePath,
    this.eTag,
    this.validTill,
    required this.touched,
    this.length,
  });

  final int? id;
  final String? url;
  final String? key;
  final String relativePath;
  final String? eTag;
  final int? validTill;
  final int touched;
  final int? length;

  factory ImageCacheObject.fromRow(Row row) => ImageCacheObject(
        id: row['_id'] as int?,
        url: row['url'] as String?,
        key: row['key'] as String?,
        relativePath: (row['relativePath'] as String?) ?? '',
        eTag: row['eTag'] as String?,
        validTill: row['validTill'] as int?,
        touched: (row['touched'] as int?) ?? 0,
        length: row['length'] as int?,
      );
}
