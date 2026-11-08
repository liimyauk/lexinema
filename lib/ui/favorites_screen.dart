import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../models/queue_item.dart';
import '../sources/media_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'app_shell.dart';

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

/// 收藏页 —— 对齐原版：展开态只有筛选 tab + 刷新；侧栏收起时左侧补
/// 「收藏」标题（原版收起态真机取证；展开态没有标题）。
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
          padding: const EdgeInsets.fromLTRB(0, 12, 20, 0),
          child: SizedBox(
            height: 40,
            child: Stack(
              children: [
                if (widget.collapsed)
                  Positioned(
                    left: 18,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: Text(
                        S.favorites,
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: LexinemaColors.textPrimary,
                        ),
                      ),
                    ),
                  ),
                Align(alignment: Alignment.center, child: _tabs()),
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  child: IconButton(
                    tooltip: S.refresh,
                    onPressed: () {
                      _adopt();
                      setState(() {});
                    },
                    icon: Icon(Icons.refresh,
                        size: 21, color: LexinemaColors.textSecondary),
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: items.isEmpty
              ? EmptyHint(text: S.emptyFavorites)
              : MediaGrid(items: items),
        ),
      ],
    );
  }

  Widget _tabs() {
    final labels = favoriteTabLabels();
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      decoration: BoxDecoration(
        color: LexinemaColors.tabContainer,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < labels.length; i++)
            InkWell(
              onTap: () => setState(() => _tab = i),
              borderRadius: BorderRadius.circular(15),
              child: Container(
                margin: const EdgeInsets.symmetric(vertical: 5),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: _tab == i
                      ? LexinemaColors.tabSelected
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Text(
                  labels[i],
                  style: TextStyle(
                    fontSize: 14,
                    height: 1,
                    color: _tab == i
                        ? LexinemaColors.textPrimary
                        : LexinemaColors.tabUnselectedText,
                    fontWeight: _tab == i ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
