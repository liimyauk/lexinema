/// 媒体片段（片头/片尾时间区间）—— 对应原版 1.1.1 `MediaSegmentDto` 的精简面。
///
/// 类型词表来自 Jellyfin `MediaSegmentType`（池证据：`intro`/`credits`/`preview`/
/// `outro`/`recap`/`commercial`/`behindthescenes`/`unknown`，1.1.1 新增后四枚）。
/// 跳过行为只用 `Intro`（片头按钮「跳过片头」）与 `Credits`/`Outro`（片尾按钮
/// 「跳过片尾」），其余类型入库不跳。
library;

/// 片段来源（外部查询失败时的日志区分用）。
enum MediaSegmentOrigin { server, introDb, theIntroDb }

/// 外部查询的身份键（来自服务端 `ProviderIds` 或本地刮削 `media_entries`）。
class MediaSegmentLookupIdentity {
  const MediaSegmentLookupIdentity({
    this.imdbId,
    this.tmdbId,
    this.tvdbId,
    this.durationMs,
  });

  final String? imdbId;
  final int? tmdbId;
  final int? tvdbId;

  /// 条目时长（TheIntroDB /media 的 `duration_ms` 消歧用）。
  final int? durationMs;

  bool get hasAnyId =>
      (imdbId != null && imdbId!.isNotEmpty) ||
      (tmdbId != null && tmdbId! > 0) ||
      (tvdbId != null && tvdbId! > 0);
}

class MediaSegment {
  const MediaSegment({
    required this.type,
    required this.startMs,
    required this.endMs,
    required this.origin,
  });

  /// 原始类型串（`Intro`/`Credits`/`Outro`/`Recap`/`Preview`/…）。
  final String type;
  final int startMs;
  final int endMs;
  final MediaSegmentOrigin origin;

  /// 是否为「片头」类（Jellyfin 官方 `Intro`）。
  bool get isIntro => type.toLowerCase() == 'intro';

  /// 是否为「片尾」类（`Credits` 与 `Outro` 都归片尾按钮）。
  bool get isCredits {
    final lower = type.toLowerCase();
    return lower == 'credits' || lower == 'outro';
  }

  /// 是否参与跳过（片头或片尾）。
  bool get isSkippable => isIntro || isCredits;

  bool containsMs(int positionMs) =>
      positionMs >= startMs && positionMs < endMs;

  MediaSegment copyWith({int? startMs, int? endMs}) => MediaSegment(
        type: type,
        startMs: startMs ?? this.startMs,
        endMs: endMs ?? this.endMs,
        origin: origin,
      );

  @override
  String toString() => 'MediaSegment($type $startMs-$endMs $origin)';
}

/// 一次查询的结论：某条目的全部可跳片段（按开始时间排序）。
class SegmentQueryResult {
  const SegmentQueryResult({required this.segments, this.externalLookedUp = false});

  const SegmentQueryResult.empty({this.externalLookedUp = false})
      : segments = const [];

  final List<MediaSegment> segments;

  /// 是否做过外部数据库查询（设置页无感知，测试与排查用）。
  final bool externalLookedUp;

  /// 给定进度下激活的片段（最多一个；区间按开始时间排序后线性扫）。
  MediaSegment? activeAt(int positionMs) {
    for (final segment in segments) {
      if (segment.containsMs(positionMs)) return segment;
    }
    return null;
  }

  /// 进度之后第一个未开始的片段（预显示按钮用）。
  MediaSegment? nextAfter(int positionMs) {
    for (final segment in segments) {
      if (segment.startMs > positionMs) return segment;
    }
    return null;
  }
}
