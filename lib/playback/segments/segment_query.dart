/// 片段查询的会话缓存 —— 对应原版 1.1.1 `playback/segments/segment_query.dart`。
///
/// 每次播放会话内按条目签名缓存（不落盘：契约里没有片段表，原版亦只在
/// 播放器存活期间持有；token `get:currentSegments`/`get:hasSegments`）。
library;

import 'media_segment.dart';

export 'media_segment.dart'
    show MediaSegment, MediaSegmentOrigin, SegmentQueryResult;

/// 会话内片段缓存。键 = 播放条目签名（`queueItemSignature`）。
class SegmentQuery {
  final Map<String, SegmentQueryResult> _cache = {};

  SegmentQueryResult? forItem(String signature) => _cache[signature];

  void put(String signature, SegmentQueryResult result) {
    _cache[signature] = result;
  }

  void clear() => _cache.clear();

  /// 会话内丢弃一个条目的缓存（换片/重查用）。
  void forget(String signature) {
    _cache.remove(signature);
  }

  /// 当前条目是否有已知的可跳片段（按钮区域/自动跳过都会先看这个）。
  bool hasSegments(String signature) =>
      _cache[signature]?.segments.isNotEmpty ?? false;
}
