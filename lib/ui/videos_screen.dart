import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../models/queue_item.dart';
import '../sources/jellyfin/jellyfin_emby_source.dart';
import '../sources/media_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'app_shell.dart';
import 'widgets/infuse_widgets.dart';

/// 视频页（Infuse 风格分段胶囊 + 远端/本地混合媒体网格）。
///
/// 数据源是关系表（`media_entries` ⋈ `media_versions` ⋈ `user_data`，
/// `AppState.libraryItems`）——刮削入库、服务器播放、打开文件三条通道
/// 都进这组表（P7）。服务器/文件源条目给占位目标，点卡片时
/// `prepareForReplay` 现场重建直链。
///
/// P17(G6):补远端数据面——已登录服务器的「继续观看 / 最近添加」并入
/// 对应分段（原版 videosRemote*GroupsProvider），未播放过的服务器内容
/// 不再与视频页完全隔离；条目用 `${sourceId}:${itemId}` 占位键，
/// 点按走同一条 `prepareForReplay` 重建通道。
class VideosScreen extends StatefulWidget {
  const VideosScreen({super.key, this.collapsed = false});

  /// 侧栏收起时，内容区左上显示当前页标题。
  final bool collapsed;

  @override
  State<VideosScreen> createState() => _VideosScreenState();
}

class _VideosScreenState extends State<VideosScreen> {
  int _tab = 0; // 0 全部 1 继续观看 2 最近添加

  /// 远端并入缓存（按 tab；刷新按钮重取）。只并入已持有会话的源，
  /// 视频页不触发新的登录。
  List<QueueItem> _remoteResume = const [];
  List<QueueItem> _remoteLatest = const [];
  bool _remoteLoading = false;

  static List<String> get _tabs => [S.tabAll, S.tabContinue, S.tabRecent];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadRemote();
    });
  }

  Future<void> _loadRemote() async {
    final app = context.read<AppState>();
    if (_remoteLoading) return;
    _remoteLoading = true;
    final resume = <QueueItem>[];
    final latest = <QueueItem>[];
    for (final cfg in app.sourceConfigs) {
      if (!isServerSourceKind(cfg.kind)) continue;
      final src = app.sourceInstance(cfg.id);
      if (src is! JellyfinEmbySource || !src.isLoggedIn) continue;
      try {
        final catalog = app.catalogService;
        resume.addAll([
          for (final item in await catalog.resume(src))
            _remoteQueueItem(cfg.id, item)
        ]);
        latest.addAll([
          for (final item in await catalog.latest(src))
            _remoteQueueItem(cfg.id, item)
        ]);
      } catch (_) {
        // 单个源不可达不拖垮视频页；下次刷新再试。
      }
    }
    _remoteLoading = false;
    if (!mounted) return;
    setState(() {
      _remoteResume = resume;
      _remoteLatest = latest;
    });
  }

  /// 远端条目 → 展示队列项：占位目标 + `${sourceId}:${itemId}` 键，
  /// 点击时 `prepareForReplay` 重建直链（与服务器播放落库的键同形）。
  QueueItem _remoteQueueItem(String sourceId, CatalogItem item) => QueueItem(
        key: '$sourceId:${item.id}',
        title: item.title,
        target: const StreamTarget(),
        posterUrl: item.posterUrl,
        sourceId: sourceId,
        remoteItemId: item.id,
        startPosition: item.positionTicks != null && item.positionTicks! > 0
            ? Duration(microseconds: item.positionTicks! ~/ 10)
            : null,
        entryKind: item.type,
        year: item.year,
        overview: item.overview,
        seriesId: item.seriesId,
        seriesName: item.seriesName,
        seasonNumber: item.seasonNumber,
        episodeNumber: item.episodeNumber,
      );

  List<QueueItem> _itemsForTab(AppState app) {
    final local = switch (_tab) {
      1 => app.libraryItems(watching: true),
      2 => app.libraryItems(), // 已按 added_at DESC 排序
      _ => app.libraryItems(),
    };
    if (_tab == 0) return local;
    final remote = _tab == 1 ? _remoteResume : _remoteLatest;
    if (remote.isEmpty) return local;
    // 已进关系表的条目以本地形态为准，避免同一内容出现两张卡。
    final seen = {
      for (final it in local)
        if (it.sourceId != null && it.remoteItemId != null)
          '${it.sourceId}:${it.remoteItemId}',
    };
    return [
      ...local,
      ...remote.where((it) => !seen.contains(it.key)),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final items = _itemsForTab(app);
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
                        S.videos,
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
                    labels: _tabs,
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
                                _loadRemote();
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
                  icon: Icons.movie_filter_outlined,
                  title: S.emptyVideos,
                )
              : MediaGrid(items: items),
        ),
      ],
    );
  }
}
