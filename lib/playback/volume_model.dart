/// 播放器音量合成 —— 把「滑块基准音量 / 音量增强 / 静音」三者的关系写成纯函数。
///
/// 缺陷背景（P24，与「全屏按钮无效」同类的**状态接线错误**）：
/// * 音量增强的基准取的是**落盘偏好**（`settings.player.volume`），而滑块
///   松手才落盘 —— 拖完滑块立刻调增强，音量会跳回旧值再叠倍数；
/// * 增强后 mpv `volume` 可到 150+，`stream.volume` 又把 `_volume` 覆盖成
///   150，于是 `Slider(max: 100)` 的位置失真，再拖一下就抹掉增强；
/// * 静音后调增强，`setVolume(0)` 被增强值覆盖 → 静音被无声解除；
/// * 取消静音恢复的是静音前的**原始**值，增强开着时声音突然变小。
///
/// 模型：两个独立量 ——
/// * `base`：用户意图音量（0–100，滑块直接操作它，落盘也是它）；
/// * `boostPercent`：增益百分比（0–100，0 = 不增强、100 = 两倍）；
/// * `muted`：静音开关（压过一切，输出恒 0）。
/// 交给 mpv 的值 = `muted ? 0 : base * (1 + boostPercent/100)`。
library;

/// 音量增强上限（百分比；100% = 两倍）。
const int volumeModelMaxBoostPercent = 100;

/// 交给 mpv 的音量（0–200；静音恒 0）。
double effectiveVolume({
  required double base,
  required int boostPercent,
  required bool muted,
}) {
  if (muted) return 0;
  final b = base.clamp(0.0, 100.0);
  final p = boostPercent.clamp(0, volumeModelMaxBoostPercent);
  return b * (1 + p / 100);
}

/// 从 mpv 回来的音量反推基准音量。
///
/// 只在「未静音且未增强」时可信（此时 mpv 值就是基准值）；增强或静音状态下
/// 回来的值不能反向覆盖用户意图，返回 null 表示「不要更新基准」。
double? baseVolumeFromMpv({
  required double mpvVolume,
  required int boostPercent,
  required bool muted,
}) {
  if (muted || boostPercent != 0) return null;
  return mpvVolume.clamp(0.0, 100.0);
}

/// 静音切换后的（base, muted）；取消静音时保留用户静音前的基准音量。
///
/// [currentBase] 是当前基准音量，[previousBase] 是进入静音时记下的值。
({double base, bool muted}) toggleMute({
  required bool muted,
  required double currentBase,
  required double previousBase,
}) {
  if (!muted) {
    // 进入静音：记住当前基准（0 音量也记 100，避免「静音→取消」变成永久静音）。
    return (base: currentBase > 0 ? currentBase : 100, muted: true);
  }
  // 取消静音：恢复静音前的基准。
  return (base: previousBase.clamp(0.0, 100.0), muted: false);
}
