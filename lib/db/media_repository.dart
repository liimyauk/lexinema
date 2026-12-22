import 'package:sqlite3/sqlite3.dart';

import 'database.dart';

/// `media_entries` / `media_versions` / `user_data` 三表的读写 —— 对应原版
/// `db/media_repository.dart`。
///
/// * `entry`：片/剧/集（`kind` + 可选 tmdb/imdb + 父子关系）。
/// * `version`：同一个 entry 在某个 source 上的具体文件（宽高/大小/etag）。
/// * `user_data`：观看位置/已看/收藏/播放次数（服务端进度合并的本地落点）。
class MediaRepository {
  MediaRepository(this.db);

  final LexinemaDatabase db;

  // ---------- entries ----------

  EntryRow? entryById(int id) {
    final rows =
        db.select('SELECT * FROM media_entries WHERE id = ? LIMIT 1', [id]);
    return rows.isEmpty ? null : EntryRow.fromRow(rows.first);
  }

  EntryRow? entryByTmdb(String tmdbId) {
    final rows = db.select(
        'SELECT * FROM media_entries WHERE tmdb_id = ? LIMIT 1', [tmdbId]);
    return rows.isEmpty ? null : EntryRow.fromRow(rows.first);
  }

  int insertEntry(EntryRow entry) {
    db.execute(
      'INSERT INTO media_entries (kind, tmdb_id, imdb_id, title, year, '
      'community_rating, overview, poster_ref, backdrop_ref, people_json, '
      'parent_entry_id, index_number, runtime_ms, added_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, COALESCE(?, CURRENT_TIMESTAMP))',
      [
        entry.kind,
        entry.tmdbId,
        entry.imdbId,
        entry.title,
        entry.year,
        entry.communityRating,
        entry.overview,
        entry.posterRef,
        entry.backdropRef,
        entry.peopleJson,
        entry.parentEntryId,
        entry.indexNumber,
        entry.runtimeMs,
        entry.addedAt,
      ],
    );
    return db.lastInsertRowId;
  }

  void updateEntryMetadata(
    int id, {
    String? title,
    int? year,
    double? communityRating,
    String? overview,
    String? posterRef,
    String? backdropRef,
    String? peopleJson,
    int? runtimeMs,
  }) =>
      db.execute(
        'UPDATE media_entries SET title = COALESCE(?, title), year = COALESCE(?, year), '
        'community_rating = COALESCE(?, community_rating), overview = COALESCE(?, overview), '
        'poster_ref = COALESCE(?, poster_ref), backdrop_ref = COALESCE(?, backdrop_ref), '
        'people_json = COALESCE(?, people_json), runtime_ms = COALESCE(?, runtime_ms) WHERE id = ?',
        [title, year, communityRating, overview, posterRef, backdropRef, peopleJson, runtimeMs, id],
      );

  /// 最近添加（视频页「最近添加」）。
  List<EntryRow> recentlyAdded({int limit = 60}) => db
      .select(
          'SELECT * FROM media_entries ORDER BY added_at DESC, id DESC LIMIT ?',
          [limit])
      .map(EntryRow.fromRow)
      .toList();

  List<EntryRow> children(int parentId) => db
      .select(
          'SELECT * FROM media_entries WHERE parent_entry_id = ? ORDER BY index_number ASC, id ASC',
          [parentId])
      .map(EntryRow.fromRow)
      .toList();

  int entryCount() =>
      db.select('SELECT count(*) AS c FROM media_entries').first['c'] as int;

  // ---------- versions ----------

  int insertVersion(VersionRow version) {
    db.execute(
      'INSERT INTO media_versions (entry_id, source_id, remote_key, container, '
      'width, height, file_size, file_modified_at, file_etag, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, COALESCE(?, CURRENT_TIMESTAMP))',
      [
        version.entryId,
        version.sourceId,
        version.remoteKey,
        version.container,
        version.width,
        version.height,
        version.fileSize,
        version.fileModifiedAt,
        version.fileEtag,
        version.updatedAt,
      ],
    );
    return db.lastInsertRowId;
  }

  /// `media_versions_lookup` 是 unique(source_id, remote_key)：存在的版本做更新。
  /// 返回版本行 id（P7 播放落库要用）。
  int upsertVersion(VersionRow version) {
    final rows = db.select(
        'SELECT id FROM media_versions WHERE source_id = ? AND remote_key = ? LIMIT 1',
        [version.sourceId, version.remoteKey]);
    if (rows.isEmpty) {
      return insertVersion(version);
    }
    final id = rows.first['id'] as int;
    db.execute(
      'UPDATE media_versions SET entry_id = ?, container = ?, width = ?, height = ?, '
      'file_size = ?, file_modified_at = ?, file_etag = ?, updated_at = COALESCE(?, CURRENT_TIMESTAMP) '
      'WHERE id = ?',
      [
        version.entryId,
        version.container,
        version.width,
        version.height,
        version.fileSize,
        version.fileModifiedAt,
        version.fileEtag,
        version.updatedAt,
        id,
      ],
    );
    return id;
  }

