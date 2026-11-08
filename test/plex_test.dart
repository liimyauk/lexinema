import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/sources/plex/plex_api_client.dart';
import 'package:lexinema/sources/plex/plex_pin_auth_service.dart';

/// P2 收尾：Plex（原版 `sources/plex/`，PIN OAuth + WS + plex.tv/api/v2）。
///
/// 契约锚点（`contract/hosts_paths.txt`）：`https://plex.tv/api/v2/`、
/// `https://app.plex.tv/auth`、`https://discover.provider.plex.tv`。
void main() {
  group('PlexApiClient · 端点与请求形态', () {
    test('createPin：POST /pins?strong=true + Plex 标准头', () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        return http.Response(
            jsonEncode({'id': 42, 'code': 'ABCD', 'authToken': null}), 201);
      });
      final api = PlexApiClient(client: client);

      final pin = await api.createPin();
      expect(pin.id, '42');
      expect(pin.code, 'ABCD');
      expect(pin.authorized, isFalse);

      expect(requests.single.method, 'POST');
      expect(requests.single.url.toString(),
          'https://plex.tv/api/v2/pins?strong=true');
      expect(requests.single.headers['X-Plex-Client-Identifier'],
          'lexinema-plex');
      expect(requests.single.headers['X-Plex-Product'], 'Lexinema');
      expect(requests.single.headers['Accept'], 'application/json');
    });

    test('checkPin：GET /pins/{id}，authToken 出现即已授权', () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        return http.Response(
            jsonEncode({'id': 42, 'code': 'ABCD', 'authToken': 'tok-1'}), 200);
      });
      final api = PlexApiClient(client: client);

      final pin = await api.checkPin('42');
      expect(pin.authToken, 'tok-1');
      expect(pin.authorized, isTrue);
      expect(requests.single.method, 'GET');
      expect(requests.single.url.toString(), 'https://plex.tv/api/v2/pins/42');
    });

    test('authorizationUrl：app.plex.tv/auth#? 带 clientID 与 code', () {
      final api = PlexApiClient(clientIdentifier: 'cid-1');
      final url = api.authorizationUrl('XYZ');
      expect(url, startsWith('https://app.plex.tv/auth#?'));
      expect(url, contains('clientID=cid-1'));
      expect(url, contains('code=XYZ'));
    });

    test('resources：includeHttps/includeRelay，裸数组与 MediaContainer 双形态',
        () async {
      final urls = <Uri>[];
      final headerTokens = <String?>[];
      var call = 0;
      final client = MockClient((request) async {
        call++;
        urls.add(request.url);
        headerTokens.add(request.headers['X-Plex-Token']);
        if (call == 1) {
          return http.Response(
              jsonEncode([
                {
                  'name': 'nas',
                  'clientIdentifier': 'srv-1',
                  'provides': 'server',
                  'accessToken': 'token-A',
                  'connections': [
                    {'uri': 'http://10.0.0.2:32400', 'local': true},
                    {'uri': 'https://nas.example.com:32400'},
                  ],
                },
              ]),
              200);
        }
        // MediaContainer 包裹形态。
        return http.Response(
            jsonEncode({
              'MediaContainer': {
                'Directory': [
                  {'name': 'other', 'provides': 'player'},
                ],
              },
            }),
            200);
      });
      final api = PlexApiClient(client: client);

      final resources = await api.resources('token-A');
      expect(urls.first.toString(),
          'https://plex.tv/api/v2/resources?includeHttps=1&includeRelay=1');
      expect(headerTokens.first, 'token-A', reason: 'token 走 X-Plex-Token 头');
      expect(resources, hasLength(1));
      expect(resources.single.isServer, isTrue);
      expect(resources.single.accessToken, 'token-A');
      // https 优先于 http。
      expect(resources.single.bestConnection!.uri,
          'https://nas.example.com:32400');

      // MediaContainer 形态也解析为列表。
      final players = await api.resources('token-A');
      expect(players.single.provides, 'player');
      expect(players.single.isServer, isFalse);
    });

    test('resources：accessToken 空串按未授权处理', () async {
      final client = MockClient((request) async => http.Response(
          jsonEncode([
            {'name': 'x', 'provides': 'server', 'accessToken': ''},
          ]),
          200));
      final api = PlexApiClient(client: client);
      final resources = await api.resources('t');
      expect(resources.single.accessToken, isNull);
    });

    test('librarySections：X-Plex-Token 走 query，服务器地址归一化', () async {
      Uri? seen;
      final client = MockClient((request) async {
        seen = request.url;
        return http.Response.bytes(
            utf8.encode(jsonEncode({
              'MediaContainer': {
                'Directory': [
                  {'key': '1', 'title': '电影', 'type': 'movie'},
                  {'key': '2', 'title': '剧集', 'type': 'show'},
                ],
              },
            })),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      });
      final api = PlexApiClient(client: client);
      final sections = await api.librarySections(
          'http://10.0.0.2:32400//', 'tk');
      expect(seen.toString(),
          'http://10.0.0.2:32400/library/sections?X-Plex-Token=tk');
      expect(sections.map((s) => s.title), ['电影', '剧集']);
      expect(sections.first.key, '1');
      expect(sections.first.type, 'movie');
    });

    test('sectionItems：Media/Part 提取 partKey + 容器分页参数', () async {
      Uri? seen;
      final client = MockClient((request) async {
        seen = request.url;
        return http.Response(
            jsonEncode({
              'MediaContainer': {
                'Metadata': [
                  {
                    'ratingKey': '100',
                    'title': 'Film',
                    'type': 'movie',
                    'year': 2024,
                    'duration': '7200000',
                    'viewOffset': '600000',
                    'thumb': '/library/metadata/100/thumb',
                    'Media': [
                      {
                        'Part': [
                          {'key': '/library/parts/200/file.mkv'},
                        ],
                      },
                    ],
                  },
                ],
              },
            }),
            200);
      });
      final api = PlexApiClient(client: client);
      final items = await api.sectionItems(
          'http://srv:32400', 'tk', '1',
          start: 50, size: 100);
      expect(seen.toString(),
          'http://srv:32400/library/sections/1/all?X-Plex-Token=tk&X-Plex-Container-Start=50&X-Plex-Container-Size=100');
      expect(items, hasLength(1));
      expect(items.single.ratingKey, '100');
      expect(items.single.partKey, '/library/parts/200/file.mkv');
      expect(items.single.durationMs, 7200000);
      expect(items.single.viewOffsetMs, 600000);
      expect(items.single.hasResume, isTrue);
      expect(items.single.year, 2024);
    });

    test('partUrl：直链带 token', () {
      final api = PlexApiClient();
      expect(
        api.partUrl('http://srv:32400/', '/library/parts/1/f.mkv', 'tk'),
        'http://srv:32400/library/parts/1/f.mkv?X-Plex-Token=tk',
      );
    });

    test('非 2xx 抛 PlexApiException', () async {
      final client = MockClient((request) async =>
          http.Response('{"error": "unauthorized"}', 401));
      final api = PlexApiClient(client: client);
      await expectLater(
        api.resources('bad'),
        throwsA(isA<PlexApiException>().having(
          (e) => e.statusCode, 'statusCode', 401)),
      );
    });

    test('端点契约集合（contractPaths）', () {
      expect(
        PlexApiClient.contractPaths,
        ['/pins', '/pins/{id}', '/resources', '/library/sections',
          '/library/sections/{key}/all'],
      );
      expect(PlexApiClient.plexTvBase, 'https://plex.tv/api/v2/');
      expect(PlexApiClient.authPage, 'https://app.plex.tv/auth');
      expect(PlexApiClient.discoverBase, 'https://discover.provider.plex.tv');
    });
  });

  group('PlexPinAuthService · PIN 流程', () {
    test('begin() 返回 pin 与授权页', () async {
      final client = MockClient((request) async => http.Response(
          jsonEncode({'id': 7, 'code': 'CODE', 'authToken': null}), 201));
      final service = PlexPinAuthService(client: PlexApiClient(client: client));
      final challenge = await service.begin();
      expect(challenge.pin.id, '7');
      expect(challenge.authorizationUrl,
          contains('https://app.plex.tv/auth#?'));
    });

    test('waitForToken 轮询到 token 出现，onPoll 逐次回调', () async {
      var polls = 0;
      final client = MockClient((request) async {
        polls++;
        return http.Response(
            jsonEncode({
              'id': 7,
              'code': 'CODE',
              'authToken': polls >= 3 ? 'tok' : null,
            }),
            200);
      });
      final service = PlexPinAuthService(
        client: PlexApiClient(client: client),
        pollInterval: const Duration(milliseconds: 1),
      );
      await service.begin();
      final pin = await service.waitForToken(
        onPoll: (p) => polls,
      );
      expect(pin.authToken, 'tok');
      expect(polls, 3);
    });

    test('已授权的 pin 直接返回，不再轮询', () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        return http.Response(
            jsonEncode({'id': 1, 'code': 'C', 'authToken': 'ready'}), 200);
      });
      final service = PlexPinAuthService(client: PlexApiClient(client: client));
      await service.begin();
      final pin = await service.waitForToken();
      expect(pin.authToken, 'ready');
      expect(calls, 1, reason: '只有 begin 的 createPin，无轮询请求');
    });

    test('超时抛 TimeoutException', () async {
      final client = MockClient((request) async => http.Response(
          jsonEncode({'id': 1, 'code': 'C', 'authToken': null}), 200));
      final service = PlexPinAuthService(
        client: PlexApiClient(client: client),
        pollInterval: const Duration(milliseconds: 1),
        timeout: const Duration(milliseconds: 30),
      );
      await service.begin();
      await expectLater(
        service.waitForToken(),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('未 begin 就 waitForToken 抛 StateError', () async {
      final service = PlexPinAuthService(
          client: PlexApiClient(client: MockClient((_) async =>
              http.Response('{}', 200))));
      await expectLater(service.waitForToken(), throwsStateError);
    });
  });
}
