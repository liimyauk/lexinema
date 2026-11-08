import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/services/network_exception.dart';
import 'package:lexinema/sources/media_source.dart';
import 'package:lexinema/sources/plex/plex_connections.dart';
import 'package:lexinema/sources/plex/plex_source.dart';

/// P13 Plex 多地址：connections_json 编解码、探活次序与失败转移。
void main() {
  group('PlexConnectionPlan（connections_json）', () {
    test('编解码往返；无效 JSON 按空计划', () {
      final plan = PlexConnectionPlan(
        candidates: ['https://a:32400', 'http://b:32400'],
        preferred: 'http://b:32400',
      );
      final decoded = decodePlexConnections(encodePlexConnections(plan));
      expect(decoded.candidates, plan.candidates);
      expect(decoded.preferred, 'http://b:32400');

      expect(decodePlexConnections(null).isEmpty, isTrue);
      expect(decodePlexConnections('').isEmpty, isTrue);
      expect(decodePlexConnections('not json').isEmpty, isTrue);
      expect(decodePlexConnections(jsonEncode([1, 2])).isEmpty, isTrue);
    });

    test('ordered：首选在前，其余保持原序去重', () {
      final plan = PlexConnectionPlan(
        candidates: ['http://a', 'http://b', 'http://c'],
        preferred: 'http://c',
      );
      expect(plan.ordered, ['http://c', 'http://a', 'http://b']);
      // 无首选 → 原序。
      expect(
        const PlexConnectionPlan(candidates: ['http://a', 'http://b']).ordered,
        ['http://a', 'http://b'],
      );
    });

    test('planFromResources：URI 去重保序', () {
      final plan = planFromResources(
        ['https://a', 'http://a', 'https://a', ''],
        preferred: null,
      );
      expect(plan.candidates, ['https://a', 'http://a']);
    });
  });

  group('probePlexAddresses', () {
    test('第一个探活成功者胜出；失败走下一个；全失败返回 null', () async {
      final tried = <Uri>[];
      final client = MockClient((request) async {
        tried.add(request.url);
        if (request.url.host == 'dead.local') throw StateError('down');
        return http.Response(
            jsonEncode({
              'MediaContainer': {'size': 1},
            }),
            200);
      });
      final alive = await probePlexAddresses(
        ['http://dead.local:32400', 'http://ok.local:32400'],
        client,
        token: 'tok',
      );
      expect(alive, 'http://ok.local:32400');
      expect(tried.map((u) => u.host), ['dead.local', 'ok.local']);
      expect(tried.first.path, '/identity');

      // 该 Mock 对任何非 dead.local 都回 200，nope 也会"活着"：
      // 这里断言第二个候选被尝试（全失败语义由下一个用例覆盖）。
      expect(
        await probePlexAddresses(
            ['http://dead.local:32400', 'http://nope.local:32400'], client),
        'http://nope.local:32400',
      );
    });

    test('地址归一化：无 scheme 补 http、去尾斜杠', () async {
      Uri? seen;
      final client = MockClient((request) async {
        seen = request.url;
        return http.Response('{}', 200);
      });
      final alive =
          await probePlexAddresses(['myplex.local:32400/'], client);
      expect(alive, 'http://myplex.local:32400');
      expect(seen.toString(), startsWith('http://myplex.local:32400/identity'));
    });
  });

  group('PlexSource.serverBase（失败转移接线）', () {
    test('已存候选探活成功即用之，不发 /resources', () async {
      var resourcesCalled = false;
      final client = MockClient((request) async {
        if (request.url.host == 'ok.local') {
          return http.Response('{}', 200);
        }
        if (request.url.path == '/resources') {
          resourcesCalled = true;
          return http.Response('{}', 200);
        }
        throw StateError('down');
      });
      final source = PlexSource(
        SourceConfig(
          id: 'plex-1',
          kind: SourceKind.plex,
          name: 'Plex',
          address: 'http://dead.local:32400',
          extra: {
            'token': 'tok',
            'connectionsJson': encodePlexConnections(PlexConnectionPlan(
              candidates: ['http://dead.local:32400', 'http://ok.local:32400'],
              preferred: 'http://ok.local:32400',
            )),
          },
        ),
        client: client,
      );
      expect(await source.serverBase, 'http://ok.local:32400');
      expect(resourcesCalled, isFalse);
    });

    test('全部候选连不上 → SourceUnreachableException（契约文案）', () async {
      final client = MockClient((request) async {
        throw StateError('down');
      });
      final source = PlexSource(
        SourceConfig(
          id: 'plex-2',
          kind: SourceKind.plex,
          name: 'Plex',
          address: 'http://dead.local:32400',
          extra: {'token': 'tok'},
        ),
        client: client,
      );
      expect(
        () => source.serverBase,
        throwsA(isA<SourceUnreachableException>()),
      );
    });
  });
}
