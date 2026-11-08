/// 服务器侧媒体片段源 —— 对应原版 1.1.1 `sources/media_segments.dart`
/// （替换 1.0.0 的 `sources/intro_segment.dart`）。
///
/// 三条通道（token 证据 `contract_111`：`_jellyfinOfficialSegments` /
/// `_introSkipperSegments` / `_embyMarkerSegments`）：
///
/// 1. **Jellyfin 官方 MediaSegments API**（10.9+）：
///    `GET /MediaSegments/{itemId}?includeSegmentTypes=Intro,Credits,…`
///    → `{items: [MediaSegmentDto]}`，`StartPositionTicks/EndPositionTicks`。
/// 2. **IntroSkipper 插件**（intro-skipper，v12 路由）：
///    `GET /Episode/{itemId}/Segments` → `[{Id,Type,Start,End,Source,Suppressed}]`，
///    边界为**秒**，`Type` 枚举名（`Introduction`/`Credits`）。
/// 3. **Emby 标记章节**：TheIntroDB 插件与 Emby 原生 Intro Skip 都把标记落成
///    章节名 `Intro`/`Intro End`/`Credits`/`Credits End`（插件
///    `TheIntroDbChapterMarkerWriter` 的命名约定），从条目详情的
///    `Chapters[]` 解析。
///
/// 端点形态取证：intro-skipper 仓库 `SegmentsController.cs`/`SegmentDto.cs`、
/// TheIntroDB/emby-plugin `TheIntroDbChapterMarkerWriter.cs`（2026-10-24）。
library;

import 'dart:convert';

import '../playback/segments/media_segment.dart';
import 'jellyfin/jellyfin_api_gateway.dart';

/// 片段查询会带上的类型全集（官方 API 的 `includeSegmentTypes`）。
const String mediaSegmentTypesAll =
    'Intro,Credits,Outro,Recap,Preview,Commercial,BehindTheScenes,Unknown';

/// Emby/Jellyfin 条目的服务器片段解析器。
class MediaSegmentsProvider {
  MediaSegmentsProvider(this._gateway);

  final JellyfinApiGateway _gateway;

  /// 依序尝试：官方 API → IntroSkipper 插件 → 标记章节。
  /// 全部不可用/无片段时返回空列表（调用方决定是否走外部查询）。
  Future<List<MediaSegment>> fetch(String itemId) async {
    final official = await _jellyfinOfficialSegments(itemId).catchError((_) {
      _gateway.log?.warn(
        _gateway.subsystem,
        '${_gateway.prefix}Failed to load server media segments',
      );
      return <MediaSegment>[];
    });
    if (official.isNotEmpty) return official;

    final plugin = await _introSkipperSegments(itemId).catchError((_) {
      _gateway.log?.warn(
        _gateway.subsystem,
        '${_gateway.prefix}Failed to load server media segments',
      );
      return <MediaSegment>[];
    });
    if (plugin.isNotEmpty) return plugin;

    return _embyMarkerSegments(itemId);
  }

  /// 外部查询需要的供给方 id 与时长（`ProviderIds` + `RunTimeTicks`）。
  Future<MediaSegmentLookupKeys?> lookupKeys(String itemId) async {
    try {
      final path =
          '/Users/${_gateway.session!.userId}/Items/$itemId';
      final res = await _gateway.client.get(
        _gateway.uri(path, {
          'Fields': 'ProviderIds,RunTimeTicks',
          if (_gateway.session != null) 'api_key': _gateway.session!.accessToken,
        }),
        headers: _gateway.authHeaders,
      );
      if (res.statusCode != 200) return null;
      final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
      final providers = ((body['ProviderIds'] ?? const {}) as Map)
          .map((k, v) => MapEntry(k.toString(), v.toString()));
      final ticks = body['RunTimeTicks'];
      return MediaSegmentLookupKeys(
        imdbId: providers['Imdb'],
        tmdbId: int.tryParse(providers['Tmdb'] ?? ''),
        tvdbId: int.tryParse(providers['Tvdb'] ?? ''),
        durationMs:
            ticks is num ? (ticks ~/ 10000) : null,
      );
    } catch (_) {
      return null;
    }
  }

  // ---------- 通道 1：官方 MediaSegments ----------

  Future<List<MediaSegment>> _jellyfinOfficialSegments(String itemId) async {
    final path = '/MediaSegments/$itemId';
    final res = await _gateway.client.get(
      _gateway.uri(path, {
        'includeSegmentTypes': mediaSegmentTypesAll,
        if (_gateway.session != null) 'api_key': _gateway.session!.accessToken,
      }),
      headers: _gateway.authHeaders,
    );
    if (res.statusCode != 200) {
      throw StateError('HTTP ${res.statusCode}');
    }
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    final items = body is Map
        ? ((body['items'] ?? const []) as List)
        : (body is List ? body : const <dynamic>[]);
    return items
        .whereType<Map>()
        .map(_segmentFromOfficialDto)
        .whereType<MediaSegment>()
        .toList();
  }

