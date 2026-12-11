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

  String _error = '';
  bool _needsReauth = false;
  bool _busy = false;
  String _searchTerm = '';
  final _search = TextEditingController();
  List<CatalogItem>? _searchResults;

  @override
  void initState() {
    super.initState();
    _load();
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
      setState(() {
        _resume = results[0] as List<CatalogItem>;
        _nextUp = results[1] as List<CatalogItem>;
        _latest = results[2] as List<CatalogItem>;
        _views = results[3] as List<CatalogView>;
        _favorites = results[4] as List<CatalogItem>;
        _busy = false;
      });
    } catch (e) {
      _handleError(e);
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
    if (src == null || term.trim().isEmpty) return;
    setState(() {
      _busy = true;
      _error = '';
      _searchTerm = term.trim();
      _searchResults = null;
    });
    try {
      final items = await _app.catalogService.search(src, term.trim());
      if (mounted) setState(() => _searchResults = items);
    } catch (e) {
      _handleError(e);
      return;
    }
    if (mounted) setState(() => _busy = false);
  }

  void _clearSearch() {
    _search.clear();
    setState(() => _searchTerm = '');
    _load(force: true);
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

  List<InfuseHeroSlide> _buildHeroSlides() {
    final pool = <CatalogItem>[];
    final seen = <String>{};
    for (final it in [
      ...?_resume,
      ...?_nextUp,
      ...?_latest,
    ]) {
      if (seen.add(it.id)) pool.add(it);
      if (pool.length >= 5) break;
    }
    return [
      for (final it in pool)
        InfuseHeroSlide(
          title: it.seriesName != null && it.seriesName!.isNotEmpty
              ? it.seriesName!
              : it.title,
          subtitle: it.seriesName != null && it.seriesName!.isNotEmpty
              ? [
                  if (_episodeCode(it) != null) _episodeCode(it)!,
                  it.title,
                ].join(' · ')
              : (it.year != null && it.year! > 0 ? '${it.year}' : null),
          overview: it.overview,
          imageUrl: it.posterUrl,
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
    return Column(
      children: [
        PageHeader(
          title: cfg?.name ?? S.servers,
          leading: widget.onCloseBranch == null
              ? null
              : IconButton(
                  tooltip: S.home,
                  onPressed: widget.onCloseBranch,
                  icon: Icon(Icons.home_outlined,
                      size: 20, color: LexinemaColors.textSecondary),
                ),
          actions: [
            SizedBox(
              width: 240,
              height: 34,
              child: TextField(
                controller: _search,
                style:
                    TextStyle(fontSize: 13, color: LexinemaColors.textPrimary),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: S.searchInServer,
                  hintStyle: TextStyle(
                      fontSize: 12.5, color: LexinemaColors.textSecondary),
                  prefixIcon: Icon(Icons.search,
                      size: 16, color: LexinemaColors.textSecondary),
                  suffixIcon: _searchTerm.isEmpty
                      ? null
                      : IconButton(
                          padding: EdgeInsets.zero,
                          icon: Icon(Icons.close,
                              size: 15, color: LexinemaColors.textSecondary),
                          onPressed: _clearSearch,
                        ),
                  filled: true,
                  fillColor: LexinemaColors.card,
                  contentPadding: const EdgeInsets.symmetric(vertical: 6),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
                  ),
                ),
                onSubmitted: _searchServer,
              ),
            ),
            const SizedBox(width: 8),
            if (app.sourceNeedsReauth(widget.sourceId) || _needsReauth)
              TextButton(
                onPressed: _relogin,
                child: Text(S.relogin),
              ),
            IconButton(
              tooltip: S.refresh,
              onPressed: () => _load(force: true),
              icon: Icon(Icons.refresh,
                  size: 20, color: LexinemaColors.textSecondary),
            ),
          ],
        ),
        Expanded(child: _body()),
      ],
    );
  }

  Widget _body() {
    if (_error.isNotEmpty) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          EmptyHint(text: _error, icon: Icons.cloud_off_outlined),
          if (_needsReauth) ...[
            const SizedBox(height: 12),
            FilledButton(onPressed: _relogin, child: Text(S.relogin)),
          ],
        ],
      );
    }
    if (_busy && _resume == null && _searchResults == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_searchTerm.isNotEmpty) {
      final results = _searchResults;
      if (results == null) return const SizedBox.shrink();
      if (results.isEmpty) {
        return EmptyHint(text: S.noMatches, icon: Icons.search_off_rounded);
      }
      return CatalogGrid(
        items: results,
        onOpen: (item) => _actions().open(context, item),
        onToggleFavorite: (item) => _actions().toggleFavorite(item),
        onTogglePlayed: (item) => _actions().togglePlayed(item),
      );
    }
    if (_resume == null) return const SizedBox.shrink();

    final heroSlides = _buildHeroSlides();
    return ListView(
      padding: const EdgeInsets.only(bottom: 32),
      children: [
        if (heroSlides.isNotEmpty) InfuseHeroBanner(slides: heroSlides),
        _viewsSection(),
        _landscapeSection(
          title: S.tabContinue,
          items: _resume,
          onViewAll: () => _pushSectionList(
            title: S.tabContinue,
            loader: () async => _resume!,
          ),
        ),
        _landscapeSection(
          title: S.nextUpSection,
          items: _nextUp,
          onViewAll: () => _pushSectionList(
            title: S.nextUpSection,
            loader: () async => _nextUp!,
          ),
        ),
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
        return InfuseLandscapeCard(
          title: it.seriesName != null && it.seriesName!.isNotEmpty
              ? it.seriesName!
              : it.title,
          subtitle: it.seriesName != null && it.seriesName!.isNotEmpty
              ? it.title
              : (it.year != null && it.year! > 0 ? '${it.year}' : null),
          badge: _episodeCode(it),
          remainingText: _remainingTextOf(it),
          imageUrl: it.posterUrl,
          progress: _progressOf(it),
          onTap: () => _actions().open(context, it),
        );
      },
    );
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

  /// 「我的媒体」：16:9 媒体库分类卡流。
  Widget _viewsSection() {
    final views = _views;
    if (views == null || views.isEmpty) return const SizedBox.shrink();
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
                AnimatedScale(
                  scale: _hovered ? 1.05 : 1.0,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: widget.posterUrl != null
                      ? CachedRemoteImage(
                          url: widget.posterUrl!, fit: BoxFit.cover)
                      : Center(
                          child: Icon(
                            _icon,
                            size: 36,
                            color: LexinemaColors.textSecondary,
                          ),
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
