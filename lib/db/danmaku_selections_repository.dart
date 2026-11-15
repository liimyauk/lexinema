import 'database.dart';

/// 弹幕选集种类 —— 对应原版 1.2.0 `models/danmaku_selection_kind.dart`
/// （AOT 串池里的 `DanmakuSelectionKind.` 枚举 + `danmaku_selections.kind` 列）。
///
/// 落库值是枚举名（drift `textEnum` 默认口径，串池证据 `DanmakuSelectionKind.`
/// 前缀来自 `EnumName` 序列化）。三类的语义：
/// * [episode]：dandanplay 等远端源匹配到的剧集（`api_id` + `episode_id`）；
/// * [local]：用户导入的本地 XML 弹幕文件（`local_path`）；
/// * [manual]：手动指定集号/关键词后的结果（只有 `title`）。
enum DanmakuSelectionKind {
  episode,
  local,
  manual;

  static DanmakuSelectionKind fromWire(String? value) =>
      DanmakuSelectionKind.values.firstWhere(
        (kind) => kind.name == value,
        orElse: () => DanmakuSelectionKind.manual,
      );

  String get wire => name;
}

/// `danmaku_selections` 表 —— 对应原版 1.2.0
/// `db/danmaku_selections_repository.dart`。
///
/// 主键 `(source_id, remote_key)`：一个媒体文件记住它选中的那一条弹幕
/// （哪个源、哪一集、是否本地文件、时间偏移多少）。索引
/// `danmaku_selections_item` 由 DDL 建出，支撑这条按媒体的查询。
///
/// 与原版一致的口径：
/// * `remote_key` 与 `media_versions.remote_key` 同源（同一媒体文件同一键）；
/// * `source_id` 是 `sources.id`（外键 `ON DELETE CASCADE`，删源连带删选集）；
/// * `offset_ms` 是弹幕时间偏移（毫秒，正数 = 弹幕整体延后）；
/// * 同一媒体重复选择即覆盖（`INSERT … ON CONFLICT … DO UPDATE`，原版 drift
///   `insertOnConflictUpdate` 口径），`updated_at` 刷新。
class DanmakuSelectionsRepository {
  DanmakuSelectionsRepository(this.db);

  final LexinemaDatabase db;

  /// 读取某媒体文件的弹幕选集；没有则 null。
  DanmakuSelection? forMedia(int sourceId, String remoteKey) {
    final rows = db.select(
      'SELECT * FROM danmaku_selections WHERE source_id = ? AND remote_key = ? LIMIT 1',
      [sourceId, remoteKey],
    );
    if (rows.isEmpty) return null;
    return DanmakuSelection.fromRow(rows.first);
  }

  /// 写入（覆盖）选集。返回是否成功 —— 失败落契约日志由调用方处理
  /// （原版错误串 `Failed to save danmaku selection`）。
  bool save(DanmakuSelection selection) {
    try {
      db.execute(
        'INSERT INTO danmaku_selections '
        '(source_id, remote_key, kind, api_id, episode_id, title, local_path, offset_ms, updated_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, CURRENT_TIMESTAMP) '
        'ON CONFLICT (source_id, remote_key) DO UPDATE SET '
        'kind = excluded.kind, api_id = excluded.api_id, '
        'episode_id = excluded.episode_id, title = excluded.title, '
        'local_path = excluded.local_path, offset_ms = excluded.offset_ms, '
        'updated_at = CURRENT_TIMESTAMP',
        [
          selection.sourceId,
          selection.remoteKey,
          selection.kind.wire,
          selection.apiId,
          selection.episodeId,
          selection.title,
          selection.localPath,
          selection.offsetMs,
        ],
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 只改时间偏移（原版「弹幕偏移」面板；错误串 `Failed to save danmaku offset`）。
  bool saveOffset(int sourceId, String remoteKey, int offsetMs) {
    try {
      db.execute(
        'UPDATE danmaku_selections SET offset_ms = ?, updated_at = CURRENT_TIMESTAMP '
        'WHERE source_id = ? AND remote_key = ?',
        [offsetMs, sourceId, remoteKey],
      );
      return db.updatedRows > 0;
    } catch (_) {
      return false;
    }
  }

  /// 移除选集（原版「删除弹幕」；错误串 `Failed to remove danmaku selection`）。
  bool remove(int sourceId, String remoteKey) {
    try {
      db.execute(
        'DELETE FROM danmaku_selections WHERE source_id = ? AND remote_key = ?',
        [sourceId, remoteKey],
      );
      return db.updatedRows > 0;
    } catch (_) {
      return false;
    }
  }

  int count() => db
      .select('SELECT count(*) AS c FROM danmaku_selections')
      .first['c'] as int;
}

/// `danmaku_selections` 一行。
class DanmakuSelection {
  const DanmakuSelection({
    required this.sourceId,
    required this.remoteKey,
    required this.kind,
    required this.title,
    this.apiId,
    this.episodeId,
    this.localPath,
    this.offsetMs = 0,
    this.updatedAt,
  });

  final int sourceId;
  final String remoteKey;
  final DanmakuSelectionKind kind;
  final String title;

  /// 弹幕源标识（`settings.danmaku.apis` 里的一项；本地导入为 null）。
  final String? apiId;

  /// dandanplay 集号（远端选集才有）。
  final int? episodeId;

  /// 本地导入的 XML 文件路径（`kind = local` 才有）。
  final String? localPath;

  /// 时间偏移（毫秒；正数 = 弹幕整体延后）。
  final int offsetMs;

  final String? updatedAt;

  bool get isRemote => kind == DanmakuSelectionKind.episode;

  DanmakuSelection copyWith({int? offsetMs}) => DanmakuSelection(
        sourceId: sourceId,
        remoteKey: remoteKey,
        kind: kind,
        title: title,
        apiId: apiId,
        episodeId: episodeId,
        localPath: localPath,
        offsetMs: offsetMs ?? this.offsetMs,
        updatedAt: updatedAt,
      );

  factory DanmakuSelection.fromRow(row) => DanmakuSelection(
        sourceId: row['source_id'] as int,
        remoteKey: row['remote_key'] as String,
        kind: DanmakuSelectionKind.fromWire(row['kind'] as String?),
        title: row['title'] as String,
        apiId: row['api_id'] as String?,
        episodeId: row['episode_id'] as int?,
        localPath: row['local_path'] as String?,
        offsetMs: (row['offset_ms'] as int?) ?? 0,
        updatedAt: row['updated_at'] as String?,
      );
}
