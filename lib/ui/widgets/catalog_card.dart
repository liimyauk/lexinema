import 'dart:ui';

import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';
import '../../sources/media_source.dart';
import '../../theme/lexinema_colors.dart';
import '../../theme/tokens.dart';
import 'cached_remote_image.dart';

/// 服务器条目海报卡（圆角海报 + 悬停微缩放与毛玻璃播放钮 + 按需显隐角标 +
/// 续播进度条 + 标题/年份信息）。
class CatalogCard extends StatefulWidget {
  const CatalogCard({
    super.key,
    required this.item,
    required this.onOpen,
    required this.onToggleFavorite,
    required this.onTogglePlayed,
    this.sourceBadge,
    this.showRating = true,
  });

  final CatalogItem item;
  final VoidCallback onOpen;
  final VoidCallback onToggleFavorite;
  final VoidCallback onTogglePlayed;

  /// 聚合模式下左下角显示的来源小标签。
  final String? sourceBadge;

  /// 是否在副标题行展示评分（如 `2024 · ★ 8.7`）。
  final bool showRating;

  @override
  State<CatalogCard> createState() => _CatalogCardState();
}

class _CatalogCardState extends State<CatalogCard> {
  bool _hovered = false;
  int _lastOpenMs = 0;

  void _handleOpen() {
    // 1.2.0 修复：快速双击卡片不再重复打开详情页或重复开播。
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastOpenMs < 400) return;
    _lastOpenMs = now;
    widget.onOpen();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final showFav = _hovered || item.favorite;
    final showPlayed = _hovered || item.played;
    final hasProgress =
        (item.runTimeTicks ?? 0) > 0 && (item.positionTicks ?? 0) > 0;
    final unplayed = item.isSeries ? (item.unplayedItemCount ?? 0) : 0;
    final rating = widget.showRating &&
            item.communityRating != null &&
            item.communityRating! > 0
        ? item.communityRating!
        : null;
    final hasYear = item.year != null && item.year! > 0;
    final hasMetaRow = hasYear || rating != null;

