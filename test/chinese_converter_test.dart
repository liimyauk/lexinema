import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/danmaku/chinese_converter.dart';

/// 简繁转换（原版 1.2.0 `danmaku/chinese_converter.dart` 的字符表口径）。
///
/// 表由 macOS ICU `Hans-Hant` / `Hant-Hans` 对 CJK 统一表意区逐字求逆生成，
/// 这里钉住四件事：方向、幂等、未命中字符原样、以及判繁（`looksTraditional`）。
void main() {
  group('简体 → 繁体', () {
    test('逐字转换：单字与短句', () {
      expect(ChineseConverter.toTraditional('弹幕'), '彈幕');
      expect(ChineseConverter.toTraditional('视频播放器'), '視頻播放器');
      expect(ChineseConverter.toTraditional('中国人'), '中國人');
      expect(ChineseConverter.toTraditional('这个问题很简单'), '這個問題很簡單');
    });

    test('已命中的字不会残留简体字形', () {
      const text = '这个视频还在加载中，请稍等';
      final traditional = ChineseConverter.toTraditional(text);
      // 「这/个/视/频/还/载/请/等」都应在表内。
      expect(traditional, isNot(contains('这')));
      expect(traditional, isNot(contains('个')));
      expect(traditional, isNot(contains('视频')));
      expect(traditional, isNot(contains('加载')));
      expect(traditional, isNot(contains('请')));
    });

    test('已经是繁体时不变（幂等）', () {
      const traditional = '彈幕已經加載完成';
      expect(ChineseConverter.toTraditional(traditional), traditional);
    });

    test('非中文字符与标点保持原样', () {
      const text = 'ok 123 !!! 弹幕';
      expect(ChineseConverter.toTraditional(text), 'ok 123 !!! 彈幕');
      expect(ChineseConverter.toTraditional(''), '');
      expect(ChineseConverter.toTraditional('hello world'), 'hello world');
    });
  });

  group('繁体 → 简体', () {
    test('逐字转换', () {
      expect(ChineseConverter.toSimplified('彈幕'), '弹幕');
      expect(ChineseConverter.toSimplified('視頻播放器'), '视频播放器');
      expect(ChineseConverter.toSimplified('這個問題很簡單'), '这个问题很简单');
    });

    test('简体文本不变（幂等）', () {
      const simplified = '弹幕已经加载完成';
      expect(ChineseConverter.toSimplified(simplified), simplified);
    });

    test('一简对多繁：常见合并字回到规范简体', () {
      // 「後來」→「后来」「皇后」→「皇后」（後/后 合并到 后）。
      expect(ChineseConverter.toSimplified('後來'), '后来');
      expect(ChineseConverter.toSimplified('皇后'), '皇后');
      // 「髮」→「发」，「發」→「发」。
      expect(ChineseConverter.toSimplified('頭髮'), '头发');
      expect(ChineseConverter.toSimplified('發現'), '发现');
    });
  });

  group('方向枚举（原版 DanmakuConversion）', () {
    test('开关 → 方向：开 = 转简体，关 = 不转换', () {
      expect(DanmakuConversion.fromEnabled(true), DanmakuConversion.simplified);
      expect(DanmakuConversion.fromEnabled(false), DanmakuConversion.none);
    });

    test('convert 按方向分派；none 原样返回', () {
      const traditional = '彈幕';
      const simplified = '弹幕';
      expect(ChineseConverter.convert(traditional, DanmakuConversion.simplified),
          simplified);
      expect(ChineseConverter.convert(simplified, DanmakuConversion.traditional),
          traditional);
      expect(ChineseConverter.convert(traditional, DanmakuConversion.none),
          traditional);
    });
  });

  group('判繁（字符表同时用来判繁体字幕）', () {
    test('繁体文本判繁', () {
      expect(ChineseConverter.looksTraditional('彈幕已經加載完成'), isTrue);
      expect(ChineseConverter.looksTraditional('這個問題很簡單'), isTrue);
    });

    test('简体文本判简', () {
      expect(ChineseConverter.looksTraditional('弹幕已经加载完成'), isFalse);
      expect(ChineseConverter.looksTraditional('这个问题很简单'), isFalse);
    });

    test('无非中文内容时返回 null（无法判断）', () {
      expect(ChineseConverter.looksTraditional(''), isNull);
      expect(ChineseConverter.looksTraditional('hello 123'), isNull);
      expect(ChineseConverter.looksTraditional('。。。'), isNull);
    });
  });

  group('表规模（裁剪表口径，不代表 OpenCC 全量）', () {
    test('两张表都覆盖到常用字量级', () {
      // 生成的表规模：简→繁 2550 条、繁→简 3048 条（ICU Hans-Hant/Hant-Hans）。
      // 断言量级而非精确值，便于后续换成 OpenCC 词表时不必改测试。
      var st = 0;
      var ts = 0;
      for (var code = 0x4E00; code <= 0x9FFF; code++) {
        final ch = String.fromCharCode(code);
        if (ChineseConverter.toTraditional(ch) != ch) st++;
        if (ChineseConverter.toSimplified(ch) != ch) ts++;
      }
      expect(st, greaterThan(2000));
      expect(ts, greaterThan(2500));
    });
  });
}
