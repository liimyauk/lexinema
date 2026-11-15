import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/playback/volume_model.dart';

/// 音量合成模型（基准音量 / 音量增强 / 静音 三者的关系）。
///
/// 这一组都是 P24 修掉的真实缺陷的回归护栏 —— 它们与「全屏按钮无效」同源：
/// 界面状态与真正驱动播放器的值接错了。
void main() {
  group('effectiveVolume：交给 mpv 的值', () {
    test('不增强不静音 = 基准音量', () {
      expect(effectiveVolume(base: 80, boostPercent: 0, muted: false), 80);
      expect(effectiveVolume(base: 0, boostPercent: 0, muted: false), 0);
      expect(effectiveVolume(base: 100, boostPercent: 0, muted: false), 100);
    });

    test('增强按百分比放大（100% = 两倍）', () {
      expect(effectiveVolume(base: 80, boostPercent: 50, muted: false), 120);
      expect(effectiveVolume(base: 80, boostPercent: 100, muted: false), 160);
      expect(effectiveVolume(base: 100, boostPercent: 100, muted: false), 200);
    });

    test('静音压过增强：输出恒 0（此前增强会无声解除静音）', () {
      expect(effectiveVolume(base: 80, boostPercent: 0, muted: true), 0);
      expect(effectiveVolume(base: 80, boostPercent: 100, muted: true), 0);
      expect(effectiveVolume(base: 100, boostPercent: 100, muted: true), 0);
    });

    test('基准 0 就是 0，不因增强而「复活」声音', () {
      expect(effectiveVolume(base: 0, boostPercent: 100, muted: false), 0);
    });

    test('越界夹取：base 0–100、boost 0–100', () {
      expect(effectiveVolume(base: 300, boostPercent: 0, muted: false), 100);
      expect(effectiveVolume(base: -50, boostPercent: 0, muted: false), 0);
      expect(effectiveVolume(base: 100, boostPercent: 500, muted: false), 200);
      expect(effectiveVolume(base: 100, boostPercent: -20, muted: false), 100);
    });
  });

  group('baseVolumeFromMpv：mpv 回流值是否可信', () {
    test('不增强不静音时可信（mpv 值就是基准）', () {
      expect(baseVolumeFromMpv(mpvVolume: 65, boostPercent: 0, muted: false), 65);
      expect(baseVolumeFromMpv(mpvVolume: 0, boostPercent: 0, muted: false), 0);
    });

    test('增强中不可信（回来的是放大后的值，会抹掉用户意图）', () {
      expect(baseVolumeFromMpv(mpvVolume: 160, boostPercent: 100, muted: false),
          isNull);
      expect(baseVolumeFromMpv(mpvVolume: 120, boostPercent: 50, muted: false),
          isNull);
    });

    test('静音中不可信（回来恒 0，会把基准清零）', () {
      expect(baseVolumeFromMpv(mpvVolume: 0, boostPercent: 0, muted: true),
          isNull);
    });

    test('可信时也夹到 0–100（mpv 可能报超范围值）', () {
      expect(baseVolumeFromMpv(mpvVolume: 150, boostPercent: 0, muted: false),
          100);
      expect(baseVolumeFromMpv(mpvVolume: -5, boostPercent: 0, muted: false), 0);
    });
  });

  group('toggleMute：静音切换', () {
    test('进入静音记住当前基准', () {
      final r = toggleMute(muted: false, currentBase: 72, previousBase: 40);
      expect(r.muted, isTrue);
      expect(r.base, 72);
    });

    test('基准为 0 时进入静音记 100（否则取消静音后永久无声）', () {
      final r = toggleMute(muted: false, currentBase: 0, previousBase: 40);
      expect(r.muted, isTrue);
      expect(r.base, 100);
    });

    test('取消静音恢复静音前的基准', () {
      final r = toggleMute(muted: true, currentBase: 100, previousBase: 72);
      expect(r.muted, isFalse);
      expect(r.base, 72);
    });
  });

  group('组合场景（真实路径）', () {
    test('拖到 55 → 增强 50% → 静音 → 取消 → 关增强', () {
      var base = 55.0;
      var boost = 0;
      var muted = false;
      var previous = 55.0;

      // 增强 50%：mpv 收到 82.5。
      boost = 50;
      expect(effectiveVolume(base: base, boostPercent: boost, muted: muted),
          82.5);

      // 静音：输出 0，但基准仍是 55。
      final m = toggleMute(muted: muted, currentBase: base, previousBase: previous);
      muted = m.muted;
      base = m.base;
      previous = m.base;
      expect(effectiveVolume(base: base, boostPercent: boost, muted: muted), 0);

      // 取消静音：回到 55 × 1.5 = 82.5（不是 55，也不是 55×2）。
      final u = toggleMute(muted: muted, currentBase: base, previousBase: previous);
      muted = u.muted;
      base = u.base;
      expect(effectiveVolume(base: base, boostPercent: boost, muted: muted),
          82.5);

      // 关掉增强：55。
      boost = 0;
      expect(effectiveVolume(base: base, boostPercent: boost, muted: muted), 55);
    });

    test('增强中拖动滑块：新位置就是新基准（不被增强后的 mpv 值污染）', () {
      var base = 80.0;
      const boost = 100;
      // mpv 收到 160；回流值不可信。
      expect(effectiveVolume(base: base, boostPercent: boost, muted: false), 160);
      expect(baseVolumeFromMpv(mpvVolume: 160, boostPercent: boost, muted: false),
          isNull);
      // 用户把滑块拖到 30 → 基准 30、mpv 收到 60。
      base = 30;
      expect(effectiveVolume(base: base, boostPercent: boost, muted: false), 60);
    });
  });
}
