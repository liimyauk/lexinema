import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 播放器键盘快捷键。
///
/// 基础播放：
/// * 空格 = 播放/暂停
/// * ← / → = 快退/快进 5 秒
/// * ↑ / ↓ = 音量 ±5
/// * M = 静音/取消静音
/// * F = 全屏切换（theaterMode）
/// * Esc = 退出全屏或收起浮层
///
/// 语言学习与倍速（可选绑定）：
/// * A / Shift+← = 上一句；D / Shift+→ = 下一句
/// * R = 单句循环/复读当前句
/// * T = 切换译文遮罩（盲听模式）
/// * [ / ] = 减速 / 加速；\ = 恢复 1.0x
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
    this.onPreviousSentence,
    this.onNextSentence,
    this.onRepeatSentence,
    this.onToggleTranslation,
    this.onSpeedDown,
    this.onSpeedUp,
    this.onSpeedReset,
    this.onToggleAlwaysOnTop,
    this.onVideoVersions,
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

  /// Esc 的统一处理（优先于「仅全屏时退出全屏」）。
  final VoidCallback? onEscape;

  /// 是否处于全屏（theaterMode）：决定 Esc 是否绑定。
  final bool theaterMode;

  final VoidCallback? onPreviousSentence;
  final VoidCallback? onNextSentence;
  final VoidCallback? onRepeatSentence;
  final VoidCallback? onToggleTranslation;
  final VoidCallback? onSpeedDown;
  final VoidCallback? onSpeedUp;
  final VoidCallback? onSpeedReset;
  final VoidCallback? onToggleAlwaysOnTop;
  final VoidCallback? onVideoVersions;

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
        if (onPreviousSentence != null) ...{
          const SingleActivator(LogicalKeyboardKey.keyA): onPreviousSentence!,
          const SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true):
              onPreviousSentence!,
        },
        if (onNextSentence != null) ...{
          const SingleActivator(LogicalKeyboardKey.keyD): onNextSentence!,
          const SingleActivator(LogicalKeyboardKey.arrowRight, shift: true):
              onNextSentence!,
        },
        if (onRepeatSentence != null)
          const SingleActivator(LogicalKeyboardKey.keyR): onRepeatSentence!,
        if (onToggleAlwaysOnTop != null) ...{
          const SingleActivator(LogicalKeyboardKey.keyT): onToggleAlwaysOnTop!,
          if (onToggleTranslation != null)
            const SingleActivator(LogicalKeyboardKey.keyT, shift: true):
                onToggleTranslation!,
        } else if (onToggleTranslation != null)
          const SingleActivator(LogicalKeyboardKey.keyT): onToggleTranslation!,
        if (onVideoVersions != null)
          const SingleActivator(LogicalKeyboardKey.keyV, shift: true):
              onVideoVersions!,
        if (onSpeedDown != null)
          const SingleActivator(LogicalKeyboardKey.bracketLeft): onSpeedDown!,
        if (onSpeedUp != null)
          const SingleActivator(LogicalKeyboardKey.bracketRight): onSpeedUp!,
        if (onSpeedReset != null)
          const SingleActivator(LogicalKeyboardKey.backslash): onSpeedReset!,
      };

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: bindings(),
      child: Focus(
        autofocus: true,
        child: child,
      ),
    );
  }
}
