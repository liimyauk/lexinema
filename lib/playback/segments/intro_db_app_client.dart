/// IntroDB（introdb.app）客户端 —— 对应原版 1.1.1
/// `playback/segments/intro_db_app_client.dart`。
///
/// `GET https://api.introdb.app/segments?imdb_id=&season=&episode=&is_movie=`
/// （该服务有公开 OpenAPI：`/segments` 返回
/// `{imdb_id, media_type, is_movie, season, episode, intro|recap|outro|post_credits:
/// {start_ms,end_ms,start_sec,end_sec,confidence,submission_count}|null}`；
/// TV 必须带 season/episode，电影走 `is_movie=true`）。
///
/// 双外部库的分工（`theIntroDb` / `introDbApp` 两个客户端 token 并存）：先查
/// TheIntroDB，无结果再查 IntroDB（调用方 [MediaSegmentLookup] 编排）。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'media_segment.dart';

class IntroDbAppClient {
  IntroDbAppClient({http.Client? client}) : client = client ?? http.Client();

  static const String base = 'https://api.introdb.app';

  final http.Client client;

  /// 返回该条目的全部片段；404/无数据/解析失败都返回空（调用方记日志）。
  Future<List<MediaSegment>> lookup({
    required bool isMovie,
    required int? season,
    required int? episode,
    required MediaSegmentLookupIdentity identity,
  }) async {
    final imdb = identity.imdbId;
    if (imdb == null || imdb.isEmpty) return const [];
    final query = <String, String>{
      'imdb_id': imdb,
      if (!isMovie) ...{
        'season': '${season ?? 0}',
        'episode': '${episode ?? 0}',
      },
      'is_movie': isMovie ? 'true' : 'false',
    };
    final res = await client.get(
      Uri.parse('$base/segments').replace(queryParameters: query),
      headers: {'Accept': 'application/json'},
    );
    if (res.statusCode != 200) return const [];
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (body is! Map) return const [];
    final out = <MediaSegment>[];
    void collect(String key, String type) {
      final entry = body[key];
      if (entry is! Map) return;
      final start = entry['start_ms'];
      final end = entry['end_ms'];
      if (start is! num || end is! num) return;
      if (end <= start) return;
      out.add(MediaSegment(
        type: type,
        startMs: start.round(),
        endMs: end.round(),
        origin: MediaSegmentOrigin.introDb,
      ));
    }

    collect('intro', 'Intro');
    collect('recap', 'Recap');
    collect('outro', 'Outro');
    collect('post_credits', 'Credits');
    return out;
  }
}
