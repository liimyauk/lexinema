import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/playback/mpv_chapters.dart';

/// mpv `chapter-list` 解析契约。
///
/// 数据来源：mpv 的 node array 经 `mpv_get_property_string` 序列化后的文本，
/// 原版 `playback/mpv_chapters.dart` 消费的就是同一属性（模块树 + `章节`/`这个视频没有章节`
/// 文案都在字符串池里）。不同 libmpv 版本的序列化细节不完全一致（`=` vs `:`、
/// 带不带引号、键序），所以解析器要全部都吃。
void main() {
  test('典型形态：title=… time=…', () {
    final chapters =
        parseMpvChapters('[{title=Opening,time=0.000000},{title=Part 2,time=60.500000}]');
    expect(chapters, hasLength(2));
    expect(chapters[0].title, 'Opening');
    expect(chapters[0].start, Duration.zero);
    expect(chapters[1].title, 'Part 2');
    expect(chapters[1].start, const Duration(seconds: 60, milliseconds: 500));
  });

  test('JSON 风格（带引号、冒号分隔、键序颠倒）', () {
    final chapters = parseMpvChapters(
        '[{"time": 12.25, "title": "Chapter 1"}, {"time": 75, "title": "Chapter 2"}]');
    expect(chapters.map((c) => c.title), ['Chapter 1', 'Chapter 2']);
    expect(chapters[0].start, const Duration(milliseconds: 12250));
    expect(chapters[1].start, const Duration(seconds: 75));
  });

  test('缺失 title：保留空串（UI 用「章节 N」补齐）', () {
    final chapters = parseMpvChapters('[{time=3.000000}]');
    expect(chapters.single.title, '');
    expect(chapters.single.start, const Duration(seconds: 3));
  });

  test('无 time 的条目被丢弃；结果按时间排序', () {
    final chapters = parseMpvChapters(
        '[{title=B,time=90},{title=NoTime},{title=A,time=10}]');
    expect(chapters.map((c) => c.title), ['A', 'B']);
  });

  test('标题里含逗号/括号/等号也能解析（引号内的分隔符不算）', () {
    final chapters = parseMpvChapters(
        '[{title="Act 1, Scene 2 (Pilot)",time=0.000000}]');
    expect(chapters.single.title, 'Act 1, Scene 2 (Pilot)');
    expect(chapters.single.start, Duration.zero);
  });

  test('转义引号还原', () {
    final chapters =
        parseMpvChapters(r'[{title="He said \"hi\"",time=1.5}]');
    expect(chapters.single.title, 'He said "hi"');
  });

  test('空值/空数组/垃圾输入 → 空列表（UI 走「这个视频没有章节」）', () {
    expect(parseMpvChapters(null), isEmpty);
    expect(parseMpvChapters(''), isEmpty);
    expect(parseMpvChapters('   '), isEmpty);
    expect(parseMpvChapters('[]'), isEmpty);
    expect(parseMpvChapters('null'), isEmpty);
    expect(parseMpvChapters('not a chapter list'), isEmpty);
  });

  test('小数秒 → 毫秒四舍五入', () {
    final chapters = parseMpvChapters('[{time=1.2345}]');
    expect(chapters.single.start, const Duration(milliseconds: 1235));
  });
}
