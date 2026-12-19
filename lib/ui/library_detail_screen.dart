import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/network_exception.dart';
import '../sources/jellyfin/jellyfin_emby_source.dart';
import '../sources/jellyfin/jellyfin_api_gateway.dart'
    show CatalogFilters, JellyfinAuthException;
import '../sources/media_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import '../l10n/app_strings.dart';
import 'server_item_actions.dart';
import 'widgets/catalog_card.dart';
import 'widgets/infuse_widgets.dart';

/// 库详情页（P17，G5/G2/G3/G8：原版 `LibraryDetailScreen` 同构——
/// 内容网格 + 分区 chips + 筛选抽屉 + 排序按钮 + 滚动加载更多 +
/// 文件夹/季下钻，一屏齐备；克隆此前缺这整块屏，排序/筛选没有挂载点）。
///
/// * 排序：8 维度（名称/加入日期/发行日期/年份/公众评分/影评人评分/
///   播放时长/随机）× 升降序，走服务端 `SortBy`/`SortOrder`，
///   按库持久化（原版 `library-sort-*` 键族）。
/// * 筛选：维度动态取自 `GET /Items/Filters`（类型/年份/家长分级）+
///   播放状态（已播放/未播放）+ 收藏，带「清除筛选」；走服务端
///   `Filters`/`Genres`/`Years`/`OfficialRatings` 参数。
/// * 分页：滚动触底增量加载（`StartIndex`），失败显示「加载更多失败。」
///   并可重试——替换旧实现「一次拉 Limit=2000」的静默截断。
/// * 下钻：Series/Season/文件夹进同屏容器模式（直陈子项）。
class LibraryDetailScreen extends StatefulWidget {
  const LibraryDetailScreen({
    super.key,
    required this.sourceId,
    this.view,
    this.parentId,
    this.parentTitle,
  });

  final String sourceId;

  /// 顶层入口：媒体库视图（排序偏好按 view.id 持久化）。
  final CatalogView? view;

  /// 下钻入口：容器（Series/Season/文件夹），排序仅在会话内生效。
  final String? parentId;
  final String? parentTitle;

  @override
  State<LibraryDetailScreen> createState() => _LibraryDetailScreenState();
}

/// 原版排序维度（含 1.2.1 新增 `DateLastContentAdded` 最新一集加入日期）。
const List<String> _sortDimensions = [
  'SortName',
  'DateCreated',
  'DateLastContentAdded',
  'PremiereDate',
  'ProductionYear',
  'CommunityRating',
  'CriticRating',
  'Runtime',
  'Random',
];

String _sortLabel(String wire) => switch (wire) {
      'DateCreated' => S.sortDateAdded,
      'DateLastContentAdded' => S.locale.languageCode == 'zh'
          ? '最新一集加入日期'
          : 'Date Last Episode Added',
      'PremiereDate' => S.sortReleaseDate,
      'ProductionYear' => S.sortYearLabel,
      'CommunityRating' => S.sortCommunityRating,
      'CriticRating' => S.sortCriticRating,
      'Runtime' => S.sortRuntime,
      'Random' => S.sortRandom,
      _ => S.sortNameLabel,
    };

class _LibraryDetailScreenState extends State<LibraryDetailScreen> {
  static const int _pageSize = 100;

  late CatalogQuery _query;
  List<CatalogItem> _items = [];
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _loadMoreFailed = false;
  String _error = '';
  bool _needsReauth = false;
  CatalogFilters? _filters;
  bool _filtersLoaded = false;
  int _reloadSeq = 0;
  final ScrollController _scroll = ScrollController();

  /// 库详情页自己的 Scaffold（嵌在 AppShell 的 Scaffold 里；
  /// 用 GlobalKey 才能从抽屉按钮可靠地拿到**内层** ScaffoldState）。
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  /// 顶层库视图才有持久化键；容器下钻用会话内状态。
  String? get _prefKey => widget.view?.id;

  bool get _containerMode => widget.view == null;

  String get _title => widget.view?.name ?? widget.parentTitle ?? '';

