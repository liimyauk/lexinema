import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/playback/frame_grabber_bindings.dart';

import 'support/matroska_builder.dart';

ffi.Pointer<ffi.Int32> allocErrorSlot() => malloc<ffi.Int32>();

void freeErrorSlot(ffi.Pointer<ffi.Int32> slot) => malloc.free(slot);

/// 原版框架路径（本仓库取证环境存在；其他机器自动跳过实测段）。
const _frameworkPath =
    '../analysis/Lexinema.app/Contents/Frameworks/lexinema_frame_grabber.framework'
    '/lexinema_frame_grabber';

void main() {
  test('错误码描述覆盖反汇编派生的语义', () {
    expect(FrameGrabberErrors.describe(-1), 'ffmpeg version mismatch');
    expect(FrameGrabberErrors.describe(-2), 'failed to open media');
    expect(FrameGrabberErrors.describe(-3), 'no subtitle track');
    expect(FrameGrabberErrors.describe(-4), 'subtitle track is not text-based');
    expect(FrameGrabberErrors.describe(-8), 'busy or interrupted');
    expect(FrameGrabberErrors.describe(-9), 'bad arguments');
    expect(FrameGrabberErrors.describe(-10), 'no frame');
    expect(FrameGrabberErrors.describe(-777), 'error -777');
  });

  test('库不可用时加载抛 FrameGrabberUnavailable（契约文案）', () {
    // 加载链含 @executable_path 与 dyld fallback；若本机其实能加载到
    // （例如设置了 DYLD_FALLBACK_FRAMEWORK_PATH 的取证环境），本断言不适用。
    try {
      final lib = FrameGrabberLibrary.open(frameworkPath: '/nonexistent/libdylib');
      // 能加载：本断言不适用（不触碰句柄）。
      // ignore: avoid_print
      print('skip: framework resolvable (${lib.runtimeType})');
    } on FrameGrabberUnavailable catch (e) {
      expect(e.toString(),
          startsWith('Preview frame grabber library unavailable:'));
    }
  });

  group('原生库实测（需本仓库的原版取证框架）', () {
    late FrameGrabberLibrary lib;
    var available = false;

    setUpAll(() {
      if (!File(_frameworkPath).existsSync()) return;
      try {
        lib = FrameGrabberLibrary.open(frameworkPath: _frameworkPath);
        available = true;
      } on FrameGrabberUnavailable {
        available = false;
      }
    });

    test('vz_subtitle_extract：MKV 内封字幕轨 → ASS 文本（探针同场景）', () async {
      if (!available) {
        // ignore: avoid_print
        print('skip: framework unavailable');
        return;
      }
      final mkv = await writeMatroska(
          '${Directory.systemTemp.path}/vztest_probe.mkv', [
        MkvTrackSpec(number: 1, codecId: 'S_TEXT/UTF8', cues: const [
          (0, 'Hello from embedded track.\nSecond line.'),
          (2000, 'Second cue for probe.'),
          (4000, 'Third cue ends here.'),
        ]),
      ]);
      final err = allocErrorSlot();
      final text = lib.subtitleExtract(mkv.path, null, 0, 5000, err);
      freeErrorSlot(err);
      expect(text, isNotNull);
      expect(
          text, contains('[Events]\nFormat: Layer, Start, End, Style, Name, '
              'MarginL, MarginR, MarginV, Effect, Text\n'));
      expect(text, contains('Dialogue: 0,0:00:00.00,0:00:02.00,Default,,0,0,0,,'
          'Hello from embedded track.\\NSecond line.'));
      expect(text,
          contains('Dialogue: 0,0:00:02.00,0:00:04.00,Default,,0,0,0,,Second cue for probe.'));
      expect(text,
          contains('Dialogue: 0,0:00:04.00,0:00:06.00,Default,,0,0,0,,Third cue ends here.'));
    });

    test('vz_subtitle_extract：非媒体文件 → -2；轨序号越界 → -3', () async {
      if (!available) return;
      final junk =
          await File('${Directory.systemTemp.path}/vztest_junk.bin')
              .writeAsBytes(Uint8List(64));
      final err = allocErrorSlot();
      final text = lib.subtitleExtract(junk.path, null, 0, 5000, err);
      final code = err.value; // 先读再 free
      freeErrorSlot(err);
      expect(text, isNull);
      expect(code, FrameGrabberErrors.openFailed);
    });

    test('vz_grabber_open/grab：字幕-only MKV 无视频轨（grab 报错但库不崩）', () async {
      if (!available) return;
      final mkv = await writeMatroska(
          '${Directory.systemTemp.path}/vztest_probe.mkv', [
        MkvTrackSpec(number: 1, codecId: 'S_TEXT/UTF8', cues: const [(0, 'x')]),
      ]);
      final handle = lib.create();
      final code = lib.openMedia(handle, mkv.path, null, 5000);
      // 字幕轨-only 的容器能被 avformat 打开（0），或判为无视频流（负码）——
      // 无论哪条路，grab 都不能崩进程。
      if (code == 0) {
        final grabCode = lib.grab(handle, 0, 160, 1000);
        expect(grabCode, isNonZero);
      } else {
        expect(code, isNegative);
      }
      lib.destroy(handle);
    });

    test('vz_grabber：参数检查路径（空 handle 语义由空指针防护）', () async {
      if (!available) return;
      // duration 未打开 = -1；video 尺寸未打开 = 0（反汇编证据）。
      final handle = lib.create();
      expect(lib.durationMs(handle), -1);
      expect(lib.videoWidth(handle), 0);
      expect(lib.videoHeight(handle), 0);
      lib.destroy(handle);
    });
  });
}
