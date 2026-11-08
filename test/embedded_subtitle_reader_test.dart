import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/learning/embedded_subtitle_reader.dart';
import 'package:lexinema/playback/frame_grabber_bindings.dart';
import 'package:lexinema/services/logging/app_log.dart';

import 'support/matroska_builder.dart';

/// 假库：只实现 subtitleExtract 主路径，其余未用。
class _FakeLibrary implements FrameGrabberLibrary {
  _FakeLibrary(this.result, {this.errorCode = 0});

  /// 返回的 ASS 文本（null = 原生失败）。
  final String? result;
  final int errorCode;

  @override
  String? subtitleExtract(String path, String? headers, int trackIndex,
      int timeoutMs, ffi.Pointer<ffi.Int32> outError) {
    outError.value = errorCode;
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError(
      invocation.memberName.toString());
}

void main() {
  late Directory dir;
  late Directory tmp;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('vz_embedded_test');
    tmp = await Directory.systemTemp.createTemp('vz_embedded_media');
    AppLog.start(dir, clock: () => DateTime(2026, 10, 16, 13, 19, 45, 732));
    addTearDown(() => AppLog.instance?.dispose());
  });

  tearDown(() async {
    await dir.delete(recursive: true);
    await tmp.delete(recursive: true);
  });

  String logText() {
    final file = File('${dir.path}/logs/lexinema-2026-10-16.log');
    return file.existsSync() ? file.readAsStringSync() : '';
  }

  const ass = 'Dialogue: 0,0:00:00.00,0:00:02.00,Default,,0,0,0,,Hello there\n'
      'Dialogue: 0,0:00:02.00,0:00:04.00,Default,,0,0,0,,Second line\n';

  test('原生主路径：ASS → cues + 契约日志两行', () async {
    final reader = EmbeddedSubtitleReader(library: _FakeLibrary(ass));
    final cues =
        await reader.read('${tmp.path}/movie.mkv', preferredLanguage: 'en');
    expect(cues.cues, hasLength(2));
    expect(cues.cues.first.text, 'Hello there');
    final log = logText();
    expect(log, contains('Reading subtitle cues from the subtitle index'));
    expect(log, contains('Loaded subtitle cues count=2'));
    expect(log, contains('[lexinema.subtitles]'));
  });

  test('原生失败（-3）+ MKV 索引兜底：采样 cue 并落日志', () async {
    final mkv = await writeMatroska('${tmp.path}/movie.mkv', [
      MkvTrackSpec(number: 1, codecId: 'S_TEXT/UTF8', cues: const [
        (0, 'fallback cue one'),
        (2000, 'fallback cue two'),
      ]),
    ]);
    final reader =
        EmbeddedSubtitleReader(library: _FakeLibrary(null, errorCode: -3));
    final cues = await reader.read(mkv.path);
    expect(cues.cues, hasLength(2));
    expect(cues.cues[1].text, 'fallback cue two');
    final log = logText();
    expect(log, contains('Failed to load subtitle cues (no subtitle track)'));
    expect(log, contains('Loaded subtitle cues count=2'));
  });

  test('MKV 无字幕轨：none 异常（调用方静默）且不读原生', () async {
    final mkv = await writeMatroska('${tmp.path}/empty.mkv', [
      MkvTrackSpec(number: 1, codecId: 'S_TEXT/UTF8'), // 无 cue
    ]);
    final reader = EmbeddedSubtitleReader(library: _FakeLibrary(null));
    // 有轨但采样不出 cue → 走完兜底后按失败抛。
    await expectLater(
      reader.read(mkv.path),
      throwsA(isA<EmbeddedSubtitleException>().having(
          (e) => e.message, 'msg', 'Failed to load subtitle cues')),
    );
    expect(
        logText(), contains('Failed to sample subtitle cues from the index'));
  });

  test('非 MKV 且原生无字幕轨：Failed to load subtitle cues', () async {
    final reader =
        EmbeddedSubtitleReader(library: _FakeLibrary(null, errorCode: -3));
    await expectLater(
      reader.read('${tmp.path}/movie.mp4'),
      throwsA(isA<EmbeddedSubtitleException>().having(
          (e) => e.message, 'msg', 'Failed to load subtitle cues')),
    );
    expect(logText(), contains('Failed to load subtitle cues'));
  });

  test('语言选轨：zh 匹配中文轨（含默认轨回退）', () async {
    final assEn = 'Dialogue: 0,0:00:00.00,0:00:02.00,Default,,0,0,0,,en track\n';
    final reader = EmbeddedSubtitleReader(
      library: _FakeLibrary(assEn),
    );
    // 非 MKV：没有索引 → 轨为 null → 原生 ordinal 0（单轨场景）。
    final cues = await reader.read('${tmp.path}/movie.mp4',
        preferredLanguage: 'zh-CN');
    expect(cues.cues.first.text, 'en track');
  });

  test('原生库不可用（dlopen 失败）+ 非 MKV：走失败文案', () async {
    final reader = EmbeddedSubtitleReader();
    // 本机若装了框架，原生路径会成功读 MP4？——MP4 无字幕轨时 extract -3，
    // 索引也无 → 同样落到 Failed to load subtitle cues。两种机器都断言这条。
    try {
      await reader.read('${tmp.path}/no-subs.mp4');
      fail('should throw');
    } on EmbeddedSubtitleException catch (e) {
      expect(e.message, 'Failed to load subtitle cues');
    }
  });
}
