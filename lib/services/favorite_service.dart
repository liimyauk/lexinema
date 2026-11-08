/// 服务器收藏服务 —— 对应原版 `services/favorite_service.dart`。
///
/// 远端收藏（Emby/Jellyfin/Plex）以服务端为准，本地 `remote_favorites` 只是
/// 镜像。列表刷新时用 [RemoteFavoritesRepository.reconcile] 做差量同步，
/// 返回的 `added`/`removed` 供 UI 增量更新（不必整页重绘）。
library;

import '../db/remote_favorites_repository.dart';
import '../sources/jellyfin/jellyfin_emby_source.dart';
import '../sources/media_source.dart';

class FavoriteService {
  FavoriteService(this.repository);

  final RemoteFavoritesRepository repository;

  /// 拉取服务端收藏列表并与本地镜像对账，返回条目。
  Future<List<CatalogItem>> refresh(
    JellyfinEmbySource source,
    int sourceRowId,
  ) async {
    final items = await source.favoriteItems();
    repository.reconcile(sourceRowId, items.map((e) => e.id));
    return items;
  }

  /// 本地镜像里是否已收藏（离线快速判断）。
  bool isFavorite(int sourceRowId, String itemId) =>
      repository.contains(sourceRowId, itemId);

  List<String> keys(int sourceRowId) => repository.keys(sourceRowId);
}
