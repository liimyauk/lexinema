/// 已看 / 续播服务 —— 对应原版 `services/played_service.dart`。
///
/// 服务端 `UserData`（`Played` / `PlaybackPositionTicks`）与本地 `user_data`
/// 表之间做合并：
/// * 标记已看 → 服务端 `POST PlayedItems` + 本地 `played=1, play_count+1`；
/// * 续播进度 → 服务端 `PlaybackPositionTicks` 与本地 `position_ms` 取「较靠后」
///   的一个（避免服务端滞后把进度拉回）。
library;

import '../db/media_repository.dart';
import '../sources/jellyfin/jellyfin_emby_source.dart';

class PlayedService {
  PlayedService(this.media);

  final MediaRepository media;

  /// 标记 / 取消已看：服务端先行，成功后落本地。
  Future<void> setPlayed(
    JellyfinEmbySource source, {
    required String itemId,
    required bool played,
    int? entryId,
  }) async {
    await source.setPlayed(itemId, played);
    if (entryId == null) return;
    if (played) {
      media.recordPlayed(entryId);
    } else {
      media.setPlayedFlag(entryId, false);
    }
  }

  /// 合并服务端进度到本地（只前进不后退）。
  void mergeProgress(int entryId, int positionMs) {
    final current = media.userData(entryId).positionMs;
    if (positionMs > current) media.recordPosition(entryId, positionMs);
  }

  /// 本地进度（断点续播起点）。
  int resumePositionMs(int entryId) => media.userData(entryId).positionMs;

  bool isPlayed(int entryId) => media.userData(entryId).played;
}
