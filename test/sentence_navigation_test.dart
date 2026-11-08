import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/playback/sentence_navigation.dart';
import 'package:lexinema/subtitles/subtitle_parsers.dart';

SubtitleCue cue(int startMs, int endMs, String text) => SubtitleCue(
      start: Duration(milliseconds: startMs),
      end: Duration(milliseconds: endMs),
      text: text,
    );

void main() {
  final cues = [
    cue(500, 2500, '第一句'),
    cue(3000, 5000, '第二句'),
    cue(5500, 7500, '第三句'),
  ];

  group('sentenceIndexAt', () {
    test('第一句之前 = -1', () {
      expect(sentenceIndexAt(cues, Duration.zero), -1);
    });
    test('句内 / 句间空隙 / 末句之后', () {
      expect(sentenceIndexAt(cues, const Duration(seconds: 1)), 0);
      expect(sentenceIndexAt(cues, const Duration(milliseconds: 2700)), 0);
      expect(sentenceIndexAt(cues, const Duration(seconds: 4)), 1);
      expect(
          sentenceIndexAt(cues, const Duration(seconds: 5, milliseconds: 200)),
          1);
      expect(sentenceIndexAt(cues, const Duration(seconds: 6)), 2);
      expect(sentenceIndexAt(cues, const Duration(seconds: 9)), 2);
    });
  });

  group('previousSentenceTarget', () {
    test('第一句之前没有目标', () {
      expect(previousSentenceTarget(cues, Duration.zero), isNull);
    });
    test('句首附近回到上一句', () {
      expect(previousSentenceTarget(cues, const Duration(milliseconds: 500)),
          const Duration(milliseconds: 500));
      expect(previousSentenceTarget(cues, const Duration(seconds: 3)),
          cues[0].start);
    });
    test('句中超过阈值先重听本句', () {
      expect(
        previousSentenceTarget(cues, const Duration(milliseconds: 2200)),
        cues[0].start,
      );
      expect(
        previousSentenceTarget(cues, const Duration(seconds: 4)),
        cues[0].start,
        reason: '进入第二句才 1 秒（未过阈值）→ 退到上一句',
      );
    });
    test('句间空隙 / 末句之后回到所属（或最后）一句', () {
      expect(
        previousSentenceTarget(cues, const Duration(milliseconds: 2700)),
        cues[0].start,
      );
      expect(
        previousSentenceTarget(cues, const Duration(seconds: 9)),
        cues[2].start,
      );
    });
  });

  group('nextSentenceTarget', () {
    test('第一句之前跳到第一句', () {
      expect(nextSentenceTarget(cues, Duration.zero), cues[0].start);
    });
    test('句内 / 空隙跳到下一句', () {
      expect(
          nextSentenceTarget(cues, const Duration(seconds: 1)), cues[1].start);
      expect(
        nextSentenceTarget(cues, const Duration(milliseconds: 2700)),
        cues[1].start,
      );
    });
    test('最后一句没有下一句', () {
      expect(nextSentenceTarget(cues, const Duration(seconds: 6)), isNull);
      expect(nextSentenceTarget(cues, const Duration(seconds: 9)), isNull);
    });
    test('空字幕表', () {
      expect(nextSentenceTarget(const [], Duration.zero), isNull);
      expect(previousSentenceTarget(const [], Duration.zero), isNull);
    });
  });
}
