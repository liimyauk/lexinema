import 'package:flutter/material.dart';

import '../../sources/media_source.dart';
import '../../theme/lexinema_colors.dart';
import '../../l10n/app_strings.dart';
import 'cached_remote_image.dart';

/// 服务器条目海报卡（原版 media_card 风格：圆角海报 + 下方两行标题 +
/// 已看/收藏角标 + 续播进度条）。
///
/// 自旧 `ServerCatalogScreen._ServerCard` 提取为公共件（P17）：服务器首页
/// 横滑栏目、查看全部列表页、库详情页网格共用同一张卡。
class CatalogCard extends StatelessWidget {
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
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      color: LexinemaColors.card,
                      child: item.posterUrl != null
                          ? CachedRemoteImage(url: item.posterUrl!)
                          : Center(
                              child: Icon(Icons.movie_outlined,
                                  size: 36, color: LexinemaColors.textSecondary)),
                    ),
                  ),
                ),
                // 已看 / 续播进度角标。
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _progressBar(),
                ),
                Positioned(
                  top: 4,
                  right: 4,
                  child: Row(
                    children: [
                      _badgeButton(
                        icon: item.favorite
                            ? Icons.favorite
                            : Icons.favorite_border,
                        active: item.favorite,
                        tooltip: item.favorite
                            ? S.unfavoriteAction
                            : S.favoriteAction,
                        onTap: onToggleFavorite,
                      ),
                      const SizedBox(width: 2),
                      _badgeButton(
                        icon: item.played
                            ? Icons.check_circle
                            : Icons.check_circle_outline,
                        active: item.played,
                        tooltip:
                            item.played ? S.unwatchedAction : S.markWatched,
                        onTap: onTogglePlayed,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(item.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 13,
                  height: 1.25,
                  color: LexinemaColors.textPrimary)),
        ],
      ),
    );
  }

  Widget _progressBar() {
    final total = item.runTimeTicks ?? 0;
    final pos = item.positionTicks ?? 0;
    if (total <= 0 || pos <= 0) return const SizedBox.shrink();
    final fraction = (pos / total).clamp(0.0, 1.0);
    return Container(
      height: 3,
      margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black45,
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
          padding: const EdgeInsets.all(4),
          decoration: const BoxDecoration(
            color: Colors.black45,
            shape: BoxShape.circle,
          ),
          child: Icon(icon,
              size: 15,
              color:
                  active ? LexinemaColors.accent : LexinemaColors.textPrimary),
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
