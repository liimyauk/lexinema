import 'package:flutter/widgets.dart';

/// 画面比例模式 —— 对应原版 1.2.0 `playback/video_fit.dart`
/// （AOT 串池证据：`package:vidzer/playback/video_fit.dart`、枚举序列化符号
/// `VideoFit.`、播放器面板键 `player_settings_video_fit` 与逐项键
/// `player_settings_fit_<wire>`；界面文案取自 1.2.0 字符串池
/// 「画面比例 / 适应 / 填满 / 拉伸」）。
///
/// 原版没有给这一项单独的偏好键（`contract_120/pref_keys.txt` 里没有
/// `settings.player.videoFit`），只随播放器会话存在 —— 与 `defaultSpeed` 同口径，
/// 因而不落盘。与 `settings.player.adaptAspectRatio`（「播放器大小自适应」=
/// window 跟随视频长宽比）是两件不同的事：那个管窗口尺寸，这个管画面在窗口里的
/// 缩放方式。
enum VideoFit {
  /// 适应：完整画面（留黑边）。
  contain,

  /// 填满：等比放大到铺满（裁边）。
  cover,

  /// 拉伸：非等比铺满（不留黑边、不变形保护）。
  stretch;

  /// 交给 `Video`/`FittedBox` 的 `BoxFit`。
  BoxFit get boxFit => switch (this) {
        VideoFit.contain => BoxFit.contain,
        VideoFit.cover => BoxFit.cover,
        VideoFit.stretch => BoxFit.fill,
      };

  /// 面板键后缀（原版 `player_settings_fit_<wire>` 的 wire 值）。
  String get wire => name;
}
