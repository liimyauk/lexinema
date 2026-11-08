import 'package:flutter/material.dart';

/// 原版设置窗口 / 播放器面板里的开关（`Switch` 的替身）。
///
/// 尺寸与配色是**像素取证**的结果，不是估计值：
/// 原版 `analysis/ui_orig_settings_play.png`（3000×2000 的 2x 截图）里
/// 开关轨道为 **68×40 px**、滑块直径 **32 px**、左右留边 **4 px**，
/// 换算到逻辑点就是 **34×20 / 16 / 2**；选中与未选中轨道同尺寸，
/// 滑块左上/右上对齐处始终留 2pt。
///
/// 颜色（`analysis/evidence/settings_window.md` §2）：
/// - 选中轨道 `#1183FE`（＝系统蓝 `#0A84FF` 经截图色管偏移后的值，这里取主题强调色）
/// - 未选中轨道 `#3F3F42`（同页采样）
/// - 未选中滑块 `#929294`（＝系统灰 `#8E8E93` 偏移后的值）
/// - 选中滑块纯白
///
/// 为什么不用 `Switch`：Material 3 的 `Switch` 轨道是 52×32、滑块 24，
/// 比原版大一圈（真机截图对比见 `analysis/实施进度.md` 的 P3-2 段）；
/// `Switch` 的尺寸没有主题参数可调，只能整体缩放，缩放会让圆角与字距发虚。
class LexinemaSwitch extends StatelessWidget {
  const LexinemaSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.activeColor,
    this.overlay = false,
  });

  /// 轨道尺寸（逻辑点）。证据：2x 截图像素 68×40。
  static const Size trackSize = Size(34, 20);

  /// 滑块直径。证据：2x 截图像素 32。
  static const double thumbDiameter = 16;

  /// 滑块与轨道边缘的间距。证据：2x 截图像素 4 → 2pt。
  static const double inset = 2;

  /// 切换动画时长（Material 的开关是 200ms 量级，这里取 180ms）。
  static const Duration animationDuration = Duration(milliseconds: 180);

  /// 未选中轨道（原版暗色采样 `#3F3F42`）。
  static const Color trackOff = Color(0xFF3F3F42);

  /// 未选中滑块（原版暗色采样 `#929294`）。
  static const Color thumbOff = Color(0xFF929294);

  /// 亮色主题下的未选中轨道（macOS 系统开关采样 `#E9E9EB`）。
  static const Color lightTrackOff = Color(0xFFE9E9EB);

  /// 轨道与滑块的测试锚点（几何契约断言用）。
  static const Key trackKey = ValueKey<String>('lexinema-switch-track');
  static const Key thumbKey = ValueKey<String>('lexinema-switch-thumb');

  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool enabled;

  /// 选中轨道色；默认取主题强调色（设置页由 `settings.accentColor` 驱动）。
  final Color? activeColor;

  /// 播放器暗色浮层里的开关：未选中配色固定暗色（不随亮色主题变亮）。
  final bool overlay;

  @override
  Widget build(BuildContext context) {
    final active = activeColor ?? Theme.of(context).colorScheme.primary;
    final canTap = enabled && onChanged != null;
    // 亮色设置页的未选中开关是浅灰轨道 + 白滑块；播放器浮层始终暗色。
    final lightOff = !overlay && Theme.of(context).brightness == Brightness.light;
    final offTrack = lightOff ? lightTrackOff : trackOff;
    final offThumb = lightOff ? Colors.white : thumbOff;
    return Semantics(
      toggled: value,
      enabled: enabled,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: canTap ? () => onChanged!(!value) : null,
          child: AnimatedContainer(
            key: trackKey,
            duration: animationDuration,
            curve: Curves.easeOut,
            width: trackSize.width,
            height: trackSize.height,
            padding: const EdgeInsets.all(inset),
            decoration: BoxDecoration(
              color: value ? active : offTrack,
              borderRadius: BorderRadius.circular(trackSize.height / 2),
            ),
            child: AnimatedAlign(
              duration: animationDuration,
              curve: Curves.easeOut,
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                key: thumbKey,
                width: thumbDiameter,
                height: thumbDiameter,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: value ? Colors.white : offThumb,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
