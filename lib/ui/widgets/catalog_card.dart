import 'dart:ui';

import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';
import '../../sources/media_source.dart';
import '../../theme/lexinema_colors.dart';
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
  });

  final CatalogItem item;
  final VoidCallback onOpen;
  final VoidCallback onToggleFavorite;
  final VoidCallback onTogglePlayed;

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
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                decoration: BoxDecoration(
                  borderRadius:
                      BorderRadius.circular(LexinemaColors.cardRadius),
                  border: Border.all(
                    color: _hovered
                        ? LexinemaColors.accent.withValues(alpha: 0.55)
                        : (LexinemaColors.isLiquidGlass
                            ? LexinemaColors.glassBorder
                            : LexinemaColors.divider),
                    width: _hovered ? 1.5 : 1,
                  ),
                  boxShadow: _hovered && !LexinemaColors.isClassic
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: LexinemaColors.isLight ? 0.16 : 0.42,
                            ),
                            blurRadius: 16,
                            offset: const Offset(0, 6),
                          ),
                        ]
                      : const [],
                ),
                child: ClipRRect(
                  borderRadius:
                      BorderRadius.circular(LexinemaColors.cardRadius - 1),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Container(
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
                      // 悬停柔暗遮罩 + 居中毛玻璃播放图标（仅悬停时挂载 BackdropFilter，降低网格 GPU 开销）
                      if (_hovered)
                        IgnorePointer(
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
                            child: Center(
                              child: ClipOval(
                                child: BackdropFilter(
                                  filter:
                                      ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                                  child: Container(
                                    width: 42,
                                    height: 42,
                                    decoration: BoxDecoration(
                                      color:
                                          Colors.black.withValues(alpha: 0.45),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Colors.white
                                            .withValues(alpha: 0.25),
                                      ),
                                    ),
                                    child: const Icon(
                                      Icons.play_arrow_rounded,
                                      color: Colors.white,
                                      size: 24,
                                    ),
                                  ),
                                ),
                              ),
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
              maxLines: item.year != null && item.year! > 0 ? 1 : 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                height: 1.25,
                color: LexinemaColors.textPrimary,
              ),
            ),
            if (item.year != null && item.year! > 0) ...[
              const SizedBox(height: 2),
              Text(
                '${item.year}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: LexinemaColors.textSecondary,
                ),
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
      height: 3.5,
      margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black54,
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
