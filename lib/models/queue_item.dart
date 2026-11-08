import 'dart:convert';

import '../sources/media_source.dart';

/// 队列条目：播放器消费的统一模型（原版 `playback/playback_request.dart` 的精简对应）。
///
/// P3 起新增 [throughCache]：该条目是否经由播放缓存端点（`/lexinema_mpv_cache/…`）。
/// 播放器打开媒体时用它落 `Opened media through the playback cache: <bool>`，
/// 与原版一致地"一次播放一行"。
class QueueItem {
  QueueItem({
    required this.key,
    required this.title,
    required this.target,
    this.posterUrl,
    this.sourceId,
    this.remoteItemId,
    this.throughCache = false,
    this.startPosition,
    this.entryKind,
    this.sourceType,
    this.year,
    this.overview,
    this.seriesId,
    this.seriesName,
    this.seasonNumber,
    this.episodeNumber,
  });

  final String key;
  final String title;
  final StreamTarget target;
  final String? posterUrl;

  /// 溯源:来自 Emby/Jellyfin 等目录源时记录源 id 与远端条目 id,
  /// 供播放进度上报(/Sessions/Playing*)使用;本地/FTP 等为 null。
  final String? sourceId;
  final String? remoteItemId;

  /// P7：媒体元数据（播放落 `media_entries` 时用；目录源播放路径从
  /// `CatalogItem` 带入，其余通道为 null，落库时按兜底形态建行）。
  final String? entryKind;

  /// 来源类型串（`local`/`smb`/`emby`…，来自 `sources.type`）；收藏页
  /// 「文件 / 电影 / 节目 / 剧集」筛选按它 + [entryKind] 分类。
  final String? sourceType;
  final int? year;
  final String? overview;
  final String? seriesId;
  final String? seriesName;
  final int? seasonNumber;
  final int? episodeNumber;

  /// 是否经播放缓存端点播放（`target.url` 即 `/lexinema_mpv_cache/<token>`）。
  final bool throughCache;

  /// 续播起点（服务器 `UserData.PlaybackPositionTicks`）；打开后 seek 到这里。
  /// 「从头播放」不传该值。
  final Duration? startPosition;

  Map<String, dynamic> toJson() => {
        'key': key,
        'title': title,
        'localPath': target.localPath,
        'url': target.url,
        'headers': target.headers,
        'posterUrl': posterUrl,
        if (sourceId != null) 'sourceId': sourceId,
        if (remoteItemId != null) 'remoteItemId': remoteItemId,
        if (throughCache) 'throughCache': true,
        if (startPosition != null && startPosition! > Duration.zero)
          'startPositionMs': startPosition!.inMilliseconds,
        if (entryKind != null) 'entryKind': entryKind,
        if (sourceType != null) 'sourceType': sourceType,
      };

  static QueueItem fromJson(Map<String, dynamic> j) => QueueItem(
        key: j['key'] as String,
        title: j['title'] as String,
        target: StreamTarget(
          localPath: j['localPath'] as String?,
          url: j['url'] as String?,
          headers: ((j['headers'] ?? {}) as Map).cast<String, String>(),
        ),
        posterUrl: j['posterUrl'] as String?,
        sourceId: j['sourceId'] as String?,
        remoteItemId: j['remoteItemId'] as String?,
        throughCache: j['throughCache'] == true,
        startPosition: j['startPositionMs'] is int
            ? Duration(milliseconds: j['startPositionMs'] as int)
            : null,
        entryKind: j['entryKind'] as String?,
        sourceType: j['sourceType'] as String?,
      );
}

String queueItemSignature(QueueItem it) =>
    jsonEncode([it.key, it.target.localPath, it.target.url]);
