import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/queue_item.dart';
import '../sources/jellyfin/jellyfin_emby_source.dart';
import '../sources/media_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'app_shell.dart';
import '../l10n/app_strings.dart';

/// 视频页(对齐原版:全部 / 继续观看 / 最近添加 分段标签 + 刷新 + 空态)。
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

  /// 侧栏收起时，内容区左上要显示当前页标题（原版收起态真机取证：
  /// 「视频」20pt 粗体，与 tab 胶囊同一行；展开时没有标题）。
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
        // 页头(对齐原版):tab 胶囊容器居中 + 仅一个刷新按钮右对齐;
        // 本地扫描入口移至「文件源」页,与原版一致。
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
                        S.videos,
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: LexinemaColors.textPrimary,
                        ),
                      ),
                    ),
                  ),
                Align(alignment: Alignment.center, child: _segmentedTabs()),
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  child: IconButton(
                    tooltip: S.refresh,
                    onPressed: () {
                      _loadRemote();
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
              ? EmptyHint(text: S.emptyVideos)
              : MediaGrid(items: items),
        ),
      ],
    );
  }

  /// 原版:三个 tab 装在一个 #252528 全圆角胶囊容器里(高约 40pt),
  /// 选中项为 #3A3A3E 内层胶囊,未选中文字 #BEBEBF。
  Widget _segmentedTabs() {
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
          for (var i = 0; i < _tabs.length; i++)
            InkWell(
              onTap: () => setState(() => _tab = i),
              borderRadius: BorderRadius.circular(15),
              child: Container(
                margin: const EdgeInsets.symmetric(vertical: 5),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(
                  color: _tab == i
                      ? LexinemaColors.tabSelected
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Text(
                  _tabs[i],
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
