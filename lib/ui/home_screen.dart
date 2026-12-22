import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../models/home_layout_config.dart';
import '../models/queue_item.dart';
import '../services/network_exception.dart';
import '../sources/jellyfin/jellyfin_api_gateway.dart'
    show JellyfinAuthException;
import '../sources/jellyfin/jellyfin_emby_source.dart';
import '../sources/media_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'app_shell.dart';
import 'home_aggregator.dart';
import 'library_detail_screen.dart';
import 'media_detail_screen.dart';
import 'player_screen.dart';
import 'section_items_screen.dart';
import 'server_item_actions.dart';
import 'widgets/catalog_card.dart';
import 'widgets/home_components.dart';
import 'widgets/infuse_widgets.dart';

/// 现代影院聚合风首页（Infuse 8 + VidHub 路线）：
///
/// * 悬浮三段式玻璃顶栏（范围快切 / 首页·收藏·搜索 / 离线状态·搜索·自定义·刷新）
/// * 全出血响应式 Crossfade Hero Spotlight（真正直接播放 + 查看详情 + 收藏）
/// * 双形态「我的媒体」库入口（紧凑玻璃胶囊条 / 16:9 封面大卡）
/// * 可拖拽排序、可开关的模块流：待看（支持合并继续观看+接下来）/ 按库最近添加 /
///   合集与片单 / 今天看什么（随机换一批）/ 收藏 / 精听与生词条
/// * `lockedSourceId != null` 时作为单服首页（`ServerHomeScreen` 委派至此）。
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.collapsed = false,
    this.lockedSourceId,
    this.onCloseBranch,
    this.onOpenServers,
    this.onOpenFiles,
    this.searchTrigger = 0,
  });

  /// 侧栏收起态标记（保留参数兼容 AppShell）。
  final bool collapsed;

  /// 非空时锁定到指定媒体服务器（从侧栏进入服务器分支）。
  final String? lockedSourceId;

  /// 关闭单服分支回调。
  final VoidCallback? onCloseBranch;

  /// 空态引导：跳转到服务器管理页。
  final VoidCallback? onOpenServers;

  /// 空态引导：跳转到文件源管理页。
  final VoidCallback? onOpenFiles;

  /// 由 `AppShell` 的全局 `⌘K` 递增，触发切换搜索 Tab 并聚焦输入框。
  final int searchTrigger;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const List<Color> _ambientGlowPalette = [
    Color(0xFF0A84FF),
    Color(0xFF5E5CE6),
    Color(0xFF32ADE6),
    Color(0xFFFF6B4A),
    Color(0xFF30D158),
  ];

  int _activeTab = 0; // 0 首页 / 1 收藏 / 2 搜索
  int _heroSlideIndex = 0;
  int _loadSeq = 0;
  int _searchSeq = 0;

  bool _loading = false;
  bool _loadedOnce = false;
  bool _refreshingRandom = false;
  bool _switchingSimilar = false;

  /// 当前范围内的服务器数据（sourceId → 数据）。
  final Map<String, List<CatalogView>> _viewsBySource = {};
  final Map<String, List<CatalogItem>> _resumeBySource = {};
  final Map<String, List<CatalogItem>> _nextUpBySource = {};
  final Map<String, List<CatalogItem>> _latestBySource = {};
  final Map<String, Map<String, List<CatalogItem>>> _latestByLib = {};
  final Map<String, List<CatalogItem>> _favoritesBySource = {};
  final Map<String, List<CatalogItem>> _collectionsBySource = {};
  final Map<String, List<CatalogItem>> _randomBySource = {};
  final Map<String, List<CatalogItem>> _topRatedBySource = {};
  final Map<String, List<CatalogItem>> _recentlyPlayedBySource = {};
  final Map<String, ({String name, String message, bool needsReauth})>
      _failedSources = {};
  final Map<String, ServerLibraryPrefs> _libraryPrefsCache = {};

  /// 「因为你看过」当前激活的种子与推荐结果。
  List<SimilarSeed> _similarSeedCandidates = const [];
  int _similarSeedCursor = 0;
  SimilarSeed? _similarSeed;
  List<ScopedCatalogItem> _similarItems = const [];

  /// Hero 收藏心形的即时乐观覆盖态与并发防重集合。
  final Map<String, bool> _heroFavOverrides = {};
  final Set<String> _heroFavInFlight = {};

  /// 本地媒体库快照缓存（仅在 AppState 通知或范围切换/刷新时重查 SQLite）。
  AppState? _boundApp;
  bool _localCacheDirty = true;
  List<QueueItem> _rawLocalWatching = const [];
  List<QueueItem> _rawLocalRecent = const [];
  List<QueueItem> _rawLocalFavorites = const [];

  /// 搜索 Tab 状态。
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  Timer? _searchDebounce;
  String _searchTerm = '';
  bool _searchingRemote = false;
  List<QueueItem> _localSearchResults = const [];
  final Map<String, ({String name, SourceKind kind, List<CatalogItem> items})>
      _remoteSearchResults = {};

  String _lastResolvedScope = '';
  List<String> _lastKnownServerIds = const [];

  bool get _isZh => S.locale.languageCode == 'zh';
  AppState get _app => context.read<AppState>();

  void _onAppStateChanged() {
    _localCacheDirty = true;
  }

  void _ensureLocalCache(AppState app, String scope) {
    if (scope != 'all' && scope != 'local') return;
    if (!_localCacheDirty) return;
    _rawLocalWatching = app.libraryItems(watching: true);
    _rawLocalRecent = app.libraryItems();
    _rawLocalFavorites = app.favoritesList();
    _localCacheDirty = false;
  }

  void _pruneRemovedServers(Set<String> validIds) {
    _viewsBySource.removeWhere((k, _) => !validIds.contains(k));
    _resumeBySource.removeWhere((k, _) => !validIds.contains(k));
    _nextUpBySource.removeWhere((k, _) => !validIds.contains(k));
    _latestBySource.removeWhere((k, _) => !validIds.contains(k));
    _latestByLib.removeWhere((k, _) => !validIds.contains(k));
    _favoritesBySource.removeWhere((k, _) => !validIds.contains(k));
    _collectionsBySource.removeWhere((k, _) => !validIds.contains(k));
    _randomBySource.removeWhere((k, _) => !validIds.contains(k));
    _topRatedBySource.removeWhere((k, _) => !validIds.contains(k));
    _recentlyPlayedBySource.removeWhere((k, _) => !validIds.contains(k));
    _failedSources.removeWhere((k, _) => !validIds.contains(k));
    _libraryPrefsCache.removeWhere((k, _) => !validIds.contains(k));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncServerPrefs();
      _lastResolvedScope = _effectiveScope(_app);
      _lastKnownServerIds = _serverConfigs(_app).map((c) => c.id).toList();
      _load();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = Provider.of<AppState>(context, listen: false);
    if (!identical(app, _boundApp)) {
      _boundApp?.removeListener(_onAppStateChanged);
      _boundApp = app;
      _boundApp!.addListener(_onAppStateChanged);
      _localCacheDirty = true;
    }
  }

  @override
  void didUpdateWidget(HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lockedSourceId != widget.lockedSourceId) {
      _activeTab = 0;
      _heroSlideIndex = 0;
      _similarSeedCandidates = const [];
      _similarSeedCursor = 0;
      _similarSeed = null;
      _similarItems = const [];
      _clearSearch();
      _load();
    }
    if (oldWidget.searchTrigger != widget.searchTrigger) {
      _openSearchTab();
    }
  }

  @override
  void dispose() {
    _boundApp?.removeListener(_onAppStateChanged);
    _searchDebounce?.cancel();
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  List<SourceConfig> _serverConfigs(AppState app) => app.sourceConfigs
      .where((s) => s.kind == SourceKind.emby || s.kind == SourceKind.jellyfin)
      .toList();

  String _effectiveScope(AppState app) {
    if (widget.lockedSourceId != null) return widget.lockedSourceId!;
    final raw = app.settings.homeScope;
    if (raw == 'all' || raw == 'local') return raw;
    final exists = _serverConfigs(app).any((s) => s.id == raw);
    return exists ? raw : 'all';
  }

  List<SourceConfig> _activeServerConfigs(AppState app, String scope) {
    final all = _serverConfigs(app);
    if (scope == 'local') return const [];
    if (scope == 'all') return all;
    return all.where((s) => s.id == scope).toList();
  }

  JellyfinEmbySource? _jellyfinSource(AppState app, String sourceId) {
    final src = app.sourceInstance(sourceId);
    return src is JellyfinEmbySource ? src : null;
  }

  // ---------- 媒体库偏好（兼容 server-home-libraries-<id>） ----------

  String _libraryPrefKey(String sourceId) => 'server-home-libraries-$sourceId';

  ServerLibraryPrefs _prefsFor(String sourceId) {
    return _libraryPrefsCache.putIfAbsent(sourceId, () {
      final raw = _app.settings.raw(_libraryPrefKey(sourceId))?.toString();
      if (raw == null || raw.isEmpty) {
        return const ServerLibraryPrefs(showLatestByLibrary: true);
      }
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final order = decoded['order'];
          final hidden = decoded['hidden'];
          return ServerLibraryPrefs(
            order: order is List
                ? order.map((e) => e.toString()).toList()
                : const [],
            hidden: hidden is List
                ? hidden.map((e) => e.toString()).toSet()
                : const {},
            showLatestByLibrary: decoded['showLatestByLibrary'] != false,
          );
        }
      } catch (_) {}
      return const ServerLibraryPrefs(showLatestByLibrary: true);
    });
  }

  Future<void> _saveLibraryPrefs(
      String sourceId, ServerLibraryPrefs prefs) async {
    _libraryPrefsCache[sourceId] = prefs;
    final encoded = jsonEncode({
      'order': prefs.order,
      'hidden': prefs.hidden.toList(),
      'showLatestByLibrary': prefs.showLatestByLibrary,
    });
    await _app.settings.setValue(_libraryPrefKey(sourceId), encoded);
  }

  void _syncServerPrefs() {
    for (final cfg in _serverConfigs(_app)) {
      _prefsFor(cfg.id);
    }
  }

  // ---------- 数据加载（多源并发 + 单服失败隔离） ----------

  Future<void> _load({bool force = false}) async {
    final seq = ++_loadSeq;
    final app = _app;
    _localCacheDirty = true;
    final scope = _effectiveScope(app);
    final validServerIds = _serverConfigs(app).map((c) => c.id).toSet();
    final servers = _activeServerConfigs(app, scope);
    final layout = app.settings.homeLayout;

    if (servers.isEmpty) {
      if (!mounted) return;
      setState(() {
        _pruneRemovedServers(validServerIds);
        _similarSeedCandidates = const [];
        _similarSeedCursor = 0;
        _similarSeed = null;
        _similarItems = const [];
        _loading = false;
        _loadedOnce = true;
        _heroFavOverrides.clear();
      });
      return;
    }

    setState(() {
      _loading = true;
    });

    final catalog = app.catalogService;

    await Future.wait(servers.map((cfg) async {
      final src = _jellyfinSource(app, cfg.id);
      if (src == null) return;
      try {
        await app.loginSource(cfg.id);
        if (!mounted || seq != _loadSeq) return;

        final results = await Future.wait([
          catalog.resume(src, force: force),
          catalog.nextUp(src, force: force),
          catalog.latest(src, force: force),
          catalog.views(src, force: force),
          _loadFavorites(app, src, cfg.id, force: force),
        ]);
        if (!mounted || seq != _loadSeq) return;

        final resumeList = results[0] as List<CatalogItem>;
        final nextUpList = JellyfinEmbySource.deduplicateNextUp(
          resumeList,
          results[1] as List<CatalogItem>,
        );
        final latestList = results[2] as List<CatalogItem>;
        final viewsList = results[3] as List<CatalogView>;
        final favList = results[4] as List<CatalogItem>;

        final needByLib = layout.groupLatestByLibrary &&
            layout.isSectionVisible(HomeSectionId.latest);
        final needCollections =
            layout.isSectionVisible(HomeSectionId.collections);
        final needRandom = layout.isSectionVisible(HomeSectionId.randomPicks) ||
            layout.heroSource == HomeHeroSource.random;
        final needTopRated =
            layout.isSectionVisible(HomeSectionId.topRatedUnwatched);
        final needBecauseWatched =
            layout.isSectionVisible(HomeSectionId.becauseYouWatched);

        final extraTasks = <Future<void>>[];
        Map<String, List<CatalogItem>>? byLibOut;
        List<CatalogItem>? collectionsOut;
        List<CatalogItem>? randomOut;
        List<CatalogItem>? topRatedOut;
        List<CatalogItem>? recentlyPlayedOut;

        if (needByLib) {
          final visibleViews = _prefsFor(cfg.id).applyTo(viewsList);
          if (visibleViews.isNotEmpty) {
            final map = <String, List<CatalogItem>>{};
            extraTasks.add(Future.wait(visibleViews.map((v) async {
              try {
                final items = await catalog.latestForView(
                  src,
                  v.id,
                  limit: 16,
                  force: force,
                );
                if (items.isNotEmpty) map[v.id] = items;
              } catch (_) {}
            })).then((_) => byLibOut = map));
          }
        }

        if (needCollections) {
          extraTasks.add(
            catalog
                .collections(src, limit: 20, force: force)
                .then((items) => collectionsOut = items)
                .catchError((_) => <CatalogItem>[]),
          );
        }

        if (needRandom) {
          extraTasks.add(
            catalog
                .randomPicks(src, limit: 16, force: force)
                .then((items) => randomOut = items)
                .catchError((_) => <CatalogItem>[]),
          );
        }

        if (needTopRated) {
          extraTasks.add(
            catalog
                .topRatedUnwatched(src, limit: 16, force: force)
                .then((items) => topRatedOut = items)
                .catchError((_) => <CatalogItem>[]),
          );
        }

        if (needBecauseWatched) {
          extraTasks.add(
            catalog
                .recentlyPlayed(src, limit: 6, force: force)
                .then((items) => recentlyPlayedOut = items)
                .catchError((_) => <CatalogItem>[]),
          );
        }

        if (extraTasks.isNotEmpty) {
          await Future.wait(extraTasks);
        }
        if (!mounted || seq != _loadSeq) return;

        setState(() {
          _failedSources.remove(cfg.id);
          _resumeBySource[cfg.id] = resumeList;
          _nextUpBySource[cfg.id] = nextUpList;
          _latestBySource[cfg.id] = latestList;
          _viewsBySource[cfg.id] = viewsList;
          _favoritesBySource[cfg.id] = favList;
          if (byLibOut != null) _latestByLib[cfg.id] = byLibOut!;
          if (collectionsOut != null) {
            _collectionsBySource[cfg.id] = collectionsOut!;
          }
          if (randomOut != null) _randomBySource[cfg.id] = randomOut!;
          if (topRatedOut != null) _topRatedBySource[cfg.id] = topRatedOut!;
          if (recentlyPlayedOut != null) {
            _recentlyPlayedBySource[cfg.id] = recentlyPlayedOut!;
          }
        });
      } catch (e) {
        if (!mounted || seq != _loadSeq) return;
        final bool reauth;
        final String msg;
        if (e is JellyfinAuthException) {
          reauth = true;
          msg = e.message;
        } else if (e is SourceUnreachableException) {
          reauth = false;
          msg = S.cannotConnectSourceHint;
        } else {
          reauth = false;
          msg = S.serverUnavailable;
        }
        setState(() {
          _failedSources[cfg.id] = (
            name: cfg.name,
            message: msg,
            needsReauth: reauth,
          );
        });
      }
    }));

    if (!mounted || seq != _loadSeq) return;
    if (layout.isSectionVisible(HomeSectionId.becauseYouWatched)) {
      final seeds = collectSimilarSeeds(
        recentlyPlayed: _scopeItems(servers, _recentlyPlayedBySource),
        resume: _scopeItems(servers, _resumeBySource),
        favorites: _scopeItems(servers, _favoritesBySource),
      );
      await _loadSimilarFromSeeds(
        seeds,
        startIndex: _similarSeedCursor,
        force: force,
        expectedSeq: seq,
      );
      if (!mounted || seq != _loadSeq) return;
    }
    setState(() {
      _pruneRemovedServers(validServerIds);
      _heroFavOverrides.clear();
      _loading = false;
      _loadedOnce = true;
    });
  }

  Future<void> _loadSimilarFromSeeds(
    List<SimilarSeed> seeds, {
    required int startIndex,
    required bool force,
    required int expectedSeq,
  }) async {
    if (seeds.isEmpty) {
      if (!mounted || expectedSeq != _loadSeq) return;
      setState(() {
        _similarSeedCandidates = const [];
        _similarSeedCursor = 0;
        _similarSeed = null;
        _similarItems = const [];
      });
      return;
    }

    final app = _app;
    final catalog = app.catalogService;
    final maxAttempts = seeds.length < 3 ? seeds.length : 3;
    for (var offset = 0; offset < maxAttempts; offset++) {
      final idx = (startIndex + offset) % seeds.length;
      final seed = seeds[idx];
      final src = _jellyfinSource(app, seed.sourceId);
      if (src == null) continue;
      try {
        final raw = await catalog.similar(src, seed.itemId, force: force);
        if (!mounted || expectedSeq != _loadSeq) return;
        final filtered = [
          for (final it in raw)
            if (it.id != seed.itemId)
              ScopedCatalogItem(
                sourceId: seed.sourceId,
                sourceName: seed.sourceName,
                sourceKind: seed.sourceKind,
                item: it,
              ),
        ];
        if (filtered.isNotEmpty) {
          setState(() {
            _similarSeedCandidates = seeds;
            _similarSeedCursor = idx;
            _similarSeed = seed;
            _similarItems = filtered;
          });
          return;
        }
      } catch (_) {}
    }

    if (!mounted || expectedSeq != _loadSeq) return;
    setState(() {
      _similarSeedCandidates = seeds;
      _similarSeed = null;
      _similarItems = const [];
    });
  }

  Future<void> _cycleSimilarSeed() async {
    if (_switchingSimilar || _similarSeedCandidates.length <= 1) return;
    setState(() => _switchingSimilar = true);
    final nextStart = (_similarSeedCursor + 1) % _similarSeedCandidates.length;
    await _loadSimilarFromSeeds(
      _similarSeedCandidates,
      startIndex: nextStart,
      force: false,
      expectedSeq: _loadSeq,
    );
    if (mounted) setState(() => _switchingSimilar = false);
  }

  Future<List<CatalogItem>> _loadFavorites(
    AppState app,
    JellyfinEmbySource src,
    String sourceId, {
    required bool force,
  }) async {
    final rowId = app.sourceRowId(sourceId);
    if (rowId != null) {
      return app.favoriteService.refresh(src, rowId);
    }
    return app.catalogService.favorites(src, force: force);
  }

  Future<void> _refreshRandomPicks() async {
    if (_refreshingRandom) return;
    final app = _app;
    final scope = _effectiveScope(app);
    final servers = _activeServerConfigs(app, scope);
    if (servers.isEmpty) return;
    setState(() => _refreshingRandom = true);
    await Future.wait(servers.map((cfg) async {
      final src = _jellyfinSource(app, cfg.id);
      if (src == null) return;
      try {
        await app.loginSource(cfg.id);
        final items =
            await app.catalogService.randomPicks(src, limit: 16, force: true);
        if (!mounted) return;
        setState(() => _randomBySource[cfg.id] = items);
      } catch (_) {}
    }));
    if (mounted) setState(() => _refreshingRandom = false);
  }

  Future<void> _reloginSource(String sourceId) async {
    try {
      await _app.loginSource(sourceId, force: true);
      await _load(force: true);
    } catch (_) {
      await _load(force: false);
    }
  }

  Future<void> _switchScope(String scope) async {
    if (widget.lockedSourceId != null) return;
    final current = _effectiveScope(_app);
    if (scope == current) return;
    await _app.saveSetting((s) => s.setHomeScope(scope));
    if (!mounted) return;
    setState(() {
      _lastResolvedScope = scope;
      _localCacheDirty = true;
      _heroSlideIndex = 0;
      _similarSeedCandidates = const [];
      _similarSeedCursor = 0;
      _similarSeed = null;
      _similarItems = const [];
      _clearSearchStateOnly();
    });
    if (_activeTab == 2 && _searchTerm.isNotEmpty) {
      await _searchScope(_searchTerm);
    } else {
      await _load();
    }
  }

  void _openSearchTab() {
    setState(() => _activeTab = 2);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  // ---------- 动作（播放 / 详情 / 收藏 / 已看 / 移除续看） ----------

  ServerItemActions _actionsFor(String sourceId) => ServerItemActions(
        context,
        sourceId,
        () async => _load(force: true),
      );

  Future<void> _playLocalItem(QueueItem item) async {
    final queue = await _app.playbackQueueFor(item);
    if (queue.isEmpty) return;
    _app.playNow(queue);
    if (mounted) openPlayerScreen(context);
  }

  /// Hero 主按钮真正直接播放（剧集自动续播当前集/下一集/第 1 集未看）。
  Future<void> _playHeroCatalogItem(ScopedCatalogItem s) async {
    final it = s.item;
    final actions = _actionsFor(s.sourceId);
    if (!it.isSeries && !it.isSeason) {
      await actions.play(context, it);
      return;
    }

    // 优先在已加载的继续观看与接下来中查找该剧集
    for (final ep in [
      ...(_resumeBySource[s.sourceId] ?? const <CatalogItem>[]),
      ...(_nextUpBySource[s.sourceId] ?? const <CatalogItem>[]),
    ]) {
      if (ep.seriesId == it.id) {
        await actions.play(context, ep);
        return;
      }
    }

    // 兜底：拉取全季剧集，播第一集未看（或第 1 集）
    final src = _jellyfinSource(_app, s.sourceId);
    if (src != null) {
      try {
        final eps = await src
            .catalogEpisodes(it.id, recursive: true)
            .timeout(const Duration(seconds: 4));
        if (!mounted) return;
        if (eps.isNotEmpty) {
          final target = eps.firstWhere(
            (e) => !e.played,
            orElse: () => eps.first,
          );
          await actions.play(context, target);
          return;
        }
      } catch (_) {}
    }

    if (!mounted) return;
    _openDetailsFor(s);
  }

  void _openDetailsFor(ScopedCatalogItem s) {
    final it = s.item;
    final targetItem = (it.isEpisode &&
            it.seriesId != null &&
            it.seriesId!.isNotEmpty)
        ? CatalogItem(
            id: it.seriesId!,
            title: it.seriesName ?? it.title,
            streamRef: '',
            type: 'Series',
            posterUrl: it.posterUrl,
            backdropUrl: it.backdropUrl,
            logoUrl: it.logoUrl,
            year: it.year,
            overview: it.overview,
            communityRating: it.communityRating,
            officialRating: it.officialRating,
            genres: it.genres,
          )
        : it;
    Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => MediaDetailScreen(
        sourceId: s.sourceId,
        item: targetItem,
      ),
    ));
  }

  Future<void> _toggleHeroFavorite(ScopedCatalogItem s) async {
    final key = s.uniqueKey;
    if (!_heroFavInFlight.add(key)) return;
    final prevOverride = _heroFavOverrides[key];
    final currentFav = prevOverride ?? s.item.favorite;
    final targetFav = !currentFav;
    setState(() => _heroFavOverrides[key] = targetFav);
    try {
      final ok = await _actionsFor(s.sourceId).toggleFavorite(
        s.item,
        desiredFavorite: targetFav,
      );
      if (!ok && mounted) {
        setState(() {
          if (prevOverride == null) {
            _heroFavOverrides.remove(key);
          } else {
            _heroFavOverrides[key] = prevOverride;
          }
        });
      }
    } finally {
      _heroFavInFlight.remove(key);
    }
  }

  void _openLibrary(HomeLibraryEntry entry) {
    Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => LibraryDetailScreen(
        sourceId: entry.sourceId,
        view: entry.view,
      ),
    ));
  }

  void _openCollection(ScopedCatalogItem s) {
    Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => LibraryDetailScreen(
        sourceId: s.sourceId,
        parentId: s.item.id,
        parentTitle: s.item.title,
      ),
    ));
  }

  Future<void> _openLayoutDialog({int initialTab = 0}) async {
    final app = _app;
    final scope = _effectiveScope(app);
    final servers = _activeServerConfigs(app, scope);
    final groups = <HomeServerLibraryGroup>[
      for (final cfg in servers)
        if ((_viewsBySource[cfg.id] ?? const []).isNotEmpty)
          HomeServerLibraryGroup(
            sourceId: cfg.id,
            sourceName: cfg.name,
            views: _viewsBySource[cfg.id]!,
            prefs: _prefsFor(cfg.id),
          ),
    ];

    final prevLayout = app.settings.homeLayout;
    final result = await showDialog<HomeLayoutDialogResult>(
      context: context,
      builder: (_) => HomeLayoutDialog(
        initialLayout: prevLayout,
        libraryGroups: groups,
        initialTab: initialTab,
      ),
    );
    if (result == null || !mounted) return;

    await app.saveSetting((s) => s.setHomeLayout(result.layout));
    var libraryUnhidden = false;
    for (final entry in result.libraryPrefs.entries) {
      final prevHidden = _prefsFor(entry.key).hidden;
      if (prevHidden.difference(entry.value.hidden).isNotEmpty) {
        libraryUnhidden = true;
      }
      await _saveLibraryPrefs(entry.key, entry.value);
    }
    if (!mounted) return;

    final needsReload = prevLayout.groupLatestByLibrary !=
            result.layout.groupLatestByLibrary ||
        (result.layout.groupLatestByLibrary && libraryUnhidden) ||
        prevLayout.isSectionVisible(HomeSectionId.collections) !=
            result.layout.isSectionVisible(HomeSectionId.collections) ||
        prevLayout.isSectionVisible(HomeSectionId.randomPicks) !=
            result.layout.isSectionVisible(HomeSectionId.randomPicks) ||
        prevLayout.isSectionVisible(HomeSectionId.topRatedUnwatched) !=
            result.layout.isSectionVisible(HomeSectionId.topRatedUnwatched) ||
        prevLayout.isSectionVisible(HomeSectionId.becauseYouWatched) !=
            result.layout.isSectionVisible(HomeSectionId.becauseYouWatched) ||
        prevLayout.heroSource != result.layout.heroSource;

    setState(() => _heroSlideIndex = 0);
    if (needsReload) {
      await _load(force: false);
    }
  }

  Future<void> _showIssuesMenu(
    List<MapEntry<String, ({String name, String message, bool needsReauth})>>
        entries,
  ) async {
    if (entries.isEmpty) return;
    if (entries.length == 1 && entries.first.value.needsReauth) {
      await _reloginSource(entries.first.key);
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_isZh ? '媒体源连接状态' : 'Source Status'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final e in entries)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    e.value.needsReauth
                        ? Icons.key_rounded
                        : Icons.cloud_off_rounded,
                    color: e.value.needsReauth
                        ? Colors.orangeAccent
                        : Colors.redAccent,
                  ),
                  title: Text(e.value.name),
                  subtitle: Text(
                    e.value.message,
                    style: const TextStyle(fontSize: 12),
                  ),
                  trailing: TextButton(
                    onPressed: () {
                      Navigator.pop(ctx);
                      if (e.value.needsReauth) {
                        _reloginSource(e.key);
                      } else {
                        _load(force: true);
                      }
                    },
                    child: Text(e.value.needsReauth ? S.relogin : S.refresh),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(S.cancel),
          ),
        ],
      ),
    );
  }

  Future<void> _showCarouselContextMenu(Offset position) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        overlay.size.width - position.dx,
        overlay.size.height - position.dy,
      ),
      items: [
        PopupMenuItem<String>(
          value: 'customize',
          child: Text(
            _isZh ? '自定义首页布局…' : 'Customize Home…',
            style: TextStyle(fontSize: 13, color: LexinemaColors.textPrimary),
          ),
        ),
        PopupMenuItem<String>(
          value: 'disable_carousel',
          child: Text(
            _isZh ? '关闭轮播图' : 'Turn off carousel',
            style: TextStyle(fontSize: 13, color: LexinemaColors.textPrimary),
          ),
        ),
      ],
    );
    if (!mounted || action == null) return;
    if (action == 'customize') {
      await _openLayoutDialog();
    } else if (action == 'disable_carousel') {
      final layout = _app.settings.homeLayout;
      await _app.saveSetting(
        (s) => s.setHomeLayout(layout.copyWith(heroSource: HomeHeroSource.off)),
      );
    }
  }

  Future<void> _showUpNextMenu(
    Offset globalPosition,
    UpNextEntry entry,
  ) async {
    final remote = entry.remote;
    if (remote == null) return;
    final item = remote.item;
    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        globalPosition.dx,
        globalPosition.dy,
        globalPosition.dx + 1,
        globalPosition.dy + 1,
      ),
      items: [
        PopupMenuItem<String>(
          value: 'play',
          child: Row(
            children: [
              const Icon(Icons.play_arrow_rounded, size: 17),
              const SizedBox(width: 8),
              Text(S.play),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'details',
          child: Row(
            children: [
              const Icon(Icons.info_outline_rounded, size: 16),
              const SizedBox(width: 8),
              Text(_isZh ? '查看详情' : 'Details'),
            ],
          ),
        ),
        if (!entry.isNextUp)
          PopupMenuItem<String>(
            value: 'remove_continue',
            child: Row(
              children: [
                const Icon(Icons.remove_circle_outline, size: 16),
                const SizedBox(width: 8),
                Text(_isZh ? '从继续观看移除' : 'Remove from Continue Watching'),
              ],
            ),
          ),
        PopupMenuItem<String>(
          value: 'played',
          child: Row(
            children: [
              Icon(
                item.played
                    ? Icons.visibility_off_outlined
                    : Icons.check_circle_outline,
                size: 16,
              ),
              const SizedBox(width: 8),
              Text(item.played ? S.unwatchedAction : S.markWatched),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'favorite',
          child: Row(
            children: [
              Icon(
                item.favorite ? Icons.favorite : Icons.favorite_border,
                size: 16,
              ),
              const SizedBox(width: 8),
              Text(item.favorite ? S.unfavoriteAction : S.favoriteAction),
            ],
          ),
        ),
      ],
    );
    if (!mounted || selected == null) return;
    final actions = _actionsFor(remote.sourceId);
    switch (selected) {
      case 'play':
        await actions.play(context, item);
      case 'details':
        _openDetailsFor(remote);
      case 'remove_continue':
        await actions.removeFromContinueWatching(item);
      case 'played':
        await actions.togglePlayed(item);
      case 'favorite':
        await actions.toggleFavorite(item);
    }
  }

  // ---------- 搜索 ----------

  void _onSearchChanged(String raw) {
    final q = raw.trim();
    _searchDebounce?.cancel();
    if (q.isEmpty) {
      _searchSeq++;
      setState(() => _clearSearchStateOnly());
      return;
    }
    final scope = _effectiveScope(_app);
    final includeLocal = scope == 'all' || scope == 'local';
    setState(() {
      _searchTerm = q;
      _localSearchResults = includeLocal ? _app.searchLibrary(q) : const [];
    });
    _searchDebounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted) _searchScope(q);
    });
  }

  Future<void> _searchScope(String term) async {
    final clean = term.trim();
    if (clean.isEmpty) return;
    final seq = ++_searchSeq;
    final app = _app;
    final scope = _effectiveScope(app);
    final servers = _activeServerConfigs(app, scope);
    final includeLocal = scope == 'all' || scope == 'local';

    setState(() {
      _searchTerm = clean;
      _localSearchResults = includeLocal ? app.searchLibrary(clean) : const [];
      _remoteSearchResults.clear();
      _searchingRemote = servers.isNotEmpty;
    });

    if (servers.isEmpty) return;
    await Future.wait(servers.map((cfg) async {
      final src = _jellyfinSource(app, cfg.id);
      if (src == null) return;
      try {
        await app.loginSource(cfg.id);
        final items = await app.catalogService.search(src, clean);
        if (!mounted || seq != _searchSeq) return;
        if (items.isNotEmpty) {
          setState(() {
            _remoteSearchResults[cfg.id] = (
              name: cfg.name,
              kind: cfg.kind,
              items: items,
            );
          });
        }
      } catch (_) {}
    }));
    if (mounted && seq == _searchSeq) {
      setState(() => _searchingRemote = false);
    }
  }

  void _clearSearchStateOnly() {
    _searchTerm = '';
    _localSearchResults = const [];
    _remoteSearchResults.clear();
    _searchingRemote = false;
  }

  void _clearSearch() {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() => _clearSearchStateOnly());
  }

  // ---------- 聚合数据视图 ----------

  List<ScopedCatalogItem> _scopeItems(
    List<SourceConfig> servers,
    Map<String, List<CatalogItem>> map,
  ) {
    final out = <ScopedCatalogItem>[];
    for (final cfg in servers) {
      final list = map[cfg.id];
      if (list == null) continue;
      for (final it in list) {
        out.add(ScopedCatalogItem(
          sourceId: cfg.id,
          sourceName: cfg.name,
          sourceKind: cfg.kind,
          item: it,
        ));
      }
    }
    return out;
  }

  List<HomeLibraryEntry> _orderedLibraries(
    AppState app,
    List<SourceConfig> servers,
  ) {
    final out = <HomeLibraryEntry>[];
    for (final cfg in servers) {
      final views = _viewsBySource[cfg.id];
      if (views == null || views.isEmpty) continue;
      final src = _jellyfinSource(app, cfg.id);
      for (final v in _prefsFor(cfg.id).applyTo(views)) {
        out.add(HomeLibraryEntry(
          sourceId: cfg.id,
          sourceName: cfg.name,
          sourceKind: cfg.kind,
          view: v,
          posterUrl: src?.gateway.posterUrl(v.id, tag: v.primaryImageTag),
        ));
      }
    }
    return out;
  }

  List<QueueItem> _filteredLocal(
    List<QueueItem> raw,
    List<SourceConfig> servers,
    String scope,
  ) {
    if (scope != 'all' && scope != 'local') return const [];
    if (scope == 'local') return raw;
    final loadedServerIds = <String>{
      for (final cfg in servers)
        if (!_failedSources.containsKey(cfg.id) &&
            _viewsBySource.containsKey(cfg.id))
          cfg.id,
    };
    return raw.where((it) {
      if (it.sourceId != null &&
          it.remoteItemId != null &&
          loadedServerIds.contains(it.sourceId)) {
        return false;
      }
      return true;
    }).toList(growable: false);
  }

  List<InfuseHeroSlide> _buildHeroSlides(List<HeroCandidate> pool,
      {required bool multiSource}) {
    final out = <InfuseHeroSlide>[];
    for (final c in pool) {
      final r = c.remote;
      if (r != null) {
        final it = r.item;
        final hasSeries = it.seriesName != null && it.seriesName!.isNotEmpty;
        final progress = catalogProgressOf(it);
        final isFav = _heroFavOverrides[r.uniqueKey] ?? it.favorite;
        out.add(InfuseHeroSlide(
          title: hasSeries ? it.seriesName! : it.title,
          subtitle: hasSeries
              ? cleanCatalogEpisodeName(it, isZh: _isZh)
              : null,
          overview: it.overview,
          imageUrl: it.backdropUrl ?? it.stillUrl ?? it.posterUrl,
          fallbackImageUrl: it.posterUrl,
          logoUrl: it.logoUrl,
          rating: it.communityRating,
          genres: it.genres,
          officialRating: it.officialRating,
          qualityBadge: it.primaryQualityBadge,
          sourceLabel: multiSource ? r.sourceName : null,
          badges: [
            if (it.year != null && it.year! > 0) '${it.year}',
            if (formatEpisodeCode(it.seasonNumber, it.episodeNumber)
                case final code?)
              code,
            if (catalogRemainingTextOf(it, isZh: _isZh) case final rem?) rem,
          ],
          progress: progress,
          isFavorite: isFav,
          playLabel: progress != null ? S.resumePlayback : S.play,
          onPlay: () => _playHeroCatalogItem(r),
          onDetails: () => _openDetailsFor(r),
          onToggleFavorite: () => _toggleHeroFavorite(r),
        ));
        continue;
      }
      final it = c.local!;
      final subtitleParts = <String>[
        if (it.seriesName != null &&
            it.seriesName!.isNotEmpty &&
            it.seriesName != it.title)
          it.seriesName!,
        if (it.seasonNumber != null && it.episodeNumber != null)
          'S${it.seasonNumber.toString().padLeft(2, '0')} · E${it.episodeNumber.toString().padLeft(2, '0')}'
        else if (it.year != null && it.year! > 0)
          '${it.year}',
      ];
      out.add(InfuseHeroSlide(
        title: it.title,
        subtitle: subtitleParts.isEmpty ? null : subtitleParts.join(' · '),
        overview: it.overview,
        imageUrl: it.posterUrl,
        sourceLabel: multiSource ? (_isZh ? '本地' : 'Local') : null,
        badges: [
          if (it.year != null && it.year! > 0) '${it.year}',
          if (formatEpisodeCode(it.seasonNumber, it.episodeNumber)
              case final code?)
            code,
        ],
        playLabel:
            it.startPosition != null && it.startPosition! > Duration.zero
                ? S.resumePlayback
                : S.play,
        onPlay: () => _playLocalItem(it),
      ));
    }
    return out;
  }

  // ---------- 视图构建 ----------

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final allServers = _serverConfigs(app);
    final currentIds = allServers.map((c) => c.id).toList();
    final scope = _effectiveScope(app);

    // 侧栏新增或删除服务器时同步刷新
    if (_loadedOnce &&
        (currentIds.length != _lastKnownServerIds.length ||
            !currentIds.every(_lastKnownServerIds.contains) ||
            scope != _lastResolvedScope)) {
      _lastKnownServerIds = currentIds;
      _lastResolvedScope = scope;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    }

    final activeServers = _activeServerConfigs(app, scope);
    final activeFailures = [
      for (final s in activeServers)
        if (_failedSources.containsKey(s.id))
          MapEntry(s.id, _failedSources[s.id]!),
    ];
    final layout = app.settings.homeLayout;
    _ensureLocalCache(app, scope);

    final localWatching =
        _filteredLocal(_rawLocalWatching, activeServers, scope);
    final localRecent =
        _filteredLocal(_rawLocalRecent, activeServers, scope);
    final localFavorites =
        _filteredLocal(_rawLocalFavorites, activeServers, scope);
    final hasAnyLocal = localWatching.isNotEmpty ||
        localRecent.isNotEmpty ||
        localFavorites.isNotEmpty;
    final multiSource = widget.lockedSourceId == null &&
        scope == 'all' &&
        (activeServers.length > 1 || (activeServers.isNotEmpty && hasAnyLocal));

    final remoteResume = _scopeItems(activeServers, _resumeBySource);
    final remoteNextUp = _scopeItems(activeServers, _nextUpBySource);
    final remoteLatest = _scopeItems(activeServers, _latestBySource);
    final remoteFavorites = _scopeItems(activeServers, _favoritesBySource);
    final remoteCollections = _scopeItems(activeServers, _collectionsBySource);
    final remoteRandom = _scopeItems(activeServers, _randomBySource);
    final remoteTopRated = sortTopRatedItems([
      for (final s in _scopeItems(activeServers, _topRatedBySource))
        if (s.item.communityRating != null && s.item.communityRating! > 0) s,
    ]);

    final heroPool = buildHeroPool(
      mode: layout.heroSource,
      latest: remoteLatest,
      resume: remoteResume,
      nextUp: remoteNextUp,
      randomPicks: remoteRandom,
      localResume: localWatching,
      localRecent: localRecent,
    );
    final heroSlides = _buildHeroSlides(heroPool, multiSource: multiSource);
    final showHero = _activeTab == 0 &&
        layout.heroSource != HomeHeroSource.off &&
        heroSlides.isNotEmpty;

    final scopeOptions = <HomeScopeOption>[
      HomeScopeOption(
        id: 'all',
        label: _isZh ? '全部媒体源' : 'All Sources',
      ),
      for (final cfg in allServers)
        HomeScopeOption(
          id: cfg.id,
          label: cfg.name,
          kind: cfg.kind,
          online: !_failedSources.containsKey(cfg.id),
          needsReauth: _failedSources[cfg.id]?.needsReauth ??
              app.sourceNeedsReauth(cfg.id),
        ),
      HomeScopeOption(
        id: 'local',
        label: _isZh ? '本地媒体库' : 'Local Library',
        kind: SourceKind.local,
      ),
    ];

    SourceConfig? lockedCfg;
    if (widget.lockedSourceId != null) {
      for (final s in app.sourceConfigs) {
        if (s.id == widget.lockedSourceId) {
          lockedCfg = s;
          break;
        }
      }
    }
    final isSupportedHomeServer = lockedCfg == null ||
        lockedCfg.kind == SourceKind.emby ||
        lockedCfg.kind == SourceKind.jellyfin;

    final anyReauth = activeFailures.any((e) => e.value.needsReauth);
    final glowColor = _ambientGlowPalette[
        _heroSlideIndex.abs() % _ambientGlowPalette.length];

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
            _openSearchTab,
        const SingleActivator(LogicalKeyboardKey.keyR, meta: true): () =>
            _load(force: true),
      },
      child: Focus(
        autofocus: true,
        child: Stack(
          children: [
            if (showHero && !LexinemaColors.isClassic)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: 520,
                child: IgnorePointer(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 650),
                    curve: Curves.easeOutCubic,
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: const Alignment(-0.4, -0.7),
                        radius: 1.15,
                        colors: [
                          glowColor.withValues(
                            alpha: LexinemaColors.isLight ? 0.09 : 0.14,
                          ),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            Positioned.fill(
              child: _buildBody(
                app: app,
                scope: scope,
                layout: layout,
                activeServers: activeServers,
                activeFailures: activeFailures,
                lockedCfg: lockedCfg,
                isSupportedHomeServer: isSupportedHomeServer,
                allServers: allServers,
                multiSource: multiSource,
                showHero: showHero,
                heroSlides: heroSlides,
                remoteResume: remoteResume,
                remoteNextUp: remoteNextUp,
                remoteLatest: remoteLatest,
                remoteFavorites: remoteFavorites,
                remoteCollections: remoteCollections,
                remoteRandom: remoteRandom,
                remoteTopRated: remoteTopRated,
                localWatching: localWatching,
                localRecent: localRecent,
                localFavorites: localFavorites,
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: HomeTopBar(
                activeTab: _activeTab,
                onTabChanged: (i) {
                  if (i == 2) {
                    _openSearchTab();
                  } else {
                    setState(() => _activeTab = i);
                  }
                },
                selectedScope: scope,
                scopeOptions: scopeOptions,
                onScopeChanged: _switchScope,
                locked: widget.lockedSourceId != null,
                lockedTitle: lockedCfg?.name ?? S.servers,
                lockedKind: lockedCfg?.kind,
                onBackToAll: widget.onCloseBranch,
                issueCount: activeFailures.length,
                needsReauth: anyReauth,
                issueTooltip: activeFailures
                    .map((e) => '${e.value.name}: ${e.value.message}')
                    .join('\n'),
                onIssueTap: () => _showIssuesMenu(activeFailures),
                refreshing: _loading,
                onOpenSearch: _openSearchTab,
                onOpenLayout: () => _openLayoutDialog(),
                onRefresh: () => _load(force: true),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody({
    required AppState app,
    required String scope,
    required HomeLayoutConfig layout,
    required List<SourceConfig> activeServers,
    required List<
            MapEntry<String, ({String name, String message, bool needsReauth})>>
        activeFailures,
    required SourceConfig? lockedCfg,
    required bool isSupportedHomeServer,
    required List<SourceConfig> allServers,
    required bool multiSource,
    required bool showHero,
    required List<InfuseHeroSlide> heroSlides,
    required List<ScopedCatalogItem> remoteResume,
    required List<ScopedCatalogItem> remoteNextUp,
    required List<ScopedCatalogItem> remoteLatest,
    required List<ScopedCatalogItem> remoteFavorites,
    required List<ScopedCatalogItem> remoteCollections,
    required List<ScopedCatalogItem> remoteRandom,
    required List<ScopedCatalogItem> remoteTopRated,
    required List<QueueItem> localWatching,
    required List<QueueItem> localRecent,
    required List<QueueItem> localFavorites,
  }) {
    const topBarPad = 64.0;
    if (_activeTab == 1) {
      return _buildFavoritesTab(
        topPadding: topBarPad,
        remoteFavorites: remoteFavorites,
        localFavorites: localFavorites,
        multiSource: multiSource,
      );
    }
    if (_activeTab == 2) {
      return _buildSearchTab(
        topPadding: topBarPad,
        multiSource: multiSource,
      );
    }

    if (widget.lockedSourceId != null &&
        lockedCfg != null &&
        !isSupportedHomeServer) {
      return Padding(
        padding: const EdgeInsets.only(top: topBarPad),
        child: InfuseEmptyState(
          icon: Icons.dns_outlined,
          title: _isZh
              ? 'Plex 暂不支持此首页视图'
              : 'Plex is not yet supported in this Home view',
        ),
      );
    }

    // 所有选中服务器均失败且无本地内容 → 整页错误态
    final allServersFailed = activeServers.isNotEmpty &&
        activeFailures.length == activeServers.length &&
        localWatching.isEmpty &&
        localRecent.isEmpty &&
        localFavorites.isEmpty;
    if (allServersFailed && _loadedOnce) {
      final firstFail = activeFailures.first;
      return Padding(
        padding: const EdgeInsets.only(top: topBarPad),
        child: InfuseEmptyState(
          icon: firstFail.value.needsReauth
              ? Icons.key_rounded
              : Icons.cloud_off_rounded,
          title: firstFail.value.message,
          action: FilledButton(
            onPressed: () {
              if (firstFail.value.needsReauth) {
                _reloginSource(firstFail.key);
              } else {
                _load(force: true);
              }
            },
            child: Text(firstFail.value.needsReauth ? S.relogin : S.refresh),
          ),
        ),
      );
    }

    // 首次加载服务器且无本地内容 → 骨架屏
    final hasAnyLocal = localWatching.isNotEmpty ||
        localRecent.isNotEmpty ||
        localFavorites.isNotEmpty;
    if (_loading && !_loadedOnce && activeServers.isNotEmpty && !hasAnyLocal) {
      return HomeSkeletonView(
        showHero: layout.heroSource != HomeHeroSource.off,
        topPadding: layout.heroSource != HomeHeroSource.off ? 0 : topBarPad,
      );
    }

    final libraries = _orderedLibraries(app, activeServers);
    final hasAnyContent = heroSlides.isNotEmpty ||
        libraries.isNotEmpty ||
        remoteResume.isNotEmpty ||
        remoteNextUp.isNotEmpty ||
        remoteLatest.isNotEmpty ||
        remoteCollections.isNotEmpty ||
        remoteRandom.isNotEmpty ||
        remoteTopRated.isNotEmpty ||
        _similarItems.isNotEmpty ||
        remoteFavorites.isNotEmpty ||
        hasAnyLocal;

    if (!hasAnyContent) {
      return Padding(
        padding: const EdgeInsets.only(top: topBarPad),
        child: InfuseEmptyState(
          icon: Icons.movie_creation_outlined,
          title: allServers.isEmpty
              ? (_isZh ? '还没有添加媒体源' : 'No media sources yet')
              : S.emptyVideos,
          subtitle: allServers.isEmpty
              ? (_isZh
                  ? '连接 Emby / Jellyfin 服务器或添加本地视频目录，即可开启聚合影院首页'
                  : 'Connect an Emby / Jellyfin server or add local folders to build your cinema home')
              : null,
          action: allServers.isEmpty
              ? Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    if (widget.onOpenServers != null)
                      FilledButton.icon(
                        onPressed: widget.onOpenServers,
                        icon: const Icon(Icons.dns_rounded, size: 17),
                        label: Text(
                            _isZh ? '添加媒体服务器' : 'Add Media Server'),
                      ),
                    if (widget.onOpenFiles != null)
                      OutlinedButton.icon(
                        onPressed: widget.onOpenFiles,
                        icon: const Icon(Icons.folder_open_rounded, size: 17),
                        label: Text(
                            _isZh ? '添加本地/文件源' : 'Add File Source'),
                      ),
                  ],
                )
              : null,
        ),
      );
    }

    final heroHeight =
        (MediaQuery.sizeOf(context).height * 0.46).clamp(340.0, 480.0);

    final sections = <Widget>[
      if (showHero)
        InfuseHeroBanner(
          slides: heroSlides,
          height: heroHeight,
          fullBleed: true,
          resetToken: '$scope:${layout.heroSource.wire}',
          onSecondaryTapUp: _showCarouselContextMenu,
          onSlideChanged: (i) {
            if (_heroSlideIndex != i) {
              setState(() => _heroSlideIndex = i);
            }
          },
        ),
    ];

    for (final sectionId in layout.visibleSections) {
      switch (sectionId) {
        case HomeSectionId.libraries:
          if (libraries.isNotEmpty) {
            sections.add(HomeLibrariesBar(
              entries: libraries,
              style: layout.libraryStyle,
              showSourceName: activeServers.length > 1,
              onTapLibrary: _openLibrary,
              onManage: () => _openLayoutDialog(initialTab: 1),
            ));
          }
        case HomeSectionId.upNext:
          sections.addAll(_buildUpNextSections(
            layout: layout,
            remoteResume: remoteResume,
            remoteNextUp: remoteNextUp,
            localWatching: localWatching,
            multiSource: multiSource,
          ));
        case HomeSectionId.latest:
          sections.addAll(_buildLatestSections(
            layout: layout,
            libraries: libraries,
            remoteLatest: remoteLatest,
            localRecent: localRecent,
            activeServers: activeServers,
            multiSource: multiSource,
          ));
        case HomeSectionId.becauseYouWatched:
          final seed = _similarSeed;
          if (seed != null && _similarItems.isNotEmpty) {
            final title = _isZh
                ? '因为你看过《${seed.title}》'
                : 'Because You Watched "${seed.title}"';
            sections.add(_scopedPosterSection(
              title: title,
              items: _similarItems,
              density: layout.density,
              multiSource: multiSource,
              headerLeading: Icon(
                Icons.recommend_rounded,
                size: 17,
                color: LexinemaColors.accent,
              ),
              headerTrailing: _similarSeedCandidates.length > 1
                  ? TextButton.icon(
                      onPressed:
                          _switchingSimilar ? null : _cycleSimilarSeed,
                      icon: Icon(
                        Icons.autorenew_rounded,
                        size: 15,
                        color: LexinemaColors.textSecondary,
                      ),
                      label: Text(
                        _switchingSimilar
                            ? (_isZh ? '切换中…' : 'Loading…')
                            : (_isZh ? '换一部' : 'Next'),
                        style: TextStyle(
                          fontSize: 12.5,
                          color: LexinemaColors.textSecondary,
                        ),
                      ),
                    )
                  : null,
              onViewAll: () => _openScopedAll(
                title: title,
                items: _similarItems,
                readCurrent: () => (
                  items: _similarItems,
                  localItems: const [],
                ),
              ),
            ));
          }
        case HomeSectionId.topRatedUnwatched:
          if (remoteTopRated.isNotEmpty) {
            final title = _isZh ? '高分未看' : 'Top Rated Unwatched';
            sections.add(_scopedPosterSection(
              title: title,
              items: remoteTopRated,
              density: layout.density,
              multiSource: multiSource,
              headerLeading: Icon(
                Icons.workspace_premium_rounded,
                size: 17,
                color: LexinemaColors.accent,
              ),
              onViewAll: () => _openScopedAll(
                title: title,
                items: remoteTopRated,
                readCurrent: () => _readScopedFromMap(
                  _topRatedBySource,
                  ratedOnly: true,
                ),
              ),
            ));
          }
        case HomeSectionId.collections:
          if (remoteCollections.isNotEmpty) {
            sections.add(_scopedPosterSection(
              title: _isZh ? '合集与片单' : 'Collections',
              items: remoteCollections,
              density: layout.density,
              multiSource: multiSource,
              headerLeading: Icon(
                Icons.collections_bookmark_rounded,
                size: 17,
                color: LexinemaColors.accent,
              ),
              onTapItem: _openCollection,
              onViewAll: () => _openScopedAll(
                title: _isZh ? '合集与片单' : 'Collections',
                items: remoteCollections,
                onTapItem: _openCollection,
                readCurrent: () => _readScopedFromMap(_collectionsBySource),
              ),
            ));
          }
        case HomeSectionId.randomPicks:
          if (remoteRandom.isNotEmpty) {
            sections.add(_scopedPosterSection(
              title: _isZh ? '今天看什么' : 'Discover',
              items: remoteRandom,
              density: layout.density,
              multiSource: multiSource,
              headerLeading: Icon(
                Icons.auto_awesome_rounded,
                size: 17,
                color: LexinemaColors.accent,
              ),
              headerTrailing: TextButton.icon(
                onPressed: _refreshingRandom ? null : _refreshRandomPicks,
                icon: Icon(
                  Icons.shuffle_rounded,
                  size: 15,
                  color: LexinemaColors.textSecondary,
                ),
                label: Text(
                  _refreshingRandom
                      ? (_isZh ? '刷新中…' : 'Shuffling…')
                      : (_isZh ? '换一批' : 'Shuffle'),
                  style: TextStyle(
                    fontSize: 12.5,
                    color: LexinemaColors.textSecondary,
                  ),
                ),
              ),
            ));
          }
        case HomeSectionId.favorites:
          sections.addAll(_buildFavoriteShelf(
            layout: layout,
            remoteFavorites: remoteFavorites,
            localFavorites: localFavorites,
            multiSource: multiSource,
          ));
        case HomeSectionId.learning:
          sections.add(const HomeLearningStrip());
      }
    }

    return ListView(
      padding: EdgeInsets.only(top: showHero ? 0 : topBarPad, bottom: 36),
      children: sections,
    );
  }

  List<Widget> _buildUpNextSections({
    required HomeLayoutConfig layout,
    required List<ScopedCatalogItem> remoteResume,
    required List<ScopedCatalogItem> remoteNextUp,
    required List<QueueItem> localWatching,
    required bool multiSource,
  }) {
    if (layout.mergeUpNext) {
      final merged = mergeUpNextItems(
        remoteResume: remoteResume,
        remoteNextUp: remoteNextUp,
        localWatching: localWatching,
        showSourceBadge: multiSource,
        isZh: _isZh,
      );
      if (merged.isEmpty) return const [];
      return [
        _upNextShelf(
          title: _isZh ? '待看' : 'Up Next',
          entries: merged,
          density: layout.density,
          onViewAll: () => _openUpNextAll(
            title: _isZh ? '待看' : 'Up Next',
            entries: merged,
            readCurrent: () => _readUpNextEntries(mode: 'merged'),
          ),
        ),
      ];
    }

    final resumeList = buildResumeOnly(
      remoteResume: remoteResume,
      localWatching: localWatching,
      showSourceBadge: multiSource,
      isZh: _isZh,
    );
    final nextList = buildNextUpOnly(
      remoteResume: remoteResume,
      remoteNextUp: remoteNextUp,
      showSourceBadge: multiSource,
      isZh: _isZh,
    );
    return [
      if (resumeList.isNotEmpty)
        _upNextShelf(
          title: S.tabContinue,
          entries: resumeList,
          density: layout.density,
          onViewAll: () => _openUpNextAll(
            title: S.tabContinue,
            entries: resumeList,
            readCurrent: () => _readUpNextEntries(mode: 'resume'),
          ),
        ),
      if (nextList.isNotEmpty)
        _upNextShelf(
          title: S.nextUpSection,
          entries: nextList,
          density: layout.density,
          onViewAll: () => _openUpNextAll(
            title: S.nextUpSection,
            entries: nextList,
            readCurrent: () => _readUpNextEntries(mode: 'nextUp'),
          ),
        ),
    ];
  }

  Widget _upNextShelf({
    required String title,
    required List<UpNextEntry> entries,
    required HomeCardDensity density,
    required VoidCallback onViewAll,
  }) {
    return InfuseShelf(
      title: title,
      height: density.landscapeShelfHeight,
      itemCount: entries.length,
      onViewAll: entries.length > 4 ? onViewAll : null,
      itemBuilder: (context, i) {
        final e = entries[i];
        return GestureDetector(
          onSecondaryTapUp: e.remote == null
              ? null
              : (d) => _showUpNextMenu(d.globalPosition, e),
          child: InfuseLandscapeCard(
            width: density.landscapeWidth,
            title: e.title,
            subtitle: e.subtitle,
            badge: e.badge,
            remainingText: e.remainingText,
            imageUrl: e.imageUrl,
            fallbackImageUrl: e.fallbackImageUrl,
            progress: e.progress,
            sourceBadge: e.sourceBadge,
            isNextUp: e.isNextUp,
            onTap: () {
              final r = e.remote;
              if (r != null) {
                _actionsFor(r.sourceId).open(context, r.item);
              } else if (e.local != null) {
                _playLocalItem(e.local!);
              }
            },
          ),
        );
      },
    );
  }

  List<Widget> _buildLatestSections({
    required HomeLayoutConfig layout,
    required List<HomeLibraryEntry> libraries,
    required List<ScopedCatalogItem> remoteLatest,
    required List<QueueItem> localRecent,
    required List<SourceConfig> activeServers,
    required bool multiSource,
  }) {
    final out = <Widget>[];
    if (layout.groupLatestByLibrary && libraries.isNotEmpty) {
      for (final lib in libraries) {
        final rawItems = _latestByLib[lib.sourceId]?[lib.view.id];
        if (rawItems == null || rawItems.isEmpty) continue;
        final scoped = [
          for (final it in rawItems)
            ScopedCatalogItem(
              sourceId: lib.sourceId,
              sourceName: lib.sourceName,
              sourceKind: lib.sourceKind,
              item: it,
            ),
        ];
        final title = activeServers.length > 1
            ? '${lib.view.name} · ${lib.sourceName}'
            : (_isZh
                ? '${lib.view.name} · 最近添加'
                : 'Latest in ${lib.view.name}');
        out.add(_scopedPosterSection(
          title: title,
          items: scoped,
          density: layout.density,
          multiSource: false,
          headerLeading: Icon(
            homeLibraryIcon(lib.view.collectionType),
            size: 17,
            color: LexinemaColors.accent,
          ),
          onViewAll: () => _openLibrary(lib),
        ));
      }
      if (out.isEmpty && remoteLatest.isNotEmpty) {
        out.add(_scopedPosterSection(
          title: S.tabRecent,
          items: remoteLatest,
          density: layout.density,
          multiSource: multiSource,
          onViewAll: () => _openScopedAll(
            title: S.tabRecent,
            items: remoteLatest,
            readCurrent: () => _readScopedFromMap(_latestBySource),
          ),
        ));
      }
    } else if (remoteLatest.isNotEmpty) {
      out.add(_scopedPosterSection(
        title: S.tabRecent,
        items: remoteLatest,
        density: layout.density,
        multiSource: multiSource,
        onViewAll: () => _openScopedAll(
          title: S.tabRecent,
          items: remoteLatest,
          readCurrent: () => _readScopedFromMap(_latestBySource),
        ),
      ));
    }

    if (localRecent.isNotEmpty) {
      out.add(InfuseShelf(
        title: activeServers.isEmpty
            ? S.tabRecent
            : (_isZh ? '本地媒体库 · 最近添加' : 'Local · Recently Added'),
        height: layout.density.posterShelfHeight,
        itemCount: localRecent.length,
        itemBuilder: (context, i) => SizedBox(
          width: layout.density.posterWidth,
          child: PosterCard(item: localRecent[i]),
        ),
      ));
    }
    return out;
  }

  List<Widget> _buildFavoriteShelf({
    required HomeLayoutConfig layout,
    required List<ScopedCatalogItem> remoteFavorites,
    required List<QueueItem> localFavorites,
    required bool multiSource,
  }) {
    final total = remoteFavorites.length + localFavorites.length;
    if (total == 0) return const [];
    return [
      InfuseShelf(
        title: S.favorites,
        height: layout.density.posterShelfHeight,
        itemCount: total,
        onViewAll: () => setState(() => _activeTab = 1),
        itemBuilder: (context, i) {
          if (i < remoteFavorites.length) {
            final s = remoteFavorites[i];
            return SizedBox(
              width: layout.density.posterWidth,
              child: CatalogCard(
                item: s.item,
                sourceBadge: multiSource ? s.sourceName : null,
                onOpen: () => _actionsFor(s.sourceId).open(context, s.item),
                onToggleFavorite: () =>
                    _actionsFor(s.sourceId).toggleFavorite(s.item),
                onTogglePlayed: () =>
                    _actionsFor(s.sourceId).togglePlayed(s.item),
              ),
            );
          }
          return SizedBox(
            width: layout.density.posterWidth,
            child: PosterCard(item: localFavorites[i - remoteFavorites.length]),
          );
        },
      ),
    ];
  }

  Widget _scopedPosterSection({
    required String title,
    required List<ScopedCatalogItem> items,
    required HomeCardDensity density,
    required bool multiSource,
    Widget? headerLeading,
    Widget? headerTrailing,
    ValueChanged<ScopedCatalogItem>? onTapItem,
    VoidCallback? onViewAll,
  }) {
    return InfuseShelf(
      title: title,
      height: density.posterShelfHeight,
      itemCount: items.length,
      headerLeading: headerLeading,
      headerTrailing: headerTrailing,
      onViewAll: onViewAll,
      itemBuilder: (context, i) {
        final s = items[i];
        return SizedBox(
          width: density.posterWidth,
          child: CatalogCard(
            item: s.item,
            sourceBadge: multiSource ? s.sourceName : null,
            onOpen: () => onTapItem != null
                ? onTapItem(s)
                : _actionsFor(s.sourceId).open(context, s.item),
            onToggleFavorite: () =>
                _actionsFor(s.sourceId).toggleFavorite(s.item),
            onTogglePlayed: () =>
                _actionsFor(s.sourceId).togglePlayed(s.item),
          ),
        );
      },
    );
  }

  ({List<ScopedCatalogItem> items, List<QueueItem> localItems})
      _readScopedFromMap(
    Map<String, List<CatalogItem>> map, {
    bool ratedOnly = false,
  }) {
    final activeServers = _activeServerConfigs(_app, _effectiveScope(_app));
    var items = _scopeItems(activeServers, map);
    if (ratedOnly) {
      items = sortTopRatedItems([
        for (final s in items)
          if (s.item.communityRating != null && s.item.communityRating! > 0) s,
      ]);
    }
    return (items: items, localItems: const []);
  }

  ({List<ScopedCatalogItem> items, List<QueueItem> localItems})
      _readUpNextEntries({
    required String mode,
  }) {
    final app = _app;
    final scope = _effectiveScope(app);
    final activeServers = _activeServerConfigs(app, scope);
    _ensureLocalCache(app, scope);
    final remoteResume = _scopeItems(activeServers, _resumeBySource);
    final remoteNextUp = _scopeItems(activeServers, _nextUpBySource);
    final localWatching =
        _filteredLocal(_rawLocalWatching, activeServers, scope);
    final entries = switch (mode) {
      'resume' => buildResumeOnly(
          remoteResume: remoteResume,
          localWatching: localWatching,
          showSourceBadge: false,
          isZh: _isZh,
        ),
      'nextUp' => buildNextUpOnly(
          remoteResume: remoteResume,
          remoteNextUp: remoteNextUp,
          showSourceBadge: false,
          isZh: _isZh,
        ),
      _ => mergeUpNextItems(
          remoteResume: remoteResume,
          remoteNextUp: remoteNextUp,
          localWatching: localWatching,
          showSourceBadge: false,
          isZh: _isZh,
        ),
    };
    return (
      items: [
        for (final e in entries)
          if (e.remote != null) e.remote!,
      ],
      localItems: [
        for (final e in entries)
          if (e.local != null) e.local!,
      ],
    );
  }

  void _openUpNextAll({
    required String title,
    required List<UpNextEntry> entries,
    required ({List<ScopedCatalogItem> items, List<QueueItem> localItems})
        Function() readCurrent,
  }) {
    final remotes = [
      for (final e in entries)
        if (e.remote != null) e.remote!,
    ];
    final locals = [
      for (final e in entries)
        if (e.local != null) e.local!,
    ];
    _openScopedAll(
      title: title,
      items: remotes,
      localItems: locals,
      readCurrent: readCurrent,
    );
  }

  void _openScopedAll({
    required String title,
    required List<ScopedCatalogItem> items,
    required ({List<ScopedCatalogItem> items, List<QueueItem> localItems})
        Function() readCurrent,
    List<QueueItem> localItems = const [],
    ValueChanged<ScopedCatalogItem>? onTapItem,
  }) {
    final sourceIds = items.map((r) => r.sourceId).toSet();
    if (localItems.isEmpty && sourceIds.length == 1 && onTapItem == null) {
      final sid = sourceIds.first;
      var initialLoad = true;
      Navigator.of(context).push<void>(MaterialPageRoute<void>(
        builder: (_) => SectionItemsScreen(
          sourceId: sid,
          title: title,
          loader: () async {
            if (initialLoad) {
              initialLoad = false;
              return [for (final r in items) r.item];
            }
            await _load(force: true);
            final current = readCurrent();
            return [for (final r in current.items) r.item];
          },
        ),
      ));
      return;
    }
    Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => _AggregatedGridScreen(
        title: title,
        initialItems: items,
        initialLocalItems: localItems,
        readCurrent: readCurrent,
        onRefresh: () => _load(force: true),
        showSourceBadge: sourceIds.length > 1 || localItems.isNotEmpty,
        onTapRemote: (s) => onTapItem != null
            ? onTapItem(s)
            : _actionsFor(s.sourceId).open(context, s.item),
        onToggleFavorite: (s) async {
          await _actionsFor(s.sourceId).toggleFavorite(s.item);
        },
        onTogglePlayed: (s) => _actionsFor(s.sourceId).togglePlayed(s.item),
      ),
    ));
  }

  Widget _buildFavoritesTab({
    required double topPadding,
    required List<ScopedCatalogItem> remoteFavorites,
    required List<QueueItem> localFavorites,
    required bool multiSource,
  }) {
    if (_loading && remoteFavorites.isEmpty && localFavorites.isEmpty) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (remoteFavorites.isEmpty && localFavorites.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: topPadding),
        child: InfuseEmptyState(
          icon: Icons.favorite_border_rounded,
          title: S.emptyFavorites,
        ),
      );
    }
    if (localFavorites.isEmpty && !multiSource) {
      return Padding(
        padding: EdgeInsets.only(top: topPadding),
        child: CatalogGrid(
          items: [for (final r in remoteFavorites) r.item],
          onOpen: (item) {
            final match = remoteFavorites.firstWhere((r) => r.item.id == item.id);
            _actionsFor(match.sourceId).open(context, item);
          },
          onToggleFavorite: (item) {
            final match = remoteFavorites.firstWhere((r) => r.item.id == item.id);
            _actionsFor(match.sourceId).toggleFavorite(item);
          },
          onTogglePlayed: (item) {
            final match = remoteFavorites.firstWhere((r) => r.item.id == item.id);
            _actionsFor(match.sourceId).togglePlayed(item);
          },
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(top: topPadding),
      child: _AggregatedItemsGridView(
        items: remoteFavorites,
        localItems: localFavorites,
        showSourceBadge: multiSource,
        onTapRemote: (s) => _actionsFor(s.sourceId).open(context, s.item),
        onToggleFavorite: (s) =>
            _actionsFor(s.sourceId).toggleFavorite(s.item),
        onTogglePlayed: (s) => _actionsFor(s.sourceId).togglePlayed(s.item),
      ),
    );
  }

  Widget _buildSearchTab({
    required double topPadding,
    required bool multiSource,
  }) {
    final app = context.watch<AppState>();
    final history = app.settings.searchHistory;
    final hasAnyResult =
        _localSearchResults.isNotEmpty || _remoteSearchResults.isNotEmpty;

    return Padding(
      padding: EdgeInsets.only(top: topPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 8, 28, 8),
            child: SizedBox(
              height: 44,
              child: TextField(
                controller: _searchController,
                focusNode: _searchFocus,
                autofocus: true,
                style:
                    TextStyle(fontSize: 14, color: LexinemaColors.textPrimary),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: widget.lockedSourceId != null
                      ? S.searchInServer
                      : S.searchInAllSources,
                  hintStyle: TextStyle(
                    fontSize: 13.5,
                    color: LexinemaColors.textSecondary,
                  ),
                  prefixIcon: Icon(
                    Icons.search_rounded,
                    size: 19,
                    color: LexinemaColors.textSecondary,
                  ),
                  suffixIcon: _searchTerm.isEmpty
                      ? null
                      : IconButton(
                          icon: Icon(
                            Icons.close_rounded,
                            size: 16,
                            color: LexinemaColors.textSecondary,
                          ),
                          onPressed: _clearSearch,
                        ),
                  filled: true,
                  fillColor: LexinemaColors.isClassic
                      ? LexinemaColors.card
                      : LexinemaColors.styledSettingsCard,
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                  enabledBorder: OutlineInputBorder(
                    borderRadius:
                        BorderRadius.circular(LexinemaColors.pillRadius),
                    borderSide: BorderSide(color: LexinemaColors.glassBorder),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius:
                        BorderRadius.circular(LexinemaColors.pillRadius),
                    borderSide:
                        BorderSide(color: LexinemaColors.accent, width: 1.5),
                  ),
                ),
                onChanged: _onSearchChanged,
                onSubmitted: (v) {
                  _searchDebounce?.cancel();
                  final q = v.trim();
                  if (q.isEmpty) return;
                  unawaited(app.saveSetting((s) => s.addSearchHistory(q)));
                  _searchScope(q);
                },
              ),
            ),
          ),
          Expanded(
            child: _searchTerm.isEmpty
                ? (history.isEmpty
                    ? InfuseEmptyState(
                        icon: Icons.search_rounded,
                        title: widget.lockedSourceId != null
                            ? S.searchInServer
                            : S.searchInAllSources,
                      )
                    : Padding(
                        padding: const EdgeInsets.fromLTRB(28, 12, 28, 24),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(
                                  _isZh ? '搜索历史' : 'Search History',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: LexinemaColors.textPrimary,
                                  ),
                                ),
                                const Spacer(),
                                TextButton(
                                  onPressed: () => app.saveSetting(
                                      (s) => s.clearSearchHistory()),
                                  child: Text(
                                    _isZh ? '清空全部' : 'Clear All',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: LexinemaColors.textSecondary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final term in history)
                                  InputChip(
                                    label: Text(
                                      term,
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: LexinemaColors.textPrimary,
                                      ),
                                    ),
                                    backgroundColor: LexinemaColors.isClassic
                                        ? LexinemaColors.card
                                        : LexinemaColors.styledSettingsCard,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        LexinemaColors.pillRadius,
                                      ),
                                    ),
                                    side: BorderSide(
                                      color: LexinemaColors.glassBorder,
                                    ),
                                    deleteIconColor:
                                        LexinemaColors.textSecondary,
                                    onPressed: () {
                                      _searchController.text = term;
                                      _searchController.selection =
                                          TextSelection.collapsed(
                                              offset: term.length);
                                      unawaited(app.saveSetting(
                                          (s) => s.addSearchHistory(term)));
                                      _searchScope(term);
                                    },
                                    onDeleted: () => app.saveSetting(
                                        (s) => s.removeSearchHistory(term)),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ))
                : (_searchingRemote && !hasAnyResult)
                    ? const Center(
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : !hasAnyResult
                        ? InfuseEmptyState(
                            icon: Icons.search_off_rounded,
                            title: S.noMatches,
                          )
                        : ListView(
                            padding: const EdgeInsets.only(bottom: 32),
                            children: [
                              if (_localSearchResults.isNotEmpty)
                                InfuseShelf(
                                  title: _isZh
                                      ? '本地媒体库 (${_localSearchResults.length})'
                                      : 'Local Library (${_localSearchResults.length})',
                                  height: 244,
                                  itemCount: _localSearchResults.length,
                                  itemBuilder: (_, i) => SizedBox(
                                    width: 136,
                                    child: PosterCard(
                                      item: _localSearchResults[i],
                                    ),
                                  ),
                                ),
                              for (final entry in _remoteSearchResults.entries)
                                _scopedPosterSection(
                                  title:
                                      '${entry.value.name} (${entry.value.items.length})',
                                  items: [
                                    for (final it in entry.value.items)
                                      ScopedCatalogItem(
                                        sourceId: entry.key,
                                        sourceName: entry.value.name,
                                        sourceKind: entry.value.kind,
                                        item: it,
                                      ),
                                  ],
                                  density: app.settings.homeLayout.density,
                                  multiSource: false,
                                  headerLeading: buildHomeSourceIcon(
                                    entry.value.kind,
                                    size: 14,
                                  ),
                                ),
                            ],
                          ),
          ),
        ],
      ),
    );
  }
}

