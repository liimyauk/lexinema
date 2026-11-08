import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/media_repository.dart';
import 'package:lexinema/db/remote_favorites_repository.dart';
import 'package:lexinema/db/sources_repository.dart';
import 'package:lexinema/services/favorite_service.dart';
import 'package:lexinema/services/media_item_actions.dart';
import 'package:lexinema/services/media_server_registry.dart';
import 'package:lexinema/services/played_service.dart';
import 'package:lexinema/services/remote_media_catalog_service.dart';
import 'package:lexinema/sources/jellyfin/jellyfin_emby_source.dart';
import 'package:lexinema/sources/media_source.dart';

/// Emby/Jellyfin 周边服务（P2）：
/// * `media_server_registry` —— 登录态集中判断；
/// * `media_item_actions` / `favorite_service` / `played_service` —— 服务端动作 +
///   本地镜像（`remote_favorites` / `user_data`）对齐；
/// * `remote_media_catalog_service` —— 按节的新鲜度缓存。

http.Response _ok(Object data) => http.Response.bytes(
      utf8.encode(jsonEncode(data)),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

/// 记录请求 + 固定登录的客户端。
class _Srv {
  final List<http.Request> requests = [];

  http.Client build() => MockClient((req) async {
        requests.add(req);
        if (req.url.path.endsWith('AuthenticateByName')) {
          return _ok({
            'AccessToken': 'T0K',
            'User': {'Id': 'U1', 'Name': 'bob'}
          });
        }
        if (req.url.path == '/Users/U1/Items') {
          return _ok({
            'Items': [
              {'Id': 'i1', 'Name': '一', 'Type': 'Movie'},
              {'Id': 'i2', 'Name': '二', 'Type': 'Movie'},
            ]
          });
        }
        if (req.url.path == '/Users/U1/Views') {
          return _ok({
            'Items': [
              {'Id': 'v1', 'Name': '电影'}
            ]
          });
        }
        return http.Response('', 204);
      });
}

JellyfinEmbySource _source(_Srv srv) => JellyfinEmbySource(SourceConfig(
      id: 'emby-1',
      kind: SourceKind.emby,
      name: 'Emby',
      address: 'http://srv:8096',
      username: 'u',
      password: 'p',
    ))..client = srv.build();

void main() {
  late Directory dir;
  late LexinemaDatabase db;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_media_services');
    db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
  });

  tearDown(() {
    db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  /// `remote_favorites.source_id` 外键指向 `sources.id`：镜像前先建源行。
  int insertSource() =>
      SourcesRepository(db).insert(const SourceRow(type: 'emby', name: 'Emby'));

  group('MediaServerRegistry', () {
    test('登记 / 登录态 / 移除', () async {
      final registry = MediaServerRegistry();
      final src = _source(_Srv());
      registry.register('emby-1', src);
      expect(registry.source('emby-1'), same(src));
      expect(registry.isLoggedIn('emby-1'), isFalse);
      await src.ensureLogin();
      expect(registry.isLoggedIn('emby-1'), isTrue);
      expect(registry.needsReauth('emby-1'), isFalse);
      registry.remove('emby-1');
      expect(registry.source('emby-1'), isNull);
      expect(registry.needsReauth('emby-1'), isFalse);
    });
  });

  group('MediaItemActions', () {
    test('收藏：服务端成功 → remote_favorites 落一行；取消 → 删除', () async {
      final srv = _Srv();
      final src = _source(srv);
      final repo = RemoteFavoritesRepository(db);
      final actions = MediaItemActions(favorites: repo);
      final rowId = insertSource();

      await src.ensureLogin();
      final next = await actions.toggleFavorite(
          source: src, sourceRowId: rowId, itemId: 'i1', favorite: true);
      expect(next, isTrue);
      expect(repo.contains(rowId, 'i1'), isTrue);

      final off = await actions.toggleFavorite(
          source: src, sourceRowId: rowId, itemId: 'i1', favorite: false);
      expect(off, isFalse);
      expect(repo.contains(rowId, 'i1'), isFalse);
    });

    test('已看：服务端成功 → user_data.play_count+1；取消 → played=0', () async {
      final srv = _Srv();
      final src = _source(srv);
      final media = MediaRepository(db);
      final actions = MediaItemActions(media: media);

      final entryId = media.insertEntry(
          const EntryRow(kind: 'movie', title: '电影'));
      await src.ensureLogin();

      await actions.setPlayed(
          source: src, itemId: 'i1', played: true, entryId: entryId);
      var data = media.userData(entryId);
      expect(data.played, isTrue);
      expect(data.playCount, 1);

      await actions.setPlayed(
          source: src, itemId: 'i1', played: false, entryId: entryId);
      data = media.userData(entryId);
      expect(data.played, isFalse);
    });
  });

  group('FavoriteService', () {
    test('refresh 拉服务端收藏并对账本地镜像', () async {
      final srv = _Srv();
      final src = _source(srv);
      final repo = RemoteFavoritesRepository(db);
      final service = FavoriteService(repo);
      final rowId = insertSource();

      await src.ensureLogin();
      final items = await service.refresh(src, rowId);
      expect(items.map((e) => e.id), ['i1', 'i2']);
      expect(repo.keys(rowId), containsAll(['i1', 'i2']));
      expect(service.isFavorite(rowId, 'i1'), isTrue);
    });
  });

  group('PlayedService', () {
    test('进度只前进不后退', () {
      final media = MediaRepository(db);
      final service = PlayedService(media);
      final entryId = media.insertEntry(
          const EntryRow(kind: 'movie', title: '电影'));
      service.mergeProgress(entryId, 5000);
      expect(service.resumePositionMs(entryId), 5000);
      service.mergeProgress(entryId, 3000); // 回退被忽略
      expect(service.resumePositionMs(entryId), 5000);
      service.mergeProgress(entryId, 8000);
      expect(service.resumePositionMs(entryId), 8000);
    });

    test('setPlayed 发服务端并落本地', () async {
      final srv = _Srv();
      final src = _source(srv);
      final media = MediaRepository(db);
      final service = PlayedService(media);
      final entryId = media.insertEntry(
          const EntryRow(kind: 'movie', title: '电影'));
      await src.ensureLogin();
      srv.requests.clear();

      await service.setPlayed(src, itemId: 'i1', played: true, entryId: entryId);
      expect(srv.requests.single.url.path, '/Users/U1/PlayedItems/i1');
      expect(service.isPlayed(entryId), isTrue);
    });
  });

  group('RemoteMediaCatalogService', () {
    test('新鲜期内命中缓存；force 或 invalidate 后重取', () async {
      final srv = _Srv();
      final src = _source(srv);
      final catalog =
          RemoteMediaCatalogService(freshness: const Duration(minutes: 5));
      await src.ensureLogin();
      srv.requests.clear();

      await catalog.views(src);
      await catalog.views(src); // 命中缓存
      expect(srv.requests.where((r) => r.url.path.endsWith('/Views')), hasLength(1));

      await catalog.views(src, force: true); // 强制重取
      expect(srv.requests.where((r) => r.url.path.endsWith('/Views')), hasLength(2));

      catalog.invalidate('emby-1');
      await catalog.views(src);
      expect(srv.requests.where((r) => r.url.path.endsWith('/Views')), hasLength(3));
    });

    test('items 按视图分别缓存', () async {
      final srv = _Srv();
      final src = _source(srv);
      final catalog = RemoteMediaCatalogService();
      await src.ensureLogin();
      srv.requests.clear();

      await catalog.items(src, 'v1');
      await catalog.items(src, 'v1');
      expect(srv.requests.where((r) => r.url.path == '/Users/U1/Items'),
          hasLength(1));
    });
  });
}
