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
  /// v1..v6 建的表（真机 1.2.0 `.schema` 顺序）。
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

  /// v7 建的索引（原版把索引整体放在那一版，1.2.0 仍在其后追加）。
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

  /// v9 追加的弹幕选集（真机 1.2.0 库里排在全部既有对象之后）。
  const expectedDanmakuTable = 'danmaku_selections';
  const expectedDanmakuIndex = 'danmaku_selections_item';

  test('新建库：user_version=9、journal_mode=delete、13 表 9 索引、顺序与原版一致', () {
    final logs = <String>[];
    final db = LexinemaDatabase.open(path(),
        log: (subsystem, message, event) =>
            logs.add('${event.name}|$subsystem|$message'));

    expect(db.userVersion, lexinemaSchemaVersion);
    expect(db.userVersion, 9);
    expect(db.journalMode, 'delete');
    expect(db.foreignKeysEnabled, isTrue);
    expect(db.tableNames, hasLength(13));
    expect(db.tableNames,
        containsAll([...expectedTables, expectedDanmakuTable]));
    expect(
      logs.join('\n'),
      contains('Created library at v9 tables=13'),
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
        'table:$expectedDanmakuTable',
        'index:$expectedDanmakuIndex',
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

  test('重复打开：不重建、不迁移，保持 9 与既有数据', () {
    final first = LexinemaDatabase.open(path());
    first.execute(
        "INSERT INTO sources (type, name, base_url) VALUES ('emby', '客厅', 'http://srv:8096')");
    first.close();

    final logs = <String>[];
    final second = LexinemaDatabase.open(path(),
        log: (subsystem, message, event) => logs.add(message));
    expect(second.userVersion, 9);
    expect(second.recreated, isFalse);
    expect(second.select('SELECT * FROM sources'), hasLength(1));
    expect(logs.join('\n'), contains('Opened library at v9'));
    second.close();
  });

  test('旧版本库按迁移链补齐到 9，且已有数据保留', () {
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
    expect(db.userVersion, 9);
    expect(db.recreated, isFalse);
    expect(logs.join('\n'), contains('Migrated library v2 -> v9'));
    // v3..v9 的表/索引/列都补齐了
    expect(db.tableNames,
        containsAll([...expectedTables, expectedDanmakuTable]));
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
    expect(db.userVersion, 9);
    // SQLite 的 ALTER 会重写 CREATE 文本：剥 IF NOT EXISTS、列追加在 created_at 后。
    // 证据：analysis/evidence/original_db_111_sources_altered.sql（1.1.1 热更新后真机库）。
    final altered = db
        .select("SELECT sql FROM sqlite_master WHERE name = 'sources'")
        .first['sql'] as String;
    final evidence = File(
            'test/fixtures/evidence/original_db_111_sources_altered.sql')
        .readAsStringSync()
        .trim();
    expect(altered, evidence);
    // 旧数据未被迁移破坏。
    expect(
        db.select('SELECT name FROM sources').first['name'], 'Plex');
    db.close();
  });

  test('v8 → v9 升级：只追加 danmaku_selections 与索引，既有表与数据不动', () {
    // 复刻 1.1.1 库（v8）→ 走 v9 迁移 → 与真机 1.2.0 库的尾部两条语句逐字一致。
    final legacyPath = path();
    final raw = sqlite3.open(legacyPath);
    for (var v = 0; v < 8; v++) {
      for (final statement in lexinemaMigrations[v]) {
        raw.execute(statement);
      }
    }
    raw.execute('PRAGMA user_version = 8');
    raw.execute(
        "INSERT INTO sources (type, name) VALUES ('local', '老库源')");
    final before = raw
        .select(
            "SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'")
        .map((row) => '${row['type']}:${row['name']}')
        .toList();
    raw.dispose();

    final db = LexinemaDatabase.open(legacyPath);
    expect(db.userVersion, 9);
    final after = db
        .select(
            "SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'")
        .map((row) => '${row['type']}:${row['name']}')
        .toList();
    // 既有对象顺序不变，只在末尾追加两条。
    expect(after.sublist(0, before.length), before);
    expect(after.sublist(before.length),
        <String>['table:danmaku_selections', 'index:danmaku_selections_item']);
    // 旧数据完好。
    expect(db.select('SELECT name FROM sources').first['name'], '老库源');
    // 新表的 DDL 与真机 1.2.0 库逐字一致：sqlite_master 里存的是**去掉
    // `IF NOT EXISTS` 后**的文本（`.schema` 输出才会把它补回来），因此这里
    // 拿常量剥掉该子句后对拍。
    final ddl = db
        .select("SELECT sql FROM sqlite_master WHERE name = 'danmaku_selections'")
        .first['sql'] as String;
    expect(ddl, lexinemaMigrations[8].first.replaceFirst('IF NOT EXISTS ', ''));
    expect(ddl, contains('"offset_ms" INTEGER NOT NULL DEFAULT 0'));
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
    expect(db.userVersion, 9);
    expect(db.tableNames,
        containsAll([...expectedTables, expectedDanmakuTable]));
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
    expect(db.userVersion, 9);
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
    // 1.0.0 快照覆盖 v1..v7 的全部语句；v8 是 1.1.1 的 ALTER、v9 是 1.2.0 的
    // 弹幕选集表 + 索引（各自单独断言，并各自有真机快照）。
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
    // v9：真机 1.2.0 库（`PRAGMA user_version = 9`）新增的两条语句，
    // 与本机 1.2.0 `.schema` 尾部逐字一致。
    final snapshot120 = File(
            'test/fixtures/snapshots/orig120/db/vidzer.sqlite.schema.sql')
        .readAsStringSync();
    final tail = snapshot120
        .split(';\n')
        .map((line) => line.trim())
        .where((line) => line.contains('danmaku_selections'))
        .toList();
    expect(lexinemaMigrations[8], hasLength(2));
    expect(tail, hasLength(2));
    expect(lexinemaMigrations[8], tail);

    final cacheSnapshot =
        File('test/fixtures/snapshots/orig/db/vidzerImageCache.db.schema.sql')
            .readAsStringSync();
    // `sqlite3 .schema` 会在语句末尾补分号，常量里不带分号。
    expect('$imageCacheObjectTable;', cacheSnapshot.trim());
  });
}