  VersionRow? versionFor(int sourceId, String remoteKey) {
    final rows = db.select(
        'SELECT * FROM media_versions WHERE source_id = ? AND remote_key = ? LIMIT 1',
        [sourceId, remoteKey]);
    return rows.isEmpty ? null : VersionRow.fromRow(rows.first);
  }

  /// 视频尺寸回填（原版 `services/video_size_backfill.dart` 用）。
  void setVersionSize(int versionId, {int? width, int? height}) => db.execute(
      'UPDATE media_versions SET width = ?, height = ? WHERE id = ?',
      [width, height, versionId]);

  /// 缺宽高的版本（尺寸回填的输入；`versionsMissingVideoSize` AOT 词）。
  List<VersionRow> versionsMissingVideoSize({int limit = 20}) => db
      .select(
          'SELECT * FROM media_versions WHERE width IS NULL OR height IS NULL '
          'ORDER BY updated_at ASC LIMIT ?',
          [limit])
      .map(VersionRow.fromRow)
      .toList();

  // ---------- 库视图（刮削结果 → 播放卡片） ----------

  /// 库视图：顶层条目（movie/series/无父兜底条目）或「看剧中」的条目。
  ///
  /// * 默认（`topLevelOnly`）：电影/兜底条目自带版本；剧集行通过
  ///   `EXISTS`（剧→季→集 的版本）入选，version 各列为 null（播放时展开）。
  /// * `watching`：有进度未看完的条目（电影/集；剧集行自身无 user_data，
  ///     天然不命中）。
  /// * `favorite`：收藏（`user_data.favorite = 1`）的条目，不限顶层——
  ///   P7 收藏页/视频页「收藏」都以这里为数据源。
  List<LibraryEntryRow> libraryRows({
    bool topLevelOnly = true,
    bool watching = false,
    bool favorite = false,
    int limit = 500,
  }) {
    final String where;
    if (watching) {
      where = 'u.position_ms > 0 AND u.played = 0';
    } else if (favorite) {
      where = 'u.favorite = 1';
    } else if (topLevelOnly) {
      where = "(e.kind IN ('movie','series') OR e.parent_entry_id IS NULL) "
          'AND (v.id IS NOT NULL OR EXISTS (SELECT 1 FROM media_versions vv '
          'JOIN media_entries ep ON ep.id = vv.entry_id WHERE ep.parent_entry_id = e.id) '
          'OR EXISTS (SELECT 1 FROM media_versions vv '
          'JOIN media_entries ep ON ep.id = vv.entry_id '
          'JOIN media_entries se ON se.id = ep.parent_entry_id '
          'WHERE se.parent_entry_id = e.id))';
    } else {
      where = '1 = 1';
    }
    return db
        .select(
          'SELECT e.id AS entry_id, e.kind, e.tmdb_id, e.title, e.year, '
          'e.community_rating, e.overview, e.poster_ref, e.parent_entry_id, '
          'e.index_number, e.added_at, v.id AS version_id, v.source_id, '
          'v.remote_key, v.width, v.height, '
          'COALESCE(u.position_ms, 0) AS position_ms, '
          'COALESCE(u.played, 0) AS played '
          'FROM media_entries e '
          'LEFT JOIN media_versions v ON v.entry_id = e.id '
          'LEFT JOIN user_data u ON u.entry_id = e.id '
          'WHERE $where '
          'ORDER BY e.added_at DESC, e.id DESC LIMIT ?',
          [limit],
        )
        .map(LibraryEntryRow.fromRow)
        .toList();
  }

  /// 一部剧（或季）下的全部集版本（按季/集序），供播放展开。
  List<VersionRow> episodeVersionsOf(int seriesEntryId) => db
      .select(
        'SELECT v.* FROM media_versions v '
        'JOIN media_entries ep ON ep.id = v.entry_id '
        'WHERE ep.kind = \'episode\' AND ('
        '  ep.parent_entry_id = ? '
        '  OR ep.parent_entry_id IN (SELECT id FROM media_entries WHERE parent_entry_id = ?)'
        ') ORDER BY ep.parent_entry_id ASC, ep.index_number ASC, ep.id ASC',
        [seriesEntryId, seriesEntryId],
      )
      .map(VersionRow.fromRow)
      .toList();

