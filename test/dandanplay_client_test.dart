import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/danmaku/dandanplay_client.dart';

/// dandanplay 客户端（1.2.0 `dandanplay_client.dart`）：match/comment 两端点、
/// API 基址可配置（settings.danmaku.apis）、失败落契约日志与异常。
void main() {
  test('match：POST /api/v2/match，fileNameOnly 模式，解析 matches', () async {
    final requests = <http.Request>[];
    final client = DandanplayClient(
      client: MockClient((req) async {
        requests.add(req);
        return http.Response(
          jsonEncode({
            'isMatched': true,
            'matches': [
              {
                'episodeId': 114514,
                'animeTitle': '某番',
                'episodeTitle': '第1话 起始',
              },
              {'episodeId': 0}, // 无效条目跳过
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    final matches = await client.match('某番 S01E01.mp4');
    expect(requests.single.method, 'POST');
    expect(requests.single.url.toString(),
        'https://api.dandanplay.net/api/v2/match');
    final body = jsonDecode(requests.single.body) as Map<String, dynamic>;
    expect(body['fileName'], '某番 S01E01.mp4');
    expect(body['matchMode'], 'fileNameOnly');
    expect(matches.single.episodeId, 114514);
    expect(matches.single.label, '某番 · 第1话 起始');
  });

  test('comments：GET /api/v2/comment/{id} 带 withRelated/chConvert，p 段解析排序',
      () async {
    final requests = <http.Request>[];
    final client = DandanplayClient(
      client: MockClient((req) async {
        requests.add(req);
        return http.Response(
          jsonEncode({
            'count': 2,
            'comments': [
              {'cid': '2', 'p': '9.0,1,16777215,[x]', 'm': '第二条'},
              {'cid': '1', 'p': '1.5,5,16711680,[x]', 'm': '第一条'},
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    final comments = await client.comments(114514, chConvert: 1);
    expect(requests.single.url.path, '/api/v2/comment/114514');
    expect(requests.single.url.queryParameters['withRelated'], 'true');
    expect(requests.single.url.queryParameters['chConvert'], '1');
    expect(comments.first.time.inMilliseconds, 1500);
    expect(comments.first.isTop, isTrue);
    expect(comments.last.text, '第二条');
  });

  test('API 基址取 settings.danmaku.apis 的自定义源（去尾斜杠）', () async {
    final client = DandanplayClient(
      apiBase: 'http://10.0.0.8:9321/',
      client: MockClient((req) async => http.Response(
            jsonEncode({'matches': []}),
            200,
            headers: {'content-type': 'application/json'},
          )),
    );
    await client.match('x.mp4');
    // 自建源不抛异常即可；基址归一由 default 分支覆盖。
    expect(client.apiBase, 'http://10.0.0.8:9321');
  });

  test('非 200 → DandanplayException（日志落 Failed to load danmaku）', () async {
    final client = DandanplayClient(
      client: MockClient((req) async => http.Response('no', 500)),
    );
    await expectLater(client.match('x.mp4'), throwsA(isA<DandanplayException>()));
    await expectLater(
        client.comments(1), throwsA(isA<DandanplayException>()));
  });
}
