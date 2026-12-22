import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../services/logging/app_log.dart';
import '../../l10n/app_strings.dart';
import '../../services/media_server_registry.dart';
import '../../services/network_exception.dart';
import '../media_source.dart';
import '../plex/plex_connections.dart' show decodePlexConnections;
import '../server_address_probe.dart';
import 'generated/client_mapping.dart';
import 'jellyfin_api_gateway.dart';
import 'jellyfin_websocket_service.dart';

/// Emby/Jellyfin 媒体源 —— 对应原版
/// `sources/jellyfin/jellyfin_emby_source.dart`。
///
/// Emby 与 Jellyfin 共用同一套 REST + WebSocket 协议，原版**只有一个**实现类，
/// 但**日志子系统按源类型分开**（原版动态日志实测两者并存）：
/// ```
/// WARN  [lexinema.source.emby] source=0 POST Users/AuthenticateByName 401 (1019 ms)
/// INFO  [lexinema.source.jellyfin] source=1 WebSocket connected
/// ```
/// 因此 [subsystem] 由 `config.kind` 决定：`SourceKind.emby` →
/// `lexinema.source.emby`，`SourceKind.jellyfin` → `lexinema.source.jellyfin`。
///
/// 本阶段补齐：
/// - 完整端点面（Catalog/Resume/Latest/Filters/Favorites/Played/Search/Users/Me）；
/// - WebSocket（`source=<id> WebSocket connected`）；
/// - 会话复用（`SourceConfig.extra` 里存 token/userId，启动不重复登录）；
/// - 认证失败语义（登录被拒 / 会话失效 → [JellyfinAuthException] 契约文案）；
/// - 网络错误归一化（[SourceUnreachableException] 契约文案）。
class JellyfinEmbySource extends MediaSource implements MediaServerAuth {
  JellyfinEmbySource(
    this.config, {
    http.Client? client,
    AppLog? log,
    WebSocketTransportFactory? webSocketConnector,
  })  : log = log,
        _webSocketConnector = webSocketConnector {
    subsystem = AppLog.source(
        config.kind == SourceKind.jellyfin ? 'jellyfin' : 'emby');
    gateway = JellyfinApiGateway(
      baseUrl: config.address,
      sourceId: config.id,
      client: client,
      log: log,
      subsystem: subsystem,
      isEmby: config.kind == SourceKind.emby,
    );
    _restoreStoredSession();
  }

  @override
  final SourceConfig config;

  final AppLog? log;
  final WebSocketTransportFactory? _webSocketConnector;

  /// 日志落点：`lexinema.source.emby` / `lexinema.source.jellyfin`（见类注释）。
  late final String subsystem;

  late final JellyfinApiGateway gateway;
  JellyfinWebSocketService? _socket;

  /// 「此媒体源需要重新登录。」的判据：无法静默恢复的认证失败。
  @override
  bool needsReauth = false;

  /// 多地址探活（1.1.1）：`connections_json` 里有多个候选（或设了首选地址）
  /// 时，按「首选 → 手动主地址 → 其余候选」逐个 `GET /System/Info/Public`
  /// （无需认证；token `systemInfoPublicGet`），第一个存活者切换 [gateway]。
  /// 全部连不上抛 [SourceUnreachableException]（契约文案）。
  ///
  /// 单候选源是空操作（保持 1.0.0 直连行为，不发探测请求）。
  Future<void> resolveAddress() async {
    final plan = decodePlexConnections(
        config.extra['connectionsJson'] as String?);
    final manual = config.address.trim();
    final candidates = <String>[
      if (manual.isNotEmpty) manual,
      ...plan.ordered.where((c) => c != manual),
    ];
    if (candidates.length <= 1 && plan.preferred == null) return;
    final alive = await probeServerAddresses(candidates, gateway.client);
    if (alive != null) {
      gateway.rebase(alive);
      return;
    }
    throw SourceUnreachableException(S.serverUnreachableAll);
  }

  /// 可注入的 HTTP 客户端（测试用 MockClient；生产由 AppState 装配日志+重试链）。
  http.Client get client => gateway.client;
  set client(http.Client value) => gateway.client = value;

  JellyfinSession? get session => gateway.session;

  /// 是否已有可用会话。
  @override
  bool get isLoggedIn => gateway.session != null;

  /// `source=<id> ` 行前缀。
  String get prefix => gateway.prefix;

