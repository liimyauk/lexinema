/// 片段跳过模式 —— 对应原版 1.1.1 `models/segment_skip_mode.dart`。
///
/// 偏好键：`settings.player.introSkipMode` / `settings.player.creditsSkipMode`
/// （替代 1.0.0 的 bool `settings.player.skipIntro`；原版不迁移旧键——真机
/// defaults 两键并存且下拉仍显示「关闭」）。落盘值为枚举名（JSON 转换器
/// `segmentSkipModeNullableFromJson` 的 prefs 形态）。
///
/// 词表证据（contract_111 差分 + 真机 UI 截图 2026-10-24）：
/// * UI 标签四枚：「关闭」「显示按钮」「自动检测」「自动跳过」
///   （`contract_111/strings_zh_hc.txt` 新增行）。
/// * 枚举名 `never`/`detect` 在串池里与 segment 特征串相邻
///   （`never|segmentMarkers`、`segments|detect`），`ask`/`off` 同池孤立词。
///   「关闭 ↔ never、显示按钮 ↔ ask、自动检测 ↔ detect、自动跳过 ↔ auto」
///   为行为推断（D5，标注见 P13 方案）。
library;

import '../l10n/app_strings.dart';

/// 跳过模式。
enum SegmentSkipMode {
  /// 关闭：不查询、不显示按钮、不自动跳。
  never,

  /// 显示按钮：用服务器提供的片段，进入片段时显示跳过按钮。
  ask,

  /// 倒计时自动跳过（1.3.0）：先显示按钮并倒计时 3 秒自动跳过，期间可取消或立即跳过。
  countdown,

  /// 自动检测：服务器没有片段时用外部数据库（IntroDB / TheIntroDB）补查，
  /// 进入片段时显示跳过按钮。
  detect,

  /// 自动跳过：同 [detect] 的查询面，进入片段时直接 seek 到片段末尾。
  auto,
}

extension SegmentSkipModeLabel on SegmentSkipMode {
  /// 界面文案（设置页两个模式下拉的选项标签）。
  String get label => switch (this) {
        SegmentSkipMode.never => S.skipModeOff,
        SegmentSkipMode.ask => S.skipModeShowButton,
        SegmentSkipMode.countdown =>
          S.locale.languageCode == 'zh' ? '倒计时跳过' : 'Countdown (3s)',
        SegmentSkipMode.detect => S.skipModeAutoDetect,
        SegmentSkipMode.auto => S.skipModeAutoSkip,
      };
}

SegmentSkipMode segmentSkipModeFromName(String? name) {
  for (final mode in SegmentSkipMode.values) {
    if (mode.name == name) return mode;
  }
  return SegmentSkipMode.never;
}

/// 该模式是否需要外部数据库（IntroDB）兜底查询。
bool segmentModeWantsExternalLookup(SegmentSkipMode mode) =>
    mode == SegmentSkipMode.detect ||
    mode == SegmentSkipMode.countdown ||
    mode == SegmentSkipMode.auto;

/// 该模式是否在片段激活时显示按钮（ask/countdown/detect）。
bool segmentModeShowsButton(SegmentSkipMode mode) =>
    mode == SegmentSkipMode.ask ||
    mode == SegmentSkipMode.countdown ||
    mode == SegmentSkipMode.detect;