  @override
  void initState() {
    super.initState();
    _query = _loadPrefs();
    _scroll.addListener(_onScroll);
    _reload(initial: true);
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  /// 1.2.2：电视剧库默认按最新一集加入日期降序，电影库默认按加入日期降序。
  CatalogQuery _defaultQueryForView(CatalogView? view) {
    final type = view?.collectionType?.toLowerCase();
    if (type == 'tvshows') {
      return const CatalogQuery(
        sortBy: 'DateLastContentAdded',
        ascending: false,
      );
    }
    if (type == 'movies') {
      return const CatalogQuery(
        sortBy: 'DateCreated',
        ascending: false,
      );
    }
    return const CatalogQuery();
  }

  CatalogQuery _loadPrefs() {
    if (_prefKey == null) return const CatalogQuery();
    final defaults = _defaultQueryForView(widget.view);
    final store = context.read<AppState>().settings;
    final sortBy = store.raw('library-sort-$_prefKey')?.toString();
    final ascendingRaw = store.raw('library-sort-ascending-$_prefKey');
    final ascending = ascendingRaw == null
        ? defaults.ascending
        : (ascendingRaw is bool
            ? ascendingRaw
            : ascendingRaw.toString() != 'false');
    return CatalogQuery(
      sortBy: _sortDimensions.contains(sortBy)
          ? (sortBy ?? defaults.sortBy)
          : defaults.sortBy,
      ascending: ascending,
    );
  }

  Future<void> _savePrefs() async {
    final key = _prefKey;
    if (key == null) return;
    final store = context.read<AppState>().settings;
    await store.setValue('library-sort-$key', _query.sortBy);
    await store.setValue('library-sort-ascending-$key', _query.ascending);
  }

  AppState get _app => context.read<AppState>();

  JellyfinEmbySource? get _source {
    final src = _app.sourceInstance(widget.sourceId);
    return src is JellyfinEmbySource ? src : null;
  }

  ServerItemActions _actions() => ServerItemActions(
      context, widget.sourceId, () async => _reload(keepScroll: true));

  void _handleError(Object e) {
    if (!mounted) return;
    setState(() {
      _loading = false;
      _loadingMore = false;
      if (e is JellyfinAuthException) {
        _error = e.message;
        _needsReauth = true;
      } else if (e is SourceUnreachableException) {
        _error = S.cannotConnectSourceHint;
      } else {
        _error = S.serverUnavailable;
      }
    });
  }

  String get _parentId => widget.view?.id ?? widget.parentId ?? '';

  bool get _recursive => !_containerMode;

  String get _includeItemTypes =>
      _containerMode ? 'Movie,Series,Season,Episode,Video' : 'Movie,Series';

  /// （重）取第一页。排序/筛选变化、收藏/已看动作、手动刷新后都走这里；
  /// 清空旧条目立即转圈（P17 实测反馈：旧条目保留时数据不变，
  /// 用户把刷新当成「点了没反应」）。
  ///
  /// [initial] = true 时在 `initState` 中调用，避免同步触发 `setState`；
  /// 首屏列表完成后再后台拉取筛选维度，避免并发 `Items/Filters` 404 回退
  /// `Limit=2000` 与首屏列表争抢连接。
  Future<void> _reload({bool keepScroll = false, bool initial = false}) async {
    final src = _source;
    if (src == null) {
      if (!initial && mounted) {
        setState(() {
          _loading = false;
          _error = S.serverUnavailable;
        });
      } else {
        _loading = false;
        _error = S.serverUnavailable;
      }
      return;
    }
    final seq = ++_reloadSeq;
    if (!initial) {
      setState(() {
        _loading = true;
        _items = const [];
        _error = '';
      });
    }
    try {
      await _app.loginSource(widget.sourceId);
      _needsReauth = false;
      var page = await _app.catalogService.page(
        src,
        _parentId,
        _query,
        startIndex: 0,
        limit: _pageSize,
        recursive: _recursive,
        includeItemTypes: _includeItemTypes,
      );
      // 无活跃筛选时若偶发返回空页，短延迟自动重试一次（防止瞬时响应异常留白）。
      if (mounted &&
          seq == _reloadSeq &&
          !_query.isActive &&
          (page == null || page.items.isEmpty)) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (!mounted || seq != _reloadSeq) return;
        page = await _app.catalogService.page(
          src,
          _parentId,
          _query,
          startIndex: 0,
          limit: _pageSize,
          recursive: _recursive,
          includeItemTypes: _includeItemTypes,
        );
      }
      if (!mounted || seq != _reloadSeq) return;
      _scrollToTop(keepScroll);
      setState(() {
        _items = page?.items ?? const [];
        _total = page?.totalRecordCount ?? 0;
        _loading = false;
        _loadMoreFailed = false;
      });
      if (!_filtersLoaded) {
        _loadFilters();
      }
    } catch (e) {
      if (!mounted || seq != _reloadSeq) return;
      _handleError(e);
    }
  }

  void _scrollToTop(bool keepScroll) {
    if (keepScroll || !_scroll.hasClients) return;
    _scroll.jumpTo(0);
  }