  /// 启动时从源配置恢复会话（不重复登录）。
  void _restoreStoredSession() {
    final token = config.extra['accessToken']?.toString();
    final userId = config.extra['userId']?.toString();
    if (token != null && token.isNotEmpty && userId != null && userId.isNotEmpty) {
      gateway.session = JellyfinSession(
        accessToken: token,
        userId: userId,
        userName: config.extra['userName']?.toString() ?? '',
        isAdministrator: config.extra['isAdministrator'] == true,
      );
    }
  }

  /// 登录态需要回写到源配置的字段（`app.json` 的 `extra`）。
  @override
  Map<String, dynamic> sessionExtra() {
    final s = gateway.session;
    if (s == null) return const {};
    return {
      'accessToken': s.accessToken,
      'userId': s.userId,
      'userName': s.userName,
      'isAdministrator': s.isAdministrator,
    };
  }

  /// 退出登录：丢掉内存里的 token（源配置的 `extra` 由 AppState 侧清理）。
  @override
  void signOut() {
    gateway.signOut();
    needsReauth = false;
  }

  /// 未登录则登录（用户名/密码取自源配置）。[force] 强制重新登录。
  ///
  /// 凭据被拒 → [JellyfinAuthException]（`expired=false`）并置 [needsReauth]；
  /// 网络不可达 → [SourceUnreachableException]。
  @override
  Future<void> ensureLogin({bool force = false}) async {
    if (!force && gateway.session != null) return;
    // 1.2.1：认证失败后不再持续频繁重试，直到用户显式重新登录（force: true）。
    if (!force && needsReauth) {
      throw const JellyfinAuthException(
          'POST', JellyfinApiGateway.pAuthenticate, 401);
    }
    try {
      await gateway.authenticate(config.username, config.password);
      needsReauth = false;
      log?.info(subsystem,
          '${gateway.prefix}Authenticated as ${gateway.session!.userName}');
    } on JellyfinAuthException {
      needsReauth = true;
      rethrow;
    } catch (e) {
      throw _translateNetwork(e);
    }
  }

  /// 带自动重登的操作包装：token 失效且本地有密码时静默重登一次再重试。
  Future<T> _authed<T>(Future<T> Function() action) async {
    await ensureLogin();
    try {
      return await _translateNetworkCall(action);
    } on JellyfinAuthException catch (e) {
      if (!e.expired || config.password.isEmpty) {
        needsReauth = true;
        rethrow;
      }
      await ensureLogin(force: true);
      try {
        return await _translateNetworkCall(action);
      } on JellyfinAuthException {
        // 重登后仍失效：需要用户重新登录。
        needsReauth = true;
        rethrow;
      }
    }
  }

  Future<T> _translateNetworkCall<T>(Future<T> Function() action) async {
    try {
      return await action();
    } catch (e) {
      throw _translateNetwork(e);
    }
  }

  /// 把 dart:io / http 的网络异常归一成原版契约的 [SourceUnreachableException]；
  /// 其他异常（含认证异常）原样返回。
  Object _translateNetwork(Object error) {
    if (error is JellyfinAuthException || error is JellyfinApiException) {
      return error;
    }
    if (error is SocketException || error is HttpException) {
      return SourceUnreachableException(
        error is SocketException ? error.message : '$error',
        uri: Uri.tryParse(gateway.base),
      );
    }
    if (error is http.ClientException) {
      return SourceUnreachableException(error.message,
          uri: Uri.tryParse(gateway.base));
    }
    return error;
  }

  // ---------- 媒体库 ----------

  @override
  Future<List<CatalogView>> catalogViews() async {
    final views = await _authed(() => gateway.views());
    return views.map(mapCatalogView).toList();
  }

  @override
  Future<List<CatalogItem>> catalogItems(String viewId) async {
    final items = await _authed(() => gateway.items(parentId: viewId));
    return items.map(_toCatalogItem).toList();
  }

  /// 最近添加（`/Items/Latest`）。
  Future<List<CatalogItem>> latestItems({String? parentId, int limit = 20}) async {
    final items =
        await _authed(() => gateway.latest(parentId: parentId, limit: limit));
    return items.map(_toCatalogItem).toList();
  }

  /// 随机发现（`SortBy=Random`，电影与剧集）。
  Future<List<CatalogItem>> randomItems({int limit = 16}) async {
    final items = await _authed(() => gateway.items(
          sortBy: 'Random',
          includeItemTypes: 'Movie,Series',
          limit: limit,
        ));
    return items.map(_toCatalogItem).toList();
  }

  /// 合集与片单（`IncludeItemTypes=BoxSet`）。
  Future<List<CatalogItem>> collectionItems({int limit = 20}) async {
    final items = await _authed(() => gateway.items(
          includeItemTypes: 'BoxSet',
          sortBy: 'SortName',
          limit: limit,
        ));
    return items.map(_toCatalogItem).toList();
  }

