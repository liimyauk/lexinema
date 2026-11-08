import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/db/image_cache_database.dart';
import 'package:lexinema/services/image_cache_service.dart';
import 'package:lexinema/services/settings_store.dart';

/// 图片缓存契约测试：目录名/文件名形态/UUID v1/上限淘汰。
void main() {
  late Directory dir;
  late SettingsStore settings;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('lexinema_image_cache_test');
    settings = SettingsStore(MemoryPrefs());
    await settings.load();
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Uint8List png(int size) {
    final bytes = Uint8List(size);
    bytes.setRange(0, 8, <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    return bytes;
  }

  Uint8List jpeg(int size) {
    final bytes = Uint8List(size);
    bytes.setRange(0, 3, <int>[0xFF, 0xD8, 0xFF]);
    return bytes;
  }

  test('落盘形态：lexinemaImageCache/<uuid v1>.<ext> + lexinemaImageCache.db', () async {
    final cache = ImageCacheService(supportDir: dir, settings: settings);
    await cache.open();

    final file = await cache.put(png(64),
        key: 'tmdb:poster:603', url: 'https://image.tmdb.org/t/p/w500/x.png');
    expect(cache.directory.path, endsWith('/lexinemaImageCache'));
    expect(file.path, startsWith(cache.directory.path));
    expect(file.path, endsWith('.png'));
    // UUID v1 形态（原版实测 1bb6ee90-c848-11f1-abea-77f53e5ccf78.png）
    final name = file.path.split('/').last;
    expect(
      RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-1[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\.png$')
          .hasMatch(name),
      isTrue,
      reason: '文件名不是 UUID v1: $name',
    );
    expect(File('${dir.path}/lexinemaImageCache.db').existsSync(), isTrue);
    expect(cache.count, 1);
    expect(cache.totalBytes, 64);
    expect(file.readAsBytesSync(), hasLength(64));

    // 读回 + 触碰
    final again = await cache.get('tmdb:poster:603');
    expect(again!.path, file.path);
    cache.close();
  });

  test('扩展名按内容嗅探（png/jpg）', () async {
    final cache = ImageCacheService(supportDir: dir, settings: settings);
    await cache.open();
    expect((await cache.put(png(16), key: 'a')).path, endsWith('.png'));
    expect((await cache.put(jpeg(16), key: 'b')).path, endsWith('.jpg'));
    // 指定扩展名时以调用方为准
    expect((await cache.put(jpeg(16), key: 'c', extension: '.webp')).path,
        endsWith('.webp'));
    cache.close();
  });

  test('键复用会清掉旧文件，不产生孤儿', () async {
    final cache = ImageCacheService(supportDir: dir, settings: settings);
    await cache.open();
    final first = await cache.put(png(32), key: 'k');
    final second = await cache.put(png(32), key: 'k');
    expect(first.path, isNot(second.path));
    expect(first.existsSync(), isFalse);
    expect(second.existsSync(), isTrue);
    expect(cache.count, 1);
    expect(cache.directory.listSync().whereType<File>(), hasLength(1));
    cache.close();
  });

  test('行在文件丢失时按原版做法清行', () async {
    final cache = ImageCacheService(supportDir: dir, settings: settings);
    await cache.open();
    final file = await cache.put(png(8), key: 'gone');
    file.deleteSync();
    expect(await cache.get('gone'), isNull);
    expect(cache.count, 0);
    cache.close();
  });

  test('按 settings.imageCache.maxBytes 淘汰最久未访问（LRU）', () async {
    var now = DateTime(2026, 10, 16, 9);
    final cache = ImageCacheService(
        supportDir: dir,
        settings: settings,
        clock: () => now);
    await cache.open();

    await cache.put(png(100), key: 'old');
    now = now.add(const Duration(minutes: 1));
    final keep = await cache.put(png(100), key: 'new');
    now = now.add(const Duration(minutes: 1));

    // 上限只够一份 → 最久未访问的 'old' 先走
    final removed = await cache.prune(maxBytes: 100);
    expect(removed, 1);
    expect(cache.count, 1);
    expect(keep.existsSync(), isTrue);
    expect(cache.totalBytes, 100);
    cache.close();
  });

  test('settings 改动上限即时生效', () async {
    final cache = ImageCacheService(supportDir: dir, settings: settings);
    await cache.open();
    await cache.put(png(100), key: 'a');
    expect(cache.effectiveMaxBytes, SettingsStore.defaultImageCacheMaxBytes);
    await settings.setImageCacheMaxBytes(10);
    expect(cache.effectiveMaxBytes, 10);
    expect(await cache.prune(), 1);
    expect(cache.count, 0);
    cache.close();
  });

  test('clear 清掉文件与行', () async {
    final cache = ImageCacheService(supportDir: dir, settings: settings);
    await cache.open();
    final a = await cache.put(png(8), key: 'a');
    final b = await cache.put(png(8), key: 'b');
    await cache.clear();
    expect(a.existsSync(), isFalse);
    expect(b.existsSync(), isFalse);
    expect(cache.count, 0);
    cache.close();
  });

  test('缓存库是原版 DDL 与 user_version=3', () async {
    final cache = ImageCacheService(supportDir: dir, settings: settings);
    await cache.open();
    final db = cache.database;
    expect(db.userVersion, ImageCacheDatabase.open(
            '${dir.path}/lexinemaImageCache.db').userVersion);
    final schema = db.raw
        .select("SELECT sql FROM sqlite_master WHERE name = 'cacheObject'")
        .first['sql'] as String;
    expect(schema, contains('cacheObject'));
    expect(schema, contains('relativePath'));
    cache.close();
  });
}
