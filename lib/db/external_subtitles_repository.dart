import 'database.dart';

/// `external_subtitle_files` 表 —— 对应原版
/// `db/external_subtitles_repository.dart`。
///
/// 外部字幕（OpenSubtitles 下载的 / 用户手动挂的）按
/// `(source_id, remote_key)` 登记，索引 `external_subtitle_files_item` 支撑
/// 「这个文件有哪些外挂字幕」的查询。
class ExternalSubtitlesRepository {
  ExternalSubtitlesRepository(this.db);

  final LexinemaDatabase db;

  static const String originOpenSubtitles = 'opensubtitles';
  static const String originManual = 'manual';
  static const String originSidecar = 'sidecar';

  /// 服务器 DeliveryUrl 的远端外挂轨（1.1.1 `downloadRemoteSubtitle` 面）。
  static const String originRemote = 'remote';

  int add({
    required int sourceId,
    required String remoteKey,
    required String path,
    required String origin,
    required String language,
    required String title,
  }) {
    db.execute(
      'INSERT INTO external_subtitle_files (source_id, remote_key, path, origin, language, title) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [sourceId, remoteKey, path, origin, language, title],
    );
    return db.lastInsertRowId;
  }

  List<ExternalSubtitle> forMedia(int sourceId, String remoteKey) => db
      .select(
          'SELECT * FROM external_subtitle_files WHERE source_id = ? AND remote_key = ? ORDER BY added_at ASC',
          [sourceId, remoteKey])
      .map(ExternalSubtitle.fromRow)
      .toList();

  /// 同一路径重复登记时去重。
  bool existsPath(int sourceId, String remoteKey, String path) => db
      .select(
          'SELECT 1 FROM external_subtitle_files WHERE source_id = ? AND remote_key = ? AND path = ? LIMIT 1',
          [sourceId, remoteKey, path])
      .isNotEmpty;

  void remove(int id) =>
      db.execute('DELETE FROM external_subtitle_files WHERE id = ?', [id]);

  int count() => db
      .select('SELECT count(*) AS c FROM external_subtitle_files')
      .first['c'] as int;
}

/// `external_subtitle_files` 一行。
class ExternalSubtitle {
  const ExternalSubtitle({
    this.id,
    required this.sourceId,
    required this.remoteKey,
    required this.path,
    required this.origin,
    required this.language,
    required this.title,
    this.addedAt,
  });

  final int? id;
  final int sourceId;
  final String remoteKey;
  final String path;
  final String origin;
  final String language;
  final String title;
  final String? addedAt;

  factory ExternalSubtitle.fromRow(row) => ExternalSubtitle(
        id: row['id'] as int?,
        sourceId: row['source_id'] as int,
        remoteKey: row['remote_key'] as String,
        path: row['path'] as String,
        origin: row['origin'] as String,
        language: row['language'] as String,
        title: row['title'] as String,
        addedAt: row['added_at'] as String?,
      );
}
