import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/services/logging/app_log.dart';
import 'package:lexinema/services/media_server_clients.dart';
import 'package:lexinema/services/network_exception.dart';
import 'package:lexinema/services/websocket_transport.dart';
import 'package:lexinema/sources/jellyfin/generated/client_mapping.dart';
import 'package:lexinema/sources/jellyfin/jellyfin_api_gateway.dart';
import 'package:lexinema/sources/jellyfin/jellyfin_emby_source.dart';
import 'package:lexinema/sources/media_source.dart';

/// Emby/Jellyfin（P2）契约测试：
/// * 端点集合对齐 `contract/endpoints.txt` 的 Emby/Jellyfin 段；
/// * 登录 / 会话失效的语义与契约文案；
/// * 收藏 / 已看 / 续播回退 / 搜索 / 筛选的路径与参数；
/// * WebSocket 建连日志 `source=<id> WebSocket connected` 与**按源类型分**的子系统；
/// * HTTP 401 落 `WARN [lexinema.source.emby] …`（原版动态日志证据）。

/// 记录请求的 MockClient。
class _Recorder {
  final List<http.Request> requests = [];
  final List<
      ({
        bool Function(http.Request) match,
        http.Response Function(http.Request) handle,
      })> handlers = [];

  http.Client build() => MockClient((req) async {
        requests.add(req);
        if (req.url.path.endsWith('AuthenticateByName')) {
          return _ok({
            'AccessToken': 'T0K',
            'User': {'Id': 'U1', 'Name': 'bob'}
          });
        }
        for (final h in handlers) {
          if (h.match(req)) return h.handle(req);
        }
        return http.Response('{}', 200);
      });

  void on(String pathSuffix, http.Response Function(http.Request) handler) =>
      handlers.add(
          (match: (r) => r.url.path.endsWith(pathSuffix), handle: handler));

  void onPath(String path, http.Response Function(http.Request) handler) =>
      handlers.add((match: (r) => r.url.path == path, handle: handler));
}

