import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/external_subtitles_repository.dart';
import 'package:lexinema/sources/media_source.dart';
import 'package:lexinema/state/app_state.dart';

/// 外挂字幕登记（P6 收尾：`external_subtitle_files` 接线）：
/// sidecar/手动选择经 `AppState.registerExternalSubtitle` 落表，
/// 同路径去重、`forMedia` 查询。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late AppState app;
  late int sourceRowId;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lexinema_extsub_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    app = AppState(supportDirOverride: dir);
    await app.bootstrap();
    // 外键指向 sources 表：先建一个本地源。
    await app.addSource(SourceConfig(
      id: 'local-0',
      kind: SourceKind.local,
      name: '媒体',
      address: dir.path,
    ));
    sourceRowId = app.sourceRowId('local-0')!;
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('登记 + 同路径去重 + forMedia', () {
    app.registerExternalSubtitle(
      sourceId: sourceRowId,
      remoteKey: '/media/a.mkv',
      path: '/media/a.zh.srt',
      origin: ExternalSubtitlesRepository.originSidecar,
      language: 'zh',
      title: 'a.zh.srt',
    );
    // 同路径重复登记（再次播放同一文件）不翻倍。
    app.registerExternalSubtitle(
      sourceId: sourceRowId,
      remoteKey: '/media/a.mkv',
      path: '/media/a.zh.srt',
      origin: ExternalSubtitlesRepository.originSidecar,
    );
    // 手动选择另一个文件 → origin=manual。
    app.registerExternalSubtitle(
      sourceId: sourceRowId,
      remoteKey: '/media/a.mkv',
      path: '/downloads/custom.ass',
      origin: ExternalSubtitlesRepository.originManual,
      language: '',
    );

    final list = app.externalSubtitlesFor(sourceRowId, '/media/a.mkv');
    expect(list, hasLength(2));
    expect(list.first.origin, 'sidecar');
    expect(list.first.language, 'zh');
    expect(list.last.origin, 'manual');

    // 其他媒体文件互不影响。
    expect(app.externalSubtitlesFor(sourceRowId, '/media/b.mkv'), isEmpty);

    final db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
    expect(ExternalSubtitlesRepository(db).count(), 2);
    db.close();
  });
}
