import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/services/logging/app_log.dart';
import 'package:lexinema/services/media_server_clients.dart';
import 'package:lexinema/services/network_exception.dart';
import 'package:lexinema/services/stale_connection_retry_client.dart';

/// P2 HTTP 客户端链：陈旧连接重试 + 脱敏请求日志 + 装配顺序。
void main() {
  late Directory dir;
  final clock = DateTime(2026, 10, 16, 9, 0, 0, 0);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_http_test');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  String logText() =>
      File('${dir.path}/logs/lexinema-2026-10-16.log').readAsStringSync();

  group('isStaleConnectionError', () {
    test('命中「连接被对端关闭」这一族', () {
      expect(
        isStaleConnectionError(http.ClientException(
            'Connection closed before full header was received')),
        isTrue,
      );
      expect(isStaleConnectionError(const SocketException('Broken pipe')), isTrue);
      expect(
        isStaleConnectionError(const SocketException('Connection reset by peer')),
        isTrue,
      );
    });

    test('不误伤 DNS/超时/业务错误', () {
      expect(isStaleConnectionError(const SocketException('Failed host lookup')),
          isFalse);
      expect(isStaleConnectionError(TimeoutException('Connection timed out')),
          isFalse);
      expect(isStaleConnectionError(StateError('boom')), isFalse);
    });
  });

  group('StaleConnectionRetryClient', () {
    test('陈旧连接失败后重试一次即成功', () async {
      var calls = 0;
      final client = StaleConnectionRetryClient(
        clientFactory: () => MockClient((request) async {
          calls++;
          if (calls == 1) {
            throw http.ClientException(
                'Connection closed before full header was received');
          }
          return http.Response('ok', 200);
        }),
      );
      final res = await client
          .post(Uri.parse('http://srv/Users/AuthenticateByName'), body: 'x');
      expect(res.statusCode, 200);
      expect(calls, 2);
      client.close();
    });

    test('非陈旧错误不重试', () async {
      var calls = 0;
      final client = StaleConnectionRetryClient(
        clientFactory: () => MockClient((request) async {
          calls++;
          throw http.ClientException('Something else broke');
        }),
      );
      await expectLater(
        client.post(Uri.parse('http://srv/x'), body: 'x'),
        throwsA(isA<http.ClientException>()),
      );
      expect(calls, 1);
      client.close();
    });

    test('重试时 body 可重放（同一 payload 发两次）', () async {
      final bodies = <String>[];
      var calls = 0;
      final client = StaleConnectionRetryClient(
        clientFactory: () => MockClient((request) async {
          calls++;
          bodies.add(request.body);
          if (calls == 1) {
            throw http.ClientException('Connection reset by peer');
          }
          return http.Response('ok', 200);
        }),
      );
      await client.post(Uri.parse('http://srv/y'), body: '{"a":1}');
      expect(bodies, ['{"a":1}', '{"a":1}']);
      client.close();
    });
  });

  group('LoggedHttpClient（经 MediaServerClients 装配）', () {
    test('落一行 source=<id> METHOD path STATUS (N ms)，并脱敏查询串', () async {
      final log = AppLog.start(dir, clock: () => clock);
      final clients = MediaServerClients(log: log);
      final client = clients.create(
        subsystem: AppLog.source('jellyfin'),
        prefix: 'source=1 ',
        transport: () => MockClient((request) async => http.Response('', 200)),
      );
      await client.post(Uri.parse(
          'http://srv:8096/Users/AuthenticateByName?api_key=SECRET'));
      await log.flush();

      final text = logText();
      expect(text, contains('[lexinema.source.jellyfin] source=1 '
          'POST Users/AuthenticateByName?api_key=*** 200'));
      // 凭据不得落盘
      expect(text, isNot(contains('SECRET')));
    });

    test('失败落 WARN 且带 error=', () async {
      final log = AppLog.start(dir, clock: () => clock);
      final clients = MediaServerClients(log: log);
      final client = clients.create(
        subsystem: AppLog.source('plex'),
        prefix: 'source=7 ',
        transport: () => MockClient((request) async {
          throw http.ClientException('nope');
        }),
      );
      await expectLater(
        client.get(Uri.parse('http://plex.tv/api/v2/resources')),
        throwsA(isA<http.ClientException>()),
      );
      await log.flush();
      expect(logText(), contains('WARN  [lexinema.source.plex] source=7 '
          'GET api/v2/resources failed'));
    });
  });

  group('network_exception 文案', () {
    test('源不可达用契约文案', () {
      expect(
        const SourceUnreachableException('connection refused').toString(),
        startsWith('Could not reach the source. Check the address and your network.'),
      );
    });

    test('会话建立失败用 Failed to establish session with 前缀', () {
      expect(
        const SessionEstablishException('srv').toString(),
        'Failed to establish session with srv',
      );
    });
  });
}
