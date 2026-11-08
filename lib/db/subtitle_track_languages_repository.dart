import 'dart:convert';

import 'database.dart';

/// `subtitle_track_languages` 表 —— 对应原版
/// `db/subtitle_track_languages_repository.dart`。
///
/// 容器字幕轨经常没有语言标签，原版用一次语言检测后把结果存下来
/// （`track_key` + `languages` JSON 数组），避免每次播放都重新检测。
class SubtitleTrackLanguagesRepository {
  SubtitleTrackLanguagesRepository(this.db);

  final LexinemaDatabase db;

  List<String>? languages(int sourceId, String remoteKey, String trackKey) {
    final rows = db.select(
        'SELECT languages FROM subtitle_track_languages '
        'WHERE source_id = ? AND remote_key = ? AND track_key = ? LIMIT 1',
        [sourceId, remoteKey, trackKey]);
    if (rows.isEmpty) return null;
    return _decode(rows.first['languages'] as String?);
  }

  void save(
    int sourceId,
    String remoteKey,
    String trackKey,
    List<String> languages,
  ) =>
      db.execute(
        'INSERT INTO subtitle_track_languages (source_id, remote_key, track_key, languages) '
        'VALUES (?, ?, ?, ?) '
        'ON CONFLICT(source_id, remote_key, track_key) DO UPDATE SET '
        'languages = excluded.languages, detected_at = CURRENT_TIMESTAMP',
        [sourceId, remoteKey, trackKey, jsonEncode(languages)],
      );

  int count() => db
      .select('SELECT count(*) AS c FROM subtitle_track_languages')
      .first['c'] as int;

  static List<String> _decode(String? json) {
    if (json == null || json.isEmpty) return const <String>[];
    try {
      final decoded = jsonDecode(json);
      if (decoded is List) return decoded.map((e) => e.toString()).toList();
    } on FormatException {
      // 坏值按空处理
    }
    return const <String>[];
  }
}
