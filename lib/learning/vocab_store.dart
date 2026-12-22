import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../db/learning_cache_repository.dart';

/// 生词本 —— P7 起落 `dictionary_cache` 表（`word:` 前缀键，与裸词键的
/// 查词缓存互不覆盖；`fetched_at_ms` 即收词时间）。`app.json`/`vocab.json`
/// 时代由启动迁移一次性搬入（见 `AppState._migrateVocabStore`）。
class VocabEntry {
  VocabEntry({
    required this.word,
    required this.translation,
    required this.context,
    required this.mediaTitle,
    required this.addedAt,
  });

  final String word;
  final String translation;
  final String context; // 所在整句字幕
  final String mediaTitle;
  final DateTime addedAt;

  Map<String, dynamic> toJson() => {
        'word': word,
        'translation': translation,
        'context': context,
        'mediaTitle': mediaTitle,
        'addedAt': addedAt.toIso8601String(),
      };

  static VocabEntry fromJson(Map<String, dynamic> j) => VocabEntry(
        word: (j['word'] ?? '') as String,
        translation: (j['translation'] ?? '') as String,
        context: (j['context'] ?? '') as String,
        mediaTitle: (j['mediaTitle'] ?? '') as String,
        addedAt: DateTime.tryParse((j['addedAt'] ?? '') as String) ??
            DateTime.now(),
      );
}

class VocabStore extends ChangeNotifier {
  VocabStore(this._repo);

  /// 收词键前缀（`dictionary_cache.cache_key`）。
  static const keyPrefix = 'word:';

  final LearningCacheRepository _repo;
  final List<VocabEntry> _entries = [];

  List<VocabEntry> get entries => List.unmodifiable(_entries);

  void load() {
    final rows = _repo.recentDictionaryEntries(
        limit: 500, prefix: keyPrefix);
    _entries
      ..clear()
      ..addAll(rows.map((r) {
        try {
          return VocabEntry.fromJson(
              (jsonDecode(r.$2) as Map).cast<String, dynamic>());
        } catch (_) {
          return VocabEntry(
              word: r.$1.substring(keyPrefix.length),
              translation: '',
              context: '',
              mediaTitle: '',
              addedAt: DateTime.now());
        }
      }));
    notifyListeners();
  }

  Future<void> add(VocabEntry e) async {
    final trimmed = e.word.trim();
    final lower = trimmed.toLowerCase();
    final normalized = trimmed == e.word
        ? e
        : VocabEntry(
            word: trimmed,
            translation: e.translation,
            context: e.context,
            mediaTitle: e.mediaTitle,
            addedAt: e.addedAt,
          );
    _entries.removeWhere((x) => x.word.trim().toLowerCase() == lower);
    _entries.add(normalized);
    _entries.sort((a, b) => b.addedAt.compareTo(a.addedAt));
    _put(normalized);
    notifyListeners();
  }

  Future<void> remove(String word) async {
    final lower = word.trim().toLowerCase();
    _entries.removeWhere((x) => x.word.trim().toLowerCase() == lower);
    _repo.deleteDictionaryEntry('$keyPrefix$lower');
    notifyListeners();
  }

  bool contains(String word) => _entries
      .any((x) => x.word.trim().toLowerCase() == word.trim().toLowerCase());

  void _put(VocabEntry e) => _repo.putDictionaryEntry(
        cacheKey: '$keyPrefix${e.word.trim().toLowerCase()}',
        entryJson: jsonEncode(e.toJson()),
        fetchedAtMs: e.addedAt.millisecondsSinceEpoch,
      );
}