  /// 一次联表查出剧集播放队列所需字段（避免循环内 N+1 查 entry / user_data）。
  List<LibraryEntryRow> episodePlaybackRowsOf(int seriesEntryId) => db
      .select(
        'SELECT ep.id AS entry_id, ep.kind, ep.tmdb_id, ep.title, ep.year, '
        'ep.community_rating, ep.overview, ep.poster_ref, ep.parent_entry_id, '
        'ep.index_number, ep.added_at, v.id AS version_id, v.source_id, '
        'v.remote_key, v.width, v.height, '
        'COALESCE(u.position_ms, 0) AS position_ms, '
        'COALESCE(u.played, 0) AS played '
        'FROM media_versions v '
        'JOIN media_entries ep ON ep.id = v.entry_id '
        'LEFT JOIN user_data u ON u.entry_id = ep.id '
        'WHERE ep.kind = \'episode\' AND ('
        '  ep.parent_entry_id = ? '
        '  OR ep.parent_entry_id IN (SELECT id FROM media_entries WHERE parent_entry_id = ?)'
        ') ORDER BY ep.parent_entry_id ASC, ep.index_number ASC, ep.id ASC',
        [seriesEntryId, seriesEntryId],
      )
      .map(LibraryEntryRow.fromRow)
      .toList();

  /// 播放进度落库（本地续播）：`db:<versionId>` 队列键由此查 entry。
  VersionRow? versionById(int versionId) {
    final rows =
        db.select('SELECT * FROM media_versions WHERE id = ? LIMIT 1', [versionId]);
    return rows.isEmpty ? null : VersionRow.fromRow(rows.first);
  }

  /// 记录某个版本的位置/播完（`user_data` 本地续播的写入口）。
  void recordVersionPosition(int versionId, int positionMs,
      {required bool finished}) {
    final version = versionById(versionId);
    if (version == null) return;
    if (finished) {
      recordPlayed(version.entryId);
    } else {
      recordPosition(version.entryId, positionMs);
    }
  }

  // ---------- user_data ----------

  UserData userData(int entryId) {
    final rows =
        db.select('SELECT * FROM user_data WHERE entry_id = ? LIMIT 1', [entryId]);
    if (rows.isEmpty) return UserData(entryId: entryId);
    return UserData.fromRow(rows.first);
  }

  /// 记录播放位置（断点续播）。
  void recordPosition(int entryId, int positionMs) => db.execute(
        'INSERT INTO user_data (entry_id, position_ms, updated_at) VALUES (?, ?, CURRENT_TIMESTAMP) '
        'ON CONFLICT(entry_id) DO UPDATE SET position_ms = excluded.position_ms, '
        'updated_at = CURRENT_TIMESTAMP',
        [entryId, positionMs],
      );

  /// 播放结束：位置清零、已看 +1、播放次数 +1。
  void recordPlayed(int entryId) => db.execute(
        'INSERT INTO user_data (entry_id, position_ms, played, play_count, updated_at) '
        'VALUES (?, 0, 1, 1, CURRENT_TIMESTAMP) '
        'ON CONFLICT(entry_id) DO UPDATE SET position_ms = 0, played = 1, '
        'play_count = play_count + 1, updated_at = CURRENT_TIMESTAMP',
        [entryId],
      );

  void setFavorite(int entryId, bool favorite) => db.execute(
        'INSERT INTO user_data (entry_id, favorite, updated_at) VALUES (?, ?, CURRENT_TIMESTAMP) '
        'ON CONFLICT(entry_id) DO UPDATE SET favorite = excluded.favorite, '
        'updated_at = CURRENT_TIMESTAMP',
        [entryId, favorite ? 1 : 0],
      );

  /// 标记 / 取消「已看」（不改播放次数；服务端 `setPlayed(false)` 落这里）。
  void setPlayedFlag(int entryId, bool played) => db.execute(
        'INSERT INTO user_data (entry_id, played, updated_at) VALUES (?, ?, CURRENT_TIMESTAMP) '
        'ON CONFLICT(entry_id) DO UPDATE SET played = excluded.played, '
        'updated_at = CURRENT_TIMESTAMP',
        [entryId, played ? 1 : 0],
      );

  List<UserData> playedEntries({int limit = 100}) => db
      .select(
          'SELECT * FROM user_data WHERE played = 1 ORDER BY updated_at DESC LIMIT ?',
          [limit])
      .map(UserData.fromRow)
      .toList();
}

/// `media_entries` 一行。
class EntryRow {
  const EntryRow({
    this.id,
    required this.kind,
    this.tmdbId,
    this.imdbId,
    required this.title,
    this.year,
    this.communityRating,
    this.overview,
    this.posterRef,
    this.backdropRef,
    this.peopleJson,
    this.parentEntryId,
    this.indexNumber,
    this.runtimeMs,
    this.addedAt,
  });

  final int? id;
  final String kind;
  final String? tmdbId;
  final String? imdbId;
  final String title;
  final int? year;
  final double? communityRating;
  final String? overview;
  final String? posterRef;
  final String? backdropRef;
  final String? peopleJson;
  final int? parentEntryId;
  final int? indexNumber;
  final int? runtimeMs;
  final String? addedAt;

