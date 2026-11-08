@Tags(['live'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lexinema/services/logging/app_log.dart';
import 'package:lexinema/services/media_server_clients.dart';
import 'package:lexinema/sources/jellyfin/jellyfin_api_gateway.dart';
import 'package:lexinema/sources/jellyfin/jellyfin_emby_source.dart';
import 'package:lexinema/sources/media_source.dart';

/// 真机联调测试（默认跳过）。
///
/// 默认 `flutter test` 不跑；需要真服务器时显式给环境变量：
/// ```
/// LEXINEMA_LIVE_EMBY=http://10.0.0.6:8095 \
/// LEXINEMA_LIVE_USER=admin LEXINEMA_LIVE_PASSWORD=*** \
///   flutter test test/live_emby_test.dart
/// ```
/// 目的：用**生产同一套代码路径**（`MediaServerClients` 日志+重试链 →
/// `JellyfinApiGateway` → `JellyfinEmbySource`）打真服务器，验证
/// 认证/媒体库/最近添加/续播/收藏/搜索/WebSocket 全链路，并核对
/// 请求日志集合与 `contract/endpoints.txt` 一致。
void main() {
  final base = Platform.environment['LEXINEMA_LIVE_EMBY'] ?? '';
  final user = Platform.environment['LEXINEMA_LIVE_USER'] ?? '';
  final password = Platform.environment['LEXINEMA_LIVE_PASSWORD'] ?? '';
  final enabled = base.isNotEmpty && user.isNotEmpty && password.isNotEmpty;

  test('live Emby：认证 + 媒体库 + 续播/收藏/搜索 + WebSocket', () async {
    final dir = Directory.systemTemp.createTempSync('lexinema-live-');
    final log = AppLog.start(dir);
    final clients = MediaServerClients(log: log);
    final cfg = SourceConfig(
      id: 'live',
      kind: SourceKind.emby,
      name: 'live',
      address: base,
      username: user,
      password: password,
    );
    final src = JellyfinEmbySource(
      cfg,
      client: clients.create(
        subsystem: AppLog.source('emby'),
        prefix: 'source=live ',
      ),
      log: log,
    );

    addTearDown(() async {
      src.signOut();
      await src.disconnectWebSocket();
      await log.dispose();
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    // 1) 认证
    await src.ensureLogin();
    expect(src.gateway.session, isNotNull, reason: '登录应成功');
    // ignore: avoid_print
    print('[live] session user=${src.gateway.session!.userName} '
        'admin=${src.gateway.session!.isAdministrator}');

    // 2) 媒体库视图 + 第一个视图的条目
    final views = await src.catalogViews();
    expect(views, isNotEmpty, reason: '服务器应有媒体库视图');
    // ignore: avoid_print
    print('[live] views=${views.map((v) => v.name).toList()}');
    final items = await src.catalogItems(views.first.id);
    // ignore: avoid_print
    print('[live] items in "${views.first.name}" = ${items.length}');
    // 电视库必须列「剧集(Series)」而不是一集一集的 Episode：真机上列 Episode 会
    // 得到 1296 条且其自身封面 500 全坏（原版只缓存 Series/Movie/CollectionFolder）。
    if (views.first.name.contains('电视') || views.first.name.contains('剧')) {
      expect(items.first.title.contains(' · S'), isFalse,
          reason: '电视库不该列出 Episode（标题里带 SxxExx）');
    }
    // 随机抽 3 个封面 URL 实际拉一次：必须 200 且是图片（真机曾因
    // `/Items/{episodeId}/Images/Primary` 500 导致封面全坏）。
    final withPoster = items.where((e) => e.posterUrl != null).take(3);
    for (final it in withPoster) {
      final res = await http.get(Uri.parse(it.posterUrl!));
      // ignore: avoid_print
      print('[live] poster ${it.posterUrl} -> ${res.statusCode} '
          '${res.headers['content-type']} ${res.bodyBytes.length}B');
      expect(res.statusCode, 200, reason: '封面应可加载: ${it.posterUrl}');
      expect(res.headers['content-type'], contains('image'));
    }
    expect(items.where((e) => e.posterUrl != null), isNotEmpty,
        reason: '媒体库条目应有封面');

    // 3) 最近添加 / 续播 / 收藏 / 搜索
    //    Emby 的 `/Items/Latest` 要带 ParentId 才有结果（不带时原样返回空集），
    //    故视图级 + 全局各取一次。
    final latestByView = <String, int>{};
    for (final v in views) {
      latestByView[v.name] = (await src.latestItems(parentId: v.id)).length;
    }
    final latest = await src.latestItems();
    final resume = await src.resumeItems();
    final favs = await src.favoriteItems();
    final hitsA = await src.searchItems('a');
    final hitsZh = await src.searchItems('电');
    // ignore: avoid_print
    print('[live] latest(by view)=$latestByView latest(global)=${latest.length} '
        'resume=${resume.length} favorites=${favs.length} '
        'search("a")=${hitsA.length} search("电")=${hitsZh.length}');

    // 4) WebSocket
    final ws = await src.connectWebSocket();
    expect(ws.isConnected, isTrue);
    await src.disconnectWebSocket();

    // 5) 日志核对：子系统 + 关键请求行
    await log.flush();
    final logFile = Directory('${dir.path}/logs')
        .listSync()
        .whereType<File>()
        .first;
    final text = logFile.readAsStringSync();
    // ignore: avoid_print
    print('[live] --- observed request lines ---');
    for (final line in text.split('\n')) {
      if (line.contains('POST ') || line.contains('GET ')) {
        // ignore: avoid_print
        print('[live] $line');
      }
    }
    expect(text, contains('[lexinema.source.emby]'));
    expect(text, contains('source=live POST Users/AuthenticateByName 200'));
    expect(text, contains('Users/${src.gateway.session!.userId}/Views 200'));
    expect(text, contains('source=live WebSocket connected'));

    // 观测到的请求路径必须落在契约端点集合内（`contract/endpoints.txt` 前 16 行）。
    // 日志里的路径不带前导 `/`（见 LoggedHttpClient._describe）；把具体 id 段
    // （userId / itemId，GUID 或数字）折叠掉后按「形状」比对。
    final uid = src.gateway.session!.userId;
    final idSeg = RegExp(r'^[0-9a-f]{16,}$', caseSensitive: false);
    String shape(String p) => p
        .split('/')
        .where((s) =>
            s.isNotEmpty &&
            !s.startsWith('{') &&
            s != uid &&
            !idSeg.hasMatch(s) &&
            int.tryParse(s) == null)
        .join('/');
    final observed = RegExp(r'source=live (?:GET|POST|PUT|DELETE) (\S+) 200')
        .allMatches(text)
        .map((m) => shape(m.group(1)!.split('?').first))
        .toSet();
    final contract =
        JellyfinApiGateway.contractPaths.map(shape).toSet();
    for (final p in observed) {
      expect(contract.contains(p), isTrue, reason: '未在契约中的请求路径: $p');
    }
    // ignore: avoid_print
    print('[live] observed shapes=${observed.toList()..sort()}');
  },
      skip: enabled
          ? false
          : '设置 LEXINEMA_LIVE_EMBY/LEXINEMA_LIVE_USER/LEXINEMA_LIVE_PASSWORD 后运行');
}
