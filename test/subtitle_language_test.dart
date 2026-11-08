import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/sources_repository.dart';
import 'package:lexinema/db/subtitle_track_languages_repository.dart';
import 'package:lexinema/learning/embedded_subtitle_reader.dart';
import 'package:lexinema/learning/subtitle_language.dart';
import 'package:lexinema/playback/frame_grabber_bindings.dart';
import 'package:lexinema/services/language_detector_channel.dart';
import 'package:lexinema/services/logging/app_log.dart';

import 'support/matroska_builder.dart';

/// 假检测器：按文本脚本判断（中文 → zh-CN，其余 → en），统计调用次数。
class _FakeDetector extends LanguageDetectorChannel {
  _FakeDetector();

  int calls = 0;
  final List<String> seen = [];

  @override
  Future<String?> detect(String text) async {
    calls++;
    seen.add(text);
    return text.contains(RegExp(r'[\u4e00-\u9fff]')) ? 'zh-CN' : 'en';
  }
}

/// 假原生库：返回固定 ASS 文本（只看选中的 track 字段）。
class _FakeLibrary implements FrameGrabberLibrary {
  @override
  String? subtitleExtract(String path, String? headers, int trackIndex,
      int timeoutMs, ffi.Pointer<ffi.Int32> outError) {
    outError.value = 0;
    return 'Dialogue: 0,0:00:00.00,0:00:02.00,Default,,0,0,0,,line one\n';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError(
      invocation.memberName.toString());
}

void main() {
  late Directory dir;
  late Directory media;
  late LexinemaDatabase db;
  late int sourceId;
  late SubtitleTrackLanguagesRepository cache;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('vz_sub_lang_test');
    media = Directory.systemTemp.createTempSync('vz_sub_lang_media');
    AppLog.start(dir, clock: () => DateTime(2026, 10, 18, 20, 30, 0, 0));
    db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
    sourceId = SourcesRepository(db).insert(const SourceRow(
      type: 'local',
      name: 'Movies',
      localPath: '/tmp/Movies',
    ));
    cache = SubtitleTrackLanguagesRepository(db);
  });

  tearDown(() async {
    AppLog.instance?.dispose();
    db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    if (media.existsSync()) media.deleteSync(recursive: true);
  });

  String logText() {
    final file = File('${dir.path}/logs/lexinema-2026-10-18.log');
    return file.existsSync() ? file.readAsStringSync() : '';
  }

  /// 两条**没有语言标签**的内封轨：轨 1 中文、轨 2 英文。
  Future<MkvSubtitleIndex> buildTwoTrackMkv() async {
    final file = await writeMatroska('${media.path}/multi.mkv', [
      MkvTrackSpec(number: 1, codecId: 'S_TEXT/UTF8', cues: const [
        (0, '这是一个中文字幕。'),
        (2000, '知识就是力量。'),
      ]),
      MkvTrackSpec(number: 2, codecId: 'S_TEXT/UTF8', cues: const [
        (0, 'The quick brown fox jumps over the lazy dog.'),
        (2000, 'Knowledge is power.'),
      ]),
    ]);
    return MkvSubtitleIndex.open(file.path);
  }

  test('检测 → 落缓存 → 日志（Detected / Learning plan refined）', () async {
    final index = await buildTwoTrackMkv();
    final detector = _FakeDetector();
    final result = await detectSubtitleTrackLanguages(
      index: index,
      detector: detector,
      cache: cache,
      sourceId: sourceId,
      remoteKey: 'multi.mkv',
      learningEnabled: true,
    );

    expect(result.byTrackNumber[1], ['zh-CN']);
    expect(result.byTrackNumber[2], ['en']);
    expect(result.detectedCount, 2);
    expect(result.remainingCount, 0);
    expect(detector.calls, 2);
    // 缓存：前缀 embedded:<轨号>，避免与 media_kit track.id 撞键。
    expect(cache.languages(sourceId, 'multi.mkv', embeddedTrackKey(1)),
        ['zh-CN']);
    expect(cache.languages(sourceId, 'multi.mkv', embeddedTrackKey(2)), ['en']);
    expect(cache.count(), 2);

    final log = logText();
    expect(log, contains('[lexinema.learning]'));
    expect(log, contains('Detected subtitle languages'));
    expect(log, contains('Learning plan refined after language detection'));
  });

  test('第二次命中缓存，不再调检测器', () async {
    final index = await buildTwoTrackMkv();
    final detector = _FakeDetector();
    await detectSubtitleTrackLanguages(
      index: index,
      detector: detector,
      cache: cache,
      sourceId: sourceId,
      remoteKey: 'multi.mkv',
    );
    final firstCalls = detector.calls;
    final again = await detectSubtitleTrackLanguages(
      index: index,
      detector: detector,
      cache: cache,
      sourceId: sourceId,
      remoteKey: 'multi.mkv',
      learningEnabled: true,
    );
    expect(detector.calls, firstCalls);
    expect(again.byTrackNumber[1], ['zh-CN']);
    expect(again.byTrackNumber[2], ['en']);
    expect(again.detectedCount, 0);
    expect(again.hadKnownLanguages, isTrue);
  });

  test('已有语言标签的轨不采样检测', () async {
    final file = await writeMatroska('${media.path}/tagged.mkv', [
      MkvTrackSpec(
          number: 1,
          codecId: 'S_TEXT/UTF8',
          language: 'eng',
          cues: const [(0, 'English line')]),
      MkvTrackSpec(number: 2, codecId: 'S_TEXT/UTF8', cues: const [
        (0, '这是中文轨'),
      ]),
    ]);
    final index = await MkvSubtitleIndex.open(file.path);
    final detector = _FakeDetector();
    final result = await detectSubtitleTrackLanguages(
      index: index,
      detector: detector,
      cache: cache,
      sourceId: sourceId,
      remoteKey: 'tagged.mkv',
      learningEnabled: true,
    );
    expect(result.byTrackNumber[1], ['en']);
    expect(result.byTrackNumber[2], ['zh-CN']);
    expect(detector.calls, 1); // 只检测没有标签的轨 2
    expect(result.hadKnownLanguages, isTrue);
    // 有轨已有标签时是 "remaining" 文案。
    expect(logText(), contains(
        'Learning plan refined after remaining language detection'));
  });

  test('学习条选轨：偏好 en 时选检测出的英文轨（轨 2）', () async {
    final index = await buildTwoTrackMkv();
    final detector = _FakeDetector();
    final result = await detectSubtitleTrackLanguages(
      index: index,
      detector: detector,
      cache: cache,
      sourceId: sourceId,
      remoteKey: 'multi.mkv',
    );
    final reader = EmbeddedSubtitleReader(library: _FakeLibrary());
    final cues = await reader.read(
      '${media.path}/multi.mkv',
      preferredLanguage: 'en',
      resolveTrackLanguages: (_) async => result.byTrackNumber,
    );
    expect(cues.track.trackNumber, 2);
    expect(cues.cues, hasLength(1));
  });

  test('无检测结果时退回第一条（保持既有行为）', () async {
    final file = await writeMatroska('${media.path}/plain.mkv', [
      MkvTrackSpec(number: 1, codecId: 'S_TEXT/UTF8', cues: const [
        (0, '第一条轨'),
      ]),
      MkvTrackSpec(number: 2, codecId: 'S_TEXT/UTF8', cues: const [
        (0, '第二条轨'),
      ]),
    ]);
    final reader = EmbeddedSubtitleReader(library: _FakeLibrary());
    final cues = await reader.read(file.path, preferredLanguage: 'en');
    expect(cues.track.trackNumber, 1);
  });
}
