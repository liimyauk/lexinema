import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/media_repository.dart';
import 'package:lexinema/db/sources_repository.dart';
import 'package:lexinema/playback/frame_grabber_bindings.dart';
import 'package:lexinema/services/logging/app_log.dart';
import 'package:lexinema/services/video_size_backfill.dart';
import 'package:lexinema/services/video_size_probe.dart';

/// 视频尺寸回填：`versionsMissingVideoSize` → 解析目标 → 探测 →
/// `setVersionVideoSize`；两条契约错误文案（errors.txt 逐字）：
/// `Failed to resolve playback for the size probe sourceId=…` /
/// `Failed to release the size probe source`。
void main() {
  late Directory dir;
  late LexinemaDatabase db;
  late MediaRepository media;
  late int sourceId;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_size_test');
    AppLog.start(dir, clock: () => DateTime(2026, 10, 18, 12, 0, 0));
    db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
    media = MediaRepository(db);
    sourceId = SourcesRepository(db).insert(
        const SourceRow(type: 'local', name: '本地', localPath: '/media'));
  });

  tearDown(() {
    db.close();
    AppLog.instance?.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  String logText() {
    final file = File('${dir.path}/logs/lexinema-2026-10-18.log');
    return file.existsSync() ? file.readAsStringSync() : '';
  }

  int seedVersion({String remoteKey = '/media/a.mkv'}) {
    final entryId = media.insertEntry(
        const EntryRow(kind: 'movie', title: 'A'));
    final versionId = media.insertVersion(VersionRow(
      entryId: entryId,
      sourceId: sourceId,
      remoteKey: remoteKey,
    ));
    return versionId;
  }

  test('回填成功：宽高落库、目标释放', () async {
    final versionId = seedVersion();
    var released = false;
    final backfill = VideoSizeBackfill(
      media: media,
      probe: _FakeProbe(const VideoSize(width: 1920, height: 1080)),
      resolve: (sourceId, key) async => SizeProbeTarget(
        url: 'file:///a.mkv',
        release: () async => released = true,
      ),
    );
    final filled = await backfill.runOnce();
    expect(filled, 1);
    expect(media.versionById(versionId)!.width, 1920);
    expect(media.versionById(versionId)!.height, 1080);
    expect(released, isTrue);
    expect(media.versionsMissingVideoSize(), isEmpty);
  });

  test('解析失败：契约文案逐字 + 不回填', () async {
    seedVersion();
    final backfill = VideoSizeBackfill(
      media: media,
      probe: _FakeProbe(null),
      resolve: (sourceId, key) async => null,
    );
    expect(await backfill.runOnce(), 0);
    expect(
      logText(),
      contains(
          'Failed to resolve playback for the size probe sourceId=$sourceId'),
    );
    expect(media.versionsMissingVideoSize(), hasLength(1));
  });

  test('探测失败（库缺失/打不开）：静默跳过；释放失败落契约文案', () async {
    seedVersion();
    final backfill = VideoSizeBackfill(
      media: media,
      probe: _FakeProbe(null),
      resolve: (sourceId, key) async => SizeProbeTarget(
        url: 'file:///a.mkv',
        release: () async => throw Exception('boom'),
      ),
    );
    expect(await backfill.runOnce(), 0);
    expect(logText(), contains('Failed to release the size probe source'));
  });

  test('FfmpegVideoSizeProbe：真库环境实测（无框架/样例自动跳过）', () async {
    const frameworkPath =
        '../analysis/Lexinema.app/Contents/Frameworks/lexinema_frame_grabber.framework'
        '/lexinema_frame_grabber';
    final sample = File('/Users/liimyauk/Movies/lexinema_sample.mp4');
    if (!sample.existsSync() || !File(frameworkPath).existsSync()) return;
    // 框架的 @rpath 依赖（Avcodec 等）需要取证环境的
    // DYLD_FALLBACK_FRAMEWORK_PATH；加载不了就跳过实测段。
    try {
      FrameGrabberLibrary.open(frameworkPath: frameworkPath);
    } catch (_) {
      return;
    }
    final size = await FfmpegVideoSizeProbe(frameworkPath: frameworkPath)
        .probe(sample.path);
    expect(size, isNotNull);
    expect(size!.width, 1280);
    expect(size.height, 854);
  });
}

class _FakeProbe implements VideoSizeProbe {
  const _FakeProbe(this.result);
  final VideoSize? result;

  @override
  Future<VideoSize?> probe(String pathOrUrl,
          {Map<String, String> headers = const {}}) async =>
      result;
}
