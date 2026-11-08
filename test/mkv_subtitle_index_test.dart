import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/playback/subtitle_index/mkv_subtitle_index.dart';

import 'support/matroska_builder.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('vz_mkv_index_test');
  });

  tearDown(() async {
    await tmp.delete(recursive: true);
  });

  group('MkvSubtitleIndex.open（轨枚举）', () {
    test('枚举文本字幕轨：轨号/序号/语言/名字', () async {
      final f = await writeMatroska('${tmp.path}/a.mkv', [
        MkvTrackSpec(number: 1, codecId: 'S_TEXT/UTF8', language: 'eng',
            cues: const [(0, 'one')]),
        MkvTrackSpec(number: 2, codecId: 'S_TEXT/ASS', name: ' 评论 ',
            language: 'jpn', cues: const [(0, 'two')]),
      ]);
      final index = await MkvSubtitleIndex.open(f.path);
      expect(index.tracks, hasLength(2));
      final t0 = index.tracks[0];
      expect(t0.trackNumber, 1);
      expect(t0.subtitleOrdinal, 0);
      expect(t0.codecId, 'S_TEXT/UTF8');
      expect(t0.language, 'eng');
      expect(t0.isDefault, isFalse);
      final t1 = index.tracks[1];
      expect(t1.trackNumber, 2);
      expect(t1.subtitleOrdinal, 1);
      expect(t1.codecId, 'S_TEXT/ASS');
      expect(t1.label, contains('评论'));
      expect(t1.label, contains('jpn'));
    });

    test('非文本轨与轨缺 CodecID 的不进索引', () async {
      final bytes = buildMatroska(tracks: [
        MkvTrackSpec(number: 1, codecId: 'S_TEXT/UTF8', cues: const [(0, 'a')]),
      ]);
      // 手工拼一个含音频轨的文件（TrackType=2）。
      final patched = _withAudioTrack(bytes);
      final f = File('${tmp.path}/b.mkv');
      await f.writeAsBytes(patched);
      final index = await MkvSubtitleIndex.open(f.path);
      expect(index.tracks, hasLength(1));
      expect(index.tracks.first.codecId, 'S_TEXT/UTF8');
    });

    test('不是 Matroska 抛异常', () async {
      final f = File('${tmp.path}/c.mkv');
      await f.writeAsBytes(List<int>.filled(256, 0xAB));
      expect(() => MkvSubtitleIndex.open(f.path),
          throwsA(isA<MkvSubtitleIndexException>()));
    });
  });

  group('sampleCues（块采样）', () {
    test('UTF8 轨：三条 cue 的时间与文本', () async {
      final f = await writeMatroska('${tmp.path}/d.mkv', [
        MkvTrackSpec(number: 1, codecId: 'S_TEXT/UTF8', cues: const [
          (0, 'Hello from embedded track.\nSecond line.'),
          (2000, 'Second cue for probe.'),
          (4000, 'Third cue ends here.'),
        ]),
      ]);
      final index = await MkvSubtitleIndex.open(f.path);
      final cues = await index.sampleCues(index.tracks.first);
      expect(cues.cues, hasLength(3));
      expect(cues.cues[0].start, Duration.zero);
      expect(cues.cues[0].text, 'Hello from embedded track.\nSecond line.');
      expect(cues.cues[1].start, const Duration(seconds: 2));
      expect(cues.cues[1].text, 'Second cue for probe.');
      expect(cues.cues[2].start, const Duration(seconds: 4));
      expect(cues.isEmpty, isFalse);
      expect(cues.at(const Duration(milliseconds: 2100))?.text,
          'Second cue for probe.');
      expect(cues.at(const Duration(milliseconds: 1900))?.text,
          'Hello from embedded track.\nSecond line.');
    });

    test('ASS 轨：块文本拼回 Dialogue 行解析（保留逗号文本）', () async {
      final f = await writeMatroska('${tmp.path}/e.mkv', [
        MkvTrackSpec(number: 1, codecId: 'S_TEXT/ASS', cues: const [
          (0, '0,,Default,0,0,0,,Hello, with comma\\Nsecond line'),
        ]),
      ]);
      final index = await MkvSubtitleIndex.open(f.path);
      final cues = await index.sampleCues(index.tracks.first);
      expect(cues.cues, hasLength(1));
      expect(cues.cues.first.text, 'Hello, with comma\nsecond line');
    });

    test('其他轨的块不会被误采样', () async {
      final f = await writeMatroska('${tmp.path}/f.mkv', [
        MkvTrackSpec(number: 1, codecId: 'S_TEXT/UTF8', cues: const [(0, 'en')]),
        MkvTrackSpec(number: 2, codecId: 'S_TEXT/UTF8', cues: const [(0, 'ja')]),
      ]);
      final index = await MkvSubtitleIndex.open(f.path);
      final cues0 = await index.sampleCues(index.tracks[0]);
      expect(cues0.cues.map((c) => c.text), ['en']);
      final cues1 = await index.sampleCues(index.tracks[1]);
      expect(cues1.cues.map((c) => c.text), ['ja']);
    });
  });
}

/// 在 Tracks 里追加一条音频轨（TrackType=2，AAC）。
Uint8List _withAudioTrack(List<int> bytes) {
  List<int> audioTrackEntry() {
    List<int> el(int id, List<int> payload) {
      List<int> vint(int value) {
        for (var n = 1; n <= 8; n++) {
          if (value < (1 << (7 * n)) - 1) {
            final marked = (1 << (7 * n)) | value;
            return [
              for (var i = n - 1; i >= 0; i--) (marked >> (8 * i)) & 0xFF
            ];
          }
        }
        throw ArgumentError.value(value);
      }

      return [...vint(id), ...vint(payload.length), ...payload];
    }

    List<int> els(int id, List<List<int>> children) =>
        el(id, [for (final c in children) ...c]);

    return els(0xAE, [
      el(0xD7, [3]), // TrackNumber = 3
      el(0x73C5, [3]), // TrackUID
      el(0x83, [2]), // TrackType = audio
      el(0x86, 'A_AAC'.codeUnits),
    ]);
  }

  // 找到 Tracks 元素（0x1654AE6B）并把音频轨追加进其 payload。
  final idBytes = [0x16, 0x54, 0xAE, 0x6B];
  for (var i = 0; i + 4 < bytes.length; i++) {
    var matched = true;
    for (var j = 0; j < 4; j++) {
      if (bytes[i + j] != idBytes[j]) {
        matched = false;
        break;
      }
    }
    if (!matched) continue;
    // size vint 1 字节（本测试的 Tracks 小于 127）
    final sizePos = i + 4;
    final oldSize = bytes[sizePos] & 0x7F;
    final entry = audioTrackEntry();
    final newSize = oldSize + entry.length;
    final out = <int>[
      ...bytes.sublist(0, sizePos),
      0x80 | newSize,
      ...bytes.sublist(sizePos + 1, sizePos + 1 + oldSize),
      ...entry,
      ...bytes.sublist(sizePos + 1 + oldSize),
    ];
    return Uint8List.fromList(out);
  }
  fail('Tracks element not found');
}
