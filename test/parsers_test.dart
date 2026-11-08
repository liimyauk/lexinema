import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/scraper/media_name_parser.dart';
import 'package:lexinema/scraper/naming/clean_date_time_parser.dart';
import 'package:lexinema/scraper/naming/clean_string_parser.dart';
import 'package:lexinema/scraper/naming/episode_path_parser.dart';
import 'package:lexinema/subtitles/subtitle_parsers.dart';

void main() {
  group('naming：AOT 表达式族（scraper/naming/*）', () {
    test('cleanString：电影名 + 年份（Jellyfin 表达式逐字）', () {
      final r = cleanString('Inception 2010 1080p BluRay x264-AMIABLE');
      expect(r.name, 'Inception');
      expect(r.year, 2010);
    });

    test('cleanString：空格分隔年份（逐字表达式语义，分隔符归一在上层）', () {
      final r = cleanString('The Matrix 1999 1080p');
      expect(r.name, 'The Matrix');
      expect(r.year, 1999);
    });

    test('cleanString：无年份整串保留', () {
      final r = cleanString('Some Random Film');
      expect(r.name, 'Some Random Film');
      expect(r.year, isNull);
    });

    test('cleanDateTime：年-月-日与日-月-年两种次序', () {
      final ymd = cleanDateTime('Show 2020 05 13');
      expect([ymd!.year, ymd.month, ymd.day], [2020, 5, 13]);
      final dmy = cleanDateTime('13-05-2020');
      expect([dmy!.day, dmy.month, dmy.year], [13, 5, 2020]);
      expect(cleanDateTime('no date here'), isNull);
    });

    test('episodePath：S01E02（剧名 + 季集）', () {
      final r = parseEpisodePath('/media/The.Office.US.S03E12.720p.WEB-DL.mkv');
      expect(r!.seriesName, isNotNull);
      expect(r.seasonNumber, 3);
      expect(r.episodeNumber, 12);
    });

    test('episodePath：2x05 形式', () {
      final r = parseEpisodePath('/media/Friends 2x05.mkv');
      expect(r!.seasonNumber, 2);
      expect(r.episodeNumber, 5);
    });

    test('episodePath：裸集数文件（无季号）', () {
      final r = parseEpisodePath('/Show/12 - The One.mkv');
      expect(r, isNotNull);
      expect(r!.seasonNumber, isNull);
      expect(r.episodeNumber, 12);
    });

    test('episodePath：电影不命中', () {
      expect(parseEpisodePath('/media/Inception.2010.1080p.mkv'), isNull);
    });
  });

  group('parseMediaPath / parseMediaName（组合入口）', () {
    test('电影：片名 + 年份（分隔符归一）', () {
      final p = parseMediaName('Inception.2010.1080p.BluRay.x264-AMIABLE.mkv');
      expect(p.title, 'Inception');
      expect(p.year, 2010);
      expect(p.isEpisode, isFalse);
    });

    test('剧集：S03E12 + 剧名清洗', () {
      final p = parseMediaName('The.Office.US.S03E12.720p.WEB-DL.mkv');
      expect(p.season, 3);
      expect(p.episode, 12);
      expect(p.title, contains('The Office US'));
    });

    test('剧集：完整路径从「Season 02」文件夹取剧名', () {
      final p = parseMediaPath('/media/操控游戏/Season 02/05.1080p.mkv');
      expect(p.isEpisode, true);
      expect(p.season, 2);
      expect(p.episode, 5);
      expect(p.title, '操控游戏');
    });

    test('剧集：specials 文件夹 = 0 季', () {
      final p = parseMediaPath('/media/Show/Specials/01.mkv');
      expect(p.season, 0);
      expect(p.episode, 1);
    });

    test('剧集：剧名带年份时剥年份', () {
      final p = parseMediaPath('/media/Firefly.2002.S01E01.mkv');
      expect(p.title, 'Firefly');
      expect(p.year, 2002);
      expect(p.season, 1);
    });

    test('2x03 形式', () {
      final p = parseMediaName('Friends 2x05.mp4');
      expect(p.season, 2);
      expect(p.episode, 5);
    });
  });

  group('字幕解析(对应 learning/subtitle_cues.dart)', () {
    const srt = '''1
00:00:01,000 --> 00:00:03,500
Hello world

2
00:00:04,000 --> 00:00:06,000
<i>Second line</i>
''';
    test('SRT 解析', () {
      final cues = parseSrt(srt);
      expect(cues.length, 2);
      expect(cues[0].start, const Duration(seconds: 1));
      expect(cues[0].end, const Duration(milliseconds: 3500));
      expect(cues[0].plainText, 'Hello world');
      expect(cues[1].plainText, 'Second line');
    });

    test('cueAt 二分定位', () {
      final cues = parseSrt(srt);
      expect(cueAt(cues, const Duration(seconds: 2))?.plainText, 'Hello world');
      expect(cueAt(cues, const Duration(seconds: 3, milliseconds: 900)), isNull);
      expect(cueAt(cues, const Duration(seconds: 5))?.plainText, 'Second line');
    });

    test('ASS 解析', () {
      const ass = '''[Script Info]
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:05.00,0:00:07.50,Default,,0,0,0,,{\\i1}ASS line{\\i0}
''';
      final cues = parseAss(ass);
      expect(cues.length, 1);
      expect(cues[0].start, const Duration(seconds: 5));
      expect(cues[0].plainText, 'ASS line');
    });
  });
}
