import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/models/queue_item.dart';
import 'package:lexinema/playback/playback_reporter.dart';
import 'package:lexinema/sources/emby_source.dart';
import 'package:lexinema/sources/ftp_source.dart';
import 'package:lexinema/sources/media_source.dart';

/// 记录路径+body 的 MockClient 工厂;登录请求返回固定 token。
class RecordingClient {
  final paths = <String>[];
  final bodies = <Map<String, dynamic>>[];

  http.Client build() => MockClient((req) async {
        if (req.url.path.endsWith('AuthenticateByName')) {
          return http.Response(
              jsonEncode({'AccessToken': 'T0K', 'User': {'Id': 'U1'}}), 200);
        }
        paths.add(req.url.path);
        bodies.add(req.body.isEmpty ? {} : jsonDecode(req.body) as Map<String, dynamic>);
        return http.Response('', 204);
      });

  EmbySource source() => EmbySource(SourceConfig(
        id: 'srv1',
        kind: SourceKind.emby,
        name: '测试服',
        address: 'http://srv:8096',
        username: 'u',
        password: 'p',
      ))..client = build();
}

void main() {
  group('PlaybackReporter(Emby/Jellyfin /Sessions/Playing*)', () {
    test('tryCreate 仅接受 Emby 源 + 非空 remoteItemId', () {
      final emby = RecordingClient().source();
      expect(PlaybackReporter.tryCreate(emby, 'ITEM'), isNotNull);
      expect(PlaybackReporter.tryCreate(emby, ''), isNull);
      final ftp = FtpSource(SourceConfig(
        id: 'f',
        kind: SourceKind.ftp,
        name: 'ftp',
        address: 'ftp://x',
      ));
      expect(PlaybackReporter.tryCreate(ftp, 'ITEM'), isNull);
    });

    test('节流:10 秒内心跳只发一次;暂停切换立即发', () async {
      final rec = RecordingClient();
      final src = rec.source();
      final rep = PlaybackReporter.tryCreate(src, 'ITEM1')!;
      await rep.start();

      rep.tick(position: const Duration(seconds: 5), duration: const Duration(minutes: 10), paused: false);
      await rep.idle;
      rep.tick(position: const Duration(seconds: 6), duration: const Duration(minutes: 10), paused: false);
      await rep.idle;
      // 同一墙钟毫秒内(远小于 10s):被节流,只有 start + 1 次 progress
      expect(rec.paths.where((p) => p.endsWith('/Progress')), hasLength(1));

      rep.tick(position: const Duration(seconds: 7), duration: const Duration(minutes: 10), paused: true);
      await rep.idle;
      // 暂停切换:立即再发一次
      expect(rec.paths.where((p) => p.endsWith('/Progress')), hasLength(2));

      await rep.stop(position: const Duration(seconds: 42));
      expect(rec.paths, [
        '/Sessions/Playing',
        '/Sessions/Playing/Progress',
        '/Sessions/Playing/Progress',
        '/Sessions/Playing/Stopped',
      ]);
      expect(rec.bodies[0]['ItemId'], 'ITEM1');
      expect(rec.bodies[1]['PositionTicks'], 5 * 1000 * 10000);
      expect(rec.bodies[1]['RunTimeTicks'], 10 * 60 * 1000 * 10000);
      expect(rec.bodies[1]['IsPaused'], false);
      expect(rec.bodies[2]['IsPaused'], true);
      expect(rec.bodies[3]['PositionTicks'], 42 * 1000 * 10000);
    });

    test('QueueItem 溯源字段进 JSON', () {
      final it = QueueItem(
        key: 'srv1:IT',
        title: '电影',
        target: StreamTarget(url: 'http://x/v'),
        sourceId: 'srv1',
        remoteItemId: 'IT',
      );
      final back = QueueItem.fromJson(
          (jsonDecode(jsonEncode(it.toJson())) as Map).cast<String, dynamic>());
      expect(back.sourceId, 'srv1');
      expect(back.remoteItemId, 'IT');
    });
  });
}
