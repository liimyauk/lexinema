import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/danmaku/danmaku_filter.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/learning_cache_repository.dart';
import 'package:lexinema/learning/dictionary_client.dart';
import 'package:lexinema/learning/subtitle_translation_prefetch.dart';
import 'package:lexinema/learning/subtitle_translator.dart';
import 'package:lexinema/playback/cache/media_cache_server.dart';
import 'package:lexinema/playback/frame_grabber_bindings.dart';
import 'package:lexinema/playback/mpv_chapters.dart';
import 'package:lexinema/playback/subtitle_index/mkv_subtitle_index.dart';
import 'package:lexinema/scraper/naming/episode_path_parser.dart';
import 'package:lexinema/scraper/naming/naming_options.dart';
import 'package:lexinema/subtitles/opensubtitles.dart';
import 'package:lexinema/subtitles/subtitle_parsers.dart';

class _FakeFrameGrabberLib implements FrameGrabberLibrary {
  _FakeFrameGrabberLib({
    required this.width,
    required this.height,
    required this.pixels,
  });

  final int width;
  final int height;
  final ffi.Pointer<ffi.Uint8> pixels;

  @override
  ffi.Pointer<ffi.Void> create() => ffi.Pointer.fromAddress(1);

  @override
  void destroy(ffi.Pointer<ffi.Void> handle) {}

  @override
  int durationMs(ffi.Pointer<ffi.Void> handle) => 1000;

  @override
  int frameHeight(ffi.Pointer<ffi.Void> handle) => height;

  @override
  ffi.Pointer<ffi.Uint8> framePixels(ffi.Pointer<ffi.Void> handle) => pixels;

  @override
  int frameWidth(ffi.Pointer<ffi.Void> handle) => width;

  @override
  void freeResult(ffi.Pointer<ffi.Void> ptr) {}

  @override
  int grab(ffi.Pointer<ffi.Void> handle, int timestampMs, int targetWidth,
          int timeoutMs) =>
      0;

  @override
  int interrupt(ffi.Pointer<ffi.Void> handle) => 0;

  @override
  int openMedia(ffi.Pointer<ffi.Void> handle, String path, String? headers,
          int timeoutMs) =>
      0;

  @override
  String? subtitleExtract(String path, String? headers, int trackIndex,
          int timeoutMs, ffi.Pointer<ffi.Int32> outError) =>
      null;

  @override
  int videoHeight(ffi.Pointer<ffi.Void> handle) => height;

  @override
  int videoWidth(ffi.Pointer<ffi.Void> handle) => width;
}

