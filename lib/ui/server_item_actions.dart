import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../sources/jellyfin/jellyfin_emby_source.dart';
import '../sources/media_source.dart';
import '../state/app_state.dart';
import 'media_detail_screen.dart';
import 'player_screen.dart';

/// 服务器条目的公共动作（P17 自旧 `ServerCatalogScreen` 提取）：
/// 播放（带进度/元数据入队）、进详情、收藏/已看（服务端动作 + 本地镜像）。
/// 服务器首页、查看全部、库详情页共用，保证行为一致。
class ServerItemActions {
  const ServerItemActions(this.context, this.sourceId, this.onChanged);

  /// 用于读 AppState 的宿主 context（屏幕 State 的 context）。
  final BuildContext context;
  final String sourceId;

  /// 条目用户态变化后的回调（重取当前视图）。
  final Future<void> Function() onChanged;

  JellyfinEmbySource? get _source {
    final src = context.read<AppState>().sourceInstance(sourceId);
    return src is JellyfinEmbySource ? src : null;
  }

  /// Series/Season 进库详情下钻，Movie 进详情页，其余直接播。
  /// [onDrill] 由宿主提供（库详情页的下钻目标；首页等没有下钻概念时
  /// Series/Movie 统一走详情页）。
  void open(
    BuildContext context,
    CatalogItem item, {
    void Function(CatalogItem item)? onDrill,
  }) {
    if (onDrill != null && item.isFolder) {
      onDrill(item);
      return;
    }
    if (item.isFolder || item.type == 'Movie') {
      Navigator.of(context).push<void>(MaterialPageRoute<void>(
        builder: (_) => MediaDetailScreen(
          sourceId: sourceId,
          item: item,
        ),
      ));
      return;
    }
    play(context, item);
  }

  Future<void> play(BuildContext context, CatalogItem item) async {
    final app = context.read<AppState>();
    final qi = await app.makeQueueItem(
      key: '$sourceId:${item.id}',
      title: item.title,
      target: StreamTarget(url: item.streamRef, headers: item.headers),
      posterUrl: item.posterUrl,
      sourceId: sourceId,
      remoteItemId: item.id,
      // 「继续观看」的条目带着服务器进度续播。
      startPosition: item.positionTicks != null && item.positionTicks! > 0
          ? Duration(microseconds: item.positionTicks! ~/ 10)
          : null,
      // P7：目录元数据随播放落 media_entries（kind/剧集归属/年份/简介）。
      entryKind: item.type,
      year: item.year,
      overview: item.overview,
      seriesId: item.seriesId,
      seriesName: item.seriesName,
      seasonNumber: item.seasonNumber,
      episodeNumber: item.episodeNumber,
    );
    app.playNow([qi]);
    if (context.mounted) openPlayerScreen(context);
  }

  /// 收藏 / 取消收藏（服务端 + 本地镜像），成功后由 [onChanged] 重取。
  Future<void> toggleFavorite(CatalogItem item) async {
    final app = context.read<AppState>();
    final src = _source;
    final rowId = app.sourceRowId(sourceId);
    if (src == null || rowId == null) return;
    try {
      await app.mediaItemActions.toggleFavorite(
        source: src,
        sourceRowId: rowId,
        itemId: item.id,
        favorite: !item.favorite,
      );
      app.catalogService.invalidate(sourceId);
      await onChanged();
    } catch (_) {
      // 动作失败不打断浏览；状态以服务端下一次刷新为准。
    }
  }

  /// 标记已看 / 取消已看。
  Future<void> togglePlayed(CatalogItem item) async {
    final app = context.read<AppState>();
    final src = _source;
    if (src == null) return;
    try {
      await app.mediaItemActions.setPlayed(
        source: src,
        itemId: item.id,
        played: !item.played,
      );
      app.catalogService.invalidate(sourceId);
      await onChanged();
    } catch (_) {}
  }

  /// 1.2.2：从「继续观看」移除。
  Future<void> removeFromContinueWatching(CatalogItem item) async {
    final app = context.read<AppState>();
    final src = _source;
    if (src == null) return;
    try {
      await app.mediaItemActions.removeFromContinueWatching(
        source: src,
        itemId: item.id,
      );
      app.catalogService.invalidate(sourceId);
      await onChanged();
    } catch (_) {}
  }
}
