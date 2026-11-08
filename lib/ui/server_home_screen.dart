import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/network_exception.dart';
import '../sources/jellyfin/jellyfin_api_gateway.dart'
    show JellyfinAuthException;
import '../sources/jellyfin/jellyfin_emby_source.dart';
import '../sources/media_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import '../l10n/app_strings.dart';
import 'app_shell.dart';
import 'library_detail_screen.dart';
import 'section_items_screen.dart';
import 'server_item_actions.dart';
import 'widgets/cached_remote_image.dart';
import 'widgets/catalog_card.dart';

/// 服务器分支首页（P17，G4：原版服务器首页是**多栏目同屏横滑流**，
/// 不是 chips 切换单列表）。栏目自上而下（2026-10-25 用户按原版实测指定）：
///
/// * 我的媒体 —— `/Users/{uid}/Views` 的库卡片，点按进**库详情页**；
/// * 继续观看 —— `/Items/Resume`（旧服回退 `/UserItems/Resume`；
///   真机 Emby 10.0.0.6 必须带 `MediaTypes=Video`）；
/// * 最近添加 —— `/Items/Latest`；
/// * 接下来 —— `/Shows/NextUp`（原版 `showsNextUpGet`；契约端点 P17 补收）；
/// * 收藏 —— `Filters=IsFavorite`，并与 `remote_favorites` 对账。
///
/// 空栏目不渲染。每条栏目带「查看全部」进全量列表页（原版
/// CatalogSectionRoute 形态）。搜索保留（契约文案「在此服务器中搜索。」），
/// 结果以网格覆盖栏目流。
class ServerHomeScreen extends StatefulWidget {
  const ServerHomeScreen({
    super.key,
    required this.sourceId,
    this.onCloseBranch,
  });

  final String sourceId;

  /// 回本地首页（原版 AppBarHomeButton 语义：关掉服务器分支）。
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

  ServerItemActions _actions() => ServerItemActions(context, widget.sourceId,
      () async => _load(force: true));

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

  /// 五栏目一次并行拉取（原版每栏目一个 Provider，互不阻塞）。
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

