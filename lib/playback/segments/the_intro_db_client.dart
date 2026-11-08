/// TheIntroDB 客户端 —— 对应原版 1.1.1 `playback/segments/the_intro_db_client.dart`。
///
/// `GET https://api.theintrodb.org/v3/media?<id>&season=&episode=&duration_ms=`
/// （App 串池证据：`https://api.theintrodb.org/v3/` + `theIntroDb`；路径与查询参数
/// 按 TheIntroDB 官方 Emby 插件 `TheIntroDbClient.cs` 的 /media 形态复刻 ——
/// v2/v3 为冻结兼容版本，id 优先级 `tvdb_id > tmdb_id > imdb_id`，响应
/// `{tvdb_id, type, season, episode, intro|recap|credits|preview: [{start_ms,end_ms}]}`）。
///
/// 可选 `Authorization: Bearer <key>`（原版偏好组 `source.account.*` 与
/// `readAccountToken` 佐证存在账户令牌通道；克隆无 key 时匿名限额 25 次/天，
/// 插件同款语义）。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'media_segment.dart';

class TheIntroDbClient {
  TheIntroDbClient({http.Client? client, this.apiKey})
      : client = client ?? http.Client();

  static const String base = 'https://api.theintrodb.org/v3';

  final http.Client client;
  final String? apiKey;

  /// 返回该条目的全部片段；404/无数据/解析失败都返回空（调用方记日志）。
  Future<List<MediaSegment>> lookup({
    required bool isMovie,
    required int? season,
    required int? episode,
    required int? durationMs,
    required MediaSegmentLookupIdentity identity,
  }) async {
    if (!identity.hasAnyId) return const [];
    final query = <String, String>{
      // id 优先级与插件一致：tvdb > tmdb > imdb。
      if (identity.tvdbId != null && identity.tvdbId! > 0)
        'tvdb_id': '${identity.tvdbId}'
      else if (identity.tmdbId != null && identity.tmdbId! > 0)
        'tmdb_id': '${identity.tmdbId}'
      else if (identity.imdbId != null && identity.imdbId!.isNotEmpty)
        'imdb_id': identity.imdbId!,
      if (!isMovie) ...{
        'season': '${season ?? 0}',
        'episode': '${episode ?? 0}',
      },
      if (durationMs != null && durationMs > 0) 'duration_ms': '$durationMs',
    };
    final res = await client.get(
      Uri.parse('$base/media').replace(queryParameters: query),
      headers: {
        'Accept': 'application/json',
        if (apiKey != null && apiKey!.isNotEmpty)
          'Authorization': 'Bearer ${apiKey!.trim()}',
      },
    );
    if (res.statusCode != 200) return const [];
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (body is! Map) return const [];
    final out = <MediaSegment>[];
    void collect(String key, String type) {
      final list = body[key];
      if (list is! List) return;
      for (final entry in list.whereType<Map>()) {
        final start = entry['start_ms'];
        final end = entry['end_ms'];
        if (start is! num || end is! num) continue;
        if (end <= start) continue;
        out.add(MediaSegment(
          type: type,
          startMs: start.round(),
          endMs: end.round(),
          origin: MediaSegmentOrigin.theIntroDb,
        ));
      }
    }

    collect('intro', 'Intro');
    collect('credits', 'Credits');
    collect('recap', 'Recap');
    collect('preview', 'Preview');
    return out;
  }
}
