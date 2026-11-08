import 'database.dart';

/// `track_selections` 表 —— 对应原版 `db/track_selections_repository.dart`。
///
/// 播放器为每个文件记住音轨序号，以及「字幕选择」：要么记住序号、
/// 要么记住外挂字幕路径（`subtitle_path`）。
class TrackSelectionsRepository {
  TrackSelectionsRepository(this.db);

  final LexinemaDatabase db;

  TrackSelection get(int sourceId, String remoteKey) {
    final rows = db.select(
        'SELECT * FROM track_selections WHERE source_id = ? AND remote_key = ? LIMIT 1',
        [sourceId, remoteKey]);
    if (rows.isEmpty) {
      return TrackSelection(sourceId: sourceId, remoteKey: remoteKey);
    }
    return TrackSelection.fromRow(rows.first);
  }

  void save(TrackSelection selection) => db.execute(
        'INSERT INTO track_selections (source_id, remote_key, audio_ordinal, '
        'subtitle_remembered, subtitle_ordinal, subtitle_path, updated_at) '
        'VALUES (?, ?, ?, ?, ?, ?, CURRENT_TIMESTAMP) '
        'ON CONFLICT(source_id, remote_key) DO UPDATE SET '
        'audio_ordinal = excluded.audio_ordinal, subtitle_remembered = excluded.subtitle_remembered, '
        'subtitle_ordinal = excluded.subtitle_ordinal, subtitle_path = excluded.subtitle_path, '
        'updated_at = CURRENT_TIMESTAMP',
        [
          selection.sourceId,
          selection.remoteKey,
          selection.audioOrdinal,
          selection.subtitleRemembered ? 1 : 0,
          selection.subtitleOrdinal,
          selection.subtitlePath,
        ],
      );

  void saveAudio(int sourceId, String remoteKey, int? audioOrdinal) {
    final current = get(sourceId, remoteKey);
    save(TrackSelection(
      sourceId: sourceId,
      remoteKey: remoteKey,
      audioOrdinal: audioOrdinal,
      subtitleRemembered: current.subtitleRemembered,
      subtitleOrdinal: current.subtitleOrdinal,
      subtitlePath: current.subtitlePath,
    ));
  }

  void saveSubtitle(
    int sourceId,
    String remoteKey, {
    int? ordinal,
    String? path,
  }) {
    final current = get(sourceId, remoteKey);
    save(TrackSelection(
      sourceId: sourceId,
      remoteKey: remoteKey,
      audioOrdinal: current.audioOrdinal,
      subtitleRemembered: true,
      subtitleOrdinal: ordinal,
      subtitlePath: path,
    ));
  }

  int count() =>
      db.select('SELECT count(*) AS c FROM track_selections').first['c'] as int;
}

/// `track_selections` 一行。
class TrackSelection {
  const TrackSelection({
    required this.sourceId,
    required this.remoteKey,
    this.audioOrdinal,
    this.subtitleRemembered = false,
    this.subtitleOrdinal,
    this.subtitlePath,
    this.updatedAt,
  });

  final int sourceId;
  final String remoteKey;
  final int? audioOrdinal;
  final bool subtitleRemembered;
  final int? subtitleOrdinal;
  final String? subtitlePath;
  final String? updatedAt;

  factory TrackSelection.fromRow(row) => TrackSelection(
        sourceId: row['source_id'] as int,
        remoteKey: row['remote_key'] as String,
        audioOrdinal: row['audio_ordinal'] as int?,
        subtitleRemembered: (row['subtitle_remembered'] as int? ?? 0) != 0,
        subtitleOrdinal: row['subtitle_ordinal'] as int?,
        subtitlePath: row['subtitle_path'] as String?,
        updatedAt: row['updated_at'] as String?,
      );
}
