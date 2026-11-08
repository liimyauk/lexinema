import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/image_cache_database.dart';
import 'package:lexinema/db/tables.dart';

/// 数据模型契约测试。
///
/// 断言的是原版 `lexinema.sqlite` 的**结构与顺序**（`.schema` 逐字节一致的前提）；
/// 逐字节比对由 `tools/vzcontract/verify_db_schema.sh` 用真实代码建库后完成。
void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_db_test');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  String path([String name = 'lexinema.sqlite']) => '${dir.path}/$name';

  /// 原版 `sqlite_master` 的创建顺序（= `sqlite3 .schema` 的输出顺序）。
  const expectedTables = <String>[
    'sources',
    'media_entries',
    'media_versions',
    'user_data',
    'scrape_queue',
    'remote_favorites',
    'translation_cache',
    'dictionary_cache',
    'external_subtitle_files',
    'file_browser_preferences',
    'track_selections',
    'subtitle_track_languages',
  ];
  const expectedIndexes = <String>[
    'media_entries_tmdb',
    'media_entries_imdb',
    'media_entries_parent',
    'media_versions_entry',
    'media_versions_lookup',
    'scrape_queue_status',
    'translation_cache_last_access',
    'external_subtitle_files_item',
  ];

  test('新建库：user_version=8、journal_mode=delete、12 表 8 索引、顺序与原版一致', () {
    final logs = <String>[];
    final db = LexinemaDatabase.open(path(),
        log: (subsystem, message, event) =>
            logs.add('${event.name}|$subsystem|$message'));

    expect(db.userVersion, lexinemaSchemaVersion);
    expect(db.userVersion, 8);
    expect(db.journalMode, 'delete');
    expect(db.foreignKeysEnabled, isTrue);
    expect(db.tableNames, hasLength(12));
    expect(db.tableNames, containsAll(expectedTables));
    expect(
      logs.join('\n'),
      contains('Created library at v8 tables=12'),
    );

    final objects = db
        .select(
            "SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'")
        .toList();
    expect(
      objects.map((row) => '${row['type']}:${row['name']}').toList(),
      <String>[
        ...expectedTables.map((name) => 'table:$name'),
        ...expectedIndexes.map((name) => 'index:$name'),
      ],
    );
    // AUTOINCREMENT 会建出 sqlite_sequence（原版 .schema 里也有这一行）。
    expect(
      db.select("SELECT 1 FROM sqlite_master WHERE name = 'sqlite_sequence'"),
      isNotEmpty,
    );
    // v8：sources 多一列 connections_json（原版 1.1.1，14 列）。
    expect(db.select('PRAGMA table_info(sources)'), hasLength(14));
    db.close();
  });

  test('重复打开：不重建、不迁移，保持 8 与既有数据', () {
    final first = LexinemaDatabase.open(path());
    first.execute(
        "INSERT INTO sources (type, name, base_url) VALUES ('emby', '客厅', 'http://srv:8096')");
    first.close();

    final logs = <String>[];
    final second = LexinemaDatabase.open(path(),
        log: (subsystem, message, event) => logs.add(message));
    expect(second.userVersion, 8);
    expect(second.recreated, isFalse);
    expect(second.select('SELECT * FROM sources'), hasLength(1));
    expect(logs.join('\n'), contains('Opened library at v8'));
    second.close();
  });

  test('旧版本库按迁移链补齐到 8，且已有数据保留', () {
    final legacyPath = path();
    final raw = sqlite3.open(legacyPath);
    for (final statement in lexinemaMigrations[0]) {
      raw.execute(statement);
    }
    for (final statement in lexinemaMigrations[1]) {
      raw.execute(statement);
    }
    raw.execute('PRAGMA user_version = 2');
    raw.execute(
        "INSERT INTO sources (type, name) VALUES ('local', '电影')");
    raw.dispose();

    final logs = <String>[];
    final db = LexinemaDatabase.open(legacyPath,
        log: (subsystem, message, event) => logs.add(message));
    expect(db.userVersion, 8);
    expect(db.recreated, isFalse);
    expect(logs.join('\n'), contains('Migrated library v2 -> v8'));
    // v3..v8 的表/索引/列都补齐了
    expect(db.tableNames, containsAll(expectedTables));
    expect(db.select('SELECT name FROM sources').first['name'], '电影');
    expect(db.select('PRAGMA table_info(sources)'), hasLength(14));
    db.close();
  });

  test('v7 → v8 升级：ALTER 后 sources 的 CREATE 文本与真机 1.1.1 升级库逐字一致', () {
    // 复刻原版 1.0.0 库（v7）→ 走 v8 迁移 → 对拍真机升级库的 sqlite_master.sql。
    final legacyPath = path();
    final raw = sqlite3.open(legacyPath);
    for (var v = 0; v < 7; v++) {
      for (final statement in lexinemaMigrations[v]) {
        raw.execute(statement);
      }
    }
    raw.execute('PRAGMA user_version = 7');
    raw.execute(
        "INSERT INTO sources (type, name) VALUES ('plex', 'Plex')");
    raw.dispose();

    final db = LexinemaDatabase.open(legacyPath);
    expect(db.userVersion, 8);
    // SQLite 的 ALTER 会重写 CREATE 文本：剥 IF NOT EXISTS、列追加在 created_at 后。
    // 证据：analysis/evidence/original_db_111_sources_altered.sql（1.1.1 热更新后真机库）。
    final altered = db
        .select("SELECT sql FROM sqlite_master WHERE name = 'sources'")
        .first['sql'] as String;
    final evidence = File(
            '../analysis/evidence/original_db_111_sources_altered.sql')
        .readAsStringSync()
        .trim();
    expect(altered, evidence);
    // 旧数据未被迁移破坏。
    expect(
        db.select('SELECT name FROM sources').first['name'], 'Plex');
    db.close();
  });

  test('legacy 库（有表但 user_version=0）走原版兜底：清空重建', () {
    final legacyPath = path();
    final raw = sqlite3.open(legacyPath);
    raw.execute('CREATE TABLE legacy_stuff (id INTEGER PRIMARY KEY)');
    raw.dispose();

    final logs = <String>[];
    final db = LexinemaDatabase.open(legacyPath,
        log: (subsystem, message, event) => logs.add(message));
    expect(db.recreated, isTrue);
    expect(
      logs.join('\n'),
      contains(
          'Legacy database migration failed; starting with an empty library'),
    );
    expect(db.userVersion, 8);
    expect(db.tableNames, containsAll(expectedTables));
    expect(db.tableNames, isNot(contains('legacy_stuff')));
    db.close();
  });

  test('版本高于当前（无法迁移）同样走兜底重建', () {
    final futurePath = path();
    final raw = sqlite3.open(futurePath);
    raw.execute('CREATE TABLE t (id INTEGER PRIMARY KEY)');
    raw.execute('PRAGMA user_version = 99');
    raw.dispose();

    final db = LexinemaDatabase.open(futurePath);
    expect(db.recreated, isTrue);
    expect(db.userVersion, 8);
    db.close();
  });

  test('图片缓存库：cacheObject 表 + user_version=3', () {
    final cache = ImageCacheDatabase.open(path(ImageCacheDatabase.dbFileName));
    expect(cache.userVersion, lexinemaImageCacheSchemaVersion);
    expect(cache.userVersion, 3);
    expect(cache.count(), 0);

    cache.upsert(ImageCacheObject(
      url: 'https://image.tmdb.org/t/p/w500/a.jpg',
      key: 'tmdb:a',
      relativePath: 'lexinemaImageCache/1bb6ee90-c848-11f1-abea-77f53e5ccf78.jpg',
      eTag: 'W/"1"',
      validTill: 1000,
      touched: 111,
      length: 512,
    ));
    expect(cache.count(), 1);
    expect(cache.totalBytes(), 512);
    expect(cache.find('tmdb:a')!.relativePath, endsWith('.jpg'));

    cache.touch('tmdb:a', 999);
    expect(cache.find('tmdb:a')!.touched, 999);

    cache.remove('tmdb:a');
    expect(cache.count(), 0);
    cache.close();
  });

  test('DDL 常量逐字等于原版快照（防手改漂移）', () {
    // 从原版快照读出纯 SQL 文本，和 tables.dart 里的常量对拍。
    // 1.0.0 快照覆盖 v1..v7 的全部语句；v8 是 1.1.1 的 ALTER（单独断言）。
    final snapshot = File('test/fixtures/snapshots/orig/db/vidzer.sqlite.schema.sql')
        .readAsStringSync();
    final statements = snapshot
        .split(';\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty && !line.contains('sqlite_sequence'))
        .toList();
    final v1toV7 = <String>[
      for (var v = 0; v < 7; v++) ...lexinemaMigrations[v],
    ];
    for (final statement in statements) {
      expect(
        v1toV7.contains(statement),
        isTrue,
        reason: 'DDL 常量缺失或漂移:\n$statement',
      );
    }
    expect(v1toV7, hasLength(statements.length));
    // v8：真机 1.1.1 升级库的唯一迁移语句（1.1.1 池里的 `addColumn` token 印证）。
    expect(lexinemaMigrations[7],
        <String>['ALTER TABLE "sources" ADD COLUMN "connections_json" TEXT NULL']);

    final cacheSnapshot =
        File('test/fixtures/snapshots/orig/db/vidzerImageCache.db.schema.sql')
            .readAsStringSync();
    // `sqlite3 .schema` 会在语句末尾补分号，常量里不带分号。
    expect('$imageCacheObjectTable;', cacheSnapshot.trim());
  });
}
