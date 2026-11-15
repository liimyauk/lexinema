import '../models/queue_item.dart';

/// 队列里的相邻集定位 —— 对应原版 1.2.0 播放器控制栏的「上一集 / 下一集」
/// （桌面串池键 `player_previous_episode` / `player_next_episode`，1.1.1 起就有；
/// 文案 `上一集` / `下一集`）。
///
/// 判定口径：
/// * 当前条目带 `seriesId` + `episodeNumber` 时，在队列里找**同一剧集**里
///   `episodeNumber ± 1` 的那一条（跨季自然落在队列顺序上，不另行推算季号）；
/// * 缺剧集信息（本地文件 / 打开文件 / 电影）时退化为队列相邻项 —— 原版对这种
///   条目是否显示按钮未取证，这里取「队列有下一条就可用」的宽松口径。
///
/// 只读，纯函数，方便直接对拍。
int? episodeNeighbourIndex(
  List<QueueItem> queue,
  int currentIndex,
  int delta,
) {
  if (queue.isEmpty || delta == 0) return null;
  if (currentIndex < 0 || currentIndex >= queue.length) return null;
  final item = queue[currentIndex];
  final seriesId = item.seriesId;
  final episode = item.episodeNumber;
  if (seriesId == null || seriesId.isEmpty || episode == null) {
    final next = currentIndex + delta;
    return (next >= 0 && next < queue.length) ? next : null;
  }
  final target = episode + delta;
  for (var i = 0; i < queue.length; i++) {
    final other = queue[i];
    if (other.seriesId == seriesId && other.episodeNumber == target) return i;
  }
  return null;
}

/// 上一集下标（无则 null）。
int? previousEpisodeIndex(List<QueueItem> queue, int currentIndex) =>
    episodeNeighbourIndex(queue, currentIndex, -1);

/// 下一集下标（无则 null）。
int? nextEpisodeIndex(List<QueueItem> queue, int currentIndex) =>
    episodeNeighbourIndex(queue, currentIndex, 1);
