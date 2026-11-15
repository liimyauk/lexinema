import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 播放器键盘快捷键（P19 轮落地，P19.4 抽成可测组件）。
///
/// 原版证据：二进制符号 `_initKeyboard`/`_keyboard`/`_macShortcuts`
/// /`_macDisablingTextShortcuts`（播放器确有键盘处理）；**具体绑定不可恢复
/// （D5）**，按键集按 mpv/mac 播放器惯例重建：
///
/// * 空格 = 播放/暂停（播完态回 0 重播，与播放按钮同径）
/// * ← / → = 快退/快进 5 秒
/// * ↑ / ↓ = 音量 ±5
/// * M = 静音/取消静音
/// * F = 全屏切换（theaterMode）
/// * Esc = 退出全屏（仅全屏时绑定）
///
/// 独立成组件是为了让「按键 → 回调」的映射可以直接用
/// `tester.sendKeyEvent` 做回归测试（PlayerScreen 挂着真 mpv 无法整屏注入）。
class PlayerKeyboardShortcuts extends StatelessWidget {
  const PlayerKeyboardShortcuts({
    super.key,
    required this.child,
    required this.onPlayPause,
    required this.onSeek,
    required this.onVolume,
    required this.onToggleMute,
    required this.onToggleFullscreen,
    required this.onExitFullscreen,
    this.onEscape,
    this.theaterMode = false,
  });

  final Widget child;

  final VoidCallback onPlayPause;

  /// 相对跳转（秒；负值 = 快退）。
  final ValueChanged<int> onSeek;

  /// 音量增减（正值 = 加）。
  final ValueChanged<double> onVolume;
  final VoidCallback onToggleMute;
  final VoidCallback onToggleFullscreen;
  final VoidCallback onExitFullscreen;

  /// Esc 的统一处理（优先于「仅全屏时退出全屏」）：播放器在 Esc 上还要收
  /// 抽屉/小窗/取词浮层，这些状态下也要能按 Esc 退出。为 null 时按键集与
  /// 旧行为一致（只在 [theaterMode] 时绑定 onExitFullscreen）。
  final VoidCallback? onEscape;

  /// 是否处于全屏（theaterMode）：决定 Esc 是否绑定。
  final bool theaterMode;

  /// 按键 → 回调映射（测试也用它核对按键集）。
  Map<ShortcutActivator, VoidCallback> bindings() =>
      <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.space): onPlayPause,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            onSeek(-5),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            onSeek(5),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            onVolume(5),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            onVolume(-5),
        const SingleActivator(LogicalKeyboardKey.keyM): onToggleMute,
        const SingleActivator(LogicalKeyboardKey.keyF): onToggleFullscreen,
        if (onEscape != null)
          const SingleActivator(LogicalKeyboardKey.escape): onEscape!
        else if (theaterMode)
          const SingleActivator(LogicalKeyboardKey.escape): onExitFullscreen,
      };

  @override
  Widget build(BuildContext context) {
    // 注意嵌套方向：按键事件从**主焦点节点向上**派发，CallbackShortcuts
    // 的内部处理器挂在自己包裹的 Focus 上——Focus 必须在 CallbackShortcuts
    // **之内**（Flutter 文档标准形态）。反过来包（Focus 在外）时快捷键
    // 永远收不到按键（P19.4 实测：sendKeyEvent 全部不触发）。
    return CallbackShortcuts(
      bindings: bindings(),
      child: Focus(
        autofocus: true,
        child: child,
      ),
    );
  }
}
