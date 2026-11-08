import '../db/learning_cache_repository.dart';
import '../services/logging/app_log.dart';
import 'dictionary_client.dart';
import 'dictionary_entry.dart';

/// 查词服务 —— 对应原版 `learning/dictionary_service.dart`。
///
/// 职责：查词 → `dictionary_cache`（`entry_json` + `fetched_at_ms`）缓存命中，
/// 未命中走 [DictionaryClient] 并落库。缓存条目 30 天内直接复用（与
/// `dictionary_cache.fetched_at_ms` 的存在一致；原版刷新策略属 D5，取保守值）。
class DictionaryService {
  DictionaryService({
    required this.repository,
    this.client,
    this.log,
    this.maxAge = const Duration(days: 30),
  }) : _client = client;

  static const String subsystem = 'lexinema.learning';

  final LearningCacheRepository repository;
  final DictionaryClient? client;
  final AppLog? log;

  /// 缓存有效期。
  final Duration maxAge;

  DictionaryClient? _client;
  final Map<String, DictionaryEntry> _memory = {};

  DictionaryClient get _resolvedClient =>
      _client ??= client ?? DictionaryClient();

  /// 查词（命中缓存不发请求）。
  Future<DictionaryEntry> lookup(String word) async {
    final key = _cacheKey(word);

    final memory = _memory[word.trim().toLowerCase()];
    if (memory != null && !memory.isEmpty) return memory;

    try {
      final cached = repository.dictionaryEntry(key);
      final fetchedAt = repository.dictionaryFetchedAt(key);
      if (cached != null && fetchedAt != null) {
        final entry = DictionaryEntry.decode(cached, fallbackWord: word);
        // 空壳条目（历史上把解析失败缓存进去的）视为未命中。
        final hasContent = entry.phonetics.isNotEmpty ||
            entry.definitions.isNotEmpty ||
            entry.examples.isNotEmpty;
        if (hasContent &&
            DateTime.fromMillisecondsSinceEpoch(fetchedAt)
                .isAfter(DateTime.now().subtract(maxAge))) {
          _memory[word.trim().toLowerCase()] = entry;
          return entry;
        }
      }
    } catch (e) {
      log?.warn(subsystem, 'Failed to read dictionary cache: $e');
    }

    final entry = await _resolvedClient.lookup(word);
    _memory[word.trim().toLowerCase()] = entry;
    try {
      repository.putDictionaryEntry(
        cacheKey: key,
        entryJson: entry.encode(),
        fetchedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (e) {
      log?.warn(subsystem, 'Failed to write dictionary cache: $e');
    }
    return entry;
  }

  /// 词典缓存条数（设置页「清除缓存」的统计项）。
  int get cachedCount => repository.dictionaryCount();

  void clearMemory() => _memory.clear();

  /// 词典查询缓存键（词小写去空白；原版键格式属 D5，取稳定规范化）。
  static String _cacheKey(String word) =>
      'bing:${word.trim().toLowerCase()}';
}
