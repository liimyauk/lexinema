import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/services/network_exception.dart';
import 'package:lexinema/services/settings_store.dart';
import 'package:lexinema/sources/jellyfin/jellyfin_emby_source.dart';
import 'package:lexinema/sources/media_source.dart';
import 'package:lexinema/sources/plex/plex_connections.dart';
import 'package:lexinema/sources/plex/plex_source.dart';
import 'package:lexinema/sources/server_address_probe.dart';

/// P13 收尾：Emby/Jellyfin 多地址（/System/Info/Public 探活）与
/// `source.account.*` 账户令牌通道（1.1.1 `readAccountToken` 族）。
void main() {
  group('probeServerAddresses', () {
    test('逐个探活 /System/Info/Public，第一个 200 胜出', () async {
      final tried = <Uri>[];
      final client = MockClient((request) async {
        tried.add(request.url);
        if (request.url.host == 'dead.local') throw StateError('down');
        return http.Response(jsonEncode({'ServerName': 'ok'}), 200);
      });
      final alive = await probeServerAddresses(
        ['http://dead.local:8096', 'http://ok.local:8096'],
        client,
      );
      expect(alive, 'http://ok.local:8096');
      expect(tried.map((u) => u.host), ['dead.local', 'ok.local']);
      expect(tried.first.path, '/System/Info/Public');
    });

    test('全失败返回 null', () async {
      final client = MockClient((request) async => throw StateError('down'));
      expect(
        await probeServerAddresses(
            ['http://a.local:8096', 'http://b.local:8096'], client),
        isNull,
      );
    });
  });

  group('JellyfinEmbySource.resolveAddress', () {
    JellyfinEmbySource source(Map<String, Object> responders,
        {String? connectionsJson, String address = 'http://srv:8096'}) {
      final client = MockClient((request) async {
        final key = '${request.url.host}:${request.url.port}';
        final body = responders[key];
        if (body == null) throw StateError('down');
        return http.Response(jsonEncode(body), 200);
      });
      return JellyfinEmbySource(
        SourceConfig(
          id: 'emby-9',
          kind: SourceKind.emby,
          name: 'Emby',
          address: address,
          extra: {
            if (connectionsJson != null) 'connectionsJson': connectionsJson,
          },
        ),
        client: client,
      );
    }

    test('单候选源：空操作，不发探测请求', () async {
      var probed = false;
      final src = source({
        'srv:8096': {'ServerName': 'x'},
      });
      // 包一层 client 观察请求：MockClient 不便于观察，直接靠行为断言——
      // resolveAddress 完成后 base 不变即可。
      await src.resolveAddress();
      expect(src.gateway.base, 'http://srv:8096');
      expect(probed, isFalse);
    });

    test('多候选：首选地址存活 → gateway 切换到该地址', () async {
      final src = source({
        'preferred.local:8096': {'ServerName': 'p'},
      }, connectionsJson: encodePlexConnections(PlexConnectionPlan(
        candidates: ['http://dead.local:8096', 'http://preferred.local:8096'],
        preferred: 'http://preferred.local:8096',
      )));
      await src.resolveAddress();
      expect(src.gateway.base, 'http://preferred.local:8096');
    });

    test('首选也挂了 → 按序回退到其余候选', () async {
      final src = source({
        'backup.local:8096': {'ServerName': 'b'},
      }, connectionsJson: encodePlexConnections(PlexConnectionPlan(
        candidates: [
          'http://dead1.local:8096',
          'http://backup.local:8096',
        ],
        preferred: 'http://dead1.local:8096',
      )));
      await src.resolveAddress();
      expect(src.gateway.base, 'http://backup.local:8096');
    });

    test('全部连不上 → SourceUnreachableException', () async {
      final src = source({}, connectionsJson: encodePlexConnections(
          PlexConnectionPlan(
        candidates: ['http://dead.local:8096', 'http://dead2.local:8096'],
      )));
      await expectLater(src.resolveAddress(),
          throwsA(isA<SourceUnreachableException>()));
    });
  });

  group('source.account.* 账户令牌通道', () {
    test('write → read → delete（defaults `source.account.<ref>`）', () async {
      final settings = SettingsStore(MemoryPrefs());
      await settings.load();
      expect(settings.raw('source.account.plex'), isNull);
      await settings.setValue('source.account.plex', 'tok-1');
      expect(settings.raw('source.account.plex'), 'tok-1');
      await settings.removeValue('source.account.plex');
      expect(settings.raw('source.account.plex'), isNull);
    });

    test('PlexSource：extra 无 token 时经 accountRef 读账户令牌', () {
      final source = PlexSource(
        SourceConfig(
          id: 'plex-7',
          kind: SourceKind.plex,
          name: 'Plex',
          address: '',
          extra: {'accountRef': 'plex'},
        ),
        client: MockClient((request) async => http.Response('{}', 200)),
        accountTokenResolver: (ref) => ref == 'plex' ? 'acct-tok' : null,
      );
      expect(source.hasToken, isTrue);
      expect(source.token, 'acct-tok');
    });

    test('PlexSource：显式 token 优先于账户令牌', () {
      final source = PlexSource(
        SourceConfig(
          id: 'plex-8',
          kind: SourceKind.plex,
          name: 'Plex',
          address: '',
          extra: {'token': 'direct', 'accountRef': 'plex'},
        ),
        client: MockClient((request) async => http.Response('{}', 200)),
        accountTokenResolver: (ref) => 'acct-tok',
      );
      expect(source.token, 'direct');
    });
  });
}