    return RepaintBoundary(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: _handleOpen,
        behavior: HitTestBehavior.opaque,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: AnimatedContainer(
                duration: LexMotion.fast,
                curve: LexMotion.enter,
                decoration: BoxDecoration(
                  borderRadius:
                      BorderRadius.circular(LexinemaColors.cardRadius),
                  border: Border.all(
                    color: LexinemaColors.cardBorderColor(hovered: _hovered),
                    width: LexinemaColors.cardBorderWidth,
                  ),
                  boxShadow: LexinemaColors.cardHoverShadows(hovered: _hovered),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(
                    LexinemaColors.cardRadius - LexinemaColors.cardBorderWidth,
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      AnimatedScale(
                        scale: _hovered ? 1.04 : 1.0,
                        duration: LexMotion.base,
                        curve: LexMotion.enter,
                        child: Container(
                          color: LexinemaColors.card,
                          child: item.posterUrl != null
                              ? CachedRemoteImage(
                                  url: item.posterUrl!,
                                  maxWidth: 480,
                                )
                              : Center(
                                  child: Icon(
                                    Icons.movie_outlined,
                                    size: 36,
                                    color: LexinemaColors.textSecondary,
                                  ),
                                ),
                        ),
                      ),
                      // 悬停柔暗遮罩常驻 AnimatedOpacity（无模糊零 GPU 成本）；
                      // 含模糊的播放球仍仅在悬停时挂载，并用 TweenAnimationBuilder 平滑淡入。
                      IgnorePointer(
                        child: AnimatedOpacity(
                          opacity: _hovered ? 1 : 0,
                          duration: LexMotion.fast,
                          curve: _hovered ? LexMotion.enter : LexMotion.exit,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.black.withValues(alpha: 0.20),
                                  Colors.black.withValues(alpha: 0.42),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (_hovered)
                        IgnorePointer(
                          child: Center(
                            child: TweenAnimationBuilder<double>(
                              tween: Tween(begin: 0.0, end: 1.0),
                              duration: LexMotion.fast,
                              curve: LexMotion.enter,
                              builder: (_, t, child) => Opacity(
                                opacity: t,
                                child: Transform.scale(
                                  scale: 0.9 + 0.1 * t,
                                  child: child,
                                ),
                              ),
                              child: _playOrb(),
                            ),
                          ),
                        ),
                      // 续播进度条
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: _progressBar(item),
                      ),
                      // 左上角未看集数角标（仅剧集且 > 0）
                      if (unplayed > 0)
                        Positioned(
                          top: 6,
                          left: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6.5, vertical: 2),
                            decoration: BoxDecoration(
                              color: LexinemaColors.accent,
                              borderRadius: BorderRadius.circular(10),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x44000000),
                                  blurRadius: 6,
                                  offset: Offset(0, 2),
                                ),
                              ],
                            ),
                            child: Text(
                              unplayed > 99 ? '99+' : '$unplayed',
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                                height: 1.1,
                              ),
                            ),
                          ),
                        ),
                      // 左下角来源角标（聚合模式）
                      if (widget.sourceBadge != null &&
                          widget.sourceBadge!.isNotEmpty)
                        Positioned(
                          left: 6,
                          right: 6,
                          bottom: hasProgress ? 14 : 6,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.62),
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.16),
                                ),
                              ),
                              child: Text(
                                widget.sourceBadge!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                      // 右上角收藏 / 已看：平时仅保留已激活项，悬停时全部显现
                      Positioned(
                        top: 6,
                        right: 6,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (showFav)
                              _badgeButton(
                                icon: item.favorite
                                    ? Icons.favorite
                                    : Icons.favorite_border,
                                active: item.favorite,
                                tooltip: item.favorite
                                    ? S.unfavoriteAction
                                    : S.favoriteAction,
                                onTap: widget.onToggleFavorite,
                              ),
                            if (showFav && showPlayed) const SizedBox(width: 4),
                            if (showPlayed)
                              _badgeButton(
                                icon: item.played
                                    ? Icons.check_circle
                                    : Icons.check_circle_outline,
                                active: item.played,
                                tooltip: item.played
                                    ? S.unwatchedAction
                                    : S.markWatched,
                                onTap: widget.onTogglePlayed,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              item.title,
              maxLines: hasMetaRow ? 1 : 2,
              overflow: TextOverflow.ellipsis,
              style: LexType.body.copyWith(
                fontWeight: FontWeight.w500,
                height: 1.25,
                color: LexinemaColors.textPrimary,
              ),
            ),
            if (hasMetaRow) ...[
              const SizedBox(height: 2),
              Row(
                children: [
                  if (hasYear)
                    Text(
                      '${item.year}',
                      style: LexType.footnote.copyWith(
                        color: LexinemaColors.textSecondary,
                        fontFeatures: LexType.tabular,
                      ),
                    ),
                  if (hasYear && rating != null)
                    Text(
                      ' · ',
                      style: LexType.footnote.copyWith(
                        color: LexinemaColors.textSecondary,
                      ),
                    ),
                  if (rating != null) ...[
                    const Icon(
                      Icons.star_rounded,
                      size: 12,
                      color: Color(0xFFFFB020),
                    ),
                    const SizedBox(width: 2),
                    Text(
                      rating.toStringAsFixed(1),
                      style: LexType.footnote.copyWith(
                        fontWeight: FontWeight.w600,
                        color: LexinemaColors.textSecondary,
                        fontFeatures: LexType.tabular,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    ),
    );
  }

  Widget _progressBar(CatalogItem item) {
    final total = item.runTimeTicks ?? 0;
    final pos = item.positionTicks ?? 0;
    if (total <= 0 || pos <= 0) return const SizedBox.shrink();
    final fraction = (pos / total).clamp(0.0, 1.0);
    return Container(
      height: 3.0,
      margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.24),
        borderRadius: BorderRadius.circular(2),
      ),
      child: FractionallySizedBox(
        alignment: Alignment.centerLeft,
        widthFactor: fraction,
        child: Container(
          decoration: BoxDecoration(
            color: LexinemaColors.accent,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    );
  }

  Widget _playOrb() {
    final orb = Container(
      width: 42,
      height: 42,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
      ),
      child: const Icon(
        Icons.play_arrow_rounded,
        color: Colors.white,
        size: 24,
      ),
    );
    if (LexinemaColors.glassBlurSigma <= 0) return ClipOval(child: orb);
    return ClipOval(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: orb,
      ),
    );
  }

  Widget _badgeButton({
    required IconData icon,
    required bool active,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.all(5),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.52),
            shape: BoxShape.circle,
          ),
          child: Icon(
            icon,
            size: 14,
            color: active ? LexinemaColors.accent : Colors.white,
          ),
        ),
      ),
    );
  }
}

/// 服务器条目网格（与 app_shell.MediaGrid 同参的 CatalogItem 版）。
class CatalogGrid extends StatelessWidget {
  const CatalogGrid({
    super.key,
    required this.items,
    required this.onOpen,
    required this.onToggleFavorite,
    required this.onTogglePlayed,
  });

  final List<CatalogItem> items;
  final void Function(CatalogItem item) onOpen;
  final void Function(CatalogItem item) onToggleFavorite;
  final void Function(CatalogItem item) onTogglePlayed;

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(28, 12, 28, 24),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 170,
        childAspectRatio: 0.60,
        crossAxisSpacing: 14,
        mainAxisSpacing: 16,
      ),
      itemCount: items.length,
      itemBuilder: (context, i) => CatalogCard(
        item: items[i],
        onOpen: () => onOpen(items[i]),
        onToggleFavorite: () => onToggleFavorite(items[i]),
        onTogglePlayed: () => onTogglePlayed(items[i]),
      ),
    );
  }
}
