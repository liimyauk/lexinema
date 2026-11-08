/// 片段查询编排 —— 对应原版 1.1.1 `playback/segments/media_segment_lookup.dart`
/// （token `init:mediaSegmentLookupProvider` / `segmentLookup`）。
///
/// 顺序：服务器片段（[ServerSegmentsFetcher]）→ 无结果且调用方要求外部查询时
/// 走 TheIntroDB → IntroDB。失败分别落契约错误行：
/// ```
/// WARN [lexinema.playback.segments] Failed to load server media segments
/// WARN [lexinema.playback.segments] Failed to look up external media segments
/// ```
/// （子系统 `lexinema.playback.segments` 为 1.1.1 新增日志子系统。）
library;

import 'dart:async';

import 'package:http/http.dart' as http;

import '../../services/logging/app_log.dart';
import '../../sources/media_segments.dart';
import 'intro_db_app_client.dart';
import 'media_segment.dart';
import 'segment_query.dart';
import 'the_intro_db_client.dart';

/// 服务器片段获取的窄接口（生产实现按 `sourceId` 路由到对应源；
/// 测试可直接打桩）。
abstract class ServerSegmentsFetcher {
  Future<List<MediaSegment>> fetch({
    required String sourceId,
    required String itemId,
  });

  Future<MediaSegmentLookupIdentity?> identity({
    required String sourceId,
    required String itemId,
  });
}

class GatewayServerSegmentsFetcher implements ServerSegmentsFetcher {
  GatewayServerSegmentsFetcher(this._provider);

  final MediaSegmentsProvider _provider;

  @override
  Future<List<MediaSegment>> fetch({
    required String sourceId,
    required String itemId,
  }) =>
      _provider.fetch(itemId);

  @override
  Future<MediaSegmentLookupIdentity?> identity({
    required String sourceId,
    required String itemId,
  }) async {
    final keys = await _provider.lookupKeys(itemId);
    if (keys == null || !keys.hasAnyId) return null;
    return MediaSegmentLookupIdentity(
      imdbId: keys.imdbId,
      tmdbId: keys.tmdbId,
      tvdbId: keys.tvdbId,
      durationMs: keys.durationMs,
    );
  }
}

class MediaSegmentLookup {
  MediaSegmentLookup({
    required this.server,
    this.log,
    http.Client? client,
    this.theIntroDbApiKey,
  })  : theIntroDb = TheIntroDbClient(
          client: client,
          apiKey: theIntroDbApiKey,
        ),
        introDb = IntroDbAppClient(client: client);

  static const String subsystem = 'lexinema.playback.segments';

  final ServerSegmentsFetcher server;
  final AppLog? log;
  final TheIntroDbClient theIntroDb;
  final IntroDbAppClient introDb;
  final String? theIntroDbApiKey;

  final SegmentQuery query = SegmentQuery();
  final Map<String, Future<SegmentQueryResult>> _inFlight = {};

  /// 查询并缓存一个条目的片段。同一签名并发调用会合并到同一次请求。
  ///
  /// [signature] 播放条目签名；[isMovie] 决定外部查询是否带 season/episode。
  Future<SegmentQueryResult> lookup({
    required String signature,
    required String sourceId,
    required String remoteItemId,
    required bool isMovie,
    required int? season,
    required int? episode,
    required bool allowExternal,
  }) async {
    final cached = query.forItem(signature);
    if (cached != null) return cached;
    final inFlight = _inFlight[signature];
    if (inFlight != null) return inFlight;

    final task = _lookupNow(
      signature: signature,
      sourceId: sourceId,
      remoteItemId: remoteItemId,
      isMovie: isMovie,
      season: season,
      episode: episode,
      allowExternal: allowExternal,
    );
    _inFlight[signature] = task;
    try {
      return await task;
    } finally {
      _inFlight.remove(signature);
    }
  }

  Future<SegmentQueryResult> _lookupNow({
    required String signature,
    required String sourceId,
    required String remoteItemId,
    required bool isMovie,
    required int? season,
    required int? episode,
    required bool allowExternal,
  }) async {
    var segments = const <MediaSegment>[];
    var externalLookedUp = false;
    try {
      segments = await server.fetch(sourceId: sourceId, itemId: remoteItemId);
    } catch (_) {
      log?.warn(subsystem, 'Failed to load server media segments');
    }

    // 服务器没有（或没有可跳片段）且模式允许时，走外部库兜底。
    if (allowExternal && !segments.any((s) => s.isSkippable)) {
      externalLookedUp = true;
      try {
        final identity =
            await server.identity(sourceId: sourceId, itemId: remoteItemId);
        if (identity != null) {
          var found = await theIntroDb.lookup(
            isMovie: isMovie,
            season: season,
            episode: episode,
            durationMs: identity.durationMs,
            identity: identity,
          );
          if (found.isEmpty) {
            found = await introDb.lookup(
              isMovie: isMovie,
              season: season,
              episode: episode,
              identity: identity,
            );
          }
          segments = [...segments, ...found];
        }
      } catch (_) {
        log?.warn(subsystem, 'Failed to look up external media segments');
      }
    }

    // 服务器实现可能返回 const 列表：复制后再排序。
    final ordered = [...segments]..sort((a, b) => a.startMs.compareTo(b.startMs));
    final result = SegmentQueryResult(
      segments: ordered,
      externalLookedUp: externalLookedUp,
    );
    query.put(signature, result);
    return result;
  }

  void forget(String signature) {
    query.forget(signature);
  }
}
