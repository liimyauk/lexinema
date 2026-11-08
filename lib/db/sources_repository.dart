import 'package:sqlite3/sqlite3.dart';

import 'database.dart';

/// `sources` / `file_browser_preferences` 两表的读写 —— 对应原版
/// `db/sources_repository.dart`。
///
/// 这是 P1 里「D2 实现替换（JSON 文档存储 → 关系型表）」的主战场：
/// 源配置不再落 `app.json`，而是落 `sources` 表；`local_paths_json` 存多目录，
/// 凭据只留 `credential_ref`（真正的密码在 keychain，与原版一致）。
class SourcesRepository {
  SourcesRepository(this.db);

  final LexinemaDatabase db;

  /// 源类型枚举（原版 `sources/*` 文件名 + `source_type` 枚举）。
  static const List<String> types = <String>[
    'local',
    'smb',
    'ftp',
    'webdav',
    'nfs',
    'emby',
    'jellyfin',
    'plex',
    'bridge',
  ];

  List<SourceRow> all() => db
      .select('SELECT * FROM sources ORDER BY sort_order ASC, id ASC')
      .map(SourceRow.fromRow)
      .toList();

  SourceRow? byId(int id) {
    final rows = db.select('SELECT * FROM sources WHERE id = ? LIMIT 1', [id]);
    return rows.isEmpty ? null : SourceRow.fromRow(rows.first);
  }

  List<SourceRow> byType(String type) => db
      .select('SELECT * FROM sources WHERE type = ? ORDER BY sort_order ASC, id ASC',
          [type])
      .map(SourceRow.fromRow)
      .toList();

  /// 插入并返回新 id。
  int insert(SourceRow source) {
    db.execute(
      'INSERT INTO sources (type, name, base_url, local_path, local_paths_json, '
      'credential_ref, remote_user_id, needs_reauth, enabled, show_in_sidebar, '
      'sort_order, connections_json, created_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, COALESCE(?, CURRENT_TIMESTAMP))',
      [
        source.type,
        source.name,
        source.baseUrl,
        source.localPath,
        source.localPathsJson,
        source.credentialRef,
        source.remoteUserId,
        source.needsReauth ? 1 : 0,
        source.enabled ? 1 : 0,
        source.showInSidebar ? 1 : 0,
        source.sortOrder,
        source.connectionsJson,
        source.createdAt,
      ],
    );
    return db.lastInsertRowId;
  }

  void update(SourceRow source) {
    db.execute(
      'UPDATE sources SET type = ?, name = ?, base_url = ?, local_path = ?, '
      'local_paths_json = ?, credential_ref = ?, remote_user_id = ?, '
      'needs_reauth = ?, enabled = ?, show_in_sidebar = ?, sort_order = ?, '
      'connections_json = ? '
      'WHERE id = ?',
      [
        source.type,
        source.name,
        source.baseUrl,
        source.localPath,
        source.localPathsJson,
        source.credentialRef,
        source.remoteUserId,
        source.needsReauth ? 1 : 0,
        source.enabled ? 1 : 0,
        source.showInSidebar ? 1 : 0,
        source.sortOrder,
        source.connectionsJson,
        source.id,
      ],
    );
  }

  /// 删除（`media_versions` / `scrape_queue` / 各类偏好靠外键级联清掉）。
  void delete(int id) => db.execute('DELETE FROM sources WHERE id = ?', [id]);

  void setNeedsReauth(int id, bool value) => db.execute(
      'UPDATE sources SET needs_reauth = ? WHERE id = ?', [value ? 1 : 0, id]);

  int count() => db.select('SELECT count(*) AS c FROM sources').first['c'] as int;

  // ---------- file_browser_preferences ----------

  FileBrowserPreferences preferences(int sourceId) {
    final rows = db.select(
        'SELECT * FROM file_browser_preferences WHERE source_id = ? LIMIT 1',
        [sourceId]);
    if (rows.isEmpty) return FileBrowserPreferences(sourceId: sourceId);
    return FileBrowserPreferences.fromRow(rows.first);
  }

