import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../services/network_exception.dart';
import '../sources/jellyfin/jellyfin_api_gateway.dart'
    show JellyfinAuthException;
import '../sources/jellyfin/jellyfin_emby_source.dart';
import '../sources/media_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'app_shell.dart';
import 'library_detail_screen.dart';
import 'section_items_screen.dart';
import 'server_item_actions.dart';
import 'widgets/cached_remote_image.dart';
import 'widgets/catalog_card.dart';
import 'widgets/glass_surface.dart';
import 'widgets/infuse_widgets.dart';

/// Infuse 风格的媒体服务器首页：
/// 紧凑顶栏（内置搜索 + 刷新）+ 顶部沉浸式 Hero 剧照轮播 +
/// 「我的媒体」库卡片 + 16:9 横版「继续观看 / 接下来」+ 2:3 竖版「最近添加 / 收藏」。
class ServerHomeScreen extends StatefulWidget {
  const ServerHomeScreen({
    super.key,
    required this.sourceId,
    this.onCloseBranch,
  });

  final String sourceId;

  /// 回本地首页（关掉服务器分支）。
  final VoidCallback? onCloseBranch;

  @override
  State<ServerHomeScreen> createState() => _ServerHomeScreenState();
}

class _ServerHomeScreenState extends State<ServerHomeScreen> {
  List<CatalogItem>? _resume;
  List<CatalogItem>? _nextUp;
  List<CatalogItem>? _latest;
  List<CatalogView>? _views;
  List<CatalogItem>? _favorites;
  /// 1.2.1：按媒体库分别展示最新内容（viewId → 条目列表）。
  Map<String, List<CatalogItem>> _latestByLibrary = const {};
  List<String> _libraryOrder = const [];
  Set<String> _hiddenLibraries = const {};
  bool _showLatestByLibrary = false;

  String _error = '';
  bool _needsReauth = false;
  bool _busy = false;
  /// 1.3.1 服务器顶部胶囊分段：0=首页，1=收藏，2=搜索。
  int _serverTab = 0;
  String _searchTerm = '';
  final _search = TextEditingController();
  List<CatalogItem>? _searchResults;

  @override
  void initState() {
    super.initState();
    _loadLibraryPrefs();
    _load();
  }

  String get _libraryPrefKey => 'server-home-libraries-${widget.sourceId}';

