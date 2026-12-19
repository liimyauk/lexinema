import 'dart:ui';

import 'package:flutter/material.dart';

import '../../theme/lexinema_colors.dart';

/// 统一界面风格材质容器（液态玻璃 / 毛玻璃 / 经典简约）。
///
/// * **液态玻璃（Liquid Glass）**：强高斯模糊 + 通透底色 + 顶部镜面折射高光 + 高亮细边框 + 柔和悬浮阴影。
/// * **毛玻璃（Frosted Glass）**：中等高斯模糊 + 雾面半透明底色 + 柔光描边 + 轻阴影。
/// * **经典简约（Classic）**：零模糊（跳过 BackdropFilter）+ 实心纯色底 + 清晰 1px 边框 + 无阴影。
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius,
    this.padding,
    this.color,
    this.borderColor,
    this.sigma,
    this.showShadow = true,
    this.darkOverlay = false,
    this.border = true,
  });

  final Widget child;
  final BorderRadius? borderRadius;
  final EdgeInsetsGeometry? padding;
  final Color? color;
  final Color? borderColor;
  final double? sigma;
  final bool showShadow;

  /// true 时使用播放器固定暗色玻璃材质（不随亮色模式变白）。
  final bool darkOverlay;
  final bool border;

  @override
  Widget build(BuildContext context) {
    final radius = borderRadius ?? BorderRadius.circular(LexinemaColors.panelRadius);
    final blurSigma = sigma ?? LexinemaColors.glassBlurSigma;
    final bgColor = color ??
        (darkOverlay
            ? LexinemaColors.playerOverlaySurface
            : LexinemaColors.glassSurface);
    final strokeColor = borderColor ??
        (darkOverlay
            ? LexinemaColors.playerOverlayBorder
            : LexinemaColors.glassBorder);
    final specular = darkOverlay
        ? LexinemaColors.playerSpecularGradient
        : LexinemaColors.liquidSpecularGradient;
    final shadows = showShadow
        ? (darkOverlay
            ? (LexinemaColors.isClassic
                ? const <BoxShadow>[]
                : [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: LexinemaColors.isLiquidGlass ? 0.45 : 0.28,
                      ),
                      blurRadius: LexinemaColors.isLiquidGlass ? 26 : 14,
                      offset: const Offset(0, 8),
                    ),
                  ])
            : LexinemaColors.glassShadows)
        : const <BoxShadow>[];

    final strokeWidth = LexinemaColors.isClassic ? 1.0 : 0.6;
    Widget surface = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: bgColor,
        gradient: specular,
        borderRadius: radius,
        border: border ? Border.all(color: strokeColor, width: strokeWidth) : null,
      ),
      child: child,
    );

    if (blurSigma > 0) {
      surface = ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
          child: surface,
        ),
      );
    } else {
      surface = ClipRRect(
        borderRadius: radius,
        child: surface,
      );
    }

    if (shadows.isEmpty) return surface;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: shadows,
      ),
      child: surface,
    );
  }
}

/// 窗口底层统一背景：保证主窗口、媒体库、详情页、设置窗口与 Hero 底部渐变
/// 颜色完全一致，不产生局部色斑或页面切换色差。
class AmbientStyleBackdrop extends StatelessWidget {
  const AmbientStyleBackdrop({
    super.key,
    required this.baseColor,
    required this.child,
  });

  final Color baseColor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(color: baseColor, child: child);
  }
}
