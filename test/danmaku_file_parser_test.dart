import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/danmaku/danmaku_comment.dart';
import 'package:lexinema/danmaku/danmaku_file_parser.dart';

/// 弹幕文件解析（1.2.0 `danmaku_file_parser.dart`）：Bilibili/AcFun 通用 XML。
void main() {
  test('解析 <d p="time,mode,size,color"> 文本，按时间排序', () {
    const xml = '''
    <?xml version="1.0" encoding="UTF-8"?>
    <i><chatserver>chat.bilibili.com</chatserver>
    <d p="12.5,1,25,16777215,0,0,0,0">普通滚动</d>
    <d p="3.0,5,25,16711680,0,0,0,0">顶部红字</d>
    <d p="3.2,4,25,65280,0,0,0,0">底部绿字</d>
    <d p="20.0,7,25,255,0,0,0,0">精确固定</d>
    <d p="30.0,1,25,16777215,0,0,0,0"></d>
    </i>''';
    final comments = DanmakuFileParser().parse(xml);
    expect(comments, hasLength(4));
    // 排序按时间
    expect(
      [for (final c in comments) c.time.inMilliseconds],
      [3000, 3200, 12500, 20000],
    );
    final top = comments[0];
    expect(top.mode, 5);
    expect(top.isTop, isTrue);
    expect(top.color, 0xFF0000);
    expect(top.text, '顶部红字');
    expect(comments[3].isFixed, isTrue);
  });

  test('XML 实体转义与文本裁剪', () {
    const xml = '<i><d p="1.0,1,25,16777215,0,0,0,0">a &amp; b &lt;c&gt;  </d></i>';
    final comments = DanmakuFileParser().parse(xml);
    expect(comments.single.text, 'a & b <c>');
  });

  test('空/无弹幕文件抛 DanmakuFileParseException（契约文案）', () {
    expect(() => DanmakuFileParser().parse('<i><maxlimit>0</maxlimit></i>'),
        throwsA(isA<DanmakuFileParseException>()));
    expect(() => DanmakuFileParser().parse('not xml at all'),
        throwsA(isA<DanmakuFileParseException>()));
  });

  test('dandanplay p 段解析（time,mode,color）', () {
    final c = DanmakuComment.fromDandanplay('83.456,1,16777215,[dandanplay]', '文本');
    expect(c.time.inMilliseconds, 83456);
    expect(c.mode, 1);
    expect(c.color, 0xFFFFFF);
    expect(c.text, '文本');
  });
}