  void _loadLibraryPrefs() {
    final raw = _app.settings.raw(_libraryPrefKey)?.toString();
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final order = decoded['order'];
        final hidden = decoded['hidden'];
        _libraryOrder = order is List ? order.map((e) => e.toString()).toList() : const [];
        _hiddenLibraries = hidden is List ? hidden.map((e) => e.toString()).toSet() : const {};
        _showLatestByLibrary = decoded['showLatestByLibrary'] == true;
      }
    } catch (_) {}
  }

  Future<void> _saveLibraryPrefs() async {
    final encoded = jsonEncode({
      'order': _libraryOrder,
      'hidden': _hiddenLibraries.toList(),
      'showLatestByLibrary': _showLatestByLibrary,
    });
    await _app.settings.setValue(_libraryPrefKey, encoded);
  }

  List<CatalogView> get _orderedVisibleViews {
    final views = _views;
    if (views == null || views.isEmpty) return const [];
    final ordered = List<CatalogView>.of(views);
    if (_libraryOrder.isNotEmpty) {
      ordered.sort((a, b) {
        final ia = _libraryOrder.indexOf(a.id);
        final ib = _libraryOrder.indexOf(b.id);
        if (ia == -1 && ib == -1) return 0;
        if (ia == -1) return 1;
        if (ib == -1) return -1;
        return ia.compareTo(ib);
      });
    }
    return ordered.where((v) => !_hiddenLibraries.contains(v.id)).toList();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  AppState get _app => context.read<AppState>();

  JellyfinEmbySource? get _source {
    final src = _app.sourceInstance(widget.sourceId);
    return src is JellyfinEmbySource ? src : null;
  }

  ServerItemActions _actions() => ServerItemActions(
        context,
        widget.sourceId,
        () async => _load(force: true),
      );

  void _handleError(Object e) {
    if (!mounted) return;
    setState(() {
      _busy = false;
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

  Future<void> _load({bool force = false}) async {
    final app = _app;
    final src = _source;
    if (src == null) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await app.loginSource(widget.sourceId);
      _needsReauth = false;
      final catalog = app.catalogService;
      final results = await Future.wait([
        catalog.resume(src, force: force),
        catalog.nextUp(src, force: force),
        catalog.latest(src, force: force),
        catalog.views(src, force: force),
        _loadFavorites(src, force: force),
      ]);
      if (!mounted) return;
      final resumeList = results[0] as List<CatalogItem>;
      // 1.2.3：Emby 首页「继续观看」与「接下来」去重，避免下一集重复显示。
      final nextUpList = JellyfinEmbySource.deduplicateNextUp(
        resumeList,
        results[1] as List<CatalogItem>,
      );
      final viewsList = results[3] as List<CatalogView>;
      setState(() {
        _resume = resumeList;
        _nextUp = nextUpList;
        _latest = results[2] as List<CatalogItem>;
        _views = viewsList;
        _favorites = results[4] as List<CatalogItem>;
        _busy = false;
      });
      if (_showLatestByLibrary) {
        await _loadLatestByLibrary(src);
      }
    } catch (e) {
      _handleError(e);
    }
  }

  Future<void> _loadLatestByLibrary(JellyfinEmbySource src) async {
    final visible = _orderedVisibleViews;
    if (visible.isEmpty) return;
    final out = <String, List<CatalogItem>>{};
    await Future.wait([
      for (final v in visible)
        src.latestItems(parentId: v.id, limit: 16).then((items) {
          if (items.isNotEmpty) out[v.id] = items;
        }).catchError((_) {}),
    ]);
    if (mounted) setState(() => _latestByLibrary = out);
  }

  Future<void> _openManageLibrariesDialog() async {
    final views = _views;
    if (views == null || views.isEmpty) return;
    final zh = S.locale.languageCode == 'zh';
    final ordered = List<CatalogView>.of(views);
    if (_libraryOrder.isNotEmpty) {
      ordered.sort((a, b) {
        final ia = _libraryOrder.indexOf(a.id);
        final ib = _libraryOrder.indexOf(b.id);
        if (ia == -1 && ib == -1) return 0;
        if (ia == -1) return 1;
        if (ib == -1) return -1;
        return ia.compareTo(ib);
      });
    }
    final hidden = Set<String>.of(_hiddenLibraries);
    var showByLib = _showLatestByLibrary;

    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(zh ? '管理首页媒体库' : 'Manage Home Libraries'),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    zh ? '按媒体库显示最新内容' : 'Show latest items by library',
                    style: const TextStyle(fontSize: 13.5),
                  ),
                  value: showByLib,
                  onChanged: (v) => setDialogState(() => showByLib = v),
                ),
                const Divider(height: 16),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 280),
                  child: ReorderableListView.builder(
                    shrinkWrap: true,
                    itemCount: ordered.length,
                    onReorderItem: (oldIndex, newIndex) {
                      setDialogState(() {
                        final moved = ordered.removeAt(oldIndex);
                        ordered.insert(newIndex, moved);
                      });
                    },
                    itemBuilder: (_, i) {
                      final v = ordered[i];
                      final visible = !hidden.contains(v.id);
                      return ListTile(
                        key: ValueKey(v.id),
                        dense: true,
                        leading: Checkbox(
                          value: visible,
                          onChanged: (checked) {
                            setDialogState(() {
                              if (checked == true) {
                                hidden.remove(v.id);
                              } else {
                                hidden.add(v.id);
                              }
                            });
                          },
                        ),
                        title: Text(v.name),
                        trailing: const Icon(Icons.drag_handle, size: 18),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(S.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(S.save),
            ),
          ],
        ),
      ),
    );
    if (saved != true || !mounted) return;
    setState(() {
      _libraryOrder = ordered.map((v) => v.id).toList();
      _hiddenLibraries = hidden;
      _showLatestByLibrary = showByLib;
    });
    await _saveLibraryPrefs();
    final src = _source;
    if (_showLatestByLibrary && src != null) {
      await _loadLatestByLibrary(src);
    }
  }

  Future<List<CatalogItem>> _loadFavorites(
    JellyfinEmbySource src, {
    required bool force,
  }) async {
    final rowId = _app.sourceRowId(widget.sourceId);
    if (rowId != null) {
      return _app.favoriteService.refresh(src, rowId);
    }
    return _app.catalogService.favorites(src, force: force);
  }

  Future<void> _searchServer(String term) async {
    final src = _source;
    final clean = term.trim();
    if (src == null || clean.isEmpty) return;
    unawaited(_app.saveSetting((s) => s.addSearchHistory(clean)));
    setState(() {
      _serverTab = 2;
      _busy = true;
      _error = '';
      _searchTerm = clean;
      _searchResults = null;
    });
    try {
      final items = await _app.catalogService.search(src, clean);
      if (mounted) setState(() => _searchResults = items);
    } catch (e) {
      _handleError(e);
      return;
    }
    if (mounted) setState(() => _busy = false);
  }

  void _clearSearch() {
    _search.clear();
    setState(() {
      _searchTerm = '';
      _searchResults = null;
    });
  }

  Future<void> _relogin() async {
    try {
      await _app.loginSource(widget.sourceId, force: true);
      _needsReauth = false;
      await _load(force: true);
    } catch (e) {
      _handleError(e);
    }
  }

  void _openLibrary(CatalogView view) {
    Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => LibraryDetailScreen(
        sourceId: widget.sourceId,
        view: view,
      ),
    ));
  }

  double? _progressOf(CatalogItem item) {
    final total = item.runTimeTicks ?? 0;
    final pos = item.positionTicks ?? 0;
    if (total <= 0 || pos <= 0) return null;
    return (pos / total).clamp(0.0, 1.0);
  }

  String? _remainingTextOf(CatalogItem item) {
    final total = item.runTimeTicks ?? 0;
    final pos = item.positionTicks ?? 0;
    if (total <= 0 || pos <= 0 || pos >= total) return null;
    final remainMin = ((total - pos) / 10000000 / 60).ceil();
    if (remainMin <= 0) return null;
    return S.locale.languageCode == 'zh'
        ? '剩余 $remainMin 分钟'
        : '${remainMin}m left';
  }

  String? _episodeCode(CatalogItem item) {
    if (item.seasonNumber == null || item.episodeNumber == null) return null;
    return 'S${item.seasonNumber.toString().padLeft(2, '0')}E${item.episodeNumber.toString().padLeft(2, '0')}';
  }

  /// 剥离目录标题里已重复的「剧名 · SxxExx」前缀，返回干净的单集名称。
  String _cleanEpisodeName(CatalogItem it) {
    var text = it.title.trim();
    final code = _episodeCode(it);
    if (code != null) {
      final marker = ' · $code';
      final idx = text.indexOf(marker);
      if (idx >= 0) {
        text = text.substring(idx + marker.length).trim();
      } else if (text.startsWith(code)) {
        text = text.substring(code.length).trim();
      }
    }
    if (it.seriesName != null &&
        it.seriesName!.isNotEmpty &&
        text.startsWith('${it.seriesName!} · ')) {
      text = text.substring(it.seriesName!.length + 3).trim();
    }
    if (text.isEmpty && it.episodeNumber != null) {
      return S.locale.languageCode == 'zh'
          ? '第 ${it.episodeNumber} 集'
          : 'Episode ${it.episodeNumber}';
    }
    return text;
  }

  List<InfuseHeroSlide> _buildHeroSlides() {
    // 1.3.0：轮播图交替展示最新电影和最近更新的剧集（无最新时兜底继续观看/接下来）。
    final movies = <CatalogItem>[];
    final shows = <CatalogItem>[];
    final others = <CatalogItem>[];
    final seen = <String>{};
    for (final it in [
      ...?_latest,
      ...?_resume,
      ...?_nextUp,
    ]) {
      if (!seen.add(it.id)) continue;
      if (it.type == 'Movie') {
        movies.add(it);
      } else if (it.isSeries || it.isEpisode) {
        shows.add(it);
      } else {
        others.add(it);
      }
    }
    final pool = <CatalogItem>[];
    var mi = 0, si = 0;
    while (pool.length < 8 && (mi < movies.length || si < shows.length)) {
      if (mi < movies.length) pool.add(movies[mi++]);
      if (pool.length < 8 && si < shows.length) pool.add(shows[si++]);
    }
    for (final it in others) {
      if (pool.length >= 8) break;
      pool.add(it);
    }

    return [
      for (final it in pool)
        InfuseHeroSlide(
          title: it.seriesName != null && it.seriesName!.isNotEmpty
              ? it.seriesName!
              : it.title,
          subtitle: it.seriesName != null && it.seriesName!.isNotEmpty
              ? _cleanEpisodeName(it)
              : null,
          overview: it.overview,
          imageUrl: it.backdropUrl ?? it.stillUrl ?? it.posterUrl,
          fallbackImageUrl: it.posterUrl,
          logoUrl: it.logoUrl,
          rating: it.communityRating,
          genres: it.genres,
          officialRating: it.officialRating,
          badges: [
            if (it.year != null && it.year! > 0) '${it.year}',
            if (_episodeCode(it) != null) _episodeCode(it)!,
            if (_remainingTextOf(it) != null) _remainingTextOf(it)!,
          ],
          progress: _progressOf(it),
          playLabel: _progressOf(it) != null ? S.resumePlayback : S.play,
          onPlay: () => _actions().open(context, it),
        ),
    ];
  }

  Future<void> _showCarouselContextMenu(Offset position) async {
    final zh = S.locale.languageCode == 'zh';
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
          value: 'disable_carousel',
          child: Text(
            zh ? '关闭轮播图' : 'Turn off carousel',
            style: TextStyle(fontSize: 13, color: LexinemaColors.textPrimary),
          ),
        ),
      ],
    );
    if (action == 'disable_carousel' && mounted) {
      await _app.saveSetting((s) => s.setShowServerCarousel(false));
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    SourceConfig? cfg;
    for (final s in app.sourceConfigs) {
      if (s.id == widget.sourceId) {
        cfg = s;
        break;
      }
    }
    final showHero = _serverTab == 0 &&
        app.settings.showServerCarousel &&
        _error.isEmpty &&
        _resume != null &&
        _buildHeroSlides().isNotEmpty;

    return Stack(
      children: [
        Positioned.fill(
          child: _body(
            showHero: showHero,
            topContentPadding: showHero ? 0 : 62,
          ),
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: _floatingTopBar(app, cfg?.name ?? S.servers),
        ),
      ],
    );
  }

  /// Vidzer 1.3.1 悬浮毛玻璃/液态玻璃顶栏：左服务器名 + 中胶囊分段 + 右圆形工具按钮。
  Widget _floatingTopBar(AppState app, String serverName) {
    final sigma = LexinemaColors.glassBlurSigma;
    final tabs = [S.home, S.favorites, S.search];
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final narrow = constraints.maxWidth < 540;
            return Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: _glassPill(
                          sigma: sigma,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 7),
                            child: Text(
                              serverName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: LexinemaColors.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                // 中央胶囊分段（窄窗下收成下拉菜单防止顶栏溢出，对齐 1.3.0）
                if (narrow)
                  _glassPill(
                    sigma: sigma,
                    child: PopupMenuButton<int>(
                      tooltip: tabs[_serverTab],
                      initialValue: _serverTab,
                      onSelected: (i) => setState(() => _serverTab = i),
                      itemBuilder: (_) => [
                        for (var i = 0; i < tabs.length; i++)
                          CheckedPopupMenuItem<int>(
                            value: i,
                            checked: _serverTab == i,
                            child: Text(tabs[i]),
                          ),
                      ],
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              tabs[_serverTab],
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: LexinemaColors.textPrimary,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(Icons.keyboard_arrow_down_rounded,
                                size: 16, color: LexinemaColors.textSecondary),
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  _glassPill(
                    sigma: sigma,
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var i = 0; i < tabs.length; i++)
                            MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                onTap: () => setState(() => _serverTab = i),
                                behavior: HitTestBehavior.opaque,
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  curve: Curves.easeOutCubic,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 16, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: _serverTab == i
                                        ? (LexinemaColors.isLight
                                            ? Colors.black.withValues(alpha: 0.09)
                                            : Colors.white.withValues(alpha: 0.16))
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(
                                      LexinemaColors.isLiquidGlass
                                          ? 18
                                          : (LexinemaColors.isClassic ? 5 : 10),
                                    ),
                                  ),
                                  child: Text(
                                    tabs[i],
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: _serverTab == i
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: LexinemaColors.textPrimary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                Expanded(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (app.sourceNeedsReauth(widget.sourceId) || _needsReauth)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: _glassPill(
                            sigma: sigma,
                            child: TextButton(
                              onPressed: _relogin,
                              child: Text(S.relogin),
                            ),
                          ),
                        ),
                      if (_views != null && _views!.isNotEmpty) ...[
                        _glassCircleButton(
                          sigma: sigma,
                          tooltip: S.locale.languageCode == 'zh'
                              ? '管理媒体库'
                              : 'Manage libraries',
                          icon: Icons.filter_list_rounded,
                          onTap: _openManageLibrariesDialog,
                        ),
                        const SizedBox(width: 8),
                      ],
                      _glassCircleButton(
                        sigma: sigma,
                        tooltip: S.refresh,
                        icon: Icons.refresh_rounded,
                        onTap: () => _load(force: true),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _glassPill({required double sigma, required Widget child}) {
    return GlassSurface(
      sigma: sigma,
      borderRadius: BorderRadius.circular(LexinemaColors.pillRadius),
      child: child,
    );
  }

  Widget _glassCircleButton({
    required double sigma,
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    final radius = BorderRadius.circular(LexinemaColors.isClassic ? 8 : 18);
    return Tooltip(
      message: tooltip,
      child: GlassSurface(
        sigma: sigma,
        borderRadius: radius,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: radius,
            onTap: onTap,
            child: SizedBox(
              width: 36,
              height: 36,
              child: Icon(icon, size: 18, color: LexinemaColors.textPrimary),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body({required bool showHero, required double topContentPadding}) {
    if (_error.isNotEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: topContentPadding),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            EmptyHint(text: _error, icon: Icons.cloud_off_outlined),
            if (_needsReauth) ...[
              const SizedBox(height: 12),
              FilledButton(onPressed: _relogin, child: Text(S.relogin)),
            ],
          ],
        ),
      );
    }
    if (_serverTab == 1) {
      return _favoritesTabBody(topContentPadding);
    }
    if (_serverTab == 2) {
      return _searchTabBody(topContentPadding);
    }
    if (_busy && _resume == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_resume == null) return const SizedBox.shrink();

    final heroSlides = showHero ? _buildHeroSlides() : const <InfuseHeroSlide>[];
    return ListView(
      padding: EdgeInsets.only(top: topContentPadding, bottom: 32),
      children: [
        if (heroSlides.isNotEmpty)
          InfuseHeroBanner(
            slides: heroSlides,
            height: 360,
            fullBleed: true,
            onSecondaryTapUp: _showCarouselContextMenu,
          ),
        _landscapeSection(
          title: S.tabContinue,
          items: _resume,
          isContinueWatching: true,
          onViewAll: () => _pushSectionList(
            title: S.tabContinue,
            loader: () async => _resume!,
          ),
        ),
        _viewsSection(),
        _landscapeSection(
          title: S.nextUpSection,
          items: _nextUp,
          onViewAll: () => _pushSectionList(
            title: S.nextUpSection,
            loader: () async => _nextUp!,
          ),
        ),
        if (_showLatestByLibrary)
          for (final v in _orderedVisibleViews)
            if (_latestByLibrary[v.id]?.isNotEmpty == true)
              _posterSection(
                title: S.locale.languageCode == 'zh'
                    ? '${v.name} · 最近添加'
                    : 'Latest in ${v.name}',
                items: _latestByLibrary[v.id],
                onViewAll: () => _openLibrary(v),
              )
        else
          _posterSection(
            title: S.tabRecent,
            items: _latest,
            onViewAll: () => _pushSectionList(
              title: S.tabRecent,
              loader: () async => _latest!,
            ),
          ),
        _posterSection(
          title: S.favorites,
          items: _favorites,
          onViewAll: () => _pushSectionList(
            title: S.favorites,
            loader: () async => _favorites!,
          ),
        ),
      ],
    );
  }

  Widget _favoritesTabBody(double topPadding) {
    final favs = _favorites;
    if (_busy && favs == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (favs == null || favs.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: topPadding),
        child: EmptyHint(text: S.emptyFavorites, icon: Icons.favorite_border),
      );
    }
    return Padding(
      padding: EdgeInsets.only(top: topPadding),
      child: CatalogGrid(
        items: favs,
        onOpen: (item) => _actions().open(context, item),
        onToggleFavorite: (item) => _actions().toggleFavorite(item),
        onTogglePlayed: (item) => _actions().togglePlayed(item),
      ),
    );
  }

  Widget _searchTabBody(double topPadding) {
    final zh = S.locale.languageCode == 'zh';
    final app = context.watch<AppState>();
    final history = app.settings.searchHistory;
    return Padding(
      padding: EdgeInsets.only(top: topPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 8, 28, 8),
            child: SizedBox(
              height: 42,
              child: TextField(
                controller: _search,
                autofocus: true,
                style:
                    TextStyle(fontSize: 14, color: LexinemaColors.textPrimary),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: S.searchInServer,
                  hintStyle: TextStyle(
                      fontSize: 13.5, color: LexinemaColors.textSecondary),
                  prefixIcon: Icon(Icons.search_rounded,
                      size: 19, color: LexinemaColors.textSecondary),
                  suffixIcon: _searchTerm.isEmpty
                      ? null
                      : IconButton(
                          icon: Icon(Icons.close_rounded,
                              size: 16, color: LexinemaColors.textSecondary),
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
                onSubmitted: _searchServer,
              ),
            ),
          ),
          Expanded(
            child: _searchTerm.isEmpty
                ? (history.isEmpty
                    ? EmptyHint(
                        text: S.searchInServer,
                        icon: Icons.search_rounded,
                      )
                    : Padding(
                        padding: const EdgeInsets.fromLTRB(28, 12, 28, 24),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(
                                  zh ? '搜索历史' : 'Search History',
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
                                    zh ? '清空全部' : 'Clear All',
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
                                        color: LexinemaColors.glassBorder),
                                    deleteIconColor:
                                        LexinemaColors.textSecondary,
                                    onPressed: () {
                                      _search.text = term;
                                      _search.selection =
                                          TextSelection.collapsed(
                                              offset: term.length);
                                      _searchServer(term);
                                    },
                                    onDeleted: () => app.saveSetting(
                                        (s) => s.removeSearchHistory(term)),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ))
                : _busy && _searchResults == null
                    ? const Center(
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : (_searchResults == null || _searchResults!.isEmpty)
                        ? EmptyHint(
                            text: S.noMatches, icon: Icons.search_off_rounded)
                        : CatalogGrid(
                            items: _searchResults!,
                            onOpen: (item) => _actions().open(context, item),
                            onToggleFavorite: (item) =>
                                _actions().toggleFavorite(item),
                            onTogglePlayed: (item) =>
                                _actions().togglePlayed(item),
                          ),
          ),
        ],
      ),
    );
  }

  Future<void> _pushSectionList({
    required String title,
    required Future<List<CatalogItem>> Function() loader,
  }) {
    return Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => SectionItemsScreen(
        sourceId: widget.sourceId,
        title: title,
        loader: loader,
      ),
    ));
  }

  /// 16:9 横版「继续观看 / 接下来」栏目。
  Widget _landscapeSection({
    required String title,
    required List<CatalogItem>? items,
    required VoidCallback onViewAll,
    bool isContinueWatching = false,
  }) {
    final list = items;
    if (list == null || list.isEmpty) return const SizedBox.shrink();
    return InfuseShelf(
      title: title,
      height: 204,
      itemCount: list.length,
      onViewAll: onViewAll,
      itemBuilder: (context, i) {
        final it = list[i];
        return GestureDetector(
          onSecondaryTapUp: (details) => _showLandscapeCardMenu(
            details.globalPosition,
            it,
            isContinueWatching: isContinueWatching,
          ),
          child: InfuseLandscapeCard(
            title: it.seriesName != null && it.seriesName!.isNotEmpty
                ? it.seriesName!
                : it.title,
            subtitle: it.seriesName != null && it.seriesName!.isNotEmpty
                ? _cleanEpisodeName(it)
                : (it.year != null && it.year! > 0 ? '${it.year}' : null),
            badge: _episodeCode(it),
            remainingText: _remainingTextOf(it),
            imageUrl: it.stillUrl ?? it.posterUrl,
            fallbackImageUrl: it.stillUrl != null ? it.posterUrl : null,
            progress: _progressOf(it),
            onTap: () => _actions().open(context, it),
          ),
        );
      },
    );
  }

  Future<void> _showLandscapeCardMenu(
    Offset globalPosition,
    CatalogItem item, {
    required bool isContinueWatching,
  }) async {
    final zh = S.locale.languageCode == 'zh';
    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        globalPosition.dx,
        globalPosition.dy,
        globalPosition.dx + 1,
        globalPosition.dy + 1,
      ),
      items: [
        if (isContinueWatching)
          PopupMenuItem<String>(
            value: 'remove_continue',
            child: Row(
              children: [
                const Icon(Icons.remove_circle_outline, size: 16),
                const SizedBox(width: 8),
                Text(zh ? '从继续观看移除' : 'Remove from Continue Watching'),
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
    switch (selected) {
      case 'remove_continue':
        await _actions().removeFromContinueWatching(item);
      case 'played':
        await _actions().togglePlayed(item);
      case 'favorite':
        await _actions().toggleFavorite(item);
    }
  }

  /// 2:3 竖版海报栏目（「最近添加 / 收藏」）。
  Widget _posterSection({
    required String title,
    required List<CatalogItem>? items,
    required VoidCallback onViewAll,
  }) {
    final list = items;
    if (list == null || list.isEmpty) return const SizedBox.shrink();
    return InfuseShelf(
      title: title,
      height: 224,
      itemCount: list.length,
      onViewAll: onViewAll,
      itemBuilder: (context, i) => SizedBox(
        width: 128,
        child: CatalogCard(
          item: list[i],
          onOpen: () => _actions().open(context, list[i]),
          onToggleFavorite: () => _actions().toggleFavorite(list[i]),
          onTogglePlayed: () => _actions().togglePlayed(list[i]),
        ),
      ),
    );
  }

  /// 「我的媒体」：16:9 媒体库分类卡流（1.2.1 支持显示/隐藏与排序）。
  Widget _viewsSection() {
    final views = _orderedVisibleViews;
    if (views.isEmpty) return const SizedBox.shrink();
    final src = _source;
    return InfuseShelf(
      title: S.myMedia,
      height: 132,
      itemCount: views.length,
      itemBuilder: (context, i) => _LibraryViewCard(
        view: views[i],
        posterUrl: src?.gateway
            .posterUrl(views[i].id, tag: views[i].primaryImageTag),
        onTap: () => _openLibrary(views[i]),
      ),
    );
  }
}

/// 「我的媒体」库卡片（Infuse 风格 16:9 悬停微缩放 + 底部渐隐标题）。
class _LibraryViewCard extends StatefulWidget {
  const _LibraryViewCard({
    required this.view,
    required this.onTap,
    this.posterUrl,
  });

  final CatalogView view;
  final String? posterUrl;
  final VoidCallback onTap;

  @override
  State<_LibraryViewCard> createState() => _LibraryViewCardState();
}

class _LibraryViewCardState extends State<_LibraryViewCard> {
  bool _hovered = false;

  IconData get _icon => switch (widget.view.collectionType) {
        'tvshows' => Icons.tv_outlined,
        'music' => Icons.music_note_outlined,
        'movies' => Icons.movie_outlined,
        'photos' => Icons.photo_outlined,
        'books' => Icons.menu_book_outlined,
        _ => Icons.video_library_outlined,
      };

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          width: 216,
          decoration: BoxDecoration(
            color: LexinemaColors.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _hovered
                  ? LexinemaColors.accent.withValues(alpha: 0.6)
                  : LexinemaColors.divider,
              width: _hovered ? 1.5 : 1,
            ),
            boxShadow: _hovered
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: LexinemaColors.isLight ? 0.14 : 0.4,
                      ),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ]
                : const [],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(13),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (widget.posterUrl != null)
                  CachedRemoteImage(
                    url: widget.posterUrl!,
                    fit: BoxFit.cover,
                  )
                else
                  Center(
                    child: Icon(
                      _icon,
                      size: 36,
                      color: LexinemaColors.textSecondary,
                    ),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(12, 22, 12, 10),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          Colors.black.withValues(alpha: 0.85),
                        ],
                      ),
                    ),
                    child: Text(
                      widget.view.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
