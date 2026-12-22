import 'dart:convert';

import 'database.dart';

/// `translation_cache` / `dictionary_cache` 两表的读写 —— 对应原版
/// `db/learning_cache_repository.dart`。
///
/// * `translation_cache`：原版按 `last_access_ms` 做 LRU 淘汰（索引
///   `translation_cache_last_access` 就是为它建的），`size_bytes` 用于算占用。
/// * `dictionary_cache`：查词结果 JSON + 抓取时间。
class LearningCacheRepository {
  LearningCacheRepository(this.db);

  final LexinemaDatabase db;

  // ---------- translation_cache ----------

  String? translation(String cacheKey) {
    final rows = db.select(
        'SELECT translation FROM translation_cache WHERE cache_key = ? LIMIT 1',
        [cacheKey]);
    return rows.isEmpty ? null : rows.first['translation'] as String?;
  }

  /// 命中时刷新 `last_access_ms`（LRU 的「最近使用」）。
  void touchTranslation(String cacheKey, int nowMs) => db.execute(
      'UPDATE translation_cache SET last_access_ms = ? WHERE cache_key = ?',
      [nowMs, cacheKey]);

  void putTranslation(
          {required String cacheKey,
          required String translation,
          required int nowMs}) =>
      db.execute(
        'INSERT INTO translation_cache (cache_key, translation, size_bytes, last_access_ms) '
        'VALUES (?, ?, ?, ?) '
        'ON CONFLICT(cache_key) DO UPDATE SET translation = excluded.translation, '
        'size_bytes = excluded.size_bytes, last_access_ms = excluded.last_access_ms',
        [cacheKey, translation, utf8.encode(translation).length, nowMs],
      );

  int translationBytes() =>
      (db.select('SELECT sum(size_bytes) AS s FROM translation_cache').first['s']
          as int?) ??
      0;

  /// 超出预算时按 `last_access_ms` 最旧优先驱逐，返回删除条数。
  int evictTranslations({required int maxBytes}) {
    var total = translationBytes();
    var removed = 0;
    for (final row in db.select(
        'SELECT cache_key, size_bytes FROM translation_cache ORDER BY last_access_ms ASC')) {
      if (total <= maxBytes) break;
      db.execute('DELETE FROM translation_cache WHERE cache_key = ?',
          [row['cache_key']]);
      total -= (row['size_bytes'] as int?) ?? 0;
      removed++;
    }
    return removed;
  }

  // ---------- dictionary_cache ----------

  String? dictionaryEntry(String cacheKey) {
    final rows = db.select(
        'SELECT entry_json FROM dictionary_cache WHERE cache_key = ? LIMIT 1',
        [cacheKey]);
    return rows.isEmpty ? null : rows.first['entry_json'] as String?;
  }

  int? dictionaryFetchedAt(String cacheKey) {
    final rows = db.select(
        'SELECT fetched_at_ms FROM dictionary_cache WHERE cache_key = ? LIMIT 1',
        [cacheKey]);
    return rows.isEmpty ? null : rows.first['fetched_at_ms'] as int?;
  }

  void putDictionaryEntry(
          {required String cacheKey,
          required String entryJson,
          required int fetchedAtMs}) =>
      db.execute(
        'INSERT INTO dictionary_cache (cache_key, entry_json, fetched_at_ms) VALUES (?, ?, ?) '
        'ON CONFLICT(cache_key) DO UPDATE SET entry_json = excluded.entry_json, '
        'fetched_at_ms = excluded.fetched_at_ms',
        [cacheKey, entryJson, fetchedAtMs],
      );

  void deleteDictionaryEntry(String cacheKey) =>
      db.execute('DELETE FROM dictionary_cache WHERE cache_key = ?', [cacheKey]);

  /// 最近条目（`fetched_at_ms` 倒序）。P7 生词本（`word:` 前缀键）以它为
  /// 列表数据源；`prefix` 为 null 时列全部词典缓存。
  List<(String, String)> recentDictionaryEntries({int limit = 200, String? prefix}) {
    final rows = prefix == null
        ? db.select(
            'SELECT cache_key, entry_json FROM dictionary_cache '
            'ORDER BY fetched_at_ms DESC LIMIT ?', [limit])
        : db.select(
            'SELECT cache_key, entry_json FROM dictionary_cache '
            'WHERE cache_key LIKE ? ESCAPE \'\\\' '
            'ORDER BY fetched_at_ms DESC LIMIT ?',
            [
              '${prefix.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_')}%',
              limit,
            ]);
    return [
      for (final row in rows) (row['cache_key'] as String, row['entry_json'] as String)
    ];
  }

  int dictionaryCount() =>
      db.select('SELECT count(*) AS c FROM dictionary_cache').first['c'] as int;
}
