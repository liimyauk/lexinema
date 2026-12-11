import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../models/queue_item.dart';
import '../sources/media_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'app_shell.dart';
import 'widgets/infuse_widgets.dart';

/// 收藏页筛选（原版展开态 tab：全部 / 电影 / 节目 / 剧集 / 文件）。
enum FavoriteTab { all, movies, shows, episodes, files }

List<String> favoriteTabLabels() => [
      S.tabAll,
      S.tabMovies,
      S.tabShows,
      S.episodesLabel,
      S.files,
    ];

/// 单条收藏是否命中筛选（纯函数，便于契约测试）。
///
/// 分类依据：`entryKind`（movie / series / episode）+ `sourceType`
/// （文件型源 local/smb/ftp/webdav/nfs → 「文件」；服务器型 → 电影/节目/剧集）。
bool favoriteMatches(FavoriteTab tab, QueueItem item) {
  final kind = item.entryKind ?? '';
  final isFile = item.sourceType != null &&
      isFileSourceKind(sourceKindFromString(item.sourceType!));
  return switch (tab) {
    FavoriteTab.all => true,
    FavoriteTab.movies => kind == 'movie' && !isFile,
    FavoriteTab.shows => kind == 'series',
    FavoriteTab.episodes => kind == 'episode',
    FavoriteTab.files => isFile,
  };
}

/// 收藏页（Infuse 风格分段胶囊 + 镜像收养 + 海报网格）。
class FavoritesScreen extends StatefulWidget {
  const FavoritesScreen({super.key, this.collapsed = false});

  final bool collapsed;

  @override
  State<FavoritesScreen> createState() => _FavoritesScreenState();
}

class _FavoritesScreenState extends State<FavoritesScreen> {
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    // P7 #7：镜像收养（远端收藏过但从未本地播放的服务器条目）。
    // 异步补行后刷新；失败静默（离线时下次再试）。
    WidgetsBinding.instance.addPostFrameCallback((_) => _adopt());
  }

  Future<void> _adopt() async {
    final app = context.read<AppState>();
    await app.adoptRemoteFavoriteMirrors();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final items = app
        .favoritesList()
        .where((it) => favoriteMatches(FavoriteTab.values[_tab], it))
        .toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 14, 24, 8),
          child: SizedBox(
            height: 40,
            child: Stack(
              children: [
                if (widget.collapsed)
                  Positioned(
                    left: 28,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: Text(
                        S.favorites,
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                          color: LexinemaColors.textPrimary,
                        ),
                      ),
                    ),
                  ),
                Align(
                  alignment: Alignment.center,
                  child: InfuseSegmentedControl(
                    labels: favoriteTabLabels(),
                    selectedIndex: _tab,
                    onChanged: (i) => setState(() => _tab = i),
                  ),
                ),
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (items.isNotEmpty) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 9, vertical: 4),
                            decoration: BoxDecoration(
                              color: LexinemaColors.card,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: LexinemaColors.divider),
                            ),
                            child: Text(
                              '${items.length}',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: LexinemaColors.textSecondary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        Tooltip(
                          message: S.refresh,
                          child: Material(
                            color: LexinemaColors.card,
                            shape: CircleBorder(
                              side: BorderSide(color: LexinemaColors.divider),
                            ),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () {
                                _adopt();
                                setState(() {});
                              },
                              child: SizedBox(
                                width: 34,
                                height: 34,
                                child: Icon(
                                  Icons.refresh_rounded,
                                  size: 18,
                                  color: LexinemaColors.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: items.isEmpty
              ? InfuseEmptyState(
                  icon: Icons.favorite_border_rounded,
                  title: S.emptyFavorites,
                )
              : MediaGrid(items: items),
        ),
      ],
    );
  }
}
