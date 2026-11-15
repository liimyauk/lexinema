/// 原版 主库数据模型契约（13 张表 + 9 个索引；1.1.1 起 sources 多一列
/// `connections_json`，1.2.0 起多 `danmaku_selections`，见 [lexinemaSchemaVersion]）。
// ignore_for_file: constant_identifier_names
//   常量名刻意保持与 SQL 里的表/索引名同形（`_media_entries`），
//   这样 DDL 与常量一一对应、diff 时肉眼可查。
///
/// 来源：对原版 `~/Library/Application Support/app.lexinema.lexinema/lexinema.sqlite`
/// 执行 `sqlite3 .schema` 的逐字输出（见 `analysis/evidence/original_db_schema.sql`
/// 与 `tools/vzcontract/snapshots/orig/db/lexinema.sqlite.schema.sql`）。
///
/// 复刻口径（两条都可验证）：
/// 1. **最终 schema 文本是硬契约**：`sqlite3 <我们的库> .schema` 必须与原版
///    逐字节一致，因此 DDL 保留 `IF NOT EXISTS`、双引号包裹、`CHECK (...)` 写法，
///    且语句创建顺序与原版 `sqlite_master` 顺序一致。
/// 2. **v1→v9 的分组是推断**：原版 drift 迁移链每一步的具体内容无法从 AOT 静态
///    恢复（D5 不可知项；v8/v9 例外——真机升级库证实分别是单条 ALTER 与
///    单表+索引）。分组可调整，但「拼接后的创建顺序」不可调整。
///
/// 验证：`dart run tool/build_contract_db.dart <out> && sqlite3 <out> .schema`
/// 与原版快照做 diff（见 `tools/vzcontract/verify_db_schema.sh`）。
library;

/// 原版主库 schema 版本（`PRAGMA user_version` 实测：1.1.1 = 8，1.2.0 = 9）。
///
/// v7→v8 的迁移形态取自真机升级库（2026-10-24，原版 1.0.0 → 1.1.1 热更新后）：
/// `sqlite_master` 里对象**顺序不变**、`sources` 的 CREATE 文本被 SQLite 重写
/// （剥掉 `IF NOT EXISTS`、列追加在 `created_at` 之后）——这是
/// `ALTER TABLE "sources" ADD COLUMN "connections_json" TEXT NULL` 的指纹，
/// 不是 drift 的表重建。因此 v8 步骤就是这条 ALTER；全新建库沿用 v1 的
/// `IF NOT EXISTS` DDL + v8 ALTER，最终 `.schema` 文本与真机升级库逐字节一致。
///
/// v8→v9 取自真机 1.2.0 库（2026-11-15，`~/Library/Application Support/
/// app.vidzer.vidzer/vidzer.sqlite`，`PRAGMA user_version = 9`）：新增
/// `danmaku_selections` 表 + `danmaku_selections_item` 索引，两者在
/// `sqlite_master` 里排在全部既有对象**之后**，与 v9 迁移追加位置一致。
const int lexinemaSchemaVersion = 9;

/// 1.1.1 时代的库版本（升级路径测试用；1.2.0 起 [lexinemaSchemaVersion] = 9）。
const int lexinemaSchemaVersion111 = 8;

/// 原版图片缓存库 schema 版本（`lexinemaImageCache.db` 实测 = 3）。
const int lexinemaImageCacheSchemaVersion = 3;

/// 原版图片缓存表 DDL（`flutter_cache_manager` 的 sqflite 存储，逐字复刻）。
const String imageCacheObjectTable = r'''CREATE TABLE cacheObject (
        _id integer primary key,
        url text,
        key text,
        relativePath text,
        eTag text,
        validTill integer,
        touched integer,
        length integer
        )''';


const String _sources = r'''CREATE TABLE IF NOT EXISTS "sources" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, "type" TEXT NOT NULL, "name" TEXT NOT NULL, "base_url" TEXT NULL, "local_path" TEXT NULL, "local_paths_json" TEXT NULL, "credential_ref" TEXT NULL, "remote_user_id" TEXT NULL, "needs_reauth" INTEGER NOT NULL DEFAULT 0 CHECK ("needs_reauth" IN (0, 1)), "enabled" INTEGER NOT NULL DEFAULT 1 CHECK ("enabled" IN (0, 1)), "show_in_sidebar" INTEGER NOT NULL DEFAULT 1 CHECK ("show_in_sidebar" IN (0, 1)), "sort_order" INTEGER NOT NULL DEFAULT 0, "created_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP))''';


