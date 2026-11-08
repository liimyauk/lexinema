import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/models/app_settings.dart';

/// 设置模型契约：取值形态逐字对齐原版 `NSUserDefaults` 实测
/// （`analysis/evidence/settings_window.md` §4）。
void main() {
  test('SubtitleStyle 编码与原版落盘字符串逐字一致', () {
    expect(
      SubtitleStyle.fallback.encode(),
      '{"originalColor":4292401368,"originalSize":20,"originalWeight":400,'
      '"translationColor":4294967295,"translationSize":23,"translationWeight":500,'
      '"backgroundColor":4278190080,"backgroundOpacity":0.55}',
    );
  });

  test('SubtitleStyle 往返与容错', () {
    expect(SubtitleStyle.decode(SubtitleStyle.fallback.encode()),
        SubtitleStyle.fallback);
    expect(SubtitleStyle.decode(null), SubtitleStyle.fallback);
    expect(SubtitleStyle.decode(''), SubtitleStyle.fallback);
    expect(SubtitleStyle.decode('{bad json'), SubtitleStyle.fallback);
    expect(SubtitleStyle.decode('[]'), SubtitleStyle.fallback);

    // 缺键/字符串数字也能读（plist 里可能是字符串）
    final partial = SubtitleStyle.decode(
        '{"originalSize":"24","backgroundOpacity":"0.8"}');
    expect(partial.originalSize, 24);
    expect(partial.backgroundOpacity, 0.8);
    expect(partial.originalColor, SubtitleStyle.fallback.originalColor);
  });

  test('SubtitleStyle.copyWith 只改指定字段', () {
    final style = SubtitleStyle.fallback.copyWith(translationSize: 30);
    expect(style.translationSize, 30);
    expect(style.originalSize, SubtitleStyle.fallback.originalSize);
    expect(style == SubtitleStyle.fallback, isFalse);
  });

  test('枚举 wire 值对齐原版实测取值', () {
    expect(AppLanguage.system.wire, 'system');
    expect(AppLanguage.english.wire, 'en');
    expect(AppLanguage.simplifiedChinese.wire, 'zh-CN');
    expect(AppThemeMode.dark.wire, 'dark');
    expect(AccentColor.blue.wire, 'blue');
    expect(AccentColor.values.map((c) => c.wire).toList(),
        ['blue', 'purple', 'pink', 'red', 'orange', 'green']);
    expect(PlaybackMode.sequential.wire, 'sequential');
    // 四个播放模式 wire 值全部是原版 1.1.1 真机实测（2026-10-25 点齿轮面板
    // 四个方块后读 `settings.player.playbackMode`），不是从文案推断的。
    expect(PlaybackMode.singleOnce.wire, 'single');
    expect(PlaybackMode.singleLoop.wire, 'repeatOne');
    expect(PlaybackMode.listLoop.wire, 'repeatAll');
    expect(PlayerCacheMode.followLearning.wire, 'followLearning');
    expect(SubtitleLanguage.simplifiedChinese.wire, 'zh-CN');
  });

  test('UI 文案对齐原版设置窗口截图', () {
    expect(AppLanguage.system.label, '跟随系统');
    expect(AppThemeMode.light.label, '亮色');
    expect(AccentColor.pink.label, '粉色');
    expect(PlaybackMode.listLoop.label, '列表循环');
    expect(SubtitleLanguage.auto.label, '自动');
  });

  test('未知取值退回默认，不抛错', () {
    expect(AppLanguage.fromWire('fr'), AppLanguage.system);
    expect(AppThemeMode.fromWire(null), AppThemeMode.system);
    expect(AccentColor.fromWire('magenta'), AccentColor.blue);
    expect(PlaybackMode.fromWire('shuffle'), PlaybackMode.sequential);
    // 实测值直读。
    expect(PlaybackMode.fromWire('single'), PlaybackMode.singleOnce);
    expect(PlaybackMode.fromWire('repeatOne'), PlaybackMode.singleLoop);
    expect(PlaybackMode.fromWire('repeatAll'), PlaybackMode.listLoop);
    // 早期克隆的推断值只做读兼容（写盘一律用实测值）。
    expect(PlaybackMode.fromWire('singleOnce'), PlaybackMode.singleOnce);
    expect(PlaybackMode.fromWire('singleLoop'), PlaybackMode.singleLoop);
    expect(PlaybackMode.fromWire('listLoop'), PlaybackMode.listLoop);
    expect(PlayerCacheMode.fromWire('turbo'), PlayerCacheMode.followLearning);
    expect(SubtitleLanguage.fromWire('xx'), SubtitleLanguage.auto);
  });

  test('formatBytes：原版「已占用」文本形态（1024 进制、1 位小数）', () {
    expect(formatBytes(0), '0 B');
    expect(formatBytes(1023), '1023 B');
    expect(formatBytes(10854), '10.6 KB'); // 原版日志行实测 10.6 KB
    expect(formatBytes(23173529), '22.1 MB'); // 原版图片缓存行实测 22.1 MB
    expect(formatBytes(2 * 1024 * 1024 * 1024), '2.0 GB');
  });

  test('字幕样式候选集覆盖当前取值', () {
    expect(SubtitleStyle.colorOptions, contains(SubtitleStyle.fallback.originalColor));
    expect(
        SubtitleStyle.colorOptions, contains(SubtitleStyle.fallback.translationColor));
    expect(SubtitleStyle.backgroundOptions,
        contains(SubtitleStyle.fallback.backgroundColor));
    expect(SubtitleStyle.fontWeightOptions,
        contains(SubtitleStyle.fallback.translationWeight));
  });
}