  MediaSegment? _segmentFromOfficialDto(Map dto) {
    final type = (dto['Type'] ?? 'Unknown').toString();
    final start = _ticksToMs(dto['StartPositionTicks']);
    final end = _ticksToMs(dto['EndPositionTicks']);
    if (start == null || end == null || end <= start) return null;
    return MediaSegment(
      type: type,
      startMs: start,
      endMs: end,
      origin: MediaSegmentOrigin.server,
    );
  }

  // ---------- 通道 2：IntroSkipper 插件 ----------

  Future<List<MediaSegment>> _introSkipperSegments(String itemId) async {
    final path = '/Episode/$itemId/Segments';
    final res = await _gateway.client.get(
      _gateway.uri(path, {
        if (_gateway.session != null) 'api_key': _gateway.session!.accessToken,
      }),
      headers: _gateway.authHeaders,
    );
    if (res.statusCode != 200) {
      throw StateError('HTTP ${res.statusCode}');
    }
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    final items = body is List ? body : const <dynamic>[];
    return items
        .whereType<Map>()
        .map(_segmentFromPluginDto)
        .whereType<MediaSegment>()
        .toList();
  }

  MediaSegment? _segmentFromPluginDto(Map dto) {
    // 插件 AnalysisMode 枚举名：Introduction / Credits（JSON 字符串形态）。
    final raw = (dto['Type'] ?? '').toString();
    final type = raw == 'Introduction' ? 'Intro' : raw;
    final start = _secondsToMs(dto['Start']);
    final end = _secondsToMs(dto['End']);
    if (start == null || end == null || end <= start) return null;
    if ((dto['Suppressed'] ?? false) == true) return null;
    return MediaSegment(
      type: type,
      startMs: start,
      endMs: end,
      origin: MediaSegmentOrigin.server,
    );
  }

  // ---------- 通道 3：Emby 标记章节 ----------

  static const _markerNames = <String, String>{
    'intro': 'Intro',
    'intro end': 'Intro',
    'credits': 'Credits',
    'credits end': 'Credits',
    'recap': 'Recap',
    'recap end': 'Recap',
    'outro': 'Outro',
  };

  Future<List<MediaSegment>> _embyMarkerSegments(String itemId) async {
    final chapters = await _chaptersOf(itemId);
    final segments = <MediaSegment>[];
    // 「Intro」= 起点，「Intro End」= 终点；没有 End 章节时开区间到下一个标记。
    for (final kind in const ['Intro', 'Credits']) {
      final starts = chapters
          .where((c) => c.$1 == kind.toLowerCase())
          .map((c) => c.$2)
          .toList()
        ..sort();
      final ends = chapters
          .where((c) => c.$1 == '$kind end'.toLowerCase())
          .map((c) => c.$2)
          .toList()
        ..sort();
      for (var i = 0; i < starts.length; i++) {
        final start = starts[i];
        final end = i < ends.length
            ? ends.where((e) => e > start).firstOrNull
            : null;
        if (end == null) continue;
        segments.add(MediaSegment(
          type: kind,
          startMs: start,
          endMs: end,
          origin: MediaSegmentOrigin.server,
        ));
      }
    }
    segments.sort((a, b) => a.startMs.compareTo(b.startMs));
    return segments;
  }

  /// `(小写章节名, 起始毫秒)` 列表；标记章节名匹配 [_markerNames]。
  Future<List<(String, int)>> _chaptersOf(String itemId) async {
    final path = '/Users/${_gateway.session!.userId}/Items/$itemId';
    final res = await _gateway.client.get(
      _gateway.uri(path, {
        'Fields': 'Chapters',
        if (_gateway.session != null) 'api_key': _gateway.session!.accessToken,
      }),
      headers: _gateway.authHeaders,
    );
    if (res.statusCode != 200) return const [];
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    final chapters = ((body['Chapters'] ?? const []) as List)
        .whereType<Map>()
        .map((chapter) {
          final name = (chapter['Name'] ?? '').toString().trim().toLowerCase();
          final ms = _ticksToMs(chapter['StartPositionTicks']);
          if (name.isEmpty || ms == null) return null;
          if (!_markerNames.containsKey(name)) return null;
          return (name, ms);
        })
        .whereType<(String, int)>()
        .toList();
    return chapters;
  }
}

/// 外部查询键（TheIntroDB / IntroDB 共用）。
class MediaSegmentLookupKeys {
  const MediaSegmentLookupKeys({
    this.imdbId,
    this.tmdbId,
    this.tvdbId,
    this.durationMs,
  });

  final String? imdbId;
  final int? tmdbId;
  final int? tvdbId;
  final int? durationMs;

  bool get hasAnyId =>
      (imdbId != null && imdbId!.isNotEmpty) ||
      (tmdbId != null && tmdbId! > 0) ||
      (tvdbId != null && tvdbId! > 0);
}

int? _ticksToMs(Object? ticks) =>
    ticks is num && ticks > 0 ? ticks ~/ 10000 : null;

int? _secondsToMs(Object? seconds) =>
    seconds is num && seconds >= 0 ? (seconds * 1000).round() : null;