  void savePreferences(FileBrowserPreferences prefs) {
    db.execute(
      'INSERT INTO file_browser_preferences (source_id, folder_view, layout, sort, sort_descending) '
      'VALUES (?, ?, ?, ?, ?) '
      'ON CONFLICT(source_id) DO UPDATE SET folder_view = excluded.folder_view, '
      'layout = excluded.layout, sort = excluded.sort, sort_descending = excluded.sort_descending',
      [
        prefs.sourceId,
        prefs.folderView ? 1 : 0,
        prefs.layout,
        prefs.sort,
        prefs.sortDescending ? 1 : 0,
      ],
    );
  }
}

/// `sources` 一行。
class SourceRow {
  const SourceRow({
    this.id,
    required this.type,
    required this.name,
    this.baseUrl,
    this.localPath,
    this.localPathsJson,
    this.credentialRef,
    this.remoteUserId,
    this.needsReauth = false,
    this.enabled = true,
    this.showInSidebar = true,
    this.sortOrder = 0,
    this.connectionsJson,
    this.createdAt,
  });

  final int? id;
  final String type;
  final String name;
  final String? baseUrl;
  final String? localPath;
  final String? localPathsJson;
  final String? credentialRef;
  final String? remoteUserId;
  final bool needsReauth;
  final bool enabled;
  final bool showInSidebar;
  final int sortOrder;

  /// 连接候选 JSON（1.1.1 `connections_json`；Plex 多地址候选与首选地址，
  /// 见 `plex_connections.dart` 的编解码）。
  final String? connectionsJson;
  final String? createdAt;

  factory SourceRow.fromRow(Row row) => SourceRow(
        id: row['id'] as int?,
        type: row['type'] as String,
        name: row['name'] as String,
        baseUrl: row['base_url'] as String?,
        localPath: row['local_path'] as String?,
        localPathsJson: row['local_paths_json'] as String?,
        credentialRef: row['credential_ref'] as String?,
        remoteUserId: row['remote_user_id'] as String?,
        needsReauth: (row['needs_reauth'] as int? ?? 0) != 0,
        enabled: (row['enabled'] as int? ?? 1) != 0,
        showInSidebar: (row['show_in_sidebar'] as int? ?? 1) != 0,
        sortOrder: (row['sort_order'] as int?) ?? 0,
        connectionsJson: row['connections_json'] as String?,
        createdAt: row['created_at'] as String?,
      );

  SourceRow copyWith(
          {int? id,
          String? credentialRef,
          String? remoteUserId,
          String? connectionsJson}) =>
      SourceRow(
        id: id ?? this.id,
        type: type,
        name: name,
        baseUrl: baseUrl,
        localPath: localPath,
        localPathsJson: localPathsJson,
        credentialRef: credentialRef ?? this.credentialRef,
        remoteUserId: remoteUserId ?? this.remoteUserId,
        needsReauth: needsReauth,
        enabled: enabled,
        showInSidebar: showInSidebar,
        sortOrder: sortOrder,
        connectionsJson: connectionsJson ?? this.connectionsJson,
        createdAt: createdAt,
      );
}

/// `file_browser_preferences` 一行。
class FileBrowserPreferences {
  const FileBrowserPreferences({
    required this.sourceId,
    this.folderView = false,
    this.layout = 'grid',
    this.sort = 'name',
    this.sortDescending = false,
  });

  final int sourceId;
  final bool folderView;
  final String layout;
  final String sort;
  final bool sortDescending;

  FileBrowserPreferences copyWith({
    bool? folderView,
    String? layout,
    String? sort,
    bool? sortDescending,
  }) =>
      FileBrowserPreferences(
        sourceId: sourceId,
        folderView: folderView ?? this.folderView,
        layout: layout ?? this.layout,
        sort: sort ?? this.sort,
        sortDescending: sortDescending ?? this.sortDescending,
      );

  factory FileBrowserPreferences.fromRow(Row row) => FileBrowserPreferences(
        sourceId: row['source_id'] as int,
        folderView: (row['folder_view'] as int? ?? 0) != 0,
        layout: (row['layout'] as String?) ?? 'grid',
        sort: (row['sort'] as String?) ?? 'name',
        sortDescending: (row['sort_descending'] as int? ?? 0) != 0,
      );
}