  /// 高分未看（`SortBy=CommunityRating` + `Filters=IsUnplayed`）。
  Future<List<CatalogItem>> topRatedUnwatchedItems({int limit = 16}) async {
    final items = await _authed(() => gateway.items(
          sortBy: 'CommunityRating',
          sortOrder: 'Descending',
          filters: 'IsUnplayed',
          includeItemTypes: 'Movie,Series',
          limit: limit,
        ));
    return items.map(_toCatalogItem).toList();
  }

  /// 最近看完的电影/剧集（`SortBy=DatePlayed` + `Filters=IsPlayed`）。
  Future<List<CatalogItem>> recentlyPlayedItems({int limit = 6}) async {
    final items = await _authed(() => gateway.items(
          sortBy: 'DatePlayed',
          sortOrder: 'Descending',
          filters: 'IsPlayed',
          includeItemTypes: 'Movie,Series',
          limit: limit,
        ));
    return items.map(_toCatalogItem).toList();
  }

  /// 续播（`/Items/Resume`，回退 `/UserItems/Resume`）。
  Future<List<CatalogItem>> resumeItems({int limit = 20}) async {
    final items = await _authed(() => gateway.resume(limit: limit));
    return items.map(_toCatalogItem).toList();
  }

  /// 收藏列表（`Filters=IsFavorite`）。
  Future<List<CatalogItem>> favoriteItems({int limit = 200}) async {
    final items = await _authed(() => gateway.favoriteItems(limit: limit));
    return items.map(_toCatalogItem).toList();
  }

  /// 「接下来」（`/Shows/NextUp`；服务器首页第二栏目，P17 补齐契约端点）。
  ///
  /// 1.2.3：Emby 源传 `EnableResumable=false`，与 Emby 4.6+ 官方一致（下一集已在
  /// 「继续观看」中展示，不与「接下来」重复）。
  @override
  Future<List<CatalogItem>> nextUpItems({int limit = 20}) async {
    final items = await _authed(() => gateway.nextUp(
          limit: limit,
          enableResumable: config.kind == SourceKind.emby ? false : null,
        ));
    return items.map(_toCatalogItem).toList();
  }

  /// 1.2.3：对「继续观看」和「接下来」做客户端去重，确保同一条目或同一剧集不会在
  /// Emby 4.6+ 首页两栏重复出现。
  static List<CatalogItem> deduplicateNextUp(
    List<CatalogItem> resume,
    List<CatalogItem> nextUp,
  ) {
    if (resume.isEmpty || nextUp.isEmpty) return nextUp;
    final resumeIds = <String>{};
    final resumeSeriesIds = <String>{};
    for (final item in resume) {
      resumeIds.add(item.id);
      if (item.seriesId != null && item.seriesId!.isNotEmpty) {
        resumeSeriesIds.add(item.seriesId!);
      }
    }
    return nextUp.where((item) {
      if (resumeIds.contains(item.id)) return false;
      if (item.seriesId != null &&
          item.seriesId!.isNotEmpty &&
          resumeSeriesIds.contains(item.seriesId!)) {
        return false;
      }
      return true;
    }).toList();
  }

  /// 排序/筛选/分页的目录查询（原版库详情页数据面：服务端
  /// `SortBy`/`SortOrder`/`Filters`/`Genres`/`Years`/`OfficialRatings`，
  /// `StartIndex` 增量加载 + `TotalRecordCount` 判断收尾）。
  @override
  Future<CatalogPage?> catalogPage(
    String parentId,
    CatalogQuery query, {
    int startIndex = 0,
    int limit = 100,
    bool recursive = true,
    String includeItemTypes = 'Movie,Series',
  }) async {
    final page = await _authed(() => gateway.itemsPage(
          parentId: parentId,
          sortBy: query.sortBy,
          sortOrder: query.sortOrderWire,
          filters: query.filtersWire.isEmpty ? null : query.filtersWire,
          genres: query.genres.isEmpty ? null : query.genres.join(','),
          years: query.years.isEmpty ? null : query.years.join(','),
          officialRatings: query.officialRatings.isEmpty
              ? null
              : query.officialRatings.join(','),
          limit: limit,
          startIndex: startIndex,
          recursive: recursive,
          includeItemTypes: includeItemTypes,
        ));
    return CatalogPage(
      items: page.items.map(_toCatalogItem).toList(),
      totalRecordCount: page.totalRecordCount,
    );
  }

