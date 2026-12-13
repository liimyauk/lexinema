/// 媒体条目动作（收藏 / 已看）—— 对应原版 `services/media_item_actions.dart`。
///
/// 原则：**服务端是权威**。先在服务端切状态，成功后再把本地镜像表对齐：
/// * 收藏 → `remote_favorites`（`(source_id, remote_key)`）；
/// * 已看 → `user_data`（`played` / `play_count`）。
///
/// 服务端失败时本地不动，避免本地与服务端分叉。
library;

import '../db/media_repository.dart';
import '../db/remote_favorites_repository.dart';
import '../sources/jellyfin/jellyfin_emby_source.dart';

class MediaItemActions {
  MediaItemActions({this.favorites, this.media});

  final RemoteFavoritesRepository? favorites;
  final MediaRepository? media;

  /// 切换服务端收藏，并把 `remote_favorites` 对齐；返回最终状态。
  ///
  /// [sourceRowId] 是 `sources` 表里的行 id（本地镜像的外键），
  /// [itemId] 是服务端条目 id。
  Future<bool> toggleFavorite({
    required JellyfinEmbySource source,
    required int sourceRowId,
    required String itemId,
    required bool favorite,
  }) async {
    final next = await source.setFavorite(itemId, favorite);
    if (next) {
      favorites?.add(sourceRowId, itemId);
    } else {
      favorites?.remove(sourceRowId, itemId);
    }
    return next;
  }

  /// 切换服务端已看，并把 `user_data` 对齐；返回最终状态。
  Future<bool> setPlayed({
    required JellyfinEmbySource source,
    required String itemId,
    required bool played,
    int? entryId,
  }) async {
    final next = await source.setPlayed(itemId, played);
    if (entryId != null) {
      if (next) {
        media?.recordPlayed(entryId);
      } else {
        media?.setPlayedFlag(entryId, false);
      }
    }
    return next;
  }

  /// 1.2.2：从「继续观看」移除（服务端 HideFromResume + 本地续播进度归零）。
  Future<void> removeFromContinueWatching({
    required JellyfinEmbySource source,
    required String itemId,
    int? entryId,
  }) async {
    await source.hideFromResume(itemId);
    if (entryId != null) {
      media?.recordPosition(entryId, 0);
    }
  }
}
