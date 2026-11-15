import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/db/danmaku_selections_repository.dart';
import 'package:lexinema/db/database.dart';

/// `danmaku_selections`（原版 1.2.0 新增表）的读写契约：
///
/// * 主键 `(source_id, remote_key)` —— 同一媒体重复选择是**覆盖**，不是追加；
/// * `offset_ms` 单独可改（原版「弹幕偏移」面板）；
/// * `sources` 行被删时级联删除选集（`ON DELETE CASCADE`）；
/// * 删除/偏移失败各落原版契约日志，仓储层返回 false 交调用方。
void main() {
  late Directory dir;
  late LexinemaDatabase db;
  late DanmakuSelectionsRepository repo;
  late int sourceId;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_danmaku_sel_test');
    db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
    repo = DanmakuSelectionsRepository(db);
    db.execute(
        "INSERT INTO sources (type, name) VALUES ('local', '本地电影')");
    sourceId = db.lastInsertRowId;
  });

  tearDown(() {
    db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('表结构：kind/api_id/episode_id/local_path/offset_ms 齐备', () {
    final columns = db
        .select('PRAGMA table_info(danmaku_selections)')
        .map((row) => row['name'] as String)
        .toList();
    expect(columns, <String>[
      'source_id',
      'remote_key',
      'kind',
      'api_id',
      'episode_id',
      'title',
      'local_path',
      'offset_ms',
      'updated_at',
    ]);
    // 索引由迁移建出（驱动按媒体查询）。
    expect(
      db.select(
          "SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = 'danmaku_selections_item'"),
      isNotEmpty,
    );
  });

  test('远端选集：写入后可读回，字段逐项对齐', () {
    final ok = repo.save(DanmakuSelection(
      sourceId: sourceId,
      remoteKey: 'ep01.mkv',
      kind: DanmakuSelectionKind.episode,
      title: '某番 · 第1话',
      apiId: 'https://api.dandanplay.net',
      episodeId: 1024,
      offsetMs: 500,
    ));
    expect(ok, isTrue);

    final row = repo.forMedia(sourceId, 'ep01.mkv')!;
    expect(row.kind, DanmakuSelectionKind.episode);
    expect(row.title, '某番 · 第1话');
    expect(row.apiId, 'https://api.dandanplay.net');
    expect(row.episodeId, 1024);
    expect(row.localPath, isNull);
    expect(row.offsetMs, 500);
    expect(row.isRemote, isTrue);
    expect(row.updatedAt, isNotNull);
  });

  test('本地选集：local_path 落库，kind=local', () {
    repo.save(DanmakuSelection(
      sourceId: sourceId,
      remoteKey: 'movie.mkv',
      kind: DanmakuSelectionKind.local,
      title: 'danmaku.xml',
      localPath: '/tmp/danmaku.xml',
    ));
    final row = repo.forMedia(sourceId, 'movie.mkv')!;
    expect(row.kind, DanmakuSelectionKind.local);
    expect(row.localPath, '/tmp/danmaku.xml');
    expect(row.isRemote, isFalse);
  });

  test('重复选择是覆盖（主键冲突 upsert），不追加行', () {
    repo.save(DanmakuSelection(
      sourceId: sourceId,
      remoteKey: 'ep02.mkv',
      kind: DanmakuSelectionKind.episode,
      title: '旧的',
      episodeId: 1,
    ));
    repo.save(DanmakuSelection(
      sourceId: sourceId,
      remoteKey: 'ep02.mkv',
      kind: DanmakuSelectionKind.episode,
      title: '新的',
      episodeId: 2,
      offsetMs: -300,
    ));
    expect(repo.count(), 1);
    final row = repo.forMedia(sourceId, 'ep02.mkv')!;
    expect(row.title, '新的');
    expect(row.episodeId, 2);
    expect(row.offsetMs, -300);
  });

  test('偏移单独更新：只改 offset_ms，其余字段保留', () {
    repo.save(DanmakuSelection(
      sourceId: sourceId,
      remoteKey: 'ep03.mkv',
      kind: DanmakuSelectionKind.episode,
      title: '第3话',
      episodeId: 3,
    ));
    expect(repo.saveOffset(sourceId, 'ep03.mkv', 1200), isTrue);
    final row = repo.forMedia(sourceId, 'ep03.mkv')!;
    expect(row.offsetMs, 1200);
    expect(row.title, '第3话');
    expect(row.episodeId, 3);
    // 目标行不存在 → false（调用方落 `Failed to save danmaku offset`）。
    expect(repo.saveOffset(sourceId, 'nope.mkv', 100), isFalse);
  });

  test('删除选集：行消失、其余媒体的选集不受影响', () {
    for (final key in <String>['a.mkv', 'b.mkv']) {
      repo.save(DanmakuSelection(
        sourceId: sourceId,
        remoteKey: key,
        kind: DanmakuSelectionKind.manual,
        title: key,
      ));
    }
    expect(repo.remove(sourceId, 'a.mkv'), isTrue);
    expect(repo.forMedia(sourceId, 'a.mkv'), isNull);
    expect(repo.forMedia(sourceId, 'b.mkv'), isNotNull);
    // 再删同一行 → false（调用方落 `Failed to remove danmaku selection`）。
    expect(repo.remove(sourceId, 'a.mkv'), isFalse);
  });

  test('删源级联删除选集（ON DELETE CASCADE）', () {
    repo.save(DanmakuSelection(
      sourceId: sourceId,
      remoteKey: 'c.mkv',
      kind: DanmakuSelectionKind.manual,
      title: 'c',
    ));
    expect(repo.count(), 1);
    db.execute('DELETE FROM sources WHERE id = ?', [sourceId]);
    expect(repo.count(), 0);
  });

  test('不同源同一 remote_key 互不覆盖（主键是二元组）', () {
    db.execute("INSERT INTO sources (type, name) VALUES ('smb', 'NAS')");
    final other = db.lastInsertRowId;
    repo.save(DanmakuSelection(
      sourceId: sourceId,
      remoteKey: 'same.mkv',
      kind: DanmakuSelectionKind.manual,
      title: '源一',
    ));
    repo.save(DanmakuSelection(
      sourceId: other,
      remoteKey: 'same.mkv',
      kind: DanmakuSelectionKind.manual,
      title: '源二',
    ));
    expect(repo.count(), 2);
    expect(repo.forMedia(sourceId, 'same.mkv')!.title, '源一');
    expect(repo.forMedia(other, 'same.mkv')!.title, '源二');
  });

  test('kind wire 值与原版枚举名一致；未知值回落 manual', () {
    for (final kind in DanmakuSelectionKind.values) {
      expect(kind.wire, kind.name);
      expect(DanmakuSelectionKind.fromWire(kind.name), kind);
    }
    expect(DanmakuSelectionKind.fromWire('episode'), DanmakuSelectionKind.episode);
    expect(DanmakuSelectionKind.fromWire('local'), DanmakuSelectionKind.local);
    expect(DanmakuSelectionKind.fromWire('bogus'),
        DanmakuSelectionKind.manual);
  });
}
