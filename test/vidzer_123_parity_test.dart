import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/models/app_settings.dart';
import 'package:lexinema/playback/mpv_cache.dart';
import 'package:lexinema/playback/mpv_configuration.dart';
import 'package:lexinema/services/settings_store.dart';
import 'package:lexinema/sources/jellyfin/jellyfin_api_gateway.dart';
import 'package:lexinema/sources/jellyfin/jellyfin_emby_source.dart';
import 'package:lexinema/sources/media_source.dart';
import 'package:lexinema/state/app_state.dart';
import 'package:lexinema/ui/sources_screen.dart';
import 'package:lexinema/ui/widgets/cached_remote_image.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('v1.2.3 Emby Continue Watching & Next Up deduplication', () {
    test('deduplicateNextUp removes duplicate item IDs and series IDs', () {
      const resume = [
        CatalogItem(
          id: 'ep-1',
          title: 'Show A · S01E01',
          streamRef: 'http://x/1',
          type: 'Episode',
          seriesId: 'series-a',
        ),
        CatalogItem(
          id: 'movie-1',
          title: 'Movie B',
          streamRef: 'http://x/2',
          type: 'Movie',
        ),
      ];
      const nextUp = [
        CatalogItem(
          id: 'ep-1',
          title: 'Show A · S01E01',
          streamRef: 'http://x/1',
          type: 'Episode',
          seriesId: 'series-a',
        ),
        CatalogItem(
          id: 'ep-2',
          title: 'Show A · S01E02',
          streamRef: 'http://x/3',
          type: 'Episode',
          seriesId: 'series-a',
        ),
        CatalogItem(
          id: 'ep-9',
          title: 'Show C · S01E01',
          streamRef: 'http://x/9',
          type: 'Episode',
          seriesId: 'series-c',
        ),
      ];

      final deduped = JellyfinEmbySource.deduplicateNextUp(resume, nextUp);
      expect(deduped.map((e) => e.id).toList(), ['ep-9']);
    });
  });

  group('v1.2.2 Emby official headers, strm direct play & multi-version', () {
    test('Emby gateway sends official Emby web headers and resolves strm direct URL', () {
      final gw = JellyfinApiGateway(
        baseUrl: 'http://emby.local:8096',
        sourceId: 'src-1',
        isEmby: true,
      );
      gw.session = const JellyfinSession(
        accessToken: 'tok-123',
        userId: 'u-1',
        userName: 'tester',
        isAdministrator: false,
      );

      final headers = gw.authHeaders;
      expect(headers['X-Emby-Client'], 'Lexinema');
      expect(headers['X-Emby-Token'], 'tok-123');
      expect(headers['X-Emby-Authorization'], contains('Token="tok-123"'));

      final item = JellyfinApiGateway.itemFromJson({
        'Id': 'item-1',
        'Name': 'Cloud Movie',
        'Type': 'Movie',
        'MediaSources': [
          {
            'Id': 'ms-1',
            'Name': '4K Cloud',
            'Path': 'https://cdn.example.com/movie.mkv?sign=abc',
            'Protocol': 'Http',
            'IsRemote': true,
            'Container': 'mkv',
            'MediaStreams': [
              {'Type': 'Video', 'Codec': 'hevc', 'Width': 3840, 'Height': 2160},
            ],
          },
          {
            'Id': 'ms-2',
            'Name': '1080p Local',
            'Path': '/media/movie-1080p.mp4',
            'Protocol': 'File',
            'IsRemote': false,
            'Container': 'mp4',
            'MediaStreams': [
              {'Type': 'Video', 'Codec': 'h264', 'Width': 1920, 'Height': 1080},
            ],
          },
        ],
      });

      expect(item.mediaSources.length, 2);
      expect(
        gw.streamUrl(item.id, mediaSource: item.mediaSources[0]),
        'https://cdn.example.com/movie.mkv?sign=abc',
      );
      expect(
        gw.streamUrl(item.id, mediaSource: item.mediaSources[1]),
        contains('MediaSourceId=ms-2'),
      );
    });

    test('hideFromResume posts HideFromResume and falls back on 404', () async {
      final calls = <String>[];
      final client = MockClient((req) async {
        calls.add('${req.method} ${req.url.path}');
        if (req.url.path.endsWith('/HideFromResume')) {
          return http.Response('', 404);
        }
        return http.Response('', 204);
      });
      final gw = JellyfinApiGateway(
        baseUrl: 'http://emby.local:8096',
        sourceId: 's1',
        client: client,
      )..session = const JellyfinSession(
          accessToken: 'tok',
          userId: 'u1',
          userName: 'u',
          isAdministrator: false,
        );

      await gw.hideFromResume('item-9');
      expect(calls, [
        'POST /Users/u1/Items/item-9/HideFromResume',
        'POST /Sessions/Playing/Stopped',
      ]);
    });
  });

  group('v1.2.1 Auth failure no rapid retry & LAN-only WebSocket', () {
    test('ensureLogin does not hammer server once needsReauth is set', () async {
      var authAttempts = 0;
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/AuthenticateByName')) {
          authAttempts++;
          return http.Response('Unauthorized', 401);
        }
        return http.Response(jsonEncode({'Items': []}), 200);
      });

      final src = JellyfinEmbySource(
        SourceConfig(
          id: 'emby-1',
          kind: SourceKind.emby,
          name: 'Emby',
          address: 'http://10.0.0.6:8096',
          username: 'u',
          password: 'bad',
        ),
        client: client,
      );

      await expectLater(src.ensureLogin(), throwsA(isA<JellyfinAuthException>()));
      expect(src.needsReauth, isTrue);
      expect(authAttempts, 1);

      // Second call without force should fail immediately without hitting server.
      await expectLater(src.ensureLogin(), throwsA(isA<JellyfinAuthException>()));
      expect(authAttempts, 1);
    });

    test('isLanServerUrl distinguishes LAN vs public servers', () {
      expect(AppState.isLanServerUrl('http://192.168.1.10:8096'), isTrue);
      expect(AppState.isLanServerUrl('http://10.0.0.6:8096'), isTrue);
      expect(AppState.isLanServerUrl('http://172.16.5.2:8096'), isTrue);
      expect(AppState.isLanServerUrl('http://localhost:8096'), isTrue);
      expect(AppState.isLanServerUrl('http://nas.local:8096'), isTrue);
      expect(AppState.isLanServerUrl('https://emby.example.com'), isFalse);
      expect(AppState.isLanServerUrl('http://1.2.3.4:8096'), isFalse);
    });
  });

  group('v1.2.1 DB migration idempotency', () {
    test('upgrading a DB where v8 column already exists does not crash', () {
      final dir = Directory.systemTemp.createTempSync('lexinema_idem_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/lexinema.sqlite';

      // Open once at latest v9, then simulate downgrade to user_version=7 while
      // keeping connections_json column and danmaku_selections table intact.
      final first = LexinemaDatabase.open(path);
      first.close();

      final raw = sqlite3.open(path);
      raw.execute('PRAGMA user_version = 7');
      raw.dispose();

      // Re-opening must cleanly migrate back to v9 without duplicate column/index errors.
      final reopened = LexinemaDatabase.open(path);
      expect(reopened.userVersion, 9);
      reopened.close();
    });
  });

  group('v1.2.1/1.2.2 Settings, HDR config, custom icons & notes', () {
    test('MpvConfiguration defines Dolby Vision & HDR color management properties', () {
      expect(MpvConfiguration.hdrProperties['tone-mapping'], 'auto');
      expect(MpvConfiguration.hdrProperties['target-colorspace-hint'], 'yes');
    });

    test('SettingsStore persists autoFullscreen, showTranslation and proxyMode', () async {
      final store = SettingsStore(MemoryPrefs());
      await store.load();
      expect(store.autoFullscreen, isFalse);
      expect(store.showTranslation, isTrue);
      expect(store.proxyMode, ProxyMode.system);

      await store.setAutoFullscreen(true);
      await store.setShowTranslation(false);
      await store.setProxyMode(ProxyMode.off);

      expect(store.autoFullscreen, isTrue);
      expect(store.showTranslation, isFalse);
      expect(store.proxyMode, ProxyMode.off);
    });

    test('sourceIconFor and sourceNotesOf read custom server icon and notes', () {
      final cfg = SourceConfig(
        id: 's1',
        kind: SourceKind.emby,
        name: 'My Emby',
        address: 'http://10.0.0.6:8096',
        extra: {
          'customIcon': 'rocket',
          'notes': ['主力服', '4K'],
        },
      );
      expect(sourceIconFor(cfg), serverCustomIcons['rocket']);
      expect(sourceNotesOf(cfg), ['主力服', '4K']);
    });

    test('v1.2.1 HLS (.m3u8) streams bypass byte-range cache for direct play', () {
      expect(
        isCacheableTarget(url: 'https://cdn.example.com/live/index.m3u8?token=1'),
        isFalse,
      );
      expect(
        isCacheableTarget(url: 'https://cdn.example.com/video.mp4'),
        isTrue,
      );
    });

    test('v1.2.0 server image maxWidth bucketing & gateway optional maxWidth', () {
      expect(
        AppStateCoverImageLoader.sizedImageUrl(
          'http://emby:8096/Items/1/Images/Primary?tag=abc',
          displayPx: 256,
        ),
        'http://emby:8096/Items/1/Images/Primary?tag=abc&maxWidth=480',
      );
      expect(
        AppStateCoverImageLoader.sizedImageUrl(
          'http://emby:8096/Items/1/Images/Backdrop?tag=xyz',
          displayPx: 1200,
        ),
        'http://emby:8096/Items/1/Images/Backdrop?tag=xyz&maxWidth=1440',
      );
      // Non-media-server URLs remain untouched.
      expect(
        AppStateCoverImageLoader.sizedImageUrl(
          'https://image.tmdb.org/t/p/w500/poster.jpg',
          displayPx: 256,
        ),
        'https://image.tmdb.org/t/p/w500/poster.jpg',
      );
    });
  });
}