/// JSON 响应（UTF-8，避免中文被 latin1 编码拒绝）。
http.Response _ok(Map<String, dynamic> data) => http.Response.bytes(
      utf8.encode(jsonEncode(data)),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

/// JSON 数组响应（`/Items/Latest` 直接返回裸数组）。
http.Response _okList(List<Map<String, dynamic>> data) => http.Response.bytes(
      utf8.encode(jsonEncode(data)),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

JellyfinEmbySource _source(
  http.Client client, {
  SourceKind kind = SourceKind.emby,
  String id = '0',
  AppLog? log,
  WebSocketTransportFactory? connector,
}) =>
    JellyfinEmbySource(
      SourceConfig(
        id: id,
        kind: kind,
        name: kind == SourceKind.emby ? 'Emby' : 'Jellyfin',
        address: 'http://srv:8096',
        username: 'u',
        password: 'p',
      ),
      client: client,
      log: log,
      webSocketConnector: connector,
    );

/// 登录返回固定 token 的客户端。
http.Client _loginOk({String token = 'T0K', String userId = 'U1'}) =>
    MockClient((req) async {
      if (req.url.path.endsWith('AuthenticateByName')) {
        return _ok({
          'AccessToken': token,
          'User': {'Id': userId, 'Name': 'bob'}
        });
      }
      return http.Response('{}', 200);
    });

/// 内存 WebSocket 传输（不依赖真实 socket）。
class _FakeTransport implements WebSocketTransport {
  final _controller = StreamController<dynamic>.broadcast();
  final List<String> sent = [];
  bool closed = false;

  @override
  Future<void> get ready => Future<void>.value();

  @override
  Stream<dynamic> get stream => _controller.stream;

  @override
  void add(String data) => sent.add(data);

  @override
  Future<void> close([int? code, String? reason]) async {
    closed = true;
    await _controller.close();
  }

  void emit(String data) => _controller.add(data);
}

void main() {
  late Directory dir;
  final clock = DateTime(2026, 10, 16, 9, 0, 0, 0);

  setUp(() => dir = Directory.systemTemp.createTempSync('lexinema_jellyfin_test'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  String logText() =>
      File('${dir.path}/logs/lexinema-2026-10-16.log').readAsStringSync();

  group('端点契约（contract/endpoints.txt）', () {
    test('覆盖 Emby/Jellyfin 段（前 16 行）', () {
      final lines = File('test/fixtures/contract/endpoints.txt').readAsLinesSync();
      final targets = lines
          .take(16)
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      expect(targets, hasLength(16));
      for (final t in targets) {
        expect(
          JellyfinApiGateway.contractPaths.any((p) => p.contains(t)),
          isTrue,
          reason: '契约端点缺失: $t',
        );
      }
    });

    test('路径模板覆盖全部实现端点', () {
      for (final path in const [
        '/Users/AuthenticateByName',
        '/Users/Me',
        '/Users/{userId}/Views',
        '/Users/{userId}/Items',
        '/Users/{userId}/Items/Latest',
        '/Users/{userId}/Items/Resume',
        '/UserItems/Resume',
        '/Items/Filters',
        '/Users/{userId}/FavoriteItems/{itemId}',
        '/UserFavoriteItems/{itemId}',
        '/Users/{userId}/PlayedItems/{itemId}',
        '/UserPlayedItems/{itemId}',
        '/Sessions/Playing',
        '/Sessions/Playing/Progress',
        '/Sessions/Playing/Stopped',
      ]) {
        expect(JellyfinApiGateway.contractPaths, contains(path));
      }
    });

    test('base URL 归一化（补 scheme、去尾斜杠）', () {
      expect(JellyfinApiGateway.normalizeBase('srv:8096'), 'http://srv:8096');
      expect(JellyfinApiGateway.normalizeBase('http://srv:8096///'),
          'http://srv:8096');
      expect(JellyfinApiGateway.normalizeBase('https://jf/'),
          'https://jf');
    });
  });

  group('登录与会话', () {
    test('POST /Users/AuthenticateByName，带 X-Emby-Authorization 与 Username/Pw', () async {
      final rec = _Recorder();
      final src = _source(rec.build());
      await src.ensureLogin();

      final req = rec.requests.single;
      expect(req.method, 'POST');
      expect(req.url.path, '/Users/AuthenticateByName');
      expect(req.headers['X-Emby-Authorization'],
          allOf(contains('MediaBrowser Client='), contains('DeviceId=')));
      expect(jsonDecode(req.body), {'Username': 'u', 'Pw': 'p'});
      expect(src.isLoggedIn, isTrue);
      expect(src.session!.userId, 'U1');
      expect(src.session!.userName, 'bob');
      expect(src.needsReauth, isFalse);
    });

    test('已登录不再重复登录', () async {
      final rec = _Recorder();
      final src = _source(rec.build());
      await src.ensureLogin();
      await src.ensureLogin();
      expect(rec.requests, hasLength(1));
    });

    test('凭据被拒（401）→ JellyfinAuthException(expired=false) + needsReauth + 契约文案',
        () async {
      final src = _source(MockClient((req) async => http.Response('nope', 401)));
      await expectLater(
        src.ensureLogin(),
        throwsA(isA<JellyfinAuthException>()
            .having((e) => e.expired, 'expired', isFalse)
            .having((e) => e.message, 'message',
                JellyfinAuthException.rejectedMessage)),
      );
      expect(src.needsReauth, isTrue);
      expect(src.isLoggedIn, isFalse);
      expect(JellyfinAuthException.rejectedMessage, '登录被拒绝，请检查用户名和密码。');
    });

    test('会话失效（401）→ 自动重登一次；仍失败则 needsReauth + 过期文案', () async {
      var logins = 0;
      final src = _source(MockClient((req) async {
        if (req.url.path.endsWith('AuthenticateByName')) {
          logins++;
          return _ok({
            'AccessToken': 'T0K',
            'User': {'Id': 'U1', 'Name': 'bob'}
          });
        }
        return http.Response('expired', 401);
      }));
      await expectLater(
        src.catalogViews(),
        throwsA(isA<JellyfinAuthException>()
            .having((e) => e.expired, 'expired', isTrue)
            .having((e) => e.message, 'message',
                JellyfinAuthException.expiredMessage)),
      );
      expect(logins, 2, reason: '首次登录 + 失效后重登一次');
      expect(src.needsReauth, isTrue);
      expect(src.isLoggedIn, isFalse);
      expect(JellyfinAuthException.expiredMessage, '登录已失效，请重新登录');
    });

    test('网络不可达 → SourceUnreachableException（契约文案）', () async {
      final src = _source(MockClient(
          (req) async => throw const SocketException('Connection refused')));
      await expectLater(
        src.catalogViews(),
        throwsA(isA<SourceUnreachableException>().having(
          (e) => e.toString(),
          'toString',
          startsWith(SourceUnreachableException.message),
        )),
      );
    });
  });

  group('浏览端点', () {
    test('catalogEpisodes：Series 递归拉 Episode，类型/季集/简介映射', () async {
      final rec = _Recorder();
      rec.on('/Items', (_) => _ok({
            'Items': [
              {
                'Id': 'e1',
                'Name': '第一集',
                'Type': 'Episode',
                'SeriesName': '某剧',
                'SeriesId': 's9',
                'SeasonName': '第 1 季',
                'ParentIndexNumber': 1,
                'IndexNumber': 2,
                'Overview': '剧集简介',
                'RunTimeTicks': 2700000000,
                'SeriesPrimaryImageTag': 'seriesTag',
                'ImageTags': {'Primary': 'epStillTag'},
                'UserData': {'Played': false, 'PlaybackPositionTicks': 100},
              }
            ],
            'TotalRecordCount': 1,
          }));
      final src = _source(rec.build());
      await src.ensureLogin();
      rec.requests.clear();

      final episodes = await src.catalogEpisodes('s9', recursive: true);
      final q = rec.requests.last.url.queryParameters;
      expect(rec.requests.last.url.path, '/Users/U1/Items');
      expect(q['ParentId'], 's9');
      expect(q['IncludeItemTypes'], 'Episode');
      expect(q['Recursive'], 'true');
      expect(q['SortBy'], 'ParentIndexNumber,IndexNumber,SortName');
      expect(q['api_key'], 'T0K');
      expect(episodes.single.type, 'Episode');
      expect(episodes.single.isEpisode, isTrue);
      expect(episodes.single.isFolder, isFalse);
      expect(episodes.single.seasonNumber, 1);
      expect(episodes.single.episodeNumber, 2);
      expect(episodes.single.overview, '剧集简介');
      expect(episodes.single.hasResume, isTrue);
      expect(episodes.single.posterUrl,
          'http://srv:8096/Items/s9/Images/Primary?tag=seriesTag');
      expect(episodes.single.stillUrl,
          'http://srv:8096/Items/e1/Images/Primary?tag=epStillTag');
    });

    test('views / items / latest / filters 的路径与参数', () async {
      final rec = _Recorder();
      rec.on('Views',
          (_) => _ok({'Items': [{'Id': 'v1', 'Name': '电影', 'CollectionType': 'movies',
                'ImageTags': {'Primary': 'viewTag'}}], 'TotalRecordCount': 1}));
      rec.on('/Items', (_) => _ok({
            'Items': [
              {
                'Id': 'i1',
                'Name': '剧集',
                'Type': 'Episode',
                'SeriesName': '某剧',
                'SeriesId': 's9',
                'SeriesPrimaryImageTag': 'seriesTag',
                'ParentIndexNumber': 1,
                'IndexNumber': 2,
                'ImageTags': {'Primary': 'episodeTag'},
                'UserData': {'Played': true, 'IsFavorite': true, 'PlaybackPositionTicks': 5},
              }
            ]
          }));
      rec.on('/Items/Latest', (_) => _ok({'Items': []}));
      rec.on('Filters', (_) => _ok({
            'Genres': ['动作'],
            'Years': [2024],
            'OfficialRatings': ['PG-13']
          }));

      final src = _source(rec.build());
      await src.ensureLogin();
      rec.requests.clear();

      final views = await src.catalogViews();
      expect(views.single.name, '电影');
      // 库卡封面 tag（「我的媒体」海报卡，P17 实测轮）。
      expect(views.single.collectionType, 'movies');
      expect(views.single.primaryImageTag, 'viewTag');
      expect(rec.requests.last.url.path, '/Users/U1/Views');
      final items = await src.catalogItems('v1');
      expect(rec.requests.last.url.queryParameters['ParentId'], 'v1');
      expect(rec.requests.last.url.queryParameters['Recursive'], 'true');
      expect(rec.requests.last.url.queryParameters['api_key'], 'T0K');
      // 媒体库列表**不含 Episode**：原版图片缓存只有 Series/Movie/CollectionFolder。
      // 真机 10.0.0.6 上带 Episode 会把电视库列成 1296 集且封面全坏（见 live 测试）。
      expect(rec.requests.last.url.queryParameters['IncludeItemTypes'],
          'Movie,Series');
      // 剧集标题带季集前缀
      expect(items.single.title, '某剧 · S01E02 剧集');
      expect(items.single.played, isTrue);
      expect(items.single.favorite, isTrue);
      expect(items.single.hasResume, isTrue);
      // 剧集封面用**所属剧集**的海报：真机上 `/Items/{episodeId}/Images/Primary`
      // 会 500，而 `SeriesPrimaryImageTag` 才是客户端实际用的图。
      expect(items.single.posterUrl,
          'http://srv:8096/Items/s9/Images/Primary?tag=seriesTag');

      await src.latestItems(limit: 5);
      expect(rec.requests.last.url.path, '/Users/U1/Items/Latest');
      expect(rec.requests.last.url.queryParameters['Limit'], '5');

      final filters = await src.filters();
      expect(rec.requests.last.url.path, '/Items/Filters');
      expect(filters.genres, ['动作']);
      expect(filters.years, [2024]);
    });

    test('排序/筛选参数与单页分页（库详情页数据面，P17）', () async {
      final rec = _Recorder();
      rec.on('/Items', (_) => _ok({
            'Items': [
              {'Id': 'p1', 'Name': '条目', 'Type': 'Movie'}
            ],
            'TotalRecordCount': 250,
          }));
      final src = _source(rec.build());
      await src.ensureLogin();
      rec.requests.clear();

      final page = await src.catalogPage(
        'v1',
        const CatalogQuery(
          sortBy: 'DateCreated',
          ascending: false,
          genres: ['动作', '科幻'],
          years: [2023, 2024],
          officialRatings: ['PG-13'],
          playState: CatalogPlayState.unplayed,
          favoriteOnly: true,
        ),
        startIndex: 100,
        limit: 100,
      );
      final q = rec.requests.single.url.queryParameters;
      expect(rec.requests.single.url.path, '/Users/U1/Items');
      expect(q['ParentId'], 'v1');
      expect(q['SortBy'], 'DateCreated');
      expect(q['SortOrder'], 'Descending');
      expect(q['Filters'], 'IsUnplayed,IsFavorite');
      expect(q['Genres'], '动作,科幻');
      expect(q['Years'], '2023,2024');
      expect(q['OfficialRatings'], 'PG-13');
      expect(q['StartIndex'], '100');
      expect(q['Limit'], '100');
      expect(page!.totalRecordCount, 250);
      expect(page.items.single.title, '条目');

      // 容器下钻：只取直陈子项 + 全类型
      await src.catalogPage(
        's9',
        const CatalogQuery(),
        recursive: false,
        includeItemTypes: 'Movie,Series,Season,Episode,Video',
      );
      final q2 = rec.requests.last.url.queryParameters;
      expect(q2['Recursive'], 'false');
      expect(q2['IncludeItemTypes'], 'Movie,Series,Season,Episode,Video');
    });

    test('接下来：GET /Shows/NextUp（P17 补收的契约端点）', () async {
      final rec = _Recorder();
      rec.on('/Shows/NextUp', (_) => _ok({
            'Items': [
              {'Id': 'n1', 'Name': '下一集', 'Type': 'Episode', 'SeriesName': '某剧'}
            ]
          }));
      final src = _source(rec.build());
      await src.ensureLogin();
      rec.requests.clear();

      final items = await src.nextUpItems(limit: 7);
      expect(rec.requests.single.url.path, '/Shows/NextUp');
      expect(rec.requests.single.url.queryParameters['UserId'], 'U1');
      expect(rec.requests.single.url.queryParameters['Limit'], '7');
      expect(items.single.title, '某剧 · 下一集');
    });

    test('媒体库列表：新版 404 回退 /UserViews（原版 Get user views）', () async {
      final rec = _Recorder();
      rec.on('Views', (req) {
        if (req.url.path == '/Users/U1/Views') {
          return http.Response('gone', 404);
        }
        return _ok({
          'Items': [
            {'Id': 'vOld', 'Name': '旧版库'}
          ]
        });
      });
      final src = _source(rec.build());
      await src.ensureLogin();
      rec.requests.clear();

      final views = await src.catalogViews();
      final paths = [for (final r in rec.requests) r.url.path];
      expect(paths, ['/Users/U1/Views', '/UserViews']);
      expect(rec.requests.last.url.queryParameters['UserId'], 'U1');
      expect(views.single.id, 'vOld');
    });

    test('条目 DTO 解析 Genres/OfficialRating（筛选维度本地推导源，P17 实测轮）',
        () {
      final d = JellyfinApiGateway.itemFromJson({
        'Id': 'g1',
        'Name': '条目',
        'Type': 'Movie',
        'Genres': ['动作', '科幻'],
        'OfficialRating': 'PG-13',
        'ProductionYear': 2024,
      });
      expect(d.genres, ['动作', '科幻']);
      expect(d.officialRating, 'PG-13');
      // 未请求 Fields 时不报错
      final empty =
          JellyfinApiGateway.itemFromJson({'Id': 'g2', 'Type': 'Movie'});
      expect(empty.genres, isEmpty);
      expect(empty.officialRating, isNull);
    });

    test('filtersWithFallback：/Items/Filters 404（老版 Emby）从库条目本地推导维度',
        () async {
      final rec = _Recorder();
      rec.on('Filters', (req) => http.Response.bytes(
          utf8.encode('找不到文件 "/Items/Filters" 。'), 404));
      rec.on('/Items', (_) => _ok({
            'Items': [
              {
                'Id': 'm1',
                'Name': '甲',
                'Type': 'Movie',
                'Genres': ['动作'],
                'OfficialRating': 'PG-13',
                'ProductionYear': 2024,
              },
              {
                'Id': 'm2',
                'Name': '乙',
                'Type': 'Movie',
                'Genres': ['动作', '科幻'],
                'ProductionYear': 2023,
              },
            ]
          }));
      final src = _source(rec.build());
      await src.ensureLogin();
      rec.requests.clear();

      final filters = await src.filtersWithFallback(parentId: 'v1');
      expect(filters.genres, ['动作', '科幻']); // 去重 + 排序
      expect(filters.years, [2024, 2023]); // 年份降序
      expect(filters.officialRatings, ['PG-13']);
      // 兜底请求带上库范围
      expect(rec.requests.last.url.path, '/Users/U1/Items');
      expect(rec.requests.last.url.queryParameters['ParentId'], 'v1');
    });

    test('最近添加：/Items/Latest 的裸数组响应也能解析（真机实测）', () async {
      final rec = _Recorder();
      // Emby/Jellyfin 的 `…/Items/Latest` 返回 **裸数组**，不是 {"Items":[…]}；
      // 只认后者会让「最近添加」恒为空（真机 10.0.0.6 于 2026-10-16 发现）。
      rec.on('/Items/Latest', (_) => _okList([
            {'Id': 'l1', 'Name': '最新一集', 'Type': 'Episode', 'SeriesName': '某剧'},
            {'Id': 'l2', 'Name': '最新电影', 'Type': 'Movie'},
          ]));
      final src = _source(rec.build());
      await src.ensureLogin();
      rec.requests.clear();

      final latest = await src.latestItems(limit: 3);
      expect(rec.requests.single.url.path, '/Users/U1/Items/Latest');
      expect(latest.map((e) => e.id).toList(), ['l1', 'l2']);
      expect(latest.first.title, '某剧 · 最新一集');

      // 对象形态 {"Items":[…]} 仍然兼容（个别服务器/代理会包一层）。
      final rec2 = _Recorder();
      rec2.on('/Items/Latest', (_) => _ok({
            'Items': [
              {'Id': 'o1', 'Name': '包了一层'}
            ]
          }));
      final src2 = _source(rec2.build());
      await src2.ensureLogin();
      expect((await src2.latestItems()).single.id, 'o1');
    });

    test('搜索：SearchTerm + Recursive', () async {
      final rec = _Recorder();
      rec.on('/Items', (_) => _ok({'Items': [{'Id': 's1', 'Name': '命中'}]}));
      final src = _source(rec.build());
      await src.ensureLogin();
      rec.requests.clear();

      final hits = await src.searchItems('矩阵');
      expect(hits.single.title, '命中');
      final url = rec.requests.single.url;
      expect(url.path, '/Users/U1/Items');
      expect(url.queryParameters['SearchTerm'], '矩阵');
      expect(url.queryParameters['Recursive'], 'true');
    });

    test('收藏列表：Filters=IsFavorite', () async {
      final rec = _Recorder();
      rec.on('/Items', (_) => _ok({'Items': []}));
      final src = _source(rec.build());
      await src.ensureLogin();
      rec.requests.clear();

      await src.favoriteItems();
      expect(rec.requests.single.url.queryParameters['Filters'], 'IsFavorite');
    });

    test('续播：新版 404 时回退 /UserItems/Resume', () async {
      final rec = _Recorder();
      rec.onPath('/Users/U1/Items/Resume', (_) => http.Response('nf', 404));
      rec.onPath('/UserItems/Resume',
          (_) => _ok({'Items': [{'Id': 'r1', 'Name': '续播'}]}));
      final src = _source(rec.build());
      await src.ensureLogin();
      rec.requests.clear();

      final items = await src.resumeItems();
      expect(items.single.title, '续播');
      expect(rec.requests.map((r) => r.url.path).toList(),
          ['/Users/U1/Items/Resume', '/UserItems/Resume']);
      expect(rec.requests.last.url.queryParameters['UserId'], 'U1');
      // 真机 Emby 10.0.0.6：Resume 不带 MediaTypes=Video 恒 0 条（原版首页
      // 有「继续观看」而克隆没有的差异根因，2026-10-25 实测）。
      expect(rec.requests.first.url.queryParameters['MediaTypes'], 'Video');
      expect(rec.requests.last.url.queryParameters['MediaTypes'], 'Video');
    });

    test('Users/Me 返回当前用户', () async {
      final rec = _Recorder();
      rec.onPath('/Users/Me', (_) => _ok({'Id': 'U1', 'Name': 'bob'}));
      final src = _source(rec.build());
      await src.ensureLogin();
      final user = await src.currentUser();
      expect(user.id, 'U1');
      expect(user.name, 'bob');
    });
  });

  group('收藏 / 已看', () {
    test('收藏：POST /Users/{uid}/FavoriteItems/{id}，取消走 DELETE', () async {
      final rec = _Recorder();
      final src = _source(rec.build());
      await src.ensureLogin();
      rec.requests.clear();

      expect(await src.setFavorite('i1', true), isTrue);
      expect(rec.requests.last.method, 'POST');
      expect(rec.requests.last.url.path, '/Users/U1/FavoriteItems/i1');
      // 不带 DatePlayed：真机 Emby 对 ISO-8601（含 Z）的该参数解析失败回 500。
      expect(rec.requests.last.url.queryParameters['DatePlayed'], isNull);

      expect(await src.setFavorite('i1', false), isFalse);
      expect(rec.requests.last.method, 'DELETE');
    });

    test('收藏端点不存在（404）才回退 /UserFavoriteItems/{id}', () async {
      final rec = _Recorder();
      rec.onPath('/Users/U1/FavoriteItems/i1', (_) => http.Response('nf', 404));
      rec.onPath('/UserFavoriteItems/i1', (_) => http.Response('', 200));
      final src = _source(rec.build());
      await src.ensureLogin();
      rec.requests.clear();

      await src.setFavorite('i1', true);
      expect(rec.requests.map((r) => r.url.path).toList(),
          ['/Users/U1/FavoriteItems/i1', '/UserFavoriteItems/i1']);
      expect(rec.requests.last.url.queryParameters['UserId'], 'U1');
    });

    test('已看：POST/DELETE PlayedItems，404 回退 /UserPlayedItems/{id}', () async {
      final rec = _Recorder();
      rec.onPath('/Users/U1/PlayedItems/i1', (_) => http.Response('nf', 405));
      rec.onPath('/UserPlayedItems/i1', (_) => http.Response('', 204));
      final src = _source(rec.build());
      await src.ensureLogin();
      rec.requests.clear();

      expect(await src.setPlayed('i1', true), isTrue);
      expect(rec.requests.map((r) => r.url.path).toList(),
          ['/Users/U1/PlayedItems/i1', '/UserPlayedItems/i1']);
    });

    test('收藏遇到 401 不回退旧端点，直接抛认证异常（会话失效会先自动重登一次）',
        () async {
      final rec = _Recorder();
      rec.onPath('/Users/U1/FavoriteItems/i1', (_) => http.Response('no', 401));
      final src = _source(rec.build());
      await src.ensureLogin();
      rec.requests.clear();

      await expectLater(
        src.setFavorite('i1', true),
        throwsA(isA<JellyfinAuthException>()),
      );
      // 绝不回退到 /UserFavoriteItems/*（那是端点不存在的回退，不是会话问题）。
      expect(rec.requests.map((r) => r.url.path),
          isNot(contains('/UserFavoriteItems/i1')));
      expect(rec.requests.first.url.path, '/Users/U1/FavoriteItems/i1');
    });
  });

  group('播放进度上报', () {
    test('/Sessions/Playing* 的路径与 body', () async {
      final rec = _Recorder();
      rec.on('Sessions/Playing', (_) => http.Response('', 204));
      final src = _source(rec.build());
      await src.ensureLogin();
      rec.requests.clear();

      await src.reportStart('i1', positionTicks: 100, playSessionId: 'sess1');
      await src.reportProgress('i1',
          positionTicks: 200,
          durationTicks: 300,
          isPaused: true,
          playSessionId: 'sess1');
      await src.reportStopped('i1', positionTicks: 400, playSessionId: 'sess1');

      expect(rec.requests.map((r) => r.url.path).toList(), [
        '/Sessions/Playing',
        '/Sessions/Playing/Progress',
        '/Sessions/Playing/Stopped',
      ]);
      final start = jsonDecode(rec.requests[0].body) as Map<String, dynamic>;
      expect(start['ItemId'], 'i1');
      expect(start['PlayMethod'], 'DirectPlay');
      expect(start['PositionTicks'], 100);
      // Emby 真机：缺 PlaySessionId 会 400（Value cannot be null (key)）。
      expect(start['PlaySessionId'], 'sess1');
      final progress = jsonDecode(rec.requests[1].body) as Map<String, dynamic>;
      expect(progress['PlaySessionId'], 'sess1');
      expect(progress['PositionTicks'], 200);
      expect(progress['RunTimeTicks'], 300);
      expect(progress['IsPaused'], true);
      expect(progress['CanSeek'], true);
      expect((jsonDecode(rec.requests[2].body)
          as Map<String, dynamic>)['PlaySessionId'], 'sess1');
    });
  });

  group('直链 / 封面', () {
    test('streamUrl 与 posterUrl', () async {
      final src = _source(_loginOk());
      await src.ensureLogin();
      final gateway = src.gateway;
      expect(gateway.streamUrl('i1'),
          'http://srv:8096/Videos/i1/stream?static=true&api_key=T0K');
      expect(gateway.posterUrl('i1', tag: 'TAG'),
          'http://srv:8096/Items/i1/Images/Primary?tag=TAG');
      // 无 tag（服务器没给封面）→ null；形态里不带 token / maxWidth，
      // 与原版 `lexinemaImageCache.db` 的 `cacheObject.url` 一致。
      expect(gateway.posterUrl('i1'), isNull);
      expect(gateway.posterUrl('i1', tag: ''), isNull);
    });

    test('封面规则：剧集/季用所属 Series 的海报，其余用自身 Primary', () {
      Map<String, dynamic> item(Map<String, dynamic> extra) => {
            'Id': 'e1',
            'Name': 'x',
            ...extra,
          };
      String? poster(Map<String, dynamic> it) {
        final d = JellyfinApiGateway.itemFromJson(it);
        return d.hasPrimaryImage
            ? 'Items/${d.posterItemId}/Images/Primary?tag=${d.posterTag}'
            : null;
      }

      // Movie：自身 Primary。
      expect(
          poster(item({'Type': 'Movie', 'ImageTags': {'Primary': 'mv'}})),
          'Items/e1/Images/Primary?tag=mv');
      // Series：自身 Primary（原版缓存里 Series 就是自身 id + 自身 tag）。
      expect(
          poster(item({'Type': 'Series', 'ImageTags': {'Primary': 'sv'}})),
          'Items/e1/Images/Primary?tag=sv');
      // Episode：改用 Series 的 id + SeriesPrimaryImageTag。
      expect(
          poster(item({
            'Type': 'Episode',
            'SeriesId': 's9',
            'SeriesPrimaryImageTag': 'sit',
            'ImageTags': {'Primary': 'ep'},
          })),
          'Items/s9/Images/Primary?tag=sit');
      // Season 同理。
      expect(
          poster(item({
            'Type': 'Season',
            'SeriesId': 's9',
            'SeriesPrimaryImageTag': 'sit',
          })),
          'Items/s9/Images/Primary?tag=sit');
      // 剧集没有 SeriesPrimaryImageTag 时退回自身 Primary（不丢封面）。
      expect(
          poster(item({'Type': 'Episode', 'SeriesId': 's9', 'ImageTags': {'Primary': 'ep'}})),
          'Items/e1/Images/Primary?tag=ep');
      // 完全没有 Primary → 无封面。
      expect(poster(item({'Type': 'Movie'})), isNull);
    });
  });

  group('子系统与日志（原版动态证据）', () {
    test('子系统按源类型分：emby→lexinema.source.emby，jellyfin→lexinema.source.jellyfin',
        () {
      expect(_source(_loginOk(), kind: SourceKind.emby).subsystem,
          'lexinema.source.emby');
      expect(_source(_loginOk(), kind: SourceKind.jellyfin).subsystem,
          'lexinema.source.jellyfin');
      expect(AppLog.subsystems, contains('lexinema.source.emby'));
    });

    test('WebSocket 建连落 source=<id> WebSocket connected；ForceKeepAlive 回 KeepAlive',
        () async {
      final log = AppLog.start(dir, clock: () => clock);
      final transports = <_FakeTransport>[];
      final src = _source(
        _loginOk(),
        kind: SourceKind.emby,
        id: '0',
        log: log,
        connector: (url, {headers}) async {
          final t = _FakeTransport();
          transports.add(t);
          return t;
        },
      );

      await src.connectWebSocket();
      await log.flush();
      expect(logText(), contains(
          'INFO  [lexinema.source.emby] source=0 WebSocket connected'));

      transports.single.emit(jsonEncode({'MessageType': 'ForceKeepAlive'}));
      await Future<void>.delayed(Duration.zero);
      expect(transports.single.sent, [jsonEncode({'MessageType': 'KeepAlive'})]);

      await src.disconnectWebSocket();
      expect(transports.single.closed, isTrue);
      await log.dispose();
    });

    test('Jellyfin 源的 WS 落 lexinema.source.jellyfin', () async {
      final log = AppLog.start(dir, clock: () => clock);
      final src = _source(_loginOk(), kind: SourceKind.jellyfin, id: '1',
          log: log, connector: (url, {headers}) async => _FakeTransport());
      await src.connectWebSocket();
      await log.flush();
      expect(logText(), contains(
          'INFO  [lexinema.source.jellyfin] source=1 WebSocket connected'));
      await src.disconnectWebSocket();
      await log.dispose();
    });

    test('HTTP 401 落 WARN [lexinema.source.emby] source=0 POST … 401（原版证据行）',
        () async {
      final log = AppLog.start(dir, clock: () => clock);
      final clients = MediaServerClients(log: log);
      final client = clients.create(
        subsystem: AppLog.source('emby'),
        prefix: 'source=0 ',
        transport: () => MockClient(
            (request) async => http.Response('nope', 401)),
      );
      await client.post(Uri.parse('http://srv:8096/Users/AuthenticateByName'));
      await log.flush();

      expect(
        logText(),
        contains('WARN  [lexinema.source.emby] source=0 '
            'POST Users/AuthenticateByName 401 ('),
      );
      await log.dispose();
    });

    test('成功请求落 INFO', () async {
      final log = AppLog.start(dir, clock: () => clock);
      final clients = MediaServerClients(log: log);
      final client = clients.create(
        subsystem: AppLog.source('jellyfin'),
        prefix: 'source=1 ',
        transport: () =>
            MockClient((request) async => http.Response('{}', 200)),
      );
      await client.get(Uri.parse('http://srv:8096/Users/1/Views'));
      await log.flush();
      expect(logText(),
          contains('INFO  [lexinema.source.jellyfin] source=1 GET Users/1/Views 200'));
      await log.dispose();
    });
  });

  group('client_mapping', () {
    test('剧集标题 / 普通标题', () {
      const episode = CatalogItemData(
        id: 'e1',
        name: '第一集',
        type: 'Episode',
        seriesName: '某剧',
        parentIndexNumber: 2,
        indexNumber: 3,
      );
      expect(catalogItemTitle(episode), '某剧 · S02E03 第一集');
      const movie = CatalogItemData(id: 'm1', name: '电影', type: 'Movie');
      expect(catalogItemTitle(movie), '电影');
      expect(mapCatalogView(const CatalogViewData(id: 'v', name: '库')).name, '库');
    });
  });
}