  /// 滚动触底增量加载（原版 _onScroll 形态；「加载更多失败。」可重试）。
  Future<void> _loadMore() async {
    if (_loadingMore || _loading || _loadMoreFailed) return;
    if (_items.length >= _total || _items.isEmpty) return;
    final src = _source;
    if (src == null) return;
    setState(() => _loadingMore = true);
    try {
      final page = await _app.catalogService.page(
        src,
        _parentId,
        _query,
        startIndex: _items.length,
        limit: _pageSize,
        recursive: _recursive,
        includeItemTypes: _includeItemTypes,
      );
      if (!mounted) return;
      setState(() {
        _items = [..._items, ...?page?.items];
        _total = page?.totalRecordCount ?? _total;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingMore = false;
        _loadMoreFailed = true;
      });
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    if (pos.maxScrollExtent == 0) return;
    if (pos.pixels >= pos.maxScrollExtent - 400) {
      _loadMore();
    }
  }

  /// 筛选抽屉的动态维度（`/Items/Filters`；404 的老版 Emby 从库条目
  /// 本地推导，见 [RemoteMediaCatalogService.filtersRelaxed]）。
  Future<void> _loadFilters() async {
    if (_filtersLoaded) return;
    _filtersLoaded = true;
    final src = _source;
    if (src == null) return;
    try {
      await _app.loginSource(widget.sourceId);
      final filters =
          await _app.catalogService.filtersRelaxed(src, _parentId);
      if (mounted) setState(() => _filters = filters);
    } catch (_) {
      // 维度拉取失败不打断浏览；抽屉里显示为空。
      _filtersLoaded = false;
    }
  }

  Future<void> _relogin() async {
    try {
      await _app.loginSource(widget.sourceId, force: true);
      _needsReauth = false;
      await _reload();
    } catch (e) {
      _handleError(e);
    }
  }

  void _updateQuery(CatalogQuery query, {bool persist = true}) {
    setState(() => _query = query);
    if (persist) _savePrefs();
    _reload(keepScroll: true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: LexinemaColors.background,
      endDrawer: _filterDrawer(),
      body: Column(
        children: [
          _header(),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _header() {
    return SizedBox(
      height: 60,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 24, 4),
        child: Row(
          children: [
            _circleAction(
              tooltip: S.back,
              icon: Icons.arrow_back,
              onTap: () => Navigator.of(context).maybePop(),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      _title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                        color: LexinemaColors.textPrimary,
                      ),
                    ),
                  ),
                  if (_total > 0) ...[
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: LexinemaColors.card,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: LexinemaColors.divider),
                      ),
                      child: Text(
                        '$_total',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: LexinemaColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            _circleAction(
              tooltip: S.refresh,
              icon: Icons.refresh_rounded,
              onTap: () => _reload(),
            ),
            const SizedBox(width: 8),
            _circleAction(
              tooltip: S.filter,
              icon: Icons.filter_list_rounded,
              active: _query.isActive,
              onTap: () {
                _loadFilters();
                _scaffoldKey.currentState?.openEndDrawer();
              },
            ),
            const SizedBox(width: 6),
            _sortButton(),
          ],
        ),
      ),
    );
  }

  Widget _circleAction({
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
    bool active = false,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active
            ? LexinemaColors.accent.withValues(alpha: 0.16)
            : LexinemaColors.glassSurface,
        shape: CircleBorder(
          side: BorderSide(
            color: active
                ? LexinemaColors.accent.withValues(alpha: 0.5)
                : LexinemaColors.glassBorder,
            width: LexinemaColors.isClassic ? 1.0 : 0.6,
          ),
        ),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 34,
            height: 34,
            child: Icon(
              icon,
              size: 18,
              color:
                  active ? LexinemaColors.accent : LexinemaColors.textPrimary,
            ),
          ),
        ),
      ),
    );
  }

  /// 排序按钮：8 维度 × 升降序（原版 _SortButton 同位）。
  Widget _sortButton() {
    return PopupMenuButton<Object>(
      tooltip: S.sort,
      icon: Icon(Icons.sort,
          size: 22, color: LexinemaColors.textSecondary),
      onSelected: (value) {
        if (value is String) {
          if (_query.sortBy == value) return;
          _updateQuery(CatalogQuery(
            sortBy: value,
            ascending: _query.ascending,
            genres: _query.genres,
            years: _query.years,
            officialRatings: _query.officialRatings,
            playState: _query.playState,
            favoriteOnly: _query.favoriteOnly,
          ));
        } else if (value is bool) {
          if (_query.ascending == value) return;
          _updateQuery(CatalogQuery(
            sortBy: _query.sortBy,
            ascending: value,
            genres: _query.genres,
            years: _query.years,
            officialRatings: _query.officialRatings,
            playState: _query.playState,
            favoriteOnly: _query.favoriteOnly,
          ));
        }
      },
      itemBuilder: (context) => [
        for (final wire in _sortDimensions)
          CheckedPopupMenuItem<Object>(
            value: wire,
            checked: _query.sortBy == wire,
            child: Text(_sortLabel(wire),
                style: TextStyle(
                    fontSize: 14, color: LexinemaColors.textPrimary)),
          ),
        const PopupMenuDivider(),
        CheckedPopupMenuItem<Object>(
          value: true,
          checked: _query.ascending,
          child: Text(S.sortAsc,
              style:
                  TextStyle(fontSize: 14, color: LexinemaColors.textPrimary)),
        ),
        CheckedPopupMenuItem<Object>(
          value: false,
          checked: !_query.ascending,
          child: Text(S.sortDesc,
              style:
                  TextStyle(fontSize: 14, color: LexinemaColors.textPrimary)),
        ),
      ],
    );
  }

  Widget _body() {
    if (_error.isNotEmpty) {
      return InfuseEmptyState(
        icon: Icons.cloud_off_rounded,
        title: _error,
        action: _needsReauth
            ? FilledButton(
                onPressed: _relogin,
                style: FilledButton.styleFrom(
                  backgroundColor: LexinemaColors.accent,
                  foregroundColor: Colors.white,
                ),
                child: Text(S.relogin),
              )
            : null,
      );
    }
    if (_loading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_items.isEmpty) {
      return InfuseEmptyState(
        icon: Icons.filter_alt_off_rounded,
        title: S.emptyLibraryFilter,
        action: OutlinedButton.icon(
          onPressed: () => _reload(),
          icon: const Icon(Icons.refresh_rounded, size: 16),
          label: Text(S.refresh),
        ),
      );
    }
    return GridView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(28, 12, 28, 24),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 170,
        childAspectRatio: 0.60,
        crossAxisSpacing: 14,
        mainAxisSpacing: 16,
      ),
      itemCount: _items.length + (_hasMore || _loadMoreFailed ? 1 : 0),
      itemBuilder: (context, i) {
        if (i >= _items.length) return _footer();
        return CatalogCard(
          item: _items[i],
          onOpen: () => _open(_items[i]),
          onToggleFavorite: () => _actions().toggleFavorite(_items[i]),
          onTogglePlayed: () => _actions().togglePlayed(_items[i]),
        );
      },
    );
  }

  bool get _hasMore => _items.length < _total;

  /// 网格尾格：加载中转圈 / 「加载更多失败。」+ 重试 / 「加载更多」按钮。
  Widget _footer() {
    if (_loadMoreFailed) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(S.loadMoreFailed,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 12, color: LexinemaColors.textSecondary)),
            const SizedBox(height: 6),
            TextButton(
              onPressed: () {
                setState(() => _loadMoreFailed = false);
                _loadMore();
              },
              child: Text(S.loadMore),
            ),
          ],
        ),
      );
    }
    if (_loadingMore) {
      return const Center(
          child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_hasMore) {
      return Center(
        child: TextButton(
          onPressed: _loadMore,
          child: Text(S.loadMore,
              style: TextStyle(
                  fontSize: 12, color: LexinemaColors.textSecondary)),
        ),
      );
    }
    return const SizedBox.shrink();
  }

  /// 文件夹下钻（容器模式同屏）；Series/Season/Movie 进媒体详情页，Episode 直接播放。
  void _open(CatalogItem item) {
    if (item.type == 'CollectionFolder' || item.type == 'Folder') {
      Navigator.of(context).push<void>(MaterialPageRoute<void>(
        builder: (_) => LibraryDetailScreen(
          sourceId: widget.sourceId,
          parentId: item.id,
          parentTitle: item.title,
        ),
      ));
      return;
    }
    _actions().open(context, item);
  }

  // ---------- 筛选抽屉（原版 _FilterDrawer 同构） ----------

  Widget _filterDrawer() {
    final filters = _filters;
    return Drawer(
      backgroundColor: LexinemaColors.sidebar,
      width: 320,
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 0),
              child: Row(
                children: [
                  Text(S.filter,
                      style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: LexinemaColors.textPrimary)),
                  const Spacer(),
                  TextButton(
                    onPressed: () {
                      _updateQuery(CatalogQuery(
                        sortBy: _query.sortBy,
                        ascending: _query.ascending,
                      ));
                    },
                    child: Text(S.clearFilters),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                children: [
                  _drawerTitle(S.filterPlayState),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _stateChip(S.playedLabel, CatalogPlayState.played),
                      _stateChip(S.unplayedLabel, CatalogPlayState.unplayed),
                    ],
                  ),
                  _drawerTitle(S.favorites),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilterChip(
                        label: Text(S.favorites),
                        selected: _query.favoriteOnly,
                        onSelected: (v) => _updateQuery(CatalogQuery(
                          sortBy: _query.sortBy,
                          ascending: _query.ascending,
                          genres: _query.genres,
                          years: _query.years,
                          officialRatings: _query.officialRatings,
                          playState: _query.playState,
                          favoriteOnly: v,
                        )),
                        labelStyle: TextStyle(
                            fontSize: 13, color: LexinemaColors.textPrimary),
                        selectedColor: LexinemaColors.selected,
                        backgroundColor: LexinemaColors.card,
                        side: BorderSide.none,
                      ),
                    ],
                  ),
                  if (filters != null && filters.genres.isNotEmpty) ...[
                    _drawerTitle(S.filterGenre),
                    _chipWrap(
                      options: filters.genres,
                      selected: _query.genres,
                      onToggle: (value) {
                        final next = [..._query.genres];
                        next.contains(value)
                            ? next.remove(value)
                            : next.add(value);
                        _updateQuery(CatalogQuery(
                          sortBy: _query.sortBy,
                          ascending: _query.ascending,
                          genres: next,
                          years: _query.years,
                          officialRatings: _query.officialRatings,
                          playState: _query.playState,
                          favoriteOnly: _query.favoriteOnly,
                        ));
                      },
                    ),
                  ],
                  if (filters != null && filters.years.isNotEmpty) ...[
                    _drawerTitle(S.filterYear),
                    _chipWrap(
                      options: [
                        for (final y in filters.years) '$y',
                      ],
                      selected: [
                        for (final y in _query.years) '$y',
                      ],
                      onToggle: (value) {
                        final year = int.tryParse(value);
                        if (year == null) return;
                        final next = [..._query.years];
                        next.contains(year)
                            ? next.remove(year)
                            : next.add(year);
                        _updateQuery(CatalogQuery(
                          sortBy: _query.sortBy,
                          ascending: _query.ascending,
                          genres: _query.genres,
                          years: next,
                          officialRatings: _query.officialRatings,
                          playState: _query.playState,
                          favoriteOnly: _query.favoriteOnly,
                        ));
                      },
                    ),
                  ],
                  if (filters != null && filters.officialRatings.isNotEmpty) ...[
                    _drawerTitle(S.filterOfficialRating),
                    _chipWrap(
                      options: filters.officialRatings,
                      selected: _query.officialRatings,
                      onToggle: (value) {
                        final next = [..._query.officialRatings];
                        next.contains(value)
                            ? next.remove(value)
                            : next.add(value);
                        _updateQuery(CatalogQuery(
                          sortBy: _query.sortBy,
                          ascending: _query.ascending,
                          genres: _query.genres,
                          years: _query.years,
                          officialRatings: next,
                          playState: _query.playState,
                          favoriteOnly: _query.favoriteOnly,
                        ));
                      },
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _drawerTitle(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 8),
      child: Text(text,
          style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: LexinemaColors.textSecondary)),
    );
  }

  Widget _stateChip(String label, CatalogPlayState state) {
    final selected = _query.playState == state;
    return FilterChip(
      label: Text(label),
      selected: selected,
      onSelected: (v) => _updateQuery(CatalogQuery(
        sortBy: _query.sortBy,
        ascending: _query.ascending,
        genres: _query.genres,
        years: _query.years,
        officialRatings: _query.officialRatings,
        playState: v ? state : CatalogPlayState.any,
        favoriteOnly: _query.favoriteOnly,
      )),
      labelStyle:
          TextStyle(fontSize: 13, color: LexinemaColors.textPrimary),
      selectedColor: LexinemaColors.selected,
      backgroundColor: LexinemaColors.card,
      side: BorderSide.none,
    );
  }

  Widget _chipWrap({
    required List<String> options,
    required List<String> selected,
    required void Function(String value) onToggle,
  }) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final option in options)
          FilterChip(
            label: Text(option),
            selected: selected.contains(option),
            onSelected: (_) => onToggle(option),
            labelStyle:
                TextStyle(fontSize: 13, color: LexinemaColors.textPrimary),
            selectedColor: LexinemaColors.selected,
            backgroundColor: LexinemaColors.card,
            side: BorderSide.none,
          ),
      ],
    );
  }
}