const String _media_entries = r'''CREATE TABLE IF NOT EXISTS "media_entries" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, "kind" TEXT NOT NULL, "tmdb_id" TEXT NULL, "imdb_id" TEXT NULL, "title" TEXT NOT NULL, "year" INTEGER NULL, "community_rating" REAL NULL, "overview" TEXT NULL, "poster_ref" TEXT NULL, "backdrop_ref" TEXT NULL, "people_json" TEXT NULL, "parent_entry_id" INTEGER NULL REFERENCES media_entries (id), "index_number" INTEGER NULL, "runtime_ms" INTEGER NULL, "added_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP))''';


const String _media_versions = r'''CREATE TABLE IF NOT EXISTS "media_versions" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, "entry_id" INTEGER NOT NULL REFERENCES media_entries (id) ON DELETE CASCADE, "source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "remote_key" TEXT NOT NULL, "container" TEXT NULL, "width" INTEGER NULL, "height" INTEGER NULL, "file_size" INTEGER NULL, "file_modified_at" TEXT NULL, "file_etag" TEXT NULL, "updated_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP))''';


const String _user_data = r'''CREATE TABLE IF NOT EXISTS "user_data" ("entry_id" INTEGER NOT NULL REFERENCES media_entries (id) ON DELETE CASCADE, "position_ms" INTEGER NOT NULL DEFAULT 0, "played" INTEGER NOT NULL DEFAULT 0 CHECK ("played" IN (0, 1)), "favorite" INTEGER NOT NULL DEFAULT 0 CHECK ("favorite" IN (0, 1)), "play_count" INTEGER NOT NULL DEFAULT 0, "updated_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP), PRIMARY KEY ("entry_id"))''';


const String _scrape_queue = r'''CREATE TABLE IF NOT EXISTS "scrape_queue" ("source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "remote_key" TEXT NOT NULL, "file_size" INTEGER NULL, "file_modified_at" TEXT NULL, "file_etag" TEXT NULL, "status" TEXT NOT NULL DEFAULT 'pending', "attempts" INTEGER NOT NULL DEFAULT 0, "error" TEXT NULL, "updated_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP), PRIMARY KEY ("source_id", "remote_key"))''';


const String _remote_favorites = r'''CREATE TABLE IF NOT EXISTS "remote_favorites" ("source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "remote_key" TEXT NOT NULL, "added_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP), PRIMARY KEY ("source_id", "remote_key"))''';


const String _translation_cache = r'''CREATE TABLE IF NOT EXISTS "translation_cache" ("cache_key" TEXT NOT NULL, "translation" TEXT NOT NULL, "size_bytes" INTEGER NOT NULL, "last_access_ms" INTEGER NOT NULL, PRIMARY KEY ("cache_key"))''';


const String _dictionary_cache = r'''CREATE TABLE IF NOT EXISTS "dictionary_cache" ("cache_key" TEXT NOT NULL, "entry_json" TEXT NOT NULL, "fetched_at_ms" INTEGER NOT NULL, PRIMARY KEY ("cache_key"))''';


const String _external_subtitle_files = r'''CREATE TABLE IF NOT EXISTS "external_subtitle_files" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, "source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "remote_key" TEXT NOT NULL, "path" TEXT NOT NULL, "origin" TEXT NOT NULL, "language" TEXT NOT NULL, "title" TEXT NOT NULL, "added_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP))''';


const String _file_browser_preferences = r'''CREATE TABLE IF NOT EXISTS "file_browser_preferences" ("source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "folder_view" INTEGER NOT NULL DEFAULT 0 CHECK ("folder_view" IN (0, 1)), "layout" TEXT NOT NULL DEFAULT 'grid', "sort" TEXT NOT NULL DEFAULT 'name', "sort_descending" INTEGER NOT NULL DEFAULT 0 CHECK ("sort_descending" IN (0, 1)), PRIMARY KEY ("source_id"))''';


const String _track_selections = r'''CREATE TABLE IF NOT EXISTS "track_selections" ("source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "remote_key" TEXT NOT NULL, "audio_ordinal" INTEGER NULL, "subtitle_remembered" INTEGER NOT NULL DEFAULT 0 CHECK ("subtitle_remembered" IN (0, 1)), "subtitle_ordinal" INTEGER NULL, "subtitle_path" TEXT NULL, "updated_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP), PRIMARY KEY ("source_id", "remote_key"))''';


