/// 远端媒体库目录服务 —— 对应原版 `services/remote_media_catalog_service.dart`。
///
/// 服务器内容页（媒体库 / 续播 / 最近添加 / 收藏）会反复来回切 tab，每次都发
/// 请求既慢又吵日志。这里加一层**按节**的新鲜度缓存（默认 5 分钟）：
/// 同一个 (source, 节) 在窗口内命中缓存，`force` 或 [invalidate] 才重取。
///
/// 注意：搜索（`SearchTerm`）不缓存——它随输入实时变化。
library;

import '../sources/jellyfin/jellyfin_api_gateway.dart';
import '../sources/jellyfin/jellyfin_emby_source.dart';
import '../sources/media_source.dart';

/// 一个缓存条目（值 + 写入时间）。
class _CacheEntry<T> {
  _CacheEntry(this.value, this.at);

  final T value;
  final DateTime at;
}

class RemoteMediaCatalogService {
  RemoteMediaCatalogService({
    this.freshness = const Duration(minutes: 5),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// 缓存有效期；超过则重取。
  final Duration freshness;
  final DateTime Function() _clock;

  final Map<String, _CacheEntry<List<CatalogView>>> _viewsCache = {};
  final Map<String, _CacheEntry<List<CatalogItem>>> _itemsCache = {};
  final Map<String, _CacheEntry<CatalogFilters>> _filtersCache = {};

  /// 媒体库视图列表。
  Future<List<CatalogView>> views(
    JellyfinEmbySource source, {
    bool force = false,
  }) =>
      _cached(_viewsCache, source.id, force, source.catalogViews);

  /// 某个视图下的条目。
  Future<List<CatalogItem>> items(
    JellyfinEmbySource source,
    String viewId, {
    bool force = false,
  }) =>
      _cached(_itemsCache, '${source.id}:view:$viewId', force,
          () => source.catalogItems(viewId));

  /// 最近添加。
  Future<List<CatalogItem>> latest(
    JellyfinEmbySource source, {
    int limit = 20,
    bool force = false,
  }) =>
      _cached(_itemsCache, '${source.id}:latest', force,
          () => source.latestItems(limit: limit));

  /// 指定媒体库的最近添加（5 分钟缓存）。
  Future<List<CatalogItem>> latestForView(
    JellyfinEmbySource source,
    String viewId, {
    int limit = 16,
    bool force = false,
  }) =>
      _cached(_itemsCache, '${source.id}:latest:$viewId', force,
          () => source.latestItems(parentId: viewId, limit: limit));

  /// 随机推荐（5 分钟缓存；换一批时传 `force: true`）。
  Future<List<CatalogItem>> randomPicks(
    JellyfinEmbySource source, {
    int limit = 16,
    bool force = false,
  }) =>
      _cached(_itemsCache, '${source.id}:random', force,
          () => source.randomItems(limit: limit));

  /// 合集与片单（5 分钟缓存）。
  Future<List<CatalogItem>> collections(
    JellyfinEmbySource source, {
    int limit = 20,
    bool force = false,
  }) =>
      _cached(_itemsCache, '${source.id}:collections', force,
          () => source.collectionItems(limit: limit));

  /// 高分未看（5 分钟缓存）。
  Future<List<CatalogItem>> topRatedUnwatched(
    JellyfinEmbySource source, {
    int limit = 16,
    bool force = false,
  }) =>
      _cached(_itemsCache, '${source.id}:topRatedUnwatched', force,
          () => source.topRatedUnwatchedItems(limit: limit));

  /// 最近看完的电影/剧集（5 分钟缓存）。
  Future<List<CatalogItem>> recentlyPlayed(
    JellyfinEmbySource source, {
    int limit = 6,
    bool force = false,
  }) =>
      _cached(_itemsCache, '${source.id}:recentlyPlayed', force,
          () => source.recentlyPlayedItems(limit: limit));

  /// 相似推荐（5 分钟缓存）。
  Future<List<CatalogItem>> similar(
    JellyfinEmbySource source,
    String itemId, {
    bool force = false,
  }) =>
      _cached(_itemsCache, '${source.id}:similar:$itemId', force,
          () => source.similarItems(itemId));

  /// 续播。
  Future<List<CatalogItem>> resume(
    JellyfinEmbySource source, {
    int limit = 20,
    bool force = false,
  }) =>
      _cached(_itemsCache, '${source.id}:resume', force,
          () => source.resumeItems(limit: limit));

  /// 收藏（服务端）。
  Future<List<CatalogItem>> favorites(
    JellyfinEmbySource source, {
    bool force = false,
  }) =>
      _cached(_itemsCache, '${source.id}:favorites', force,
          source.favoriteItems);

  /// 「接下来」（`/Shows/NextUp`；服务器首页第二栏目）。
  Future<List<CatalogItem>> nextUp(
    JellyfinEmbySource source, {
    int limit = 20,
    bool force = false,
  }) =>
      _cached(_itemsCache, '${source.id}:nextUp', force,
          () => source.nextUpItems(limit: limit));

  /// 排序/筛选/分页的单页查询（不缓存：随排序/筛选/页码实时变化，
  /// 与搜索同口径；增量加载由库详情页自己拼接页结果）。
  Future<CatalogPage?> page(
    JellyfinEmbySource source,
    String parentId,
    CatalogQuery query, {
    int startIndex = 0,
    int limit = 100,
    bool recursive = true,
    String includeItemTypes = 'Movie,Series',
  }) =>
      source.catalogPage(
        parentId,
        query,
        startIndex: startIndex,
        limit: limit,
        recursive: recursive,
        includeItemTypes: includeItemTypes,
      );

  /// 服务器内搜索（不缓存）。
  Future<List<CatalogItem>> search(
    JellyfinEmbySource source,
    String term, {
    String? parentId,
  }) =>
      source.searchItems(term, parentId: parentId);

  /// 可筛选字段。
  Future<CatalogFilters> filters(JellyfinEmbySource source, {String? parentId}) =>
      source.filters(parentId: parentId);

  /// 可筛选字段，带本地推导兜底（`/Items/Filters` 404 的老版 Emby
  /// 从库条目全集收集维度；缓存 5 分钟避免每次进媒体库重复触发 404 与 2000 条拉取）。
  Future<CatalogFilters> filtersRelaxed(
    JellyfinEmbySource source,
    String parentId, {
    bool force = false,
  }) =>
      _cached(_filtersCache, '${source.id}:filters:$parentId', force,
          () => source.filtersWithFallback(parentId: parentId));

  /// 清掉某个源的全部缓存（登出、手动刷新、条目被改后调用）。
  void invalidate(String sourceId) {
    _viewsCache.remove(sourceId);
    _itemsCache.removeWhere((key, _) => key.startsWith('$sourceId:'));
    _filtersCache.removeWhere((key, _) => key.startsWith('$sourceId:'));
  }

  void clear() {
    _viewsCache.clear();
    _itemsCache.clear();
    _filtersCache.clear();
  }

  Future<T> _cached<T>(
    Map<String, _CacheEntry<T>> cache,
    String key,
    bool force,
    Future<T> Function() load,
  ) async {
    final hit = cache[key];
    if (!force &&
        hit != null &&
        _clock().difference(hit.at) < freshness) {
      return hit.value;
    }
    final value = await load();
    cache[key] = _CacheEntry<T>(value, _clock());
    return value;
  }
}
