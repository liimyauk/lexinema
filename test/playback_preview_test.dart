import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/playback/bif_file.dart';
import 'package:lexinema/playback/playback_preview.dart';
import 'package:lexinema/playback/seek_preview_source.dart';
import 'package:lexinema/playback/trickplay_preview.dart';
import 'package:lexinema/services/logging/app_log.dart';

/// 把当时的日志文件读成文本（BIF 告警断言用）。
String _logText(Directory dir) {
  final logs = Directory('${dir.path}/logs');
  if (!logs.existsSync()) return '';
  final files = logs.listSync().whereType<File>().toList();
  return files.map((f) => f.readAsStringSync()).join();
}

/// 可控的假取帧源：记录请求、按脚本应答。
class _FakeGrabber implements SeekPreviewSource {
  _FakeGrabber();

  final List<int> requests = <int>[];
  var disposed = false;
  Completer<void>? _gate;

  /// 挂起下一帧抓取（测 latest-wins）。
  void holdNext() => _gate = Completer<void>();

  void release() {
    _gate?.complete();
    _gate = null;
  }

  @override
  Future<ExtractedFrame?> grab(int timestampMs,
      {int targetWidth = 160, int timeoutMs = 5000}) async {
    requests.add(timestampMs);
    final gate = _gate;
    if (gate != null) await gate.future;
    return ExtractedFrame(
      timestampMs: timestampMs,
      width: 2,
      height: 2,
      rgba: Uint8List.fromList(
          [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255]),
    );
  }

  @override
  void dispose() => disposed = true;
}