const String _subtitle_track_languages = r'''CREATE TABLE IF NOT EXISTS "subtitle_track_languages" ("source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "remote_key" TEXT NOT NULL, "track_key" TEXT NOT NULL, "languages" TEXT NOT NULL, "detected_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP), PRIMARY KEY ("source_id", "remote_key", "track_key"))''';


const String _idx_media_entries_tmdb = r'''CREATE INDEX media_entries_tmdb ON media_entries (tmdb_id)''';


const String _idx_media_entries_imdb = r'''CREATE INDEX media_entries_imdb ON media_entries (imdb_id)''';


const String _idx_media_entries_parent = r'''CREATE INDEX media_entries_parent ON media_entries (parent_entry_id)''';


const String _idx_media_versions_entry = r'''CREATE INDEX media_versions_entry ON media_versions (entry_id)''';


const String _idx_media_versions_lookup = r'''CREATE UNIQUE INDEX media_versions_lookup ON media_versions (source_id, remote_key)''';


const String _idx_scrape_queue_status = r'''CREATE INDEX scrape_queue_status ON scrape_queue (status, updated_at)''';


const String _idx_translation_cache_last_access = r'''CREATE INDEX translation_cache_last_access ON translation_cache (last_access_ms)''';


const String _idx_external_subtitle_files_item = r'''CREATE INDEX external_subtitle_files_item ON external_subtitle_files (source_id, remote_key)''';


/// v9 弹幕选集（1.2.0 `danmaku_selections`；DDL 取自本机真机 1.2.0 库
/// `sqlite3 .schema` 逐字输出，列序/默认值/主键都与原版一致）。
const String _danmaku_selections = r'''CREATE TABLE IF NOT EXISTS "danmaku_selections" ("source_id" INTEGER NOT NULL REFERENCES sources (id) ON DELETE CASCADE, "remote_key" TEXT NOT NULL, "kind" TEXT NOT NULL, "api_id" TEXT NULL, "episode_id" INTEGER NULL, "title" TEXT NOT NULL, "local_path" TEXT NULL, "offset_ms" INTEGER NOT NULL DEFAULT 0, "updated_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP), PRIMARY KEY ("source_id", "remote_key"))''';


const String _idx_danmaku_selections_item = r'''CREATE INDEX danmaku_selections_item ON danmaku_selections (source_id, remote_key)''';


/// v1 → v8 迁移链：每一项是一个版本新增/变更的语句，索引 = 版本号 - 1。
///
/// 拼接顺序（`lexinemaCreateStatements`）必须与原版 `sqlite_master` 顺序一致，
/// 否则 `.schema` 逐字节比对会失败。
const List<List<String>> lexinemaMigrations = <List<String>>[
  // v1 源 / 媒体条目 / 媒体版本 / 观看数据
  <String>[_sources, _media_entries, _media_versions, _user_data],
  // v2 刮削队列 / 远端收藏
  <String>[_scrape_queue, _remote_favorites],
  // v3 翻译 / 词典缓存
  <String>[_translation_cache, _dictionary_cache],
  // v4 外部字幕文件登记
  <String>[_external_subtitle_files],
  // v5 文件浏览偏好
  <String>[_file_browser_preferences],
  // v6 轨道选择记忆 / 字幕轨道语言
  <String>[_track_selections, _subtitle_track_languages],
  // v7 索引（原版把索引整体放在最后一版迁移里）
  <String>[
    _idx_media_entries_tmdb,
    _idx_media_entries_imdb,
    _idx_media_entries_parent,
    _idx_media_versions_entry,
    _idx_media_versions_lookup,
    _idx_scrape_queue_status,
    _idx_translation_cache_last_access,
    _idx_external_subtitle_files_item,
  ],
  // v8 源多地址连接候选（1.1.1；SQLite 会把 ALTER 重写进 CREATE 文本并剥掉
  // IF NOT EXISTS——真机升级库实证，见 [lexinemaSchemaVersion] 注释）。
  <String>['ALTER TABLE "sources" ADD COLUMN "connections_json" TEXT NULL'],
  // v9 弹幕选集（1.2.0 新增；真机 1.2.0 库 `.schema` 里该表与索引排在
  // `external_subtitle_files_item` 之后，即最后一版迁移的末尾）。
  <String>[_danmaku_selections, _idx_danmaku_selections_item],
];

/// 全新库按顺序建库所需的全部语句（user_version 0 → 最新）。
List<String> get lexinemaCreateStatements =>
    <String>[for (final List<String> step in lexinemaMigrations) ...step];
