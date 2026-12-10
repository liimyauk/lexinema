import 'dart:ui';

import 'package:flutter/material.dart';

import '../../../theme/lexinema_colors.dart';

/// 播放器控制栏的**锚定浮层**（原版 1.1.1 形态）。
///
/// 取证（2026-10-25 真机，`screencapture -l <window>` 2x 逐像素测量）：
/// 原版齿轮 / 速度表盘 / 字幕三个按钮点开的都是**贴着按钮上沿弹出的浮层**，
/// 不是 Material 的底部 sheet：
///
/// * 面板底色 `#2C2C2F`（采样 44,44,47），圆角约 10pt，右上角带投影；
/// * 左缘与触发按钮**中心**对齐后向左展开，面板底边距控制栏约 6pt；
/// * 宽度由内容决定（齿轮面板 ~300pt，速度菜单 ~110pt）；
/// * 点击面板外任意处关闭（与 Flutter `Drawer` 同语义，原版实测一致）。
///
/// 这一层只负责「定位 + 背板 + 关闭手势」，具体内容由调用方给 [builder]。
/// 之所以不用 `showMenu` / `PopupMenuButton`：Material 的弹出菜单带自己的
/// 内边距、分隔线与菜单项高度（48pt），与原版行高（约 36pt）差一截。
class PlayerPopover extends StatelessWidget {
  const PlayerPopover({
    super.key,
    required this.anchor,
    required this.width,
    required this.child,
    this.gap = 6,
    this.below = false,
  });

  /// 触发按钮在**屏幕坐标**里的矩形（`RenderBox.localToGlobal` 结果）。
  final Rect anchor;

  /// 面板宽度（原版按内容自适应，这里由调用方按取证值给出）。
  final double width;

  /// 面板底边与锚点顶边的间距（原版采样 6pt）。
  final double gap;

  /// 弹出方向。默认**朝上生长**（控制栏按钮：底边贴按钮上沿）；信息栏 ⓘ 的
  /// 播放详情原版贴在按钮**下方**（取证：固定宽面板贴在 ⓘ 下方）——顶边贴
  /// 按钮下沿、超出窗口下缘的内容自带滚动。
  final bool below;

  final Widget child;

  /// 面板底色（原版采样 `#2C2C2F`）。
  static const Color background = Color(0xFF2C2C2F);

  /// 面板圆角半径（原版 2x 截图圆角 20px → 10pt）。
  static const double radius = 10;

  /// 行高：齿轮面板四行在原版里各占 36pt（2x 截图 72px）。
  static const double rowHeight = 36;

  /// 行内左右留白（原版 2x 采样 32px → 16pt；字幕菜单实测左缘 39.5pt =
  /// 16pt 留白 + 24pt 图标槽位）。
  static const double rowPadding = 16;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // 右对齐到锚点中心：面板向右最多长到屏幕边距内，向左可以覆盖得多一些。
    final maxLeft = media.size.width - width - 12;
    final left = (anchor.center.dx - 24).clamp(12.0, maxLeft < 12 ? 12.0 : maxLeft);
    // 朝上生长：底边贴按钮上沿 + gap；朝下生长（below）：顶边贴按钮下沿 + gap。
    final bottom = below ? null : media.size.height - (anchor.top - gap);
    final top = below ? anchor.bottom + gap : null;
    // 朝下生长的面板做高度上限 + 滚动（ⓘ 在窗口顶部，余量可能不足一行）。
    final maxHeight = below
        ? (media.size.height - top! - 12).clamp(120.0, double.infinity)
        : null;

    return Stack(
      children: [
        // 面板下是透明手势层：点击面板外关闭（原版实测语义）。
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.of(context).pop(),
          ),
        ),
        Positioned(
          left: left,
          top: top,
          bottom: bottom,
          width: width,
          child: Material(
            color: Colors.transparent,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x66000000),
                    blurRadius: 20,
                    offset: Offset(0, 8),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(radius),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: background.withValues(alpha: 0.82),
                      borderRadius: BorderRadius.circular(radius),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    ),
                    child: maxHeight == null
                        ? child
                        : ConstrainedBox(
                            constraints:
                                BoxConstraints(maxHeight: maxHeight),
                            child: SingleChildScrollView(child: child),
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 打开一个锚定浮层；返回后调用方无需再关心路由。
Future<void> showPlayerPopover({
  required BuildContext context,
  required Rect anchor,
  required double width,
  required WidgetBuilder builder,
  double gap = 6,
  bool below = false,
}) {
  return Navigator.of(context, rootNavigator: true).push(
    PageRouteBuilder<void>(
      opaque: false,
      barrierColor: Colors.transparent,
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (ctx, _, __) => PlayerPopover(
        anchor: anchor,
        width: width,
        gap: gap,
        below: below,
        child: Builder(builder: builder),
      ),
    ),
  );
}

/// 浮层里的一行（图标 + 标题 + 右侧尾随件）。
///
/// 行高 36pt、左右留白 16pt、图标 18pt、标题 14pt（均为原版 2x 截图像素换算），
/// 右侧尾随件在原版里是「当前值文本」（音量增强的 `+0%`）或 `>` 指示。
class PlayerPopoverRow extends StatelessWidget {
  const PlayerPopoverRow({
    super.key,
    this.icon,
    required this.title,
    this.trailing,
    this.onTap,
    this.selected = false,
    this.reserveIconGutter = false,
    this.fontSize = 14,
    this.height,
  });

  /// 行首图标。原版**字幕菜单的行没有图标**（只有齿轮面板有），
  /// 所以这里是可选的；给了就渲染图标 + 12pt 间距。
  final IconData? icon;
  final String title;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool selected;

  /// 无图标时是否仍保留图标列宽度。原版字幕菜单的行**没有图标**，但文字左缘
  /// 落在 39.5pt（2x 截图实测）＝ 16pt 留白 + 24pt 图标槽位对齐。
  final bool reserveIconGutter;

  /// 文字字号。齿轮面板 14pt；字幕菜单 12.5pt（原版文件名 `lexinema_sample.srt`
  /// 在 166.5pt 宽面板里正好放下，2x 截图文字宽 107.5pt）。
  final double fontSize;

  /// 行高。齿轮面板 36pt；**字幕菜单 32pt**（原版四个文字带中心距实测
  /// 33.75/32.25/31.25pt）。null 用默认 [PlayerPopover.rowHeight]。
  final double? height;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        height: height ?? PlayerPopover.rowHeight,
        child: Padding(
          padding:
              const EdgeInsets.symmetric(horizontal: PlayerPopover.rowPadding),
          child: Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 18, color: Colors.white),
                const SizedBox(width: 12),
              ] else if (reserveIconGutter)
                const SizedBox(width: 24),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: fontSize,
                    color: selected
                        ? LexinemaColors.overlayTextPrimary
                        : Colors.white,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 8),
                trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 浮层里的分隔线（原版字幕菜单里「关闭 / 轨道列表」与「搜索字幕」之间有一条）。
class PlayerPopoverDivider extends StatelessWidget {
  const PlayerPopoverDivider({super.key});

  @override
  Widget build(BuildContext context) => Container(
        height: 1,
        color: LexinemaColors.overlayDivider,
      );
}
