import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/models/segment_skip_mode.dart';
import 'package:lexinema/playback/network_speed.dart';
import 'package:lexinema/playback/segments/intro_db_app_client.dart';
import 'package:lexinema/playback/segments/media_segment.dart';
import 'package:lexinema/playback/segments/media_segment_lookup.dart';
import 'package:lexinema/playback/segments/the_intro_db_client.dart';
import 'package:lexinema/services/logging/app_log.dart';
import 'package:lexinema/sources/jellyfin/jellyfin_api_gateway.dart';
import 'package:lexinema/sources/media_segments.dart';

/// P13 片段体系：模型语义、服务器三通道解析、外部两库客户端与编排器
/// （含契约错误日志行），以及网速计量（clearNetworkSpeed 语义）。
void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_segments_test');
  });
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  // 固定「现在」，日志文件名可预测。
  DateTime now() => DateTime.utc(2026, 10, 24, 12, 0, 0);
  AppLog logFor() => AppLog.start(dir, clock: now);
  String logText() =>
      File('${dir.path}/logs/lexinema-2026-10-24.log').readAsStringSync();

  group('SegmentSkipMode', () {
    test('词表与解析：未知值回落「关闭」', () {
      expect(segmentSkipModeFromName('auto'), SegmentSkipMode.auto);
      expect(segmentSkipModeFromName('ask'), SegmentSkipMode.ask);
      expect(segmentSkipModeFromName('never'), SegmentSkipMode.never);
      expect(segmentSkipModeFromName('detect'), SegmentSkipMode.detect);
      expect(segmentSkipModeFromName('nope'), SegmentSkipMode.never);
      expect(segmentSkipModeFromName(null), SegmentSkipMode.never);
      expect(segmentModeWantsExternalLookup(SegmentSkipMode.never), isFalse);
      expect(segmentModeWantsExternalLookup(SegmentSkipMode.ask), isFalse);
      expect(segmentModeWantsExternalLookup(SegmentSkipMode.detect), isTrue);
      expect(segmentModeWantsExternalLookup(SegmentSkipMode.auto), isTrue);
      expect(segmentModeShowsButton(SegmentSkipMode.ask), isTrue);
      expect(segmentModeShowsButton(SegmentSkipMode.detect), isTrue);
      expect(segmentModeShowsButton(SegmentSkipMode.auto), isFalse);
    });
  });

  group('MediaSegment', () {
    test('类型归类：Intro=片头；Credits/Outro=片尾；其余不跳', () {
      const intro = MediaSegment(
          type: 'Intro',
          startMs: 0,
          endMs: 30000,
          origin: MediaSegmentOrigin.server);
      const credits = MediaSegment(
          type: 'Credits',
          startMs: 100000,
          endMs: 120000,
          origin: MediaSegmentOrigin.server);
      const outro = MediaSegment(
          type: 'Outro',
          startMs: 100000,
          endMs: 120000,
          origin: MediaSegmentOrigin.introDb);
      const preview = MediaSegment(
          type: 'Preview',
          startMs: 0,
          endMs: 1000,
          origin: MediaSegmentOrigin.server);
      expect(intro.isIntro, isTrue);
      expect(intro.isCredits, isFalse);
      expect(credits.isCredits, isTrue);
      expect(outro.isCredits, isTrue);
      expect(preview.isSkippable, isFalse);
      expect(intro.containsMs(29999), isTrue);
      expect(intro.containsMs(30000), isFalse);
    });

    test('activeAt / nextAfter', () {
      const result = SegmentQueryResult(segments: [
        MediaSegment(
            type: 'Intro',
            startMs: 1000,
            endMs: 2000,
            origin: MediaSegmentOrigin.server),
        MediaSegment(
            type: 'Credits',
            startMs: 5000,
            endMs: 6000,
            origin: MediaSegmentOrigin.server),
      ]);
      expect(result.activeAt(1500)?.isIntro, isTrue);
      expect(result.activeAt(2500), isNull);
      expect(result.nextAfter(2000)?.isCredits, isTrue);
    });
  });

  group('MediaSegmentsProvider（三通道）', () {
    test('官方 /MediaSegments 优先（ticks → ms），带 includeSegmentTypes', () async {
      final gateway = StubGateway(responders: {
        RegExp('/MediaSegments/'): {
          'items': [
            {
              'Type': 'Intro',
              'StartPositionTicks': 10000000, // 1s
              'EndPositionTicks': 300000000, // 30s
            },
          ],
        },
      });
      final segments = await MediaSegmentsProvider(gateway).fetch('item1');
      expect(segments, hasLength(1));
      expect(segments.first.type, 'Intro');
      expect(segments.first.startMs, 1000);
      expect(segments.first.endMs, 30000);
      expect(
        gateway.requests.any((r) =>
            r.url.path.contains('/MediaSegments/item1') &&
            r.url.queryParameters['includeSegmentTypes']
                    ?.contains('Intro') ==
                true),
        isTrue,
      );
    });

    test('官方无数据 → IntroSkipper 插件（秒边界 + Introduction 别名 + 墓碑丢弃）',
        () async {
      final gateway = StubGateway(responders: {
        RegExp(r'/Episode/.+/Segments$'): [
          {
            'Type': 'Introduction',
            'Start': 2.0,
            'End': 12.5,
            'Suppressed': false,
          },
          {
            'Type': 'Credits',
            'Start': 90.0,
            'End': 100.0,
            'Suppressed': true,
          },
        ],
      });
      final segments = await MediaSegmentsProvider(gateway).fetch('item1');
      expect(segments, hasLength(1));
      expect(segments.first.type, 'Intro');
      expect(segments.first.startMs, 2000);
      expect(segments.first.endMs, 12500);
      expect(
        gateway.requests
            .any((r) => r.url.path.endsWith('/Episode/item1/Segments')),
        isTrue,
      );
    });

    test('两通道都没有 → Emby 标记章节（Intro/Intro End 配对）', () async {
      final gateway = StubGateway(responders: {
        RegExp(r'/Users/[^/]+/Items/[^/]+$'): {
          'Chapters': [
            {'Name': 'Intro', 'StartPositionTicks': 50000000},
            {'Name': 'Intro End', 'StartPositionTicks': 150000000},
          ],
        },
      });
      final segments = await MediaSegmentsProvider(gateway).fetch('item1');
      expect(segments, hasLength(1));
      expect(segments.first.type, 'Intro');
      expect(segments.first.startMs, 5000);
      expect(segments.first.endMs, 15000);
    });

    test('官方 API 500 → 契约错误行，退插件通道', () async {
      final gateway = StubGateway(
        responders: {
          RegExp(r'/Episode/.+/Segments$'): [
            {
              'Type': 'Introduction',
              'Start': 1.0,
              'End': 2.0,
              'Suppressed': false,
            },
          ],
        },
        statusOverrides: {RegExp('/MediaSegments/'): 500},
        log: logFor(),
      );
      final segments = await MediaSegmentsProvider(gateway).fetch('item1');
      expect(segments, hasLength(1));
      expect(logText(), contains('Failed to load server media segments'));
    });

    test('lookupKeys：ProviderIds → 外部查询身份（含时长）', () async {
      final gateway = StubGateway(responders: {
        RegExp(r'/Users/[^/]+/Items/[^/]+$'): {
          'ProviderIds': {'Imdb': 'tt0944947', 'Tmdb': '1399'},
          'RunTimeTicks': 3600000000,
        },
      });
      final keys = await MediaSegmentsProvider(gateway).lookupKeys('item1');
      expect(keys, isNotNull);
      expect(keys!.imdbId, 'tt0944947');
      expect(keys.tmdbId, 1399);
      expect(keys.durationMs, 360000);
      expect(keys.hasAnyId, isTrue);
    });
  });

  group('外部库客户端', () {
    test('TheIntroDB v3 /media：id 优先级 tvdb > tmdb > imdb，四类片段收集', () async {
      final urls = <Uri>[];
      final client = MockClient((request) async {
        urls.add(request.url);
        return http.Response(
            jsonEncode({
              'tvdb_id': 121361,
              'type': 'tv',
              'intro': [
                {'start_ms': 1000, 'end_ms': 2000},
              ],
              'credits': [
                {'start_ms': 3000, 'end_ms': 4000},
              ],
              'recap': <Object>[],
              'preview': [
                {'start_ms': 0, 'end_ms': 0}, // 非法区间丢弃
              ],
            }),
            200);
      });
      final segments = await TheIntroDbClient(client: client).lookup(
        isMovie: false,
        season: 1,
        episode: 2,
        durationMs: 2400000,
        identity: const MediaSegmentLookupIdentity(
            imdbId: 'tt0944947', tmdbId: 1399, tvdbId: 121361),
      );
      expect(urls.single.host, 'api.theintrodb.org');
      expect(urls.single.path, '/v3/media');
      expect(urls.single.queryParameters['tvdb_id'], '121361');
      expect(urls.single.queryParameters['season'], '1');
      expect(urls.single.queryParameters['episode'], '2');
      expect(urls.single.queryParameters['duration_ms'], '2400000');
      expect(segments, hasLength(2));
      expect(segments.first.origin, MediaSegmentOrigin.theIntroDb);
    });

    test('TheIntroDB：只有 imdb 时用 imdb_id；电影不带 season/episode', () async {
      final urls = <Uri>[];
      final client = MockClient((request) async {
        urls.add(request.url);
        return http.Response(jsonEncode({}), 200);
      });
      await TheIntroDbClient(client: client).lookup(
        isMovie: true,
        season: null,
        episode: null,
        durationMs: null,
        identity: const MediaSegmentLookupIdentity(imdbId: 'tt0111161'),
      );
      expect(urls.single.queryParameters['imdb_id'], 'tt0111161');
      expect(urls.single.queryParameters.containsKey('season'), isFalse);
    });

    test('IntroDB.app /segments：imdb 必填，outro/post_credits 归片尾', () async {
      final urls = <Uri>[];
      final client = MockClient((request) async {
        urls.add(request.url);
        return http.Response(
            jsonEncode({
              'imdb_id': 'tt0903747',
              'media_type': 'tv',
              'intro': {
                'start_ms': 1000,
                'end_ms': 2000,
                'confidence': 0.9,
                'submission_count': 3,
              },
              'recap': null,
              'outro': {'start_ms': 5000, 'end_ms': 6000},
              'post_credits': null,
            }),
            200);
      });
      final segments = await IntroDbAppClient(client: client).lookup(
        isMovie: false,
        season: 1,
        episode: 1,
        identity: const MediaSegmentLookupIdentity(imdbId: 'tt0903747'),
      );
      expect(urls.single.host, 'api.introdb.app');
      expect(urls.single.path, '/segments');
      expect(urls.single.queryParameters['imdb_id'], 'tt0903747');
      expect(segments.map((s) => s.type), ['Intro', 'Outro']);
      expect(segments.every((s) => s.origin == MediaSegmentOrigin.introDb),
          isTrue);
    });

    test('IntroDB.app：无 imdb 身份直接空手而归（不发请求）', () async {
      var called = false;
      final client = MockClient((request) async {
        called = true;
        return http.Response('{}', 200);
      });
      final segments = await IntroDbAppClient(client: client).lookup(
        isMovie: true,
        season: null,
        episode: null,
        identity: const MediaSegmentLookupIdentity(tmdbId: 42),
      );
      expect(called, isFalse);
      expect(segments, isEmpty);
    });
  });

  group('MediaSegmentLookup（编排）', () {
    test('服务器优先；无片段且允许外部时走外部库；会话内缓存', () async {
      final lookup = MediaSegmentLookup(
        server: _FakeServer(
          segments: () => <MediaSegment>[],
          identity: () =>
              const MediaSegmentLookupIdentity(imdbId: 'tt0903747'),
        ),
        client: MockClient((request) async {
          if (request.url.host == 'api.theintrodb.org') {
            return http.Response(
                jsonEncode({
                  'intro': [
                    {'start_ms': 1000, 'end_ms': 2000},
                  ],
                }),
                200);
          }
          return http.Response('not found', 404);
        }),
      );
      final result = await lookup.lookup(
        signature: 'sig-1',
        sourceId: 'emby-0',
        remoteItemId: 'item-1',
        isMovie: false,
        season: 1,
        episode: 1,
        allowExternal: true,
      );
      expect(result.segments, hasLength(1));
      expect(result.externalLookedUp, isTrue);
      // 会话缓存命中：同签名第二次查询直接复用（结果一致）。
      final second = await lookup.lookup(
        signature: 'sig-1',
        sourceId: 'emby-0',
        remoteItemId: 'item-1',
        isMovie: false,
        season: 1,
        episode: 1,
        allowExternal: true,
      );
      expect(second.segments, hasLength(1));
      expect(second.externalLookedUp, isTrue);
    });

    test('服务器已有可跳片段时不做外部查询', () async {
      var externalCalled = false;
      final lookup = MediaSegmentLookup(
        server: _FakeServer(
          segments: () => [
            const MediaSegment(
                type: 'Intro',
                startMs: 0,
                endMs: 1000,
                origin: MediaSegmentOrigin.server),
          ],
          identity: () {
            externalCalled = true;
            return const MediaSegmentLookupIdentity(imdbId: 'tt0903747');
          },
        ),
        client: MockClient((request) async => http.Response('{}', 200)),
      );
      final result = await lookup.lookup(
        signature: 'sig-2',
        sourceId: 'emby-0',
        remoteItemId: 'item-2',
        isMovie: false,
        season: 1,
        episode: 1,
        allowExternal: true,
      );
      expect(result.segments, hasLength(1));
      expect(result.externalLookedUp, isFalse);
      expect(externalCalled, isFalse);
    });

    test('服务器失败落契约行；外部失败落契约行', () async {
      final failingServer = MediaSegmentLookup(
        server: _FakeServer(throwOnFetch: true),
        log: logFor(),
      );
      await failingServer.lookup(
        signature: 'sig-3',
        sourceId: 'emby-0',
        remoteItemId: 'item-3',
        isMovie: true,
        season: null,
        episode: null,
        allowExternal: false,
      );
      expect(logText(), contains('Failed to load server media segments'));

      final failingExternal = MediaSegmentLookup(
        server: _FakeServer(
          segments: () => <MediaSegment>[],
          identity: () =>
              const MediaSegmentLookupIdentity(imdbId: 'tt0903747'),
        ),
        log: logFor(),
        client: MockClient((request) async => throw StateError('offline')),
      );
      final result = await failingExternal.lookup(
        signature: 'sig-4',
        sourceId: 'emby-0',
        remoteItemId: 'item-4',
        isMovie: false,
        season: 1,
        episode: 1,
        allowExternal: true,
      );
      expect(result.segments, isEmpty);
      expect(logText(),
          contains('Failed to look up external media segments'));
    });
  });

  group('NetworkSpeed（网速显示）', () {
    test('滑动窗口平均与清零（clearNetworkSpeed 语义）', () {
      final speed = NetworkSpeed();
      speed.add(1024);
      speed.add(2048);
      expect(speed.bytesPerSecond, closeTo(1536, 0.1));
      speed.clear();
      expect(speed.bytesPerSecond, 0);
      expect(speed.format(), '0 B/s');
    });

    test('窗口长度截断（默认 5 个采样）', () {
      final speed = NetworkSpeed(windowSize: 3);
      for (final value in [100.0, 200.0, 300.0, 400.0]) {
        speed.add(value);
      }
      expect(speed.bytesPerSecond, closeTo(300, 0.1));
    });

    test('格式化：B/KB/MB 分档；负值/NaN 归零', () {
      expect(NetworkSpeed.formatBytesPerSecond(512), '512 B/s');
      expect(NetworkSpeed.formatBytesPerSecond(2048), '2.00 KB/s');
      expect(
          NetworkSpeed.formatBytesPerSecond(1024 * 1024 * 12.34), '12.3 MB/s');
      expect(NetworkSpeed.formatBytesPerSecond(-5), '0 B/s');
      expect(NetworkSpeed.formatBytesPerSecond(double.nan), '0 B/s');
    });
  });
}

