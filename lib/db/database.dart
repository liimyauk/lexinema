import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'tables.dart';

/// 数据层生命周期事件。原因见 [DbLog]。
enum DbEvent {
  /// 首次建库（原版在正常路径下**不打日志**）。
  created,

  /// 打开既有库（原版不打日志）。
  opened,

  /// 版本迁移成功（原版不打日志）。
  migrated,

  /// 无法迁移 → 清空重建（原版会打：`Legacy database migration failed; …`）。
  fallback,
}

/// 数据层日志回调（子系统, 消息, 事件）。由 AppLog 注入，测试里可传 null。
///
/// 为什么带 [DbEvent]：原版的正常启动路径上**没有** `[lexinema.db]` 行（证据
/// `tools/vzcontract/snapshots/orig/logs/*.log`），只有 legacy 兜底这类异常才落
/// 一行。把事件交给调用方，让「应用层」决定是否落日志，数据层不自作主张。
typedef DbLog = void Function(String subsystem, String message, DbEvent event);

/// 原版 主库（`lexinema.sqlite`）——对应原版 `db/database.dart`（drift/sqflite）。
///
/// 与原版的一致性口径：
/// * 文件名、位置：`<Application Support>/lexinema.sqlite`（原版实测）。
/// * `PRAGMA user_version = 9`（原版 1.2.0 实测；1.1.1 为 8）。
/// * `journal_mode = delete`（原版实测；不是 WAL）。
/// * `foreign_keys = ON`（原版字符串池里的 `PRAGMA foreign_keys = `）。
/// * `.schema` 文本与语句创建顺序逐字节等于原版（见 [lexinemaMigrations]）。
///
/// 不依赖 Flutter，可在 `flutter test` 与纯 Dart CLI 里运行（验证脚本要用后者）。
class LexinemaDatabase {
  LexinemaDatabase._(this.raw, this.path, {required this.recreated});

  /// 底层 sqlite3 句柄。
  final Database raw;

  /// 库文件绝对路径。
  final String path;

  /// 是否走过「无法迁移 → 清空重建」兜底（对应原版
  /// `Legacy database migration failed; starting with an empty library`）。
  final bool recreated;

  static const String dbFileName = 'lexinema.sqlite';

  /// 打开（必要时创建/迁移）主库。
  static LexinemaDatabase open(String path, {DbLog? log}) {
    final file = File(path);
    final fresh = !file.existsSync() || file.lengthSync() == 0;
    if (!fresh) {
      // 已存在的库：确认它是 sqlite（原版 drift 也会在无关文件上失败）。
    }
    final parent = file.parent;
    if (!parent.existsSync()) parent.createSync(recursive: true);

    final db = sqlite3.open(path);
    var recreated = false;
    try {
      // 原版实测 journal_mode=delete（sqlite 默认即 delete，显式写出以便断言）。
      db.execute('PRAGMA journal_mode = delete');

      final version = userVersionOf(db);
      if (fresh) {
        _migrate(db, 0, lexinemaSchemaVersion);
        log?.call(
            'lexinema.db',
            'Created library at v$lexinemaSchemaVersion '
                'tables=${tableNamesOf(db).length}',
            DbEvent.created);
      } else if (version == lexinemaSchemaVersion) {
        log?.call('lexinema.db', 'Opened library at v$version', DbEvent.opened);
      } else if (version > 0 && version < lexinemaSchemaVersion) {
        _migrate(db, version, lexinemaSchemaVersion);
        log?.call('lexinema.db',
            'Migrated library v$version -> v$lexinemaSchemaVersion',
            DbEvent.migrated);
      } else {
        // user_version 为 0 但已有表，或版本高于当前：原版在 legacy 迁移失败时
        // 「从空库开始」。这里保持同一语义与同一句日志文案。
        log?.call(
            'lexinema.db',
            'Legacy database migration failed; starting with an empty library',
            DbEvent.fallback);
        _dropAll(db);
        _migrate(db, 0, lexinemaSchemaVersion);
        recreated = true;
      }
      db.execute('PRAGMA foreign_keys = ON');
      return LexinemaDatabase._(db, path, recreated: recreated);
    } catch (_) {
      db.dispose();
      rethrow;
    }
  }

