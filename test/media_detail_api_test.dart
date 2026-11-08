import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/models/queue_item.dart';
import 'package:lexinema/sources/jellyfin/jellyfin_api_gateway.dart';
import 'package:lexinema/sources/jellyfin/jellyfin_emby_source.dart';
import 'package:lexinema/sources/media_source.dart';

/// 详情页数据面（P6 第二子阶段）：
/// * 条目详情 `GET /Users/{uid}/Items/{itemId}`（People/类型/评分/剧照）；
/// * 相似推荐 `GET /Items/{itemId}/Similar?UserId=…`（真机 Emby 实测形态）；
/// * 人物参演 `PersonIds=…` 过滤 + `StartIndex` 分页取全量；
/// * `QueueItem.startPosition` 的 JSON 往返（续播起点）。

http.Response _ok(Object data) => http.Response.bytes(
      utf8.encode(jsonEncode(data)),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

Map<String, dynamic> _movieJson(String id) => {
      'Id': id,
      'Name': '731',
      'Type': 'Movie',
      'ProductionYear': 2025,
      'Overview': '一部电影。',
      'RunTimeTicks': 72000000000,
      'ImageTags': {'Primary': 'tag-$id'},
      'UserData': {
        'Played': false,
        'IsFavorite': true,
        'PlaybackPositionTicks': 6000000000,
      },
      'People': [
        {
          'Id': 'p1',
          'Name': '赵林山',
          'Type': 'Director',
        },
        {
          'Id': 'p2',
          'Name': '姜武',
          'Role': 'Wang Yongzhang',
          'Type': 'Actor',
          'PrimaryImageTag': 'ptag-p2',
        },
      ],
      'Genres': ['剧情', '战争'],
      'BackdropImageTags': ['bd-0'],
      'CommunityRating': 4.2,
      'OfficialRating': 'NR',
    };

JellyfinApiGateway _gateway(http.Client client) => JellyfinApiGateway(
      baseUrl: 'http://srv:8096',
      sourceId: '0',
      client: client,
    )..session = const JellyfinSession(
        accessToken: 'T0K', userId: 'U1', userName: 'bob', isAdministrator: false);

JellyfinEmbySource _source(http.Client client) => JellyfinEmbySource(SourceConfig(
      id: '0',
      kind: SourceKind.emby,
      name: 'Emby',
      address: 'http://srv:8096',
      username: 'u',
      password: 'p',
      extra: const {'accessToken': 'T0K', 'userId': 'U1'},
    ), client: client);

void main() {
  group('条目详情（GET /Users/{uid}/Items/{itemId}）', () {
    test('解析 People/类型/评分/剧照/用户态', () async {
      late Uri asked;
      final gw = _gateway(MockClient((req) async {
        asked = req.url;
        return _ok(_movieJson('6381'));
      }));
      final detail = await gw.itemDetail('6381');

      expect(asked.path, '/Users/U1/Items/6381');
      expect(asked.queryParameters['api_key'], 'T0K');

      expect(detail.item.id, '6381');
      expect(detail.item.name, '731');
      expect(detail.item.type, 'Movie');
      expect(detail.item.favorite, isTrue);
      expect(detail.item.positionTicks, 6000000000);

      expect(detail.people, hasLength(2));
      expect(detail.people[0].type, 'Director');
      expect(detail.people[0].primaryImageTag, isNull);
      expect(detail.people[1].name, '姜武');
      expect(detail.people[1].role, 'Wang Yongzhang');
      expect(detail.people[1].primaryImageTag, 'ptag-p2');

      expect(detail.genres, ['剧情', '战争']);
      expect(detail.backdropImageTags, ['bd-0']);
      expect(detail.communityRating, 4.2);
      expect(detail.officialRating, 'NR');
    });

    test('端点模板进入契约集合', () {
      expect(JellyfinApiGateway.contractPaths,
          contains('/Users/{userId}/Items/{itemId}'));
      expect(JellyfinApiGateway.contractPaths, contains('/Items/{itemId}/Similar'));
    });
  });

  group('相似推荐（GET /Items/{itemId}/Similar）', () {
    test('路径与参数（UserId/Limit），映射条目', () async {
      late Uri asked;
      final gw = _gateway(MockClient((req) async {
        asked = req.url;
        return _ok({
          'Items': [
            {'Id': '6376', 'Name': '好东西', 'Type': 'Movie',
             'ImageTags': {'Primary': 't6376'}},
            {'Id': '6351', 'Name': '长安的荔枝', 'Type': 'Movie'},
          ],
          'TotalRecordCount': 2,
        });
      }));
      final items = await gw.similar('6381', limit: 8);

      expect(asked.path, '/Items/6381/Similar');
      expect(asked.queryParameters['UserId'], 'U1');
      expect(asked.queryParameters['Limit'], '8');
      expect(items.map((i) => i.name), ['好东西', '长安的荔枝']);
    });
  });

  group('人物参演（PersonIds 过滤 + 分页）', () {
    test('itemsPaged 按 StartIndex 循环到不足一页', () async {
      final starts = <int?>[];
      final gw = _gateway(MockClient((req) async {
        if (req.url.path.endsWith('/Items')) {
          starts.add(int.tryParse(req.url.queryParameters['StartIndex'] ?? ''));
          final start = starts.last ?? 0;
          // 总量 3：第一页 2 条（StartIndex=0），第二页 1 条（StartIndex=2）。
          final items = [
            for (var i = 0; i < 2 && start + i < 3; i++)
              {'Id': 'i${start + i}', 'Name': '条目${start + i}', 'Type': 'Movie'},
          ];
          return _ok({'Items': items, 'TotalRecordCount': 3});
        }
        return _ok(const {});
      }));
      final items = await gw.itemsPaged(
        includeItemTypes: 'Movie,Series',
        recursive: true,
        personIds: 'p2',
        pageSize: 2,
      );

      expect(items, hasLength(3));
      expect(starts, [0, 2]);
      expect(items.map((i) => i.id), ['i0', 'i1', 'i2']);
    });

    test('personItems 带 PersonIds 参数', () async {
      late Uri asked;
      final gw = _gateway(MockClient((req) async {
        asked = req.url;
        return _ok({'Items': [], 'TotalRecordCount': 0});
      }));
      await gw.personItems('p2');
      expect(asked.path, '/Users/U1/Items');
      expect(asked.queryParameters['PersonIds'], 'p2');
      expect(asked.queryParameters['Recursive'], 'true');
      expect(asked.queryParameters['IncludeItemTypes'], 'Movie,Series');
    });
  });

  group('源层映射', () {
    test('itemDetail：人物头像与剧照 URL 形态', () async {
      final src = _source(MockClient((req) async {
        if (req.url.path == '/Users/U1/Items/6381') {
          return _ok(_movieJson('6381'));
        }
        return _ok(const {});
      }));
      final detail = (await src.itemDetail('6381'))!;

      expect(detail, isNotNull);
      // 头像：/Items/{pid}/Images/Primary?tag=（People[].PrimaryImageTag）。
      expect(detail.people[1].imageUrl,
          'http://srv:8096/Items/p2/Images/Primary?tag=ptag-p2');
      expect(detail.people[0].imageUrl, isNull);
      // 剧照：/Items/{id}/Images/Backdrop?tag=。
      expect(detail.backdropUrls,
          ['http://srv:8096/Items/6381/Images/Backdrop?tag=bd-0']);
      // 领域模型：导演/演员契约文案。
      expect(detail.people[0].typeLabel, '导演');
      expect(detail.people[1].typeLabel, '演员');
      expect(detail.item.streamRef,
          'http://srv:8096/Videos/6381/stream?static=true&api_key=T0K');
    });

    test('similarItems / personItems 映射 CatalogItem', () async {
      final src = _source(MockClient((req) async {
        if (req.url.path == '/Items/6381/Similar') {
          return _ok({
            'Items': [
              {'Id': '6376', 'Name': '好东西', 'Type': 'Movie',
               'ImageTags': {'Primary': 't'}},
            ],
          });
        }
        if (req.url.path == '/Users/U1/Items') {
          return _ok({
            'Items': [
              {'Id': 's9', 'Name': '操控游戏', 'Type': 'Series',
               'ImageTags': {'Primary': 't2'}},
            ],
            'TotalRecordCount': 1,
          });
        }
        return _ok(const {});
      }));

      final similar = await src.similarItems('6381');
      expect(similar.single.title, '好东西');
      expect(similar.single.type, 'Movie');
      expect(similar.single.isFolder, isFalse);

      final personShows = await src.personItems('p2');
      expect(personShows.single.title, '操控游戏');
      expect(personShows.single.isFolder, isTrue); // Series 进详情页
    });

    test('客串演员/编剧/制片的契约文案', () {
      expect(const CatalogPerson(id: 'a', name: 'x', type: 'GuestActor').typeLabel,
          '客串演员');
      expect(const CatalogPerson(id: 'a', name: 'x', type: 'Writer').typeLabel, '编剧');
      expect(const CatalogPerson(id: 'a', name: 'x', type: 'Producer').typeLabel, '制片');
      expect(const CatalogPerson(id: 'a', name: 'x', type: 'Whatever').typeLabel, '演员');
    });
  });

  group('QueueItem.startPosition（续播起点）', () {
    test('JSON 往返：>0 才写 startPositionMs', () {
      final it = QueueItem(
        key: 'k',
        title: 't',
        target: StreamTarget(url: 'http://x/v.mp4'),
        startPosition: const Duration(milliseconds: 90000),
      );
      final json = it.toJson();
      expect(json['startPositionMs'], 90000);
      final back = QueueItem.fromJson(json);
      expect(back.startPosition, const Duration(milliseconds: 90000));

      final zero = QueueItem(
        key: 'k',
        title: 't',
        target: StreamTarget(url: 'http://x/v.mp4'),
      );
      expect(zero.toJson().containsKey('startPositionMs'), isFalse);
      expect(back.startPosition, isNot(zero.startPosition));
    });
  });
}