  factory EntryRow.fromRow(Row row) => EntryRow(
        id: row['id'] as int?,
        kind: row['kind'] as String,
        tmdbId: row['tmdb_id'] as String?,
        imdbId: row['imdb_id'] as String?,
        title: row['title'] as String,
        year: row['year'] as int?,
        communityRating: (row['community_rating'] as num?)?.toDouble(),
        overview: row['overview'] as String?,
        posterRef: row['poster_ref'] as String?,
        backdropRef: row['backdrop_ref'] as String?,
        peopleJson: row['people_json'] as String?,
        parentEntryId: row['parent_entry_id'] as int?,
        indexNumber: row['index_number'] as int?,
        runtimeMs: row['runtime_ms'] as int?,
        addedAt: row['added_at'] as String?,
      );
}

/// `media_versions` 一行。
class VersionRow {
  const VersionRow({
    this.id,
    required this.entryId,
    required this.sourceId,
    required this.remoteKey,
    this.container,
    this.width,
    this.height,
    this.fileSize,
    this.fileModifiedAt,
    this.fileEtag,
    this.updatedAt,
  });

  final int? id;
  final int entryId;
  final int sourceId;
  final String remoteKey;
  final String? container;
  final int? width;
  final int? height;
  final int? fileSize;
  final String? fileModifiedAt;
  final String? fileEtag;
  final String? updatedAt;

  factory VersionRow.fromRow(Row row) => VersionRow(
        id: row['id'] as int?,
        entryId: row['entry_id'] as int,
        sourceId: row['source_id'] as int,
        remoteKey: row['remote_key'] as String,
        container: row['container'] as String?,
        width: row['width'] as int?,
        height: row['height'] as int?,
        fileSize: row['file_size'] as int?,
        fileModifiedAt: row['file_modified_at'] as String?,
        fileEtag: row['file_etag'] as String?,
        updatedAt: row['updated_at'] as String?,
      );
}

/// `libraryRows()` 的一行：条目 + 版本 + 观看状态。
class LibraryEntryRow {
  const LibraryEntryRow({
    required this.entryId,
    required this.kind,
    this.tmdbId,
    required this.title,
    this.year,
    this.rating,
    this.overview,
    this.posterRef,
    this.parentEntryId,
    this.indexNumber,
    this.addedAt,
    required this.versionId,
    required this.sourceId,
    required this.remoteKey,
    this.width,
    this.height,
    this.positionMs = 0,
    this.played = false,
  });

  final int entryId;
  final String kind;
  final String? tmdbId;
  final String title;
  final int? year;
  final double? rating;
  final String? overview;
  final String? posterRef;
  final int? parentEntryId;
  final int? indexNumber;
  final String? addedAt;

  /// 剧集行无自有版本（版本在集上），三列可为 null。
  final int? versionId;
  final int? sourceId;
  final String? remoteKey;
  final int? width;
  final int? height;
  final int positionMs;
  final bool played;

  factory LibraryEntryRow.fromRow(Row row) => LibraryEntryRow(
        entryId: row['entry_id'] as int,
        kind: row['kind'] as String,
        tmdbId: row['tmdb_id'] as String?,
        title: row['title'] as String,
        year: row['year'] as int?,
        rating: (row['community_rating'] as num?)?.toDouble(),
        overview: row['overview'] as String?,
        posterRef: row['poster_ref'] as String?,
        parentEntryId: row['parent_entry_id'] as int?,
        indexNumber: row['index_number'] as int?,
        addedAt: row['added_at'] as String?,
        versionId: row['version_id'] as int?,
        sourceId: row['source_id'] as int?,
        remoteKey: row['remote_key'] as String?,
        width: row['width'] as int?,
        height: row['height'] as int?,
        positionMs: (row['position_ms'] as int?) ?? 0,
        played: (row['played'] as int? ?? 0) != 0,
      );
}

/// `user_data` 一行。
class UserData {
  const UserData({
    required this.entryId,
    this.positionMs = 0,
    this.played = false,
    this.favorite = false,
    this.playCount = 0,
    this.updatedAt,
  });

  final int entryId;
  final int positionMs;
  final bool played;
  final bool favorite;
  final int playCount;
  final String? updatedAt;

  factory UserData.fromRow(Row row) => UserData(
        entryId: row['entry_id'] as int,
        positionMs: (row['position_ms'] as int?) ?? 0,
        played: (row['played'] as int? ?? 0) != 0,
        favorite: (row['favorite'] as int? ?? 0) != 0,
        playCount: (row['play_count'] as int?) ?? 0,
        updatedAt: row['updated_at'] as String?,
      );
}
