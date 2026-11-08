import 'database.dart';

/// `remote_favorites` 表 —— 对应原版 `db/remote_favorites_repository.dart`。
///
/// 远端（Emby/Jellyfin/Plex）收藏按 `(source_id, remote_key)` 记录，
/// 与原版一致：本地只是服务端状态的镜像，真正的收藏动作发到服务端。
class RemoteFavoritesRepository {
  RemoteFavoritesRepository(this.db);

  final LexinemaDatabase db;

  static const String tombstonePrefix = '-';

  void add(int sourceId, String remoteKey) => db.execute(
      'INSERT INTO remote_favorites (source_id, remote_key) VALUES (?, ?) '
      'ON CONFLICT(source_id, remote_key) DO NOTHING',
      [sourceId, remoteKey]);

  void remove(int sourceId, String remoteKey) => db.execute(
      'DELETE FROM remote_favorites WHERE source_id = ? AND remote_key = ?',
      [sourceId, remoteKey]);

  bool contains(int sourceId, String remoteKey) => db
      .select(
          'SELECT 1 FROM remote_favorites WHERE source_id = ? AND remote_key = ? LIMIT 1',
          [sourceId, remoteKey])
      .isNotEmpty;

  List<String> keys(int sourceId) => db
      .select(
          'SELECT remote_key FROM remote_favorites WHERE source_id = ? ORDER BY added_at DESC',
          [sourceId])
      .map((row) => row['remote_key'] as String)
      .toList();

  int count() =>
      db.select('SELECT count(*) AS c FROM remote_favorites').first['c'] as int;

  /// 与服务端列表对齐：返回本次新增/删除的键（原版 `favorite_service` 需要）。
  ({List<String> added, List<String> removed}) reconcile(
      int sourceId, Iterable<String> remoteKeys) {
    final remote = remoteKeys.toSet();
    final local = keys(sourceId).toSet();
    final added = remote.difference(local).toList();
    final removed = local.difference(remote).toList();
    for (final key in added) {
      add(sourceId, key);
    }
    for (final key in removed) {
      remove(sourceId, key);
    }
    return (added: added, removed: removed);
  }
}