  /// `PRAGMA user_version`。
  int get userVersion => userVersionOf(raw);

  /// `PRAGMA journal_mode`（原版 = delete）。
  String get journalMode =>
      (raw.select('PRAGMA journal_mode').first.values.first as String)
          .toLowerCase();

  /// `PRAGMA foreign_keys`（原版开启）。
  bool get foreignKeysEnabled =>
      (raw.select('PRAGMA foreign_keys').first.values.first as int) == 1;

  List<String> get tableNames => tableNamesOf(raw);

  /// 自增主键最后一次插入的 rowid。
  int get lastInsertRowId => raw.lastInsertRowId;

  /// 最近一次语句影响的行数。
  int get updatedRows => raw.updatedRows;

  ResultSet select(String sql, [List<Object?> parameters = const []]) =>
      raw.select(sql, parameters);

  void execute(String sql, [List<Object?> parameters = const []]) =>
      raw.execute(sql, parameters);

  /// 事务包装；异常回滚后重新抛出。
  T transaction<T>(T Function() body) {
    raw.execute('BEGIN');
    try {
      final result = body();
      raw.execute('COMMIT');
      return result;
    } catch (_) {
      raw.execute('ROLLBACK');
      rethrow;
    }
  }

  void close() => raw.dispose();

  // ---------- 内部 ----------

  static int userVersionOf(Database db) =>
      (db.select('PRAGMA user_version').first.values.first as int?) ?? 0;

  static List<String> tableNamesOf(Database db) => db
      .select(
          "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
      .map((row) => row['name'] as String)
      .toList();

  /// 逐版本执行迁移。索引 = 版本号 - 1。
  ///
  /// 1.2.1 幂等加固：用户装回旧版本再升级时，部分列/索引可能已存在；
  /// 执行 `ALTER TABLE ... ADD COLUMN` 或 `CREATE [UNIQUE] INDEX` 前先查
  /// `PRAGMA table_info` / `sqlite_master`，已存在则跳过，既避免重复迁移崩溃，
  /// 又不改变最终 `sqlite_master` 的 DDL 文本。
  static void _migrate(Database db, int from, int to) {
    if (from >= to) return;
    db.execute('BEGIN');
    try {
      for (var v = from; v < to; v++) {
        for (final statement in lexinemaMigrations[v]) {
          if (_alreadyApplied(db, statement)) continue;
          db.execute(statement);
        }
      }
      db.execute('PRAGMA user_version = $to');
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  static final RegExp _alterAddColumnRe = RegExp(
    r'^\s*ALTER\s+TABLE\s+"?(\w+)"?\s+ADD\s+COLUMN\s+"?(\w+)"?\b',
    caseSensitive: false,
  );
  static final RegExp _createIndexRe = RegExp(
    r'^\s*CREATE\s+(?:UNIQUE\s+)?INDEX\s+(?:IF\s+NOT\s+EXISTS\s+)?"?(\w+)"?\b',
    caseSensitive: false,
  );

  static bool _alreadyApplied(Database db, String statement) {
    final alterMatch = _alterAddColumnRe.firstMatch(statement);
    if (alterMatch != null) {
      final table = alterMatch.group(1)!;
      final column = alterMatch.group(2)!;
      final cols = db.select('PRAGMA table_info("$table")');
      return cols.any((row) =>
          (row['name'] as String?)?.toLowerCase() == column.toLowerCase());
    }
    final indexMatch = _createIndexRe.firstMatch(statement);
    if (indexMatch != null) {
      final indexName = indexMatch.group(1)!;
      final rows = db.select(
        "SELECT 1 FROM sqlite_master WHERE type='index' AND name = ?",
        [indexName],
      );
      return rows.isNotEmpty;
    }
    return false;
  }

  static void _dropAll(Database db) {
    final objects = db
        .select(
            "SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'")
        .toList();
    db.execute('BEGIN');
    try {
      for (final row in objects) {
        final type = row['type'] as String;
        final name = row['name'] as String;
        if (type == 'table') {
          db.execute('DROP TABLE IF EXISTS "$name"');
        } else if (type == 'index') {
          db.execute('DROP INDEX IF EXISTS "$name"');
        }
      }
      db.execute('PRAGMA user_version = 0');
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }
}
