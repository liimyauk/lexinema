import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/db/external_subtitles_repository.dart';
import 'package:lexinema/playback/cache/block_store.dart';
import 'package:lexinema/playback/cache/byte_ranges.dart';
import 'package:lexinema/playback/cache/media_cache_server.dart';
import 'package:lexinema/playback/cache/playback_cache.dart';
import 'package:lexinema/sources/jellyfin/jellyfin_api_gateway.dart';
import 'package:lexinema/subtitles/subtitle_parsers.dart';

/// P13 收尾：远端外挂字幕经播放缓存读取链路（1.1.1 `downloadRemoteSubtitle`
/// 面）——DeliveryUrl 解析、缓存字节读取、SRT 解析与契约登记形态。
void main() {
  late Directory dir;
  late HttpServer upstream;
  late MediaCacheServer server;
  late PlaybackCache cache;
  const srtText = '1\n00:00:01,000 --> 00:00:02,000\nHello cache\n\n'
      '2\n00:00:03,000 --> 00:00:04,000\nSecond line\n';

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('lexinema_remote_sub_test');
    upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final payload = Uint8List.fromList(utf8.encode(srtText));
    upstream.listen((req) async {
      final range = ByteRange.parse(req.headers.value(HttpHeaders.rangeHeader));
      final resolved = range?.resolve(payload.length);
      final start = resolved?.start ?? 0;
      final end = resolved?.end ?? payload.length - 1;
      req.response.statusCode = range == null ? 200 : 206;
      req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (range != null) {
        req.response.headers.set(HttpHeaders.contentRangeHeader,
            ByteRange.contentRange(start, end, payload.length));
      }
      req.response.contentLength = end - start + 1;
      if (req.method != 'HEAD') {
        req.response.add(payload.sublist(start, end + 1));
      }
      await req.response.close();
    });
    server = MediaCacheServer(
      store: BlockStore(directory: Directory('${dir.path}/playbackCache')),
    );
    await server.start();
    cache = PlaybackCache(server: server);
    await cache.configure(dir);
  });

  tearDown(() async {
    await cache.stop();
    await server.stop();
    await upstream.close(force: true);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('gateway.externalSubtitleStreams', () {
    test('提取 IsExternal 字幕流（含 DeliveryUrl），直连补 api_key', () async {
      final urls = <Uri>[];
      final gateway = JellyfinApiGateway(
        baseUrl: 'http://stub:8096',
        sourceId: 'emby-0',
        client: MockClient((request) async {
          urls.add(request.url);
          return http.Response(
              jsonEncode({
                'MediaSources': [
                  {
                    'Id': 'ms-1',
                    'MediaStreams': [
                      {
                        'Index': 2,
                        'Type': 'Subtitle',
                        'IsExternal': true,
                        'Language': 'eng',
                        'DisplayTitle': 'English (SRT)',
                        'DeliveryUrl':
                            '/Videos/item-1/ms-1/Subtitles/2/0/Stream.srt',
                      },
                      {
                        'Index': 3,
                        'Type': 'Subtitle',
                        'IsExternal': false, // 内封轨不算
                      },
                      {
                        'Index': 4,
                        'Type': 'Video',
                      },
                    ],
                  },
                ],
              }),
              200);
        }),
      );
      gateway.session = const JellyfinSession(
        accessToken: 'tok',
        userId: 'u1',
        userName: 'tester',
        isAdministrator: false,
      );
      final streams =
          await gateway.externalSubtitleStreams('item-1');
      expect(streams, hasLength(1));
      expect(streams.first['Index'], 2);
      expect(streams.first['Language'], 'eng');
      expect(streams.first['MediaSourceId'], 'ms-1');
      expect(urls.single.queryParameters['Fields'], 'MediaStreams');
      expect(urls.single.queryParameters['api_key'], 'tok');

      final delivery = gateway.deliveryUrl(streams.first);
      expect(delivery,
          'http://stub:8096/Videos/item-1/ms-1/Subtitles/2/0/Stream.srt?api_key=tok');
    });
  });

  group('PlaybackCache.fetchThroughCache', () {
    test('经块存储取回远端字幕字节，块落盘可复用', () async {
      final upstreamUrl =
          'http://127.0.0.1:${upstream.port}/subs.srt';
      final bytes = await cache.fetchThroughCache(upstreamUrl);
      expect(bytes, isNotNull);
      expect(utf8.decode(bytes!), contains('Hello cache'));
      // 尾块已落盘（不足 4MiB 的文件也缓存——media 路由的整文件语义）。
      expect(await server.store.blockCount(), greaterThanOrEqualTo(1));
      // 二次读取命中缓存（上游关掉也能拿到）。
      await upstream.close(force: true);
      final again = await cache.fetchThroughCache(upstreamUrl);
      expect(utf8.decode(again!), contains('Second line'));
    });

    test('解析出的 cues 与登记形态', () async {
      final bytes = await cache.fetchThroughCache(
          'http://127.0.0.1:${upstream.port}/Stream.srt');
      final cues = parseSubtitleFile('Stream.srt', utf8.decode(bytes!));
      expect(cues, hasLength(2));
      expect(cues.first.text, 'Hello cache');
      // 登记形态：origin=remote、path=DeliveryUrl。
      expect(ExternalSubtitlesRepository.originRemote, 'remote');
    });
  });
}