  /// 剧集/季的下级 Episode；走契约内的 `/Users/{uid}/Items`（ParentId +
  /// IncludeItemTypes=Episode），不用非契约的 `/Shows/...` 端点。
  /// 超大剧集按 500/页循环 `StartIndex` 取全量（单次 `Limit=2000` 会截断）。
  @override
  Future<List<CatalogItem>> catalogEpisodes(String parentId,
      {bool recursive = false}) async {
    final items = await _authed(() => gateway.itemsPaged(
          parentId: parentId,
          includeItemTypes: 'Episode',
          recursive: recursive,
          sortBy: 'ParentIndexNumber,IndexNumber,SortName',
        ));
    final out = items.map(_toCatalogItem).toList();
    out.sort((a, b) {
      final sa = a.seasonNumber ?? 0x7fffffff;
      final sb = b.seasonNumber ?? 0x7fffffff;
      if (sa != sb) return sa.compareTo(sb);
      final ea = a.episodeNumber ?? 0x7fffffff;
      final eb = b.episodeNumber ?? 0x7fffffff;
      if (ea != eb) return ea.compareTo(eb);
      return a.title.compareTo(b.title);
    });
    return out;
  }

  /// 条目详情（`GET /Users/{uid}/Items/{id}`）：演职人员头像走
  /// `/Items/{pid}/Images/Primary?tag=People[].PrimaryImageTag`。
  @override
  Future<CatalogItemDetail?> itemDetail(String itemId) async {
    final data = await _authed(() => gateway.itemDetail(itemId));
    return CatalogItemDetail(
      item: _toCatalogItem(data.item),
      people: [
        for (final p in data.people)
          if (p.id.isNotEmpty)
            CatalogPerson(
              id: p.id,
              name: p.name,
              type: p.type,
              role: p.role,
              imageUrl: gateway.posterUrl(p.id, tag: p.primaryImageTag),
            ),
      ],
      genres: data.genres,
      backdropUrls: [
        for (final tag in data.backdropImageTags)
          if (gateway.backdropUrl(itemId, tag) case final url?) url,
      ],
      communityRating: data.communityRating,
      officialRating: data.officialRating,
    );
  }

  /// 相似推荐（`GET /Items/{id}/Similar?UserId=…`）。
  @override
  Future<List<CatalogItem>> similarItems(String itemId) async {
    final items = await _authed(() => gateway.similar(itemId));
    return items.map(_toCatalogItem).toList();
  }

  /// 人物的参演条目（`PersonIds=…` 过滤，分页取全量）。
  @override
  Future<List<CatalogItem>> personItems(String personId) async {
    final items = await _authed(() => gateway.personItems(personId));
    return items.map(_toCatalogItem).toList();
  }

  /// 服务器内搜索（`SearchTerm=…`）。
  Future<List<CatalogItem>> searchItems(String term,
      {String? parentId, int limit = 100}) async {
    final items = await _authed(() =>
        gateway.search(term, parentId: parentId, limit: limit));
    return items.map(_toCatalogItem).toList();
  }

  /// 可筛选字段（`/Items/Filters`）。
  Future<CatalogFilters> filters({String? parentId}) =>
      _authed(() => gateway.filters(parentId: parentId));

  /// 可筛选字段，带本地推导兜底：老版 Emby 没有 `/Items/Filters`
  /// （真机 10.0.0.6 恒 404「找不到文件」）时，从库条目全集
  /// （`Fields=Genres,OfficialRating` 随 items 下发）收集类型/年份/家长分级。
  Future<CatalogFilters> filtersWithFallback({String? parentId}) async {
    try {
      return await filters(parentId: parentId);
    } on JellyfinApiException catch (e) {
      if (e.statusCode != 404) rethrow;
    }
    final items = await _authed(() => gateway.items(
          parentId: parentId,
          limit: 2000,
        ));
    final genres = <String>{};
    final ratings = <String>{};
    final years = <int>{};
    for (final item in items) {
      genres.addAll(item.genres);
      if (item.officialRating != null && item.officialRating!.isNotEmpty) {
        ratings.add(item.officialRating!);
      }
      if (item.productionYear != null) years.add(item.productionYear!);
    }
    return CatalogFilters(
      genres: genres.toList()..sort(),
      years: years.toList()..sort((a, b) => b.compareTo(a)),
      officialRatings: ratings.toList()..sort(),
    );
  }

  /// 当前用户（`/Users/Me`）。会话失效时会先尝试重登。
  Future<CatalogItemUser> currentUser() async {
    final data = await _authed(() => gateway.currentUser());
    return CatalogItemUser(
      id: (data['Id'] ?? '').toString(),
      name: (data['Name'] ?? '').toString(),
    );
  }