void main() {
  test('P0-1: DanmakuSettings 值相等与 hashCode', () {
    const a = DanmakuSettings(blockRules: ['foo', 'bar'], offsetMs: 250);
    const b = DanmakuSettings(blockRules: ['foo', 'bar'], offsetMs: 250);
    const c = DanmakuSettings(blockRules: ['foo'], offsetMs: 250);
    expect(a, equals(b));
    expect(a.hashCode, equals(b.hashCode));
    expect(a, isNot(equals(c)));
  });

  test('P0-5: fnv1a64Hex 与 movieHash 输出无符号 16 位十六进制且正确定位尾块', () async {
    // 确认 bit 63 置位时仍返回合法 16 位十六进制（无负号）。
    final hexPattern = RegExp(r'^[0-9a-f]{16}$');
    var sawHighBit = false;
    for (var i = 0; i < 64; i++) {
      final h = MediaCacheServer.fnv1a64Hex('sample-$i');
      expect(h, matches(hexPattern));
      if ('89abcdef'.contains(h[0])) sawHighBit = true;
    }
    expect(sawHighBit, isTrue);

    final dir = Directory.systemTemp.createTempSync('lexinema_hash_test_');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    const size = 100000; // 65536 <= size < 131072
    final bytes = Uint8List(size);
    final bd = ByteData.sublistView(bytes);
    // 头部与尾块末尾各放一个独立标记（size - 8 仅落在 tail [34464, 100000)，不与 head [0, 65536) 重叠）。
    bd.setUint64(0, 0xFF00000000000001, Endian.little);
    bd.setUint64(size - 8, 0x0000000000000002, Endian.little);
    final file = File('${dir.path}/sample.mkv')..writeAsBytesSync(bytes);

    final digest = await movieHash(file.path);
    expect(digest, matches(hexPattern));
    // 若误把 tailOffset 设为 0，结果将是 size + 2 * head；正确结果是 size + head + tail。
    final expected =
        (size + 0xFF00000000000001 + 0x0000000000000002) & 0xFFFFFFFFFFFFFFFF;
    final expectedHex =
        '${((expected >>> 32) & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0')}'
        '${(expected & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0')}';
    expect(digest, expectedHex);
  });

  test('P0-6: MkvSubtitleIndex 跳过空载荷块并正确符号扩展负 int16 时间戳', () async {
    List<int> el(List<int> id, List<int> payload) {
      final len = payload.length;
      return [...id, 0x80 | len, ...payload];
    }

    final ebmlHeader = el([0x1A, 0x45, 0xDF, 0xA3], [0x42, 0x86, 0x81, 0x01]);
    final trackEntry = el([0xAE], [
      ...el([0xD7], [1]),
      ...el([0x83], [17]),
      ...el([0x86], utf8.encode('S_TEXT/UTF8')),
    ]);
    final tracks = el([0x16, 0x54, 0xAE, 0x6B], trackEntry);
    // Cluster timecode = 1000ms; SimpleBlock 1 = empty; SimpleBlock 2 = -36ms (0xFFDC)
    final emptyBlock = el([0xA3], const []);
    final negBlockPayload = <int>[
      0x81, // track 1 VINT
      0xFF, 0xDC, // -36 ms (int16 BE)
      0x00, // flags
      ...utf8.encode('Hello'),
    ];
    final negBlock = el([0xA3], negBlockPayload);
    final cluster = el([0x1F, 0x43, 0xB6, 0x75], [
      ...el([0xE7], [0x03, 0xE8]), // 1000 ms
      ...emptyBlock,
      ...negBlock,
    ]);
    final segment = el([0x18, 0x53, 0x80, 0x67], [...tracks, ...cluster]);

    final dir = Directory.systemTemp.createTempSync('lexinema_mkv_audit_');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final f = File('${dir.path}/neg.mkv')
      ..writeAsBytesSync([...ebmlHeader, ...segment]);

    final idx = await MkvSubtitleIndex.open(f.path);
    final sampled = await idx.sampleCues(idx.tracks.single);
    expect(sampled.cues, hasLength(1));
    expect(sampled.cues.single.text, 'Hello');
    expect(sampled.cues.single.start, const Duration(milliseconds: 964));
  });

  test('P0-7: copyGrabbedFrame 防御负尺寸/零尺寸与空指针', () {
    final neg = copyGrabbedFrame(
      _FakeFrameGrabberLib(
        width: -2,
        height: -2,
        pixels: ffi.Pointer.fromAddress(0x1000),
      ),
      ffi.Pointer.fromAddress(1),
      timestampMs: 123,
    );
    expect(neg.width, 0);
    expect(neg.height, 0);
    expect(neg.rgba, isEmpty);

    final nullPtr = copyGrabbedFrame(
      _FakeFrameGrabberLib(
        width: 10,
        height: 10,
        pixels: ffi.Pointer.fromAddress(0),
      ),
      ffi.Pointer.fromAddress(1),
      timestampMs: 456,
    );
    expect(nullPtr.width, 0);
    expect(nullPtr.height, 0);
    expect(nullPtr.rgba, isEmpty);
  });

  test('P1-12: SubtitleTranslationPrefetch 严格遵守 concurrency 上限', () async {
    final dir = Directory.systemTemp.createTempSync('lexinema_prefetch_test_');
    final db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
    addTearDown(() {
      db.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    var active = 0;
    var maxActive = 0;
    final gates = <Completer<void>>[];
    final translator = SubtitleTranslator(
      repository: LearningCacheRepository(db),
      client: MockClient((req) async {
        active++;
        if (active > maxActive) maxActive = active;
        final gate = Completer<void>();
        gates.add(gate);
        await gate.future;
        active--;
        final q = req.url.queryParameters['q'] ?? '';
        return http.Response.bytes(
          utf8.encode(jsonEncode([
            [
              ['译:$q'],
              null,
            ]
          ])),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );

    final prefetch = SubtitleTranslationPrefetch(
      translator: translator,
      lookahead: 5,
      concurrency: 2,
    );
    prefetch.prefetch(['one', 'two', 'three', 'four', 'five']);
    await Future<void>.delayed(Duration.zero);
    expect(maxActive, 2);
    expect(gates, hasLength(2));

    while (gates.isNotEmpty) {
      gates.removeAt(0).complete();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(maxActive, 2);
  });

  test('P1-15: 电影年份不被误判为剧集，季目录正则线性时间匹配', () {
    for (final path in [
      '/movies/1917.mkv',
      '/movies/Blade Runner 2049.mkv',
      '/movies/Inception 2010 1080p.mkv',
      '/movies/Movie [2020].mkv',
    ]) {
      expect(parseEpisodePath(path), isNull, reason: path);
    }
    final validEp = parseEpisodePath('/shows/Lost/Lost S01E02.mkv');
    expect(validEp, isNotNull);
    expect(validEp!.seasonNumber, 1);
    expect(validEp.episodeNumber, 2);

    final longPath = '${List.filled(28, '/a').join()}/no_match';
    final sw = Stopwatch()..start();
    for (final pattern in NamingOptions.defaultSeasonExpressions) {
      RegExp(pattern).firstMatch(longPath);
    }
    sw.stop();
    expect(sw.elapsedMilliseconds, lessThan(200));
  });

  test('P2-1: 字幕解析补零毫秒、保留纯数字台词并支持 VTT MM:SS.mmm', () {
    const srt = '''
1
00:00:01,5 --> 00:00:02,50
1984

2
00:00:03,000 --> 00:00:04,000
3
''';
    final srtCues = parseSrt(srt);
    expect(srtCues, hasLength(2));
    expect(srtCues[0].start, const Duration(milliseconds: 1500));
    expect(srtCues[0].end, const Duration(milliseconds: 2500));
    expect(srtCues[0].text, '1984');
    expect(srtCues[1].text, '3');

    const vtt = '''WEBVTT

01:00.000 --> 01:01.000
1984

01:02.500 --> 01:05.25
Short VTT line
''';
    final vttCues = parseSrt(vtt);
    expect(vttCues, hasLength(2));
    expect(vttCues[0].text, '1984');
    expect(vttCues[1].start, const Duration(minutes: 1, seconds: 2, milliseconds: 500));
    expect(vttCues[1].end, const Duration(minutes: 1, seconds: 5, milliseconds: 250));
    expect(vttCues[1].text, 'Short VTT line');
  });

  test('P2-2: parseMpvChapters 跳过 NaN / Infinity 时间戳', () {
    final chapters = parseMpvChapters(
      '[{"title":"bad1","time":NaN},{"title":"bad2","time":Infinity},{"title":"ok","time":12.5}]',
    );
    expect(chapters, hasLength(1));
    expect(chapters.single.title, 'ok');
    expect(chapters.single.start, const Duration(milliseconds: 12500));
  });

  test('P2: parseBingDictionary 数字实体越界或溢出不抛 RangeError 并保留原文', () {
    const html = '''
<div class="hd_prUS b_primtxt">美&#160;[&#230; &#99999999; &#x110000; &#X110000; &#99999999999999999999999;]</div>
<ul><li><span class="pos">n.</span><span class="def b_regtxt">&#230; &#99999999; &#x110000; &#99999999999999999999999;</span></li></ul>
''';
    final entry = parseBingDictionary('cat', html);
    expect(entry.phonetics, hasLength(1));
    expect(
      entry.phonetics.single.value,
      'æ &#99999999; &#x110000; &#X110000; &#99999999999999999999999;',
    );
    expect(entry.definitions, hasLength(1));
    expect(entry.definitions.single.meanings.join(';'), contains('æ'));
  });
}
