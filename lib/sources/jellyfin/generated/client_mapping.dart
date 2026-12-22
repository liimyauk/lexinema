/// Emby/Jellyfin DTO → 领域模型映射 —— 对应原版
/// `sources/jellyfin/generated/client_mapping.dart`。
///
/// 原版用 swagger 生成 DTO（`jellyfin_open_api.swagger.dart`），再由
/// `client_mapping.dart` 把 DTO 转成 `sources/source_models.dart` 的领域模型。
/// 这里保持同一分层：网关（`jellyfin_api_gateway.dart`）只负责 HTTP 与 JSON
/// 解析，**映射集中在本文件**，播放列表/详情页都从这里取模型。
library;

import '../../media_source.dart';
import '../jellyfin_api_gateway.dart';

/// 剧集标题带季集前缀（`S01E02 剧集名`），与 Emby/Jellyfin 客户端一致。
String episodeLabel(CatalogItemData d) {
  final season = d.parentIndexNumber;
  final episode = d.indexNumber;
  if (season == null && episode == null) return d.name;
  final s = (season ?? 0).toString().padLeft(2, '0');
  final e = (episode ?? 0).toString().padLeft(2, '0');
  return 'S${s}E$e ${d.name}';
}

/// 条目标题：剧集加季集前缀，其余用原名。
String catalogItemTitle(CatalogItemData d) =>
    d.isEpisode && d.seriesName != null ? '${d.seriesName} · ${episodeLabel(d)}'
                                        : d.name;

/// [`CatalogItemData`] → [`CatalogItem`]。
///
/// [streamRef] 是直连播放地址（`/Videos/{id}/stream?static=true`），
/// [posterUrl] 为封面地址（无主图时为 null），[headers] 为播放时附带的认证头。
CatalogItem mapCatalogItem(
  CatalogItemData d, {
  required String streamRef,
  String? posterUrl,
  String? stillUrl,
  String? backdropUrl,
  String? logoUrl,
  Map<String, String> headers = const {},
  List<MediaVersion> mediaVersions = const [],
}) =>
    CatalogItem(
      id: d.id,
      title: catalogItemTitle(d),
      streamRef: streamRef,
      posterUrl: posterUrl,
      stillUrl: stillUrl,
      backdropUrl: backdropUrl,
      logoUrl: logoUrl,
      communityRating: d.communityRating,
      officialRating: d.officialRating,
      genres: d.genres,
      year: d.productionYear,
      headers: headers,
      played: d.played,
      favorite: d.favorite,
      positionTicks: d.positionTicks,
      runTimeTicks: d.runTimeTicks,
      unplayedItemCount: d.unplayedItemCount,
      lastPlayedDate: d.lastPlayedDate,
      type: d.type,
      seriesId: d.seriesId,
      seriesName: d.seriesName,
      seasonNumber: d.parentIndexNumber,
      episodeNumber: d.indexNumber,
      overview: d.overview,
      mediaVersions: mediaVersions,
    );

/// [`CatalogViewData`] → [`CatalogView`]。
CatalogView mapCatalogView(CatalogViewData v) => CatalogView(
      id: v.id,
      name: v.name,
      collectionType: v.collectionType,
      primaryImageTag: v.primaryImageTag,
      childCount: v.childCount,
    );
