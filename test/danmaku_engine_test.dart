import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/danmaku/danmaku_comment.dart';
import 'package:lexinema/danmaku/danmaku_filter.dart';
import 'package:lexinema/playback/danmaku_session.dart';

/// 弹幕过滤器与会话（1.2.0 `danmaku_filter.dart` / `danmaku_session.dart`）。
DanmakuComment c(int ms, int mode, {int color = 0xFFFFFF, String text = 'x'}) =>
    DanmakuComment(
        time: Duration(milliseconds: ms), mode: mode, color: color, text: text);

void main() {
  group('DanmakuFilter（设置五开关 + 屏蔽规则）', () {
    test('类型开关：滚动/顶部/底部/固定 各自可关', () {
      const settings = DanmakuSettings(showScroll: false);
      expect(DanmakuFilter(settings).accepts(c(0, 1)), isFalse);
      expect(DanmakuFilter(settings).accepts(c(0, 5)), isTrue);
      expect(DanmakuFilter(settings).accepts(c(0, 6)), isFalse, reason: '逆向归滚动');
    });

    test('彩色开关关闭 = 只看白色', () {
      const settings = DanmakuSettings(showColored: false);
      expect(DanmakuFilter(settings).accepts(c(0, 1, color: 0xFF0000)), isFalse);
      expect(DanmakuFilter(settings).accepts(c(0, 1, color: 0xFFFFFF)), isTrue);
    });

    test('屏蔽规则：关键词与正则各一行，非法正则按字面量', () {
      const settings = DanmakuSettings(
          blockRules: ['剧透', '广告\\d+', '(非法正则', 'third']);
      final filter = DanmakuFilter(settings);
      expect(filter.accepts(c(0, 1, text: '前方剧透警告')), isFalse);
      expect(filter.accepts(c(0, 1, text: '这是广告123链接')), isFalse);
      // 「(非法正则」按字面量匹配
      expect(filter.accepts(c(0, 1, text: '包含(非法正则的内容')), isFalse);
      expect(filter.accepts(c(0, 1, text: '正常评论')), isTrue);
    });
  });

  group('DanmakuSession', () {
    test('按设置过滤并保持时间序；count 为过滤后条数', () {
      const settings = DanmakuSettings(showTop: false);
      final session = DanmakuSession(settings: settings, comments: [
        c(1000, 1),
        c(2000, 5),
        c(3000, 4),
      ]);
      expect(session.count, 2);
      expect(session.commentsIn(0, 9999).map((x) => x.mode), [1, 4]);
    });

    test('commentsIn 窗口取半开区间 [from, to)', () {
      final session = DanmakuSession(
          settings: const DanmakuSettings(),
          comments: [c(1000, 1), c(1500, 1), c(2000, 1)]);
      expect(session.commentsIn(1000, 2000).length, 2);
      expect(session.commentsIn(2500, 4000), isEmpty);
    });
  });

  group('时间偏移与简繁转换（danmaku_selections.offset_ms / conversion）', () {
    test('offsetMs 正值整体延后：所有条目的时间同步平移', () {
      final session = DanmakuSession(
        settings: const DanmakuSettings(offsetMs: 500),
        comments: [c(1000, 1), c(2000, 4)],
      );
      final times = session
          .commentsIn(0, 99999)
          .map((x) => x.time.inMilliseconds)
          .toList();
      expect(times, [1500, 2500]);
      expect(session.count, 2);
    });

    test('offsetMs 负值整体提前；平移后落到 0 之前的条目被丢弃', () {
      final session = DanmakuSession(
        settings: const DanmakuSettings(offsetMs: -1200),
        comments: [c(1000, 1), c(2000, 1), c(3000, 1)],
      );
      // 1000-1200 = -200 丢弃；其余前移 1200ms。
      expect(session.count, 2);
      expect(session.commentsIn(0, 99999).map((x) => x.time.inMilliseconds),
          [800, 1800]);
    });

    test('conversion 开启后弹幕文本转成简体，关闭时原样', () {
      final comments = [c(1000, 1, text: '這個彈幕很長')];
      final on = DanmakuSession(
          settings: const DanmakuSettings(conversion: true),
          comments: comments);
      expect(on.commentsIn(0, 99999).first.text, '这个弹幕很长');
      final off = DanmakuSession(
          settings: const DanmakuSettings(conversion: false),
          comments: comments);
      expect(off.commentsIn(0, 99999).first.text, '這個彈幕很長');
    });

    test('偏移与转换同时生效', () {
      final session = DanmakuSession(
        settings: const DanmakuSettings(conversion: true, offsetMs: 300),
        comments: [c(1000, 1, text: '彈幕')],
      );
      final first = session.commentsIn(0, 99999).first;
      expect(first.text, '弹幕');
      expect(first.time.inMilliseconds, 1300);
    });

    test('复制设置时只换一个字段，其余保持', () {
      const base = DanmakuSettings(fontSize: 30, blockRules: ['广告']);
      final next = base.copyWith(offsetMs: -800);
      expect(next.offsetMs, -800);
      expect(next.fontSize, 30);
      expect(next.blockRules, ['广告']);
      expect(base.offsetMs, 0);
    });
  });

  group('轨道分配', () {
    test('滚动弹幕：占用未满 55% 寿命的轨道可复用', () {
      const settings = DanmakuSettings();
      final lifetime = DanmakuPainter.scrollLifetime(settings);
      final first = LiveDanmaku(c(0, 1), 0, 0);
      // 时间过了寿命 60%：轨道 0 空出，新弹幕复用 0 而不是开新轨。
      final nowMs = (lifetime.inMilliseconds * 0.6).round();
      expect(pickScrollLane([first], nowMs, lifetime), 0);
      // 时间刚过 10%：轨道 0 仍占用 → 新轨 1。
      expect(pickScrollLane([first], 100, lifetime), 1);
    });

    test('固定弹幕：顶部与底部各自成轨', () {
      const settings = DanmakuSettings();
      final top = LiveDanmaku(c(0, 5), 0, 0);
      expect(pickFixedLane([top], 100, bottom: false, settings: settings), 1);
      // 底部与顶部不互斥：底部第一条也是 lane 0。
      expect(pickFixedLane([top], 100, bottom: true, settings: settings), 0);
    });
  });
}