  CatalogItem _toCatalogItem(CatalogItemData d) {
    final serverHeaders = gateway.session == null
        ? const <String, String>{}
        : {'X-Emby-Token': gateway.session!.accessToken};
    final versions = <MediaVersion>[
      for (final ms in d.mediaSources)
        MediaVersion(
          id: ms.id.isNotEmpty ? ms.id : d.id,
          name: ms.name,
          streamRef: gateway.streamUrl(d.id, mediaSource: ms),
          container: ms.container,
          videoCodec: ms.videoCodec,
          width: ms.width,
          height: ms.height,
          bitrate: ms.bitrate,
          sizeBytes: ms.size,
          isRemote: ms.remoteDirectUrl != null,
          headers: ms.remoteDirectUrl != null ? const {} : serverHeaders,
        ),
    ];
    final primaryMs = d.mediaSources.isNotEmpty ? d.mediaSources.first : null;
    final primaryStreamRef = gateway.streamUrl(d.id, mediaSource: primaryMs);
    final isPrimaryRemote = primaryMs?.remoteDirectUrl != null;
    return mapCatalogItem(
      d,
      streamRef: primaryStreamRef,
      posterUrl: gateway.posterUrl(d.posterItemId ?? d.id, tag: d.posterTag),
      stillUrl: d.isEpisode && d.episodeImageTag != null
          ? gateway.posterUrl(d.id, tag: d.episodeImageTag)
          : null,
      backdropUrl: d.backdropItemId != null && d.backdropTag != null
          ? gateway.backdropUrl(d.backdropItemId!, d.backdropTag!)
          : null,
      logoUrl: d.logoItemId != null && d.logoTag != null
          ? gateway.logoUrl(d.logoItemId!, d.logoTag!, maxWidth: 640)
          : null,
      headers: isPrimaryRemote ? const {} : serverHeaders,
      mediaVersions: versions,
    );
  }

  // ---------- 收藏 / 已看 / 继续观看移除 ----------

  /// 切换收藏；返回目标状态（服务端动作成功后）。
  Future<bool> setFavorite(String itemId, bool favorite) async {
    await _authed(() => gateway.setFavorite(itemId, favorite));
    return favorite;
  }

  /// 切换已看；返回目标状态。
  Future<bool> setPlayed(String itemId, bool played) async {
    await _authed(() => gateway.setPlayed(itemId, played));
    return played;
  }

  /// 1.2.2：从「继续观看」移除。
  Future<void> hideFromResume(String itemId) async {
    await _authed(() => gateway.hideFromResume(itemId));
  }

  // ---------- 目录浏览（Emby 不走文件树） ----------

  @override
  Future<List<RemoteEntry>> list(String path) async => const [];

  @override
  Future<StreamTarget> openEntry(RemoteEntry entry) async =>
      StreamTarget(url: entry.path);

  // ---------- 播放进度上报（/Sessions/Playing*） ----------

  Future<void> reportStart(String itemId,
          {int? positionTicks, String? playSessionId}) =>
      _authed(() => gateway.reportStart(itemId,
          positionTicks: positionTicks, playSessionId: playSessionId));

  Future<void> reportProgress(
    String itemId, {
    int? positionTicks,
    int? durationTicks,
    bool? isPaused,
    String? playSessionId,
  }) =>
      _authed(() => gateway.reportProgress(itemId,
          positionTicks: positionTicks,
          durationTicks: durationTicks,
          isPaused: isPaused,
          playSessionId: playSessionId));

  Future<void> reportStopped(String itemId,
          {int? positionTicks, String? playSessionId}) =>
      _authed(() => gateway.reportStopped(itemId,
          positionTicks: positionTicks, playSessionId: playSessionId));

  // ---------- WebSocket ----------

  /// 建立会话推送连接（`source=<id> WebSocket connected`）。
  Future<JellyfinWebSocketService> connectWebSocket() async {
    await ensureLogin();
    final existing = _socket;
    if (existing != null && existing.isConnected) return existing;
    if (existing != null) unawaited(existing.stop());
    final socket = JellyfinWebSocketService(
      sourceId: config.id,
      baseUrl: gateway.base,
      accessToken: gateway.session!.accessToken,
      deviceId: gateway.deviceId,
      connector: _webSocketConnector,
      log: log,
      subsystem: subsystem,
    );
    _socket = socket;
    await socket.start();
    return socket;
  }

  Future<void> disconnectWebSocket() async {
    await _socket?.stop();
    _socket = null;
  }
}

/// `/Users/Me` 的精简结果。
class CatalogItemUser {
  const CatalogItemUser({required this.id, required this.name});

  final String id;
  final String name;
}
