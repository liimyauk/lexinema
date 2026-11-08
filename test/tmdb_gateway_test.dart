import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/scraper/tmdb_gateway.dart';

/// TMDB 网关契约：路径/参数（`append_to_response=credits,images,external_ids`、
/// `primary_release_year` / `first_air_date_year`）、`w500` 图片 URL、
/// tv 详情缓存键 `scrape:tmdb:tv:`、三条异常文案（AOT 逐字）。
void main() {
  final requests = <Uri>[];

  http.Client clientFor(Map<String, Object?> Function(Uri) respond) =>
      MockClient((request) async {
        requests.add(request.url);
        return http.Response.bytes(
            utf8.encode(jsonEncode(respond(request.url))), 200);
      });

  setUp(() => requests.clear());

  test('空 key：TmdbConfigurationException 文案逐字', () {
    expect(
      () => HttpTmdbGateway(apiKey: ''),
      throwsA(isA<TmdbConfigurationException>().having(
          (e) => e.message, 'message', 'A TMDB API key is required.')),
    );
  });

  test('searchMovie：路径与 primary_release_year', () async {
    final gateway = HttpTmdbGateway(
      apiKey: 'k',
      client: clientFor((uri) => {
            'results': [
              {'id': 550, 'title': 'Fight Club', 'release_date': '1999-10-15'}
            ]
          }),
    );
    final hit = await gateway.searchMovie('Fight Club', year: 1999);
    expect(hit!.tmdbId, '550');
    expect(hit.title, 'Fight Club');
    expect(requests.single.path, '/3/search/movie');
    expect(requests.single.queryParameters['primary_release_year'], '1999');
    expect(requests.single.queryParameters['language'], 'zh-CN');
    expect(requests.single.queryParameters['api_key'], 'k');
  });

  test('searchTv：first_air_date_year + 空结果返回 null', () async {
    var empty = false;
    final gateway = HttpTmdbGateway(
      apiKey: 'k',
      client: MockClient((request) async {
        requests.add(request.url);
        return http.Response.bytes(
            utf8.encode(jsonEncode(empty
                ? {'results': []}
                : {
                    'results': [
                      {'id': 94952, 'name': 'House of the Dragon'}
                    ]
                  })),
            200);
      }),
    );
    final hit = await gateway.searchTv('House of the Dragon', year: 2022);
    expect(hit!.tmdbId, '94952');
    expect(requests.single.queryParameters['first_air_date_year'], '2022');
    empty = true;
    expect(await gateway.searchTv('nothing'), isNull);
  });

  test('movieDetail：append_to_response 与字段映射（w500 URL）', () async {
    final gateway = HttpTmdbGateway(
      apiKey: 'k',
      client: clientFor((uri) => {
            'id': 550,
            'title': '搏击俱乐部',
            'release_date': '1999-10-15',
            'vote_average': 8.4,
            'overview': '简介',
            'poster_path': '/p.jpg',
            'backdrop_path': '/b.jpg',
            'runtime': 139,
            'credits': {
              'cast': [
                {'name': 'Brad Pitt', 'character': 'Tyler', 'profile_path': '/p1.jpg'}
              ],
              'crew': [
                {'name': 'David Fincher', 'job': 'Director'}
              ],
            },
            'external_ids': {'imdb_id': 'tt0137523'},
          }),
    );
    final d = await gateway.movieDetail('550');
    expect(requests.single.path, '/3/movie/550');
    expect(requests.single.queryParameters['append_to_response'],
        'credits,images,external_ids');
    expect(d.title, '搏击俱乐部');
    expect(d.year, 1999);
    expect(d.rating, 8.4);
    expect(d.imdbId, 'tt0137523');
    expect(d.runtimeMinutes, 139);
    expect(d.people.first.name, 'Brad Pitt');
    expect(d.people.any((p) => p.role == 'Director'), isTrue);
    expect(tmdbImageUrl(d.posterPath), 'https://image.tmdb.org/t/p/w500/p.jpg');
  });

  test('tvDetail：tv 详情缓存，二次调用不再请求', () async {
    final gateway = HttpTmdbGateway(
      apiKey: 'k',
      client: clientFor((uri) => {
            'id': 94952,
            'name': '龙之家族',
            'first_air_date': '2022-08-21',
          }),
    );
    await gateway.tvDetail('94952');
    await gateway.tvDetail('94952');
    expect(requests, hasLength(1));
  });

  test('episodeDetail：season/episode 路径；404 返回 null', () async {
    var status = 200;
    final gateway = HttpTmdbGateway(
      apiKey: 'k',
      client: MockClient((request) async {
        requests.add(request.url);
        return http.Response.bytes(
            utf8.encode(jsonEncode({
              'name': 'The Heirs of the Dragon',
              'overview': '第一集',
              'air_date': '2022-08-21',
              'still_path': '/s.jpg',
              'vote_average': 8.1,
              'runtime': 66,
            })),
            status);
      }),
    );
    final e = await gateway.episodeDetail('94952', 1, 1);
    expect(requests.single.path, '/3/tv/94952/season/1/episode/1');
    expect(e!.name, 'The Heirs of the Dragon');
    expect(e.runtimeMinutes, 66);
    status = 404;
    expect(await gateway.episodeDetail('94952', 9, 9), isNull);
  });

  test('异常文案：request failed / invalid JSON', () async {
    final gateway = HttpTmdbGateway(
      apiKey: 'k',
      client: MockClient((request) async =>
          http.Response('{"errors":["x"]}', 401)),
    );
    await expectLater(
      gateway.searchMovie('x'),
      throwsA(isA<TmdbException>()
          .having((e) => e.message, 'message', 'TMDB request failed (401).')),
    );

    final badJson = HttpTmdbGateway(
      apiKey: 'k',
      client: MockClient((request) async => http.Response('[1,2]', 200)),
    );
    await expectLater(
      badJson.searchMovie('x'),
      throwsA(isA<TmdbException>().having(
          (e) => e.message, 'message', 'TMDB returned invalid JSON.')),
    );
  });
}