/// 同步解码器（绕过 dart:ui 异步）。
Future<ui.Image> _syncDecoder(Uint8List rgba, int width, int height) {
  throw StateError('not used');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('vz_preview_test');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  group('PlaybackPreview', () {
    test('BIF 优先：命中直接给 JPEG 帧，不触抓帧器', () async {
      final bif = BifFile.parse(_bifBytes());
      final grabber = _FakeGrabber();
      final preview = PlaybackPreview(frameDecoder: _syncDecoder)
        ..attach(bif: bif, grabber: () async => grabber);
      final thumb = await preview.frameAt(1500);
      expect(thumb?.jpegBytes, isNotNull);
      expect(thumb?.timestampMs, 1000);
      expect(grabber.requests, isEmpty);
      preview.dispose();
    });

    test('无 BIF 走抓帧器：RGBA 解码 + latest-wins', () async {
      final grabber = _FakeGrabber()..holdNext();
      final preview = PlaybackPreview()
        ..attach(grabber: () async => grabber);
      final first = preview.frameAt(1000);
      final second = preview.frameAt(2000);
      grabber.release();
      // 第一个请求被第二个取代 → null；第二个拿到解码后的图。
      expect(await first, isNull);
      final got = await second;
      expect(got, isNotNull);
      expect(got!.timestampMs, 2000);
      expect(got.image, isNotNull);
      got.image!.dispose();
      expect(grabber.requests, [1000, 2000]);
      preview.dispose();
      expect(grabber.disposed, isTrue);
    });

    test('换片 attach：旧抓帧器被释放、来源被替换', () async {
      final old = _FakeGrabber();
      final preview = PlaybackPreview()
        ..attach(grabber: () async => old);
      // 抓帧器是惰性创建的：先触发一次物化。
      final thumb = await preview.frameAt(100);
      thumb?.image?.dispose();
      expect(old.requests, [100]);
      final neu = _FakeGrabber();
      preview.attach(grabber: () async => neu);
      expect(old.disposed, isTrue);
      expect(preview.hasSource, isTrue);
      // 未物化的新来源不会被 dispose（工厂从未运行）。
      expect(neu.disposed, isFalse);
      final thumb2 = await preview.frameAt(200);
      thumb2?.image?.dispose();
      expect(neu.requests, [200]);
      preview.dispose();
      expect(neu.disposed, isTrue);
    });

    test('工厂打开失败：降级为无来源，后续悬停直接跳过', () async {
      final preview = PlaybackPreview(frameDecoder: _syncDecoder)
        ..attach(grabber: () async => null);
      expect(await preview.frameAt(0), isNull);
      expect(preview.hasSource, isTrue); // 工厂仍在（由 attach 语义决定）
      // 再触发也不炸。
      expect(await preview.frameAt(500), isNull);
      preview.dispose();
    });

    test('hasSource：BIF 命中或工厂存在', () {
      final preview = PlaybackPreview(frameDecoder: _syncDecoder);
      expect(preview.hasSource, isFalse);
      final bif = BifFile.parse(_bifBytes());
      preview.attach(bif: bif);
      expect(preview.hasSource, isTrue);
    });
  });

  group('TrickplayPreview.find', () {
    test('同名 .bif 命中', () async {
      final media = File('${dir.path}/movie.mp4');
      await media.writeAsBytes(List<int>.filled(16, 1));
      await File('${dir.path}/movie.bif').writeAsBytes(_bifBytes());
      final found = await TrickplayPreview.find(media.path);
      expect(found, isNotNull);
      expect(found!.bif.entries, hasLength(2));
      expect(found.source.endsWith('movie.bif'), isTrue);
    });

    test('Trickplay/index.bif 命中', () async {
      final media = File('${dir.path}/movie2.mp4');
      await media.writeAsBytes(List<int>.filled(16, 1));
      final bifPath = '${dir.path}/Trickplay/index.bif';
      await File(bifPath).create(recursive: true);
      await File(bifPath).writeAsBytes(_bifBytes());
      final found = await TrickplayPreview.find(media.path);
      expect(found, isNotNull);
      expect(found!.source.endsWith('Trickplay/index.bif'), isTrue);
    });

    test('没有 BIF 返回 null（且不落 WARN —— 服务器没生成不是错误）', () async {
      final log = AppLog.start(dir);
      addTearDown(log.dispose);
      final media = File('${dir.path}/movie3.mp4');
      await media.writeAsBytes(List<int>.filled(16, 1));
      expect(await TrickplayPreview.find(media.path), isNull);
      await log.flush();
      expect(_logText(dir), isNot(contains(malformedBifMessage)));
    });

    test('BIF 存在但解析不出来 → 落契约文案 Trickplay BIF file is malformed', () async {
      final log = AppLog.start(dir);
      addTearDown(log.dispose);
      final media = File('${dir.path}/movie4.mp4');
      await media.writeAsBytes(List<int>.filled(16, 1));
      // 同目录同名 .bif，但不是 BIF（魔数不符）——1.1.1 真机日志的原场景。
      await File('${dir.path}/movie4.bif')
          .writeAsBytes(List<int>.filled(128, 0x7f));
      expect(await TrickplayPreview.find(media.path), isNull);
      await log.flush();
      final text = _logText(dir);
      expect(text, contains('[lexinema.playback.preview] $malformedBifMessage'));
      expect(text, contains('WARN'));
    });
  });
}

/// 构造一个两帧的 BIF（时间戳 1000/2000，帧体是伪 JPEG 字节）。
Uint8List _bifBytes() {
  final out = BytesBuilder();
  final header = ByteData(64);
  header.setUint8(0, 0x42);
  header.setUint8(1, 0x49);
  header.setUint8(2, 0x46);
  header.setUint8(3, 0xFF);
  header.setUint32(4, 1, Endian.little); // version
  header.setUint32(8, 2, Endian.little); // frame count
  header.setUint32(12, 1000, Endian.little); // timescale
  header.setUint32(16, 1000, Endian.little); // interval
  out.add(header.buffer.asUint8List());

  const frame = [0xFF, 0xD8, 0xFF, 0xD9]; // JPEG 魔数首尾（解析器不校验内容）
  final frame1 = Uint8List.fromList(frame);
  final frame2 = Uint8List.fromList([...frame, ...frame]);
  final indexSize = 3 * 12; // 2 帧 + 终结符
  final offset0 = 64 + indexSize;
  final offset1 = offset0 + frame1.length;
  final index = ByteData(indexSize);
  index.setUint32(0, 1000, Endian.little);
  index.setUint64(4, offset0, Endian.little);
  index.setUint32(12, 2000, Endian.little);
  index.setUint64(16, offset1, Endian.little);
  index.setUint32(24, 0xFFFFFFFF, Endian.little);
  out.add(index.buffer.asUint8List());
  out.add(frame1);
  out.add(frame2);
  return out.toBytes();
}