  /// 收藏：有本地镜像行时走对账刷新（与原收藏页口径一致），否则直取服务端。
  Future<List<CatalogItem>> _loadFavorites(JellyfinEmbySource src,
      {required bool force}) async {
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
                      size: 22, color: LexinemaColors.textSecondary),
                ),
          actions: [
            if (app.sourceNeedsReauth(widget.sourceId) || _needsReauth)
              TextButton(
                onPressed: _relogin,
                child: Text(S.relogin),
              ),
            IconButton(
              tooltip: S.refresh,
              onPressed: () => _load(force: true),
              icon: Icon(Icons.refresh,
                  size: 22, color: LexinemaColors.textSecondary),
            ),
          ],
        ),
        _searchBar(),
        Expanded(child: _body()),
      ],
    );
  }

  Widget _searchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 4, 28, 4),
      child: TextField(
        controller: _search,
        style: TextStyle(fontSize: 13, color: LexinemaColors.textPrimary),
        decoration: InputDecoration(
          isDense: true,
          hintText: S.searchInServer,
          hintStyle:
              TextStyle(fontSize: 13, color: LexinemaColors.textSecondary),
          prefixIcon:
              Icon(Icons.search, size: 18, color: LexinemaColors.textSecondary),
          suffixIcon: _searchTerm.isEmpty
              ? null
              : IconButton(
                  icon: Icon(Icons.close,
                      size: 16, color: LexinemaColors.textSecondary),
                  onPressed: _clearSearch,
                ),
          filled: true,
          fillColor: LexinemaColors.card,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide.none,
          ),
        ),
        onSubmitted: _searchServer,
      ),
    );
  }

  Widget _body() {
    if (_error.isNotEmpty) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          EmptyHint(text: _error),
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
      if (results.isEmpty) return EmptyHint(text: S.noMatches);
      return CatalogGrid(
        items: results,
        onOpen: (item) => _actions().open(context, item),
        onToggleFavorite: (item) => _actions().toggleFavorite(item),
        onTogglePlayed: (item) => _actions().togglePlayed(item),
      );
    }
    if (_resume == null) return const SizedBox.shrink();
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        // 栏目顺序按用户实测原版指定：我的媒体 → 继续观看 → 最近添加，
        // 接下来、收藏顺延；空栏目不渲染。
        _viewsSection(),
        _itemSection(
          title: S.tabContinue,
          items: _resume,
          onViewAll: () => _pushSectionList(
            title: S.tabContinue,
            loader: () async => _resume!,
          ),
        ),
        _itemSection(
          title: S.tabRecent,
          items: _latest,
          onViewAll: () => _pushSectionList(
            title: S.tabRecent,
            loader: () async => _latest!,
          ),
        ),
        _itemSection(
          title: S.nextUpSection,
          items: _nextUp,
          onViewAll: () => _pushSectionList(
            title: S.nextUpSection,
            loader: () async => _nextUp!,
          ),
        ),
        _itemSection(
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

  /// 横滑栏目（原版 widgets/horizontal_section.dart 形态）：
  /// 标题行 + 「查看全部」+ 横向海报流。
  Widget _itemSection({
    required String title,
    required List<CatalogItem>? items,
    required VoidCallback onViewAll,
  }) {
    final list = items;
    if (list == null || list.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 16, 20, 8),
          child: Row(
            children: [
              Text(title,
                  style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: LexinemaColors.textPrimary)),
              const Spacer(),
              TextButton(
                onPressed: onViewAll,
                child: Text(S.viewAll,
                    style: TextStyle(
                        fontSize: 13, color: LexinemaColors.textSecondary)),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 210,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            scrollDirection: Axis.horizontal,
            itemCount: list.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, i) => SizedBox(
              width: 122,
              child: CatalogCard(
                item: list[i],
                onOpen: () => _actions().open(context, list[i]),
                onToggleFavorite: () => _actions().toggleFavorite(list[i]),
                onTogglePlayed: () => _actions().togglePlayed(list[i]),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 「我的媒体」：媒体库卡片流（视图海报封面，真机视图带
  /// `ImageTags.Primary`），点按进库详情页（排序/筛选/分页的挂载点）。
  Widget _viewsSection() {
    final views = _views;
    if (views == null || views.isEmpty) return const SizedBox.shrink();
    final src = _source;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 16, 20, 8),
          child: Text(S.myMedia,
              style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: LexinemaColors.textPrimary)),
        ),
        SizedBox(
          height: 150,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            scrollDirection: Axis.horizontal,
            itemCount: views.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, i) => _LibraryViewCard(
              view: views[i],
              posterUrl: src?.gateway
                  .posterUrl(views[i].id, tag: views[i].primaryImageTag),
              onTap: () => _openLibrary(views[i]),
            ),
          ),
        ),
      ],
    );
  }
}

/// 「我的媒体」库卡片（原版 _LibraryViewCard 同位：视图海报封面 + 底部
/// 名称条；点按进库详情页。无封面时回退图标卡）。
class _LibraryViewCard extends StatelessWidget {
  const _LibraryViewCard({
    required this.view,
    required this.onTap,
    this.posterUrl,
  });

  final CatalogView view;
  final String? posterUrl;
  final VoidCallback onTap;

  IconData get _icon => switch (view.collectionType) {
        'tvshows' => Icons.tv_outlined,
        'music' => Icons.music_note_outlined,
        'movies' => Icons.movie_outlined,
        'photos' => Icons.photo_outlined,
        'books' => Icons.menu_book_outlined,
        _ => Icons.video_library_outlined,
      };

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 200,
        decoration: BoxDecoration(
          color: LexinemaColors.card,
          borderRadius: BorderRadius.circular(12),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (posterUrl != null)
                CachedRemoteImage(url: posterUrl!)
              else
                Center(
                    child: Icon(_icon,
                        size: 34, color: LexinemaColors.textSecondary)),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(10, 18, 10, 8),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black87],
                    ),
                  ),
                  child: Text(view.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: Colors.white)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