class _AggregatedGridScreen extends StatefulWidget {
  const _AggregatedGridScreen({
    required this.title,
    required this.initialItems,
    required this.initialLocalItems,
    required this.readCurrent,
    required this.onRefresh,
    required this.showSourceBadge,
    required this.onTapRemote,
    required this.onToggleFavorite,
    required this.onTogglePlayed,
  });

  final String title;
  final List<ScopedCatalogItem> initialItems;
  final List<QueueItem> initialLocalItems;
  final ({List<ScopedCatalogItem> items, List<QueueItem> localItems})
      Function() readCurrent;
  final Future<void> Function() onRefresh;
  final bool showSourceBadge;
  final ValueChanged<ScopedCatalogItem> onTapRemote;
  final Future<void> Function(ScopedCatalogItem) onToggleFavorite;
  final Future<void> Function(ScopedCatalogItem) onTogglePlayed;

  @override
  State<_AggregatedGridScreen> createState() => _AggregatedGridScreenState();
}

class _AggregatedGridScreenState extends State<_AggregatedGridScreen> {
  late List<ScopedCatalogItem> _items;
  late List<QueueItem> _localItems;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    _items = widget.initialItems;
    _localItems = widget.initialLocalItems;
  }

  void _syncFromSource() {
    if (!mounted) return;
    final current = widget.readCurrent();
    setState(() {
      _items = current.items;
      _localItems = current.localItems;
    });
  }

  Future<void> _handleRefresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await widget.onRefresh();
      _syncFromSource();
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Widget _circleButton({
    required String tooltip,
    required IconData icon,
    required VoidCallback? onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: LexinemaColors.card,
        shape: CircleBorder(
          side: BorderSide(color: LexinemaColors.divider),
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
              color: LexinemaColors.textPrimary,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final showBadge = widget.showSourceBadge ||
        _items.map((r) => r.sourceId).toSet().length > 1 ||
        _localItems.isNotEmpty;
    return Column(
      children: [
        PageHeader(
          title: widget.title,
          leading: _circleButton(
            tooltip: S.back,
            icon: Icons.arrow_back,
            onTap: () => Navigator.of(context).maybePop(),
          ),
          actions: [
            _circleButton(
              tooltip: S.refresh,
              icon: _refreshing
                  ? Icons.hourglass_top_rounded
                  : Icons.refresh_rounded,
              onTap: _refreshing ? null : _handleRefresh,
            ),
          ],
        ),
        Expanded(
          child: _AggregatedItemsGridView(
            items: _items,
            localItems: _localItems,
            showSourceBadge: showBadge,
            onTapRemote: widget.onTapRemote,
            onToggleFavorite: (s) async {
              await widget.onToggleFavorite(s);
              _syncFromSource();
            },
            onTogglePlayed: (s) async {
              await widget.onTogglePlayed(s);
              _syncFromSource();
            },
          ),
        ),
      ],
    );
  }
}

class _AggregatedItemsGridView extends StatelessWidget {
  const _AggregatedItemsGridView({
    required this.items,
    required this.localItems,
    required this.showSourceBadge,
    required this.onTapRemote,
    required this.onToggleFavorite,
    required this.onTogglePlayed,
  });

  final List<ScopedCatalogItem> items;
  final List<QueueItem> localItems;
  final bool showSourceBadge;
  final ValueChanged<ScopedCatalogItem> onTapRemote;
  final ValueChanged<ScopedCatalogItem> onToggleFavorite;
  final ValueChanged<ScopedCatalogItem> onTogglePlayed;

  @override
  Widget build(BuildContext context) {
    final total = items.length + localItems.length;
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(28, 12, 28, 28),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 170,
        childAspectRatio: 0.60,
        crossAxisSpacing: 14,
        mainAxisSpacing: 16,
      ),
      itemCount: total,
      itemBuilder: (context, i) {
        if (i < items.length) {
          final s = items[i];
          return CatalogCard(
            item: s.item,
            sourceBadge: showSourceBadge ? s.sourceName : null,
            onOpen: () => onTapRemote(s),
            onToggleFavorite: () => onToggleFavorite(s),
            onTogglePlayed: () => onTogglePlayed(s),
          );
        }
        return PosterCard(item: localItems[i - items.length]);
      },
    );
  }
}
