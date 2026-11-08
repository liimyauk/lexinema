import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/playback/subtitle_index/indexed_subtitle_cues.dart';

void main() {
  // 原生 `vz_subtitle_extract` 实测输出（探针取证，逐字）。
  const nativeAss = '[Events]\n'
      'Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, '
      'Effect, Text\n'
      'Dialogue: 0,0:00:00.00,0:00:02.00,Default,,0,0,0,,Hello from embedded '
      'track.\\NSecond line.\n'
      'Dialogue: 0,0:00:02.00,0:00:04.00,Default,,0,0,0,,Second cue for probe.\n'
      'Dialogue: 0,0:00:04.00,0:00:06.00,Default,,0,0,0,,Third cue ends here.\n';

  IndexedSubtitleTrack track() => const IndexedSubtitleTrack(
        trackNumber: 1,
        subtitleOrdinal: 0,
        codecId: IndexedSubtitleTrack.utf8Codec,
        language: 'eng',
      );

  test('fromAss：解析原生提取输出（含 \\N 换行）', () {
    final cues = IndexedSubtitleCues.fromAss(track(), nativeAss);
    expect(cues.cues, hasLength(3));
    expect(cues.cues[0].start, Duration.zero);
    expect(cues.cues[0].end, const Duration(seconds: 2));
    expect(cues.cues[0].text, 'Hello from embedded track.\nSecond line.');
    expect(cues.cues[2].start, const Duration(seconds: 4));
    expect(cues.isEmpty, isFalse);
  });

  test('at：按位置查 cue（区间内命中，区间外为空）', () {
    final cues = IndexedSubtitleCues.fromAss(track(), nativeAss);
    expect(cues.at(const Duration(milliseconds: 500))?.text,
        contains('Hello from embedded track.'));
    expect(cues.at(const Duration(seconds: 5))?.text,
        'Third cue ends here.');
    expect(cues.at(const Duration(seconds: 30)), isNull);
  });

  test('cue 按起始时间排序（构造乱序输入）', () {
    final cues = IndexedSubtitleCues.fromAss(
      track(),
      'Dialogue: 0,0:00:04.00,0:00:06.00,Default,,0,0,0,,later\n'
          'Dialogue: 0,0:00:00.00,0:00:02.00,Default,,0,0,0,,earlier\n',
    );
    expect(cues.cues.first.text, 'earlier');
    expect(cues.cues.last.text, 'later');
  });

  test('label：名字/语言优先，缺省退回「字幕 N」', () {
    const named = IndexedSubtitleTrack(
      trackNumber: 2,
      subtitleOrdinal: 1,
      codecId: IndexedSubtitleTrack.assCodec,
      language: 'jpn',
      name: 'コメント',
    );
    expect(named.label, 'コメント · jpn');

    const bare = IndexedSubtitleTrack(
      trackNumber: 3,
      subtitleOrdinal: 2,
      codecId: IndexedSubtitleTrack.webvttCodec,
    );
    expect(bare.label, '字幕 3');
  });
}