// ───────────────────────── 测试基建 ─────────────────────────

/// 伪 Jellyfin 网关：按路径正则路由响应；记录全部请求。
class StubGateway extends JellyfinApiGateway {
  StubGateway({
    this.responders = const {},
    this.statusOverrides = const {},
    super.log,
  })  : requests = [],
        super(
          baseUrl: 'http://stub:8096',
          sourceId: 'emby-0',
        ) {
    client = MockClient(_handle);
    session = const JellyfinSession(
      accessToken: 'token-1',
      userId: 'user-1',
      userName: 'tester',
      isAdministrator: false,
    );
  }

  /// 路径正则 → 响应体（JSON 编码）。
  final Map<Pattern, Object> responders;

  /// 路径正则 → 强制状态码（测错误路径）。
  final Map<Pattern, int> statusOverrides;
  final List<http.BaseRequest> requests;

  static http.Response _unhandled(http.Request request) =>
      http.Response('not found', 404);

  Future<http.Response> _handle(http.Request request) async {
    requests.add(request);
    for (final entry in statusOverrides.entries) {
      if (entry.key.allMatches(request.url.path).isNotEmpty) {
        return http.Response('boom', entry.value);
      }
    }
    for (final entry in responders.entries) {
      if (entry.key.allMatches(request.url.path).isNotEmpty) {
        return http.Response(jsonEncode(entry.value), 200,
            headers: {'content-type': 'application/json'});
      }
    }
    return _unhandled(request);
  }
}

class _FakeServer implements ServerSegmentsFetcher {
  _FakeServer({
    List<MediaSegment> Function()? segments,
    MediaSegmentLookupIdentity Function()? identity,
    this.throwOnFetch = false,
  })  : _segments = segments,
        _identity = identity;

  final List<MediaSegment> Function()? _segments;
  final MediaSegmentLookupIdentity Function()? _identity;
  final bool throwOnFetch;

  @override
  Future<List<MediaSegment>> fetch({
    required String sourceId,
    required String itemId,
  }) async {
    if (throwOnFetch) throw StateError('down');
    return _segments?.call() ?? const [];
  }

  @override
  Future<MediaSegmentLookupIdentity?> identity({
    required String sourceId,
    required String itemId,
  }) async =>
      _identity?.call();
}
