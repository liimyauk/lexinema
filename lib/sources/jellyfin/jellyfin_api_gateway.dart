import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../services/logging/app_log.dart';
import '../../l10n/app_strings.dart';

/// Emby/Jellyfin REST 网关 —— 对应原版 `sources/jellyfin/jellyfin_api_gateway.dart`。
///
/// 原版用 swagger 生成的 chopper 客户端（`jellyfin_open_api.swagger.chopper.dart`），
/// 把端点拆成一堆方法。这里按契约 `contract/endpoints.txt` 逐个复刻同一批
/// **方法 + 路径模板**，并用 [contractPaths] 把覆盖面固定下来，供断言脚本比对：
///
/// ```
/// /Users/AuthenticateByName   POST  登录换 token
/// /Users/Me                   GET   当前用户
/// /Users/{userId}/Views       GET   媒体库列表（旧服回退 /UserViews）
/// /Users/{userId}/Items       GET   库内条目（递归）
/// /Users/{userId}/Items/Latest     GET   最近添加
/// /Users/{userId}/Items/Resume     GET   续播（新版）
/// /UserItems/Resume           GET   续播（旧版）
/// /Shows/NextUp               GET   接下来（剧集更新队列）
/// /Items/Filters              GET   可筛选字段
/// /Users/{userId}/FavoriteItems/{itemId}   POST/DELETE  收藏
/// /UserFavoriteItems/{itemId}             POST/DELETE  收藏（旧版）
/// /Users/{userId}/PlayedItems/{itemId}     POST/DELETE  已看
/// /UserPlayedItems/{itemId}               POST/DELETE  已看（旧版）
/// /Sessions/Playing[/Progress|/Stopped]    POST  播放进度
/// ```
///
/// 日志落 `lexinema.source.jellyfin`（契约里 Emby 与 Jellyfin **共用**这一个子系统，
/// 没有 `lexinema.source.emby`），行前缀 `source=<id> `，与原版
/// `source=1 WebSocket connected` 同形。
class JellyfinApiGateway {
  JellyfinApiGateway({
    required String baseUrl,
    required this.sourceId,
    http.Client? client,
    this.log,
    this.subsystem = 'lexinema.source.jellyfin',
    this.isEmby = false,
    this.clientName = 'Lexinema',
    this.deviceName = 'macOS',
    this.deviceId = 'lexinema',
    this.version = '1.2.3',
  })  : base = normalizeBase(baseUrl),
        client = client ?? http.Client();

  /// 归一化后的服务器根（无尾斜杠）。
  ///
  /// 可变：1.1.1 多地址探活（`/System/Info/Public`）后经 [rebase] 切换到
  /// 存活候选，后续 `uri()` 全部走新根。
  String base;

  /// 探活成功后切换服务器根（保持归一化形态）。
  void rebase(String newBase) {
    base = normalizeBase(newBase);
  }

  /// 源 id（日志/进度上报里用）。
  final String sourceId;

  /// 可注入（测试用 MockClient，生产用加了日志+重试的链）。
  http.Client client;

  final AppLog? log;
  final String subsystem;

  /// 是否为 Emby 源（1.2.2：对齐官方 Emby Web 请求头与参数，提升第三方 Emby 兼容性）。
  final bool isEmby;
  final String clientName;
  final String deviceName;
  final String deviceId;
  final String version;

  /// 登录后的会话。
  JellyfinSession? session;

  String get prefix => 'source=$sourceId ';

  // ---------- 端点契约（逐字路径模板） ----------

  static const String pAuthenticate = '/Users/AuthenticateByName';
  static const String pUsersMe = '/Users/Me';
  static const String pUsers = '/Users/';
  static const String pViews = '/Users/{userId}/Views';
  static const String pItems = '/Users/{userId}/Items';
  static const String pItemsLatest = '/Users/{userId}/Items/Latest';
  static const String pItemsResume = '/Users/{userId}/Items/Resume';
  static const String pUserItemsResume = '/UserItems/Resume';
  static const String pItemsFilters = '/Items/Filters';
  /// 「接下来」：`GET /Shows/NextUp`（原版 `showsNextUpGet`/`GetNextUp` 符号；
  /// 契约 `contract/endpoints.txt` 此前因提取白名单漏收，P17 已补）。
  static const String pShowsNextUp = '/Shows/NextUp';
  /// 旧服务器媒体库列表：`GET /UserViews?UserId=…`（原版 `Get user views.`）。
  static const String pUserViews = '/UserViews';
  static const String pFavoriteItem =
      '/Users/{userId}/FavoriteItems/{itemId}';
  static const String pUserFavoriteItem = '/UserFavoriteItems/{itemId}';
  static const String pPlayedItem = '/Users/{userId}/PlayedItems/{itemId}';
  static const String pUserPlayedItem = '/UserPlayedItems/{itemId}';
  static const String pSessionsPlaying = '/Sessions/Playing';
  static const String pSessionsProgress = '/Sessions/Playing/Progress';
  static const String pSessionsStopped = '/Sessions/Playing/Stopped';

  /// 条目详情：`GET /Users/{userId}/Items/{itemId}`（完整 DTO，含 `People`）。
  /// 契约前缀 `/Users/`（`contract/endpoints.txt` 第 14 行的通配段）。
  static const String pItemDetail = '/Users/{userId}/Items/{itemId}';

  /// 相似推荐：`GET /Items/{itemId}/Similar?UserId=…`。
  /// 契约前缀 `/Items/`（`contract/endpoints.txt` 第 3 行的通配段）。
  /// 真机 Emby 10.0.0.6 实测：Jellyfin 形态 200；老式 `/Users/{uid}/Items/{id}/Similar` 404。
  static const String pItemSimilar = '/Items/{itemId}/Similar';

  /// 覆盖到的端点集合（断言脚本用它比对 `contract/endpoints.txt` 的前 16 行）。
  static const List<String> contractPaths = <String>[
    pAuthenticate,
    pUsersMe,
    pViews,
    pItems,
    pItemsLatest,
    pItemsResume,
    pUserItemsResume,
    pItemsFilters,
    pShowsNextUp,
    pUserViews,
    pFavoriteItem,
    pUserFavoriteItem,
    pPlayedItem,
    pUserPlayedItem,
    pSessionsPlaying,
    pSessionsProgress,
    pSessionsStopped,
    pItemDetail,
    pItemSimilar,
  ];

  /// 去掉尾斜杠并补 scheme（原版同样宽容「只填 host:port」）。
  static String normalizeBase(String raw) {
    var value = raw.trim();
    if (value.isEmpty) return value;
    if (!value.startsWith('http://') && !value.startsWith('https://')) {
      value = 'http://$value';
    }
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  Uri uri(String path, [Map<String, String>? query]) {
    final resolved = Uri.parse('$base$path');
    return query == null || query.isEmpty
        ? resolved
        : resolved.replace(queryParameters: query);
  }

  Map<String, String> get authHeaders => <String, String>{
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'X-Emby-Authorization': 'MediaBrowser Client="$clientName", '
            'Device="$deviceName", DeviceId="$deviceId", Version="$version"'
            '${session != null ? ', Token="${session!.accessToken}"' : ''}',
        if (isEmby) ...{
          'X-Emby-Client': clientName,
          'X-Emby-Device-Name': deviceName,
          'X-Emby-Device-Id': deviceId,
          'X-Emby-Client-Version': version,
        },
        if (session != null) 'X-Emby-Token': session!.accessToken,
      };

  // ---------- 认证 ----------

  /// `POST /Users/AuthenticateByName`。
  ///
  /// 凭据错误（401/403）抛 [JellyfinAuthException]（`expired=false`），UI 落
  /// 契约文案「登录被拒绝，请检查用户名和密码。」；其他非 200 抛
  /// [JellyfinApiException]。
  Future<JellyfinSession> authenticate(String username, String password) async {
    final res = await client.post(
      uri(pAuthenticate),
      headers: authHeaders,
      body: jsonEncode({'Username': username, 'Pw': password}),
    );
    if (res.statusCode == 401 || res.statusCode == 403) {
      session = null;
      throw JellyfinAuthException('POST', pAuthenticate, res.statusCode);
    }
    if (res.statusCode != 200) {
      throw JellyfinApiException(
          'POST', pAuthenticate, res.statusCode, res.body);
    }
    final data = decodeJson(res.body);
    final token = _string(data['AccessToken']);
    final user = data['User'] is Map
        ? (data['User'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final userId = _string(user['Id']);
    if (token == null || userId == null) {
      throw JellyfinApiException(
          'POST', pAuthenticate, res.statusCode, 'missing AccessToken/User.Id');
    }
    session = JellyfinSession(
      accessToken: token,
      userId: userId,
      userName: _string(user['Name']) ?? '',
      isAdministrator: user['Policy'] is Map
          ? (user['Policy'] as Map)['IsAdministrator'] == true
          : false,
    );
    return session!;
  }

  /// 清掉本客户端持有的会话（退出登录 / token 失效后调用）。
  void signOut() => session = null;

  /// `GET /Users/Me`（校验 token 是否仍有效）。
  ///
  /// token 失效（401/403）时清掉会话并抛 `expired` 的
  /// [JellyfinAuthException]（契约文案「登录已失效，请重新登录」）。
  Future<Map<String, dynamic>> currentUser() async {
    final res = await client.get(uri(pUsersMe), headers: authHeaders);
    _expectOk('GET', pUsersMe, res);
    return decodeJson(res.body);
  }

  // ---------- 浏览 ----------

  /// `GET /Users/{userId}/Views`；旧服务器 404/405 时回退
  /// `GET /UserViews?UserId=…`（两者原版都存在，与续播回退同判据）。
  Future<List<CatalogViewData>> views() async {
    final userId = _requireUserId();
    final path = '/Users/$userId/Views';
    var res = await client.get(uri(path), headers: authHeaders);
    if (res.statusCode == 404 || res.statusCode == 405) {
      res = await client.get(
          uri(pUserViews, {'UserId': userId}), headers: authHeaders);
      _expectOk('GET', pUserViews, res);
    } else {
      _expectOk('GET', path, res);
    }
    final items = _itemsOf(res.body);
    return items
        .map((e) => CatalogViewData(
              id: _string(e['Id']) ?? '',
              name: _string(e['Name']) ?? '',
              collectionType: _string(e['CollectionType']),
              // 库卡封面（真机 10.0.0.6：视图 ImageTags 含 Primary）。
              primaryImageTag: _string((e['ImageTags'] is Map
                      ? (e['ImageTags'] as Map).cast<String, dynamic>()
                      : const <String, dynamic>{})['Primary']),
              childCount: e['ChildCount'] is int ? e['ChildCount'] as int : null,
            ))
        .where((v) => v.id.isNotEmpty)
        .toList();
  }

  /// `GET /Users/{userId}/Items`（递归取条目）。
  ///
  /// [includeItemTypes] 默认 `Movie,Series` —— **不含 Episode**：原版图片缓存里
  /// 只有 Series / Movie / CollectionFolder 三类，没有剧集条目；真机上带 Episode
  /// 会让电视库列出 1296 集（且剧集自身封面 500 全坏），而 `Movie,Series` 得到
  /// 57 部剧集、封面齐备。
  ///
  /// [sortOrder] 为服务端取值 `Ascending`/`Descending`（P17：原版库详情页
  /// 8 维度 × 升降序都走服务端 `SortBy`/`SortOrder`）；[filters] 为逗号分隔的
  /// `IsPlayed`/`IsUnplayed`/`IsFavorite`；[genres]/[years]/[officialRatings]
  /// 为筛选抽屉的逗号分隔取值。
  Future<List<CatalogItemData>> items({
    String? parentId,
    String includeItemTypes = 'Movie,Series',
    String sortBy = 'SortName',
    String? sortOrder,
    String? filters,
    String? genres,
    String? years,
    String? officialRatings,
    int limit = 2000,
    int? startIndex,
    bool recursive = true,
    String? searchTerm,
    String? personIds,
  }) async {
    final path = '/Users/${_requireUserId()}/Items';
    final res = await client.get(
      uri(path, {
        if (parentId != null && parentId.isNotEmpty) 'ParentId': parentId,
        'Recursive': '$recursive',
        'IncludeItemTypes': includeItemTypes,
        'SortBy': sortBy,
        if (sortOrder != null && sortOrder.isNotEmpty) 'SortOrder': sortOrder,
        if (filters != null && filters.isNotEmpty) 'Filters': filters,
        if (genres != null && genres.isNotEmpty) 'Genres': genres,
        if (years != null && years.isNotEmpty) 'Years': years,
        if (officialRatings != null && officialRatings.isNotEmpty)
          'OfficialRatings': officialRatings,
        'Limit': '$limit',
        if (startIndex != null) 'StartIndex': '$startIndex',
        'Fields': 'ProductionYear,Path,MediaSources,Overview,Genres,OfficialRating',
        if (searchTerm != null && searchTerm.isNotEmpty) 'SearchTerm': searchTerm,
        if (personIds != null && personIds.isNotEmpty) 'PersonIds': personIds,
        if (session != null) 'api_key': session!.accessToken,
      }),
      headers: authHeaders,
    );
    _expectOk('GET', path, res);
    return _itemsOf(res.body).map(_itemFrom).toList();
  }

  /// 单页取条目并带 `TotalRecordCount`（P17：库详情页滚动增量加载用；
  /// 原版 `_onScroll` 触底加载「加载更多」/「加载更多失败。」重试）。
  Future<ItemsPage> itemsPage({
    String? parentId,
    String includeItemTypes = 'Movie,Series',
    String sortBy = 'SortName',
    String? sortOrder,
    String? filters,
    String? genres,
    String? years,
    String? officialRatings,
    int limit = 100,
    int startIndex = 0,
    bool recursive = true,
    String? searchTerm,
  }) async {
    final path = '/Users/${_requireUserId()}/Items';
    final res = await client.get(
      uri(path, {
        if (parentId != null && parentId.isNotEmpty) 'ParentId': parentId,
        'Recursive': '$recursive',
        'IncludeItemTypes': includeItemTypes,
        'SortBy': sortBy,
        if (sortOrder != null && sortOrder.isNotEmpty) 'SortOrder': sortOrder,
        if (filters != null && filters.isNotEmpty) 'Filters': filters,
        if (genres != null && genres.isNotEmpty) 'Genres': genres,
        if (years != null && years.isNotEmpty) 'Years': years,
        if (officialRatings != null && officialRatings.isNotEmpty)
          'OfficialRatings': officialRatings,
        'Limit': '$limit',
        'StartIndex': '$startIndex',
        'Fields': 'ProductionYear,Path,MediaSources,Overview,Genres,OfficialRating',
        if (searchTerm != null && searchTerm.isNotEmpty) 'SearchTerm': searchTerm,
        if (session != null) 'api_key': session!.accessToken,
      }),
      headers: authHeaders,
    );
    _expectOk('GET', path, res);
    final data = decodeJson(res.body);
    final list = data['Items'] is List ? data['Items'] as List : const [];
    return ItemsPage(
      items: list
          .whereType<Map>()
          .map((e) => _itemFrom(e.cast<String, dynamic>()))
          .toList(),
      totalRecordCount: data['TotalRecordCount'] is int
          ? data['TotalRecordCount'] as int
          : list.length,
    );
  }

  /// 分页取全量：按 [pageSize] 循环 `StartIndex` 直到取满 `TotalRecordCount`
  /// 或单页不足一页（防御服务器不回 `TotalRecordCount` 的场景）。
  Future<List<CatalogItemData>> itemsPaged({
    String? parentId,
    String includeItemTypes = 'Episode',
    String sortBy = 'SortName',
    bool recursive = false,
    String? personIds,
    int pageSize = 500,
    int maxItems = 5000,
  }) async {
    final out = <CatalogItemData>[];
    var start = 0;
    while (out.length < maxItems) {
      final page = await items(
        parentId: parentId,
        includeItemTypes: includeItemTypes,
        sortBy: sortBy,
        limit: pageSize,
        startIndex: start,
        recursive: recursive,
        personIds: personIds,
      );
      out.addAll(page);
      if (page.length < pageSize) break;
      start += page.length;
    }
    return out.length > maxItems ? out.sublist(0, maxItems) : out;
  }

  /// `GET /Users/{userId}/Items/{itemId}` —— 条目详情（含 `People`/`Genres`/
  /// `BackdropImageTags`/评分；真机 10.0.0.6 实测 200）。
  Future<CatalogItemDetailData> itemDetail(String itemId) async {
    final path = '/Users/${_requireUserId()}/Items/$itemId';
    final res = await client.get(
      uri(path, {
        if (session != null) 'api_key': session!.accessToken,
      }),
      headers: authHeaders,
    );
    _expectOk('GET', path, res);
    return _detailFrom(decodeJson(res.body));
  }

  /// 远端外挂字幕轨（1.1.1 `downloadRemoteSubtitle` 面）：条目详情
  /// `MediaSources[].MediaStreams[]` 里 `Type=Subtitle && IsExternal` 的流。
  /// 返回原始字段（Index/Language/DisplayTitle/DeliveryUrl/MediaSourceId）。
  Future<List<Map<String, dynamic>>> externalSubtitleStreams(
      String itemId) async {
    final path = '/Users/${_requireUserId()}/Items/$itemId';
    final res = await client.get(
      uri(path, {
        'Fields': 'MediaStreams',
        if (session != null) 'api_key': session!.accessToken,
      }),
      headers: authHeaders,
    );
    _expectOk('GET', path, res);
    final body = decodeJson(res.body);
    final sources = (body['MediaSources'] ?? const []) as List;
    final out = <Map<String, dynamic>>[];
    for (final source in sources.whereType<Map>()) {
      final mediaSourceId = (source['Id'] ?? '').toString();
      for (final stream in ((source['MediaStreams'] ?? const []) as List)
          .whereType<Map>()) {
        if ((stream['Type'] ?? '').toString() != 'Subtitle') continue;
        if ((stream['IsExternal'] ?? false) != true) continue;
        final delivery = (stream['DeliveryUrl'] ?? '').toString();
        if (delivery.isEmpty) continue;
        out.add(<String, dynamic>{
          'Index': stream['Index'],
          'Language': (stream['Language'] ?? '').toString(),
          'DisplayTitle': (stream['DisplayTitle'] ?? '').toString(),
          'DeliveryUrl': delivery,
          'MediaSourceId': mediaSourceId,
        });
      }
    }
    return out;
  }

  /// DeliveryUrl → 绝对地址（补 api_key，直连或缓存代理都走它）。
  String deliveryUrl(Map<String, dynamic> stream) {
    final delivery = (stream['DeliveryUrl'] ?? '').toString();
    final absolute = delivery.startsWith('http') ? delivery : '$base$delivery';
    final uri0 = Uri.parse(absolute);
    if (uri0.queryParameters.containsKey('api_key')) return absolute;
    return uri0
        .replace(queryParameters: {
          ...uri0.queryParameters,
          if (session != null) 'api_key': session!.accessToken,
        })
        .toString();
  }

  /// `GET /Items/{itemId}/Similar?UserId=…` —— 相似推荐。
  Future<List<CatalogItemData>> similar(String itemId, {int limit = 12}) async {
    final path = '/Items/$itemId/Similar';
    final res = await client.get(
      uri(path, {
        'UserId': _requireUserId(),
        'Limit': '$limit',
        'Fields': 'ProductionYear,Path,MediaSources,Overview,Genres,OfficialRating',
        if (session != null) 'api_key': session!.accessToken,
      }),
      headers: authHeaders,
    );
    _expectOk('GET', path, res);
    return _itemsOf(res.body).map(_itemFrom).toList();
  }

  /// 人物的作品列表：`GET /Users/{userId}/Items?PersonIds=…&Recursive=true`
  ///（真机实测 200，`TotalRecordCount` 正常返回）。
  Future<List<CatalogItemData>> personItems(String personId,
          {String includeItemTypes = 'Movie,Series', int maxItems = 500}) =>
      itemsPaged(
        includeItemTypes: includeItemTypes,
        recursive: true,
        personIds: personId,
        maxItems: maxItems,
      );

  /// `GET /Users/{userId}/Items/Latest`。
  Future<List<CatalogItemData>> latest({String? parentId, int limit = 20}) async {
    final path = '/Users/${_requireUserId()}/Items/Latest';
    final res = await client.get(
      uri(path, {
        if (parentId != null && parentId.isNotEmpty) 'ParentId': parentId,
        'Limit': '$limit',
        'Fields': 'ProductionYear,Path,MediaSources,Overview,Genres,OfficialRating',
        if (session != null) 'api_key': session!.accessToken,
      }),
      headers: authHeaders,
    );
    _expectOk('GET', path, res);
    return _itemsOf(res.body).map(_itemFrom).toList();
  }

  /// 续播：优先新版 `GET /Users/{userId}/Items/Resume`，旧服务器回退
  /// `GET /UserItems/Resume`（两者原版都存在）。
  ///
  /// **必须带 `MediaTypes=Video`**：真机 Emby 10.0.0.6 实测（2026-10-25），
  /// 不带该参数时 `/Items/Resume` 恒返回 0 条——服务器上确有进行中的
  /// 条目（`Filters=IsResumable` 可见 3 条），带上 `MediaTypes=Video`
  /// 立即返回 2 条。原版首页有「继续观看」而克隆没有即此差异。
  Future<List<CatalogItemData>> resume({int limit = 20}) async {
    final path = '/Users/${_requireUserId()}/Items/Resume';
    final res = await client.get(
      uri(path, {
        'MediaTypes': 'Video',
        'Limit': '$limit',
        'Fields': 'ProductionYear,Path,MediaSources,Overview,Genres,OfficialRating',
        if (session != null) 'api_key': session!.accessToken,
      }),
      headers: authHeaders,
    );
    if (res.statusCode >= 400) {
      return _resumeLegacy(limit: limit);
    }
    return _itemsOf(res.body).map(_itemFrom).toList();
  }

  Future<List<CatalogItemData>> _resumeLegacy({int limit = 20}) async {
    final userId = _requireUserId();
    final res = await client.get(
      uri(pUserItemsResume,
          {'UserId': userId, 'MediaTypes': 'Video', 'Limit': '$limit'}),
      headers: authHeaders,
    );
    _expectOk('GET', pUserItemsResume, res);
    return _itemsOf(res.body).map(_itemFrom).toList();
  }

  /// 「接下来」：`GET /Shows/NextUp`（剧集有更新的下一集；服务器首页第
  /// 二栏目，原版 `showsNextUpGet` 符号 + 契约 `/Shows/NextUp`）。
  ///
  /// 1.2.3：`enableResumable=false`（Emby 4.6+ 官方参数）避免将已在「继续观看」
  /// 中的下一集重复返回。
  Future<List<CatalogItemData>> nextUp({
    int limit = 20,
    bool? enableResumable,
  }) async {
    final res = await client.get(
      uri(pShowsNextUp, {
        'UserId': _requireUserId(),
        'Limit': '$limit',
        if (enableResumable != null) 'EnableResumable': '$enableResumable',
        'Fields': 'ProductionYear,Path,MediaSources,Overview,Genres,OfficialRating',
        if (session != null) 'api_key': session!.accessToken,
      }),
      headers: authHeaders,
    );
    _expectOk('GET', pShowsNextUp, res);
    return _itemsOf(res.body).map(_itemFrom).toList();
  }

  /// `GET /Items/Filters`。
  Future<CatalogFilters> filters({String? parentId, String? userId}) async {
    final res = await client.get(
      uri(pItemsFilters, {
        if (userId != null || session != null)
          'UserId': userId ?? session!.userId,
        if (parentId != null && parentId.isNotEmpty) 'ParentId': parentId,
      }),
      headers: authHeaders,
    );
    _expectOk('GET', pItemsFilters, res);
    final data = decodeJson(res.body);
    return CatalogFilters(
      genres: _stringList(data['Genres']),
      years: _intList(data['Years']),
      officialRatings: _stringList(data['OfficialRatings']),
    );
  }

  /// 服务器内搜索：`GET /Users/{userId}/Items?SearchTerm=…&Recursive=true`。
  ///
  /// 对应原版文案「在此服务器中搜索。」/「此服务器中没有匹配的标题。」的
  /// 数据来源。
  Future<List<CatalogItemData>> search(
    String term, {
    String? parentId,
    String includeItemTypes = 'Movie,Series,Episode,Video',
    int limit = 100,
  }) async {
    final path = '/Users/${_requireUserId()}/Items';
    final res = await client.get(
      uri(path, {
        'SearchTerm': term,
        'Recursive': 'true',
        'IncludeItemTypes': includeItemTypes,
        'Limit': '$limit',
        'Fields': 'ProductionYear,Path,MediaSources,Overview',
        if (parentId != null && parentId.isNotEmpty) 'ParentId': parentId,
        if (session != null) 'api_key': session!.accessToken,
      }),
      headers: authHeaders,
    );
    _expectOk('GET', path, res);
    return _itemsOf(res.body).map(_itemFrom).toList();
  }

  /// 收藏列表：`GET /Users/{userId}/Items?Filters=IsFavorite`（Emby/Jellyfin
  /// 通用；结果用 `UserData.IsFavorite` 标记）。UI 空态文案
  /// 「此服务器上还没有收藏。」。
  Future<List<CatalogItemData>> favoriteItems({int limit = 200}) async {
    final path = '/Users/${_requireUserId()}/Items';
    final res = await client.get(
      uri(path, {
        'Filters': 'IsFavorite',
        'Recursive': 'true',
        'IncludeItemTypes': 'Movie,Series,Episode,Video',
        'Limit': '$limit',
        'Fields': 'ProductionYear,Path,MediaSources,Overview,Genres,OfficialRating',
        if (session != null) 'api_key': session!.accessToken,
      }),
      headers: authHeaders,
    );
    _expectOk('GET', path, res);
    return _itemsOf(res.body).map(_itemFrom).toList();
  }

  // ---------- 收藏 / 已看 ----------

  /// 收藏：`POST|DELETE /Users/{userId}/FavoriteItems/{itemId}`。
  /// 旧服务器回退 `/UserFavoriteItems/{itemId}`（仅在 404/405 这类「端点不存在」
  /// 时回退；401/403 是会话问题，直接抛 [JellyfinAuthException] 让上层重新登录）。
  Future<void> setFavorite(String itemId, bool favorite) async {
    final userId = _requireUserId();
    final path = pFavoriteItem
        .replaceFirst('{userId}', userId)
        .replaceFirst('{itemId}', itemId);
    final res = await _toggle(favorite, path);
    if (_shouldFallback('POST', path, res)) {
      await _toggleLegacy(
          favorite, pUserFavoriteItem, '/UserFavoriteItems/$itemId', userId);
    }
  }

  /// 已看：`POST|DELETE /Users/{userId}/PlayedItems/{itemId}`。
  /// 旧服务器回退 `/UserPlayedItems/{itemId}`（回退判据同上）。
  Future<void> setPlayed(String itemId, bool played) async {
    final userId = _requireUserId();
    final path =
        pPlayedItem.replaceFirst('{userId}', userId).replaceFirst('{itemId}', itemId);
    final res = await _toggle(played, path);
    if (_shouldFallback('POST', path, res)) {
      await _toggleLegacy(
          played, pUserPlayedItem, '/UserPlayedItems/$itemId', userId);
    }
  }

  /// 是否该走「旧版端点」回退：只有「端点不存在/方法不允许」才回退。
  bool _shouldFallback(String method, String path, http.Response res) {
    if (res.statusCode < 400) return false;
    if (res.statusCode == 401 || res.statusCode == 403) {
      session = null;
      throw JellyfinAuthException(method, path, res.statusCode, expired: true);
    }
    return res.statusCode == 404 || res.statusCode == 405;
  }

  Future<http.Response> _toggle(bool on, String path) {
    // 不带 DatePlayed：真机 Emby 10.0.0.6 对 ISO-8601（含 Z）的该参数解析
    // 失败回 500（`String '…' was not recognized as a valid DateTime`），
    // 服务器自己会记播放时间。
    final url = uri(path, {
      if (session != null) 'api_key': session!.accessToken,
    });
    return on
        ? client.post(url, headers: authHeaders)
        : client.delete(url, headers: authHeaders);
  }

  Future<void> _toggleLegacy(
      bool on, String template, String path, String userId) async {
    final url = uri(path, {
      'UserId': userId,
      if (session != null) 'api_key': session!.accessToken,
    });
    final res = on
        ? await client.post(url, headers: authHeaders)
        : await client.delete(url, headers: authHeaders);
    if (res.statusCode == 401 || res.statusCode == 403) {
      session = null;
      throw JellyfinAuthException(on ? 'POST' : 'DELETE', template,
          res.statusCode,
          expired: true);
    }
    if (res.statusCode >= 400) {
      throw JellyfinApiException(
          on ? 'POST' : 'DELETE', template, res.statusCode, res.body);
    }
  }

  /// 从「继续观看」移除（1.2.2）：
  /// Emby/Jellyfin 优先 `POST /Users/{userId}/Items/{itemId}/HideFromResume?Hide=true`；
  /// 不支持该端点的老服（404/405）回退到上报 `PositionTicks=0` 清空续播进度。
  Future<void> hideFromResume(String itemId) async {
    final userId = _requireUserId();
    final path = '/Users/$userId/Items/$itemId/HideFromResume';
    final res = await client.post(
      uri(path, {
        'Hide': 'true',
        if (session != null) 'api_key': session!.accessToken,
      }),
      headers: authHeaders,
    );
    if (res.statusCode == 401 || res.statusCode == 403) {
      session = null;
      throw JellyfinAuthException('POST', path, res.statusCode, expired: true);
    }
    if (res.statusCode == 404 || res.statusCode == 405) {
      await reportStopped(itemId, positionTicks: 0);
      return;
    }
    if (res.statusCode >= 300) {
      throw JellyfinApiException('POST', path, res.statusCode, res.body);
    }
  }

  // ---------- 播放进度（/Sessions/Playing*） ----------

  Future<void> reportStart(String itemId,
          {int? positionTicks, String? playSessionId}) =>
      _postPlayback(pSessionsPlaying, {
        'ItemId': itemId,
        'PlayMethod': 'DirectPlay',
        // Emby 的 /Sessions/Playing 必填 PlaySessionId（真机缺它会 400
        // `Value cannot be null. (Parameter 'key')`）。
        if (playSessionId != null) 'PlaySessionId': playSessionId,
        if (positionTicks != null) 'PositionTicks': positionTicks,
      });

  Future<void> reportProgress(
    String itemId, {
    int? positionTicks,
    int? durationTicks,
    bool? isPaused,
    String? playSessionId,
  }) =>
      _postPlayback(pSessionsProgress, {
        'ItemId': itemId,
        'CanSeek': true,
        'IsMuted': false,
        if (playSessionId != null) 'PlaySessionId': playSessionId,
        if (positionTicks != null) 'PositionTicks': positionTicks,
        if (durationTicks != null) 'RunTimeTicks': durationTicks,
        if (isPaused != null) 'IsPaused': isPaused,
      });

  Future<void> reportStopped(String itemId,
          {int? positionTicks, String? playSessionId}) =>
      _postPlayback(pSessionsStopped, {
        'ItemId': itemId,
        if (playSessionId != null) 'PlaySessionId': playSessionId,
        if (positionTicks != null) 'PositionTicks': positionTicks,
      });

  Future<void> _postPlayback(String path, Map<String, dynamic> body) async {
    final res = await client.post(
      uri(path),
      headers: authHeaders,
      body: jsonEncode(body),
    );
    if (res.statusCode == 401 || res.statusCode == 403) {
      session = null;
      throw JellyfinAuthException('POST', path, res.statusCode, expired: true);
    }
    if (res.statusCode >= 300) {
      throw JellyfinApiException('POST', path, res.statusCode, res.body);
    }
  }

  // ---------- 流地址 ----------

  /// 直连播放地址：`/Videos/{id}/stream?static=true&api_key=…`。
  ///
  /// 1.2.2：支持指定 [mediaSourceId]（多版本切换），以及 Emby `.strm` 条目指向
  /// 网盘/云存储等远程直链（`http://` / `https://` 或 `IsRemote=true`）时直接返回
  /// 远程地址播放，避免部分 Emby 服务器转发失败。
  String streamUrl(String itemId, {MediaSourceData? mediaSource}) {
    if (mediaSource != null) {
      final remote = mediaSource.remoteDirectUrl;
      if (remote != null) return remote;
      final direct = mediaSource.directStreamUrl;
      if (direct != null && direct.isNotEmpty) {
        return direct.startsWith('http://') || direct.startsWith('https://')
            ? direct
            : '$base$direct';
      }
      if (mediaSource.id.isNotEmpty && mediaSource.id != itemId) {
        return '$base/Videos/$itemId/stream?static=true'
            '&MediaSourceId=${Uri.encodeQueryComponent(mediaSource.id)}'
            '&api_key=${session?.accessToken ?? ''}';
      }
    }
    return '$base/Videos/$itemId/stream?static=true&api_key=${session?.accessToken ?? ''}';
  }

  /// 封面：`/Items/{id}/Images/Primary?tag={imageTag}`。
  ///
  /// 形态取自原版 `lexinemaImageCache.db`（每条 `cacheObject.url` 逐字如此）：
  /// **无 token、无 `maxWidth`**，只用 `tag` 做缓存失效键。真机验证：同一 URL
  /// 返回的字节数与原版缓存里的 `length` 完全一致（如 `Items/7420/…`
  /// = `1815091`B），且不需要认证头。
  ///
  /// 人物头像同形态（`/Items/{personId}/Images/Primary?tag=…`，真机 200；
  /// tag 取 `People[].PrimaryImageTag`）。
  String? posterUrl(String itemId, {String? tag, int? maxWidth}) {
    if (tag == null || tag.isEmpty) return null;
    final size = (maxWidth != null && maxWidth > 0) ? '&maxWidth=$maxWidth' : '';
    return '$base/Items/$itemId/Images/Primary?tag=$tag$size';
  }

  /// 剧照：`/Items/{id}/Images/Backdrop?tag={backdropTag}`（与封面同族端点）。
  String? backdropUrl(String itemId, String tag, {int? maxWidth}) {
    if (tag.isEmpty) return null;
    final size = (maxWidth != null && maxWidth > 0) ? '&maxWidth=$maxWidth' : '';
    return '$base/Items/$itemId/Images/Backdrop?tag=$tag$size';
  }

  String? logoUrl(String itemId, String tag, {int? maxWidth}) {
    if (tag.isEmpty) return null;
    final size = (maxWidth != null && maxWidth > 0) ? '&maxWidth=$maxWidth' : '';
    return '$base/Items/$itemId/Images/Logo?tag=$tag$size';
  }

  // ---------- 内部 ----------

  String _requireUserId() {
    final id = session?.userId;
    if (id == null || id.isEmpty) {
      throw StateError('JellyfinApiGateway 尚未登录：缺少 userId');
    }
    return id;
  }

  void _expectOk(String method, String path, http.Response res) {
    if (res.statusCode == 401 || res.statusCode == 403) {
      // token 失效：清会话并抛「需要重新登录」这一族。
      session = null;
      throw JellyfinAuthException(method, path, res.statusCode, expired: true);
    }
    if (res.statusCode >= 300) {
      throw JellyfinApiException(method, path, res.statusCode, res.body);
    }
  }

  static Map<String, dynamic> decodeJson(String body) {
    if (body.isEmpty) return const <String, dynamic>{};
    final decoded = jsonDecode(body);
    return decoded is Map ? decoded.cast<String, dynamic>() : const {};
  }

  static List<Map<String, dynamic>> _itemsOf(String body) {
    if (body.isEmpty) return const [];
    final decoded = jsonDecode(body);
    // `GET …/Items` 返回 `{"Items":[…],"TotalRecordCount":N}`，但
    // `GET …/Items/Latest` 直接返回**裸数组** `[…]`（Emby/Jellyfin 均如此，
    // 真机 10.0.0.6 实测）。两种都收，否则「最近添加」恒为空。
    final List<dynamic> items;
    if (decoded is List) {
      items = decoded;
    } else if (decoded is Map && decoded['Items'] is List) {
      items = decoded['Items'] as List;
    } else {
      return const [];
    }
    return items
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
  }

  /// 单个条目 JSON → DTO（**仅测试用**；生产路径走 [views]/[items]/[latest] 等）。
  static CatalogItemData itemFromJson(Map<String, dynamic> e) => _itemFrom(e);

  static CatalogItemData _itemFrom(Map<String, dynamic> e) {    final id = _string(e['Id']) ?? '';
    final type = _string(e['Type']) ?? '';
    final imageTags = e['ImageTags'] is Map
        ? (e['ImageTags'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final userData = e['UserData'] is Map
        ? (e['UserData'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    // 封面：Emby 上剧集/季**自己的** Primary 图会 500，客户端一律改用所属
    // 剧集（Series）的海报 —— 原版图片缓存里只有 Series/Movie/CollectionFolder
    // 的条目、没有 Episode，且缓存 tag 与剧集的 `SeriesPrimaryImageTag` 逐字相同。
    final seriesId = _string(e['SeriesId']);
    final seriesTag = _string(e['SeriesPrimaryImageTag']);
    final ownTag = _string(imageTags['Primary']);
    final episodeLike = type == 'Episode' || type == 'Season';
    final posterItemId =
        episodeLike && seriesId != null && seriesTag != null ? seriesId : id;
    final posterTag = episodeLike ? (seriesTag ?? ownTag) : ownTag;
    final ownBackdrops = _stringList(e['BackdropImageTags']);
    final parentBackdrops = _stringList(e['ParentBackdropImageTags']);
    final parentBackdropId = _string(e['ParentBackdropItemId']);
    final backdropItemId = ownBackdrops.isNotEmpty
        ? id
        : (parentBackdrops.isNotEmpty && parentBackdropId != null
            ? parentBackdropId
            : null);
    final backdropTag = ownBackdrops.isNotEmpty
        ? ownBackdrops.first
        : (parentBackdrops.isNotEmpty ? parentBackdrops.first : null);
    final ownLogoTag = _string(imageTags['Logo']);
    final parentLogoTag = _string(e['ParentLogoImageTag']);
    final parentLogoId = _string(e['ParentLogoItemId']);
    final logoItemId = ownLogoTag != null
        ? id
        : (parentLogoTag != null && (parentLogoId ?? seriesId) != null
            ? (parentLogoId ?? seriesId)
            : null);
    final logoTag = ownLogoTag ?? parentLogoTag;
    final communityRating = e['CommunityRating'] is num
        ? (e['CommunityRating'] as num).toDouble()
        : null;
    return CatalogItemData(
      id: id,
      name: _string(e['Name']) ?? '',
      type: type,
      seriesName: _string(e['SeriesName']),
      seriesId: seriesId,
      seasonName: _string(e['SeasonName']),
      indexNumber: e['IndexNumber'] is int ? e['IndexNumber'] as int : null,
      parentIndexNumber:
          e['ParentIndexNumber'] is int ? e['ParentIndexNumber'] as int : null,
      productionYear:
          e['ProductionYear'] is int ? e['ProductionYear'] as int : null,
      overview: _string(e['Overview']),
      runTimeTicks: e['RunTimeTicks'] is int ? e['RunTimeTicks'] as int : null,
      posterItemId: posterItemId,
      posterTag: posterTag,
      episodeImageTag: type == 'Episode' ? ownTag : null,
      backdropItemId: backdropItemId,
      backdropTag: backdropTag,
      logoItemId: logoItemId,
      logoTag: logoTag,
      communityRating: communityRating,
      played: userData['Played'] == true,
      favorite: userData['IsFavorite'] == true,
      positionTicks:
          userData['PlaybackPositionTicks'] is int
              ? userData['PlaybackPositionTicks'] as int
              : null,
      unplayedItemCount: userData['UnplayedItemCount'] is int
          ? userData['UnplayedItemCount'] as int
          : null,
      lastPlayedDate: _string(userData['LastPlayedDate']),
      genres: _stringList(e['Genres']),
      officialRating: _string(e['OfficialRating']),
      mediaSources: _mediaSourcesOf(e['MediaSources']),
    );
  }

  static List<MediaSourceData> _mediaSourcesOf(Object? raw) {
    if (raw is! List) return const [];
    final out = <MediaSourceData>[];
    for (final entry in raw.whereType<Map>()) {
      final m = entry.cast<String, dynamic>();
      final id = _string(m['Id']) ?? '';
      final name = _string(m['Name']) ?? '';
      final path = _string(m['Path']);
      final protocol = _string(m['Protocol']);
      final isRemote = m['IsRemote'] == true;
      final container = _string(m['Container']);
      final directStreamUrl = _string(m['DirectStreamUrl']);
      final size = m['Size'] is int ? m['Size'] as int : null;
      final bitrate = m['Bitrate'] is int ? m['Bitrate'] as int : null;
      String? videoCodec;
      int? width;
      int? height;
      final streams = m['MediaStreams'];
      if (streams is List) {
        for (final s in streams.whereType<Map>()) {
          if (_string(s['Type']) == 'Video') {
            videoCodec = _string(s['Codec']);
            width = s['Width'] is int ? s['Width'] as int : null;
            height = s['Height'] is int ? s['Height'] as int : null;
            break;
          }
        }
      }
      out.add(MediaSourceData(
        id: id,
        name: name,
        path: path,
        protocol: protocol,
        isRemote: isRemote,
        container: container,
        directStreamUrl: directStreamUrl,
        size: size,
        bitrate: bitrate,
        videoCodec: videoCodec,
        width: width,
        height: height,
      ));
    }
    return out;
  }

  static String? _string(Object? value) => value?.toString();

  /// 完整条目 DTO → 详情（在 [_itemFrom] 基础上补 `People`/`Genres`/评分）。
  static CatalogItemDetailData _detailFrom(Map<String, dynamic> e) {
    final people = (e['People'] is List ? e['People'] as List : const [])
        .whereType<Map>()
        .map((p) {
      final m = p.cast<String, dynamic>();
      return CatalogPersonData(
        id: _string(m['Id']) ?? '',
        name: _string(m['Name']) ?? '',
        role: _string(m['Role']),
        type: _string(m['Type']) ?? 'Actor',
        primaryImageTag: _string(m['PrimaryImageTag']),
      );
    }).toList();
    return CatalogItemDetailData(
      item: _itemFrom(e),
      people: people,
      genres: _stringList(e['Genres']),
      backdropImageTags: _stringList(e['BackdropImageTags']),
      communityRating: e['CommunityRating'] is num
          ? (e['CommunityRating'] as num).toDouble()
          : null,
      officialRating: _string(e['OfficialRating']),
    );
  }

  static List<String> _stringList(Object? value) =>
      value is List ? value.map((e) => e.toString()).toList() : const [];

  static List<int> _intList(Object? value) =>
      value is List ? value.whereType<int>().toList() : const [];
}

/// 登录后的会话。
class JellyfinSession {
  const JellyfinSession({
    required this.accessToken,
    required this.userId,
    required this.userName,
    required this.isAdministrator,
  });

  final String accessToken;
  final String userId;
  final String userName;
  final bool isAdministrator;
}

/// 视图（媒体库）。
class CatalogViewData {
  const CatalogViewData({
    required this.id,
    required this.name,
    this.collectionType,
    this.primaryImageTag,
    this.childCount,
  });

  final String id;
  final String name;
  final String? collectionType;

  /// 库卡封面 tag（`ImageTags.Primary`；「我的媒体」卡的海报失效键）。
  final String? primaryImageTag;

  /// 库内条目总数（Emby/Jellyfin 视图 `ChildCount`，缺失时为 null）。
  final int? childCount;
}

/// 条目。
class CatalogItemData {
  const CatalogItemData({
    required this.id,
    required this.name,
    required this.type,
    this.seriesName,
    this.seriesId,
    this.seasonName,
    this.indexNumber,
    this.parentIndexNumber,
    this.productionYear,
    this.overview,
    this.runTimeTicks,
    this.posterItemId,
    this.posterTag,
    this.episodeImageTag,
    this.backdropItemId,
    this.backdropTag,
    this.logoItemId,
    this.logoTag,
    this.communityRating,
    this.played = false,
    this.favorite = false,
    this.positionTicks,
    this.unplayedItemCount,
    this.lastPlayedDate,
    this.genres = const [],
    this.officialRating,
    this.mediaSources = const [],
  });

  final String id;
  final String name;
  final String type;
  final String? seriesName;
  final String? seriesId;
  final String? seasonName;
  final int? indexNumber;
  final int? parentIndexNumber;
  final int? productionYear;
  final String? overview;
  final int? runTimeTicks;

  /// 封面所属条目 id（剧集/季为所属 Series 的 id，其余为自身 id）。
  final String? posterItemId;

  /// 封面图片 tag（`ImageTags.Primary`，剧集/季用 `SeriesPrimaryImageTag`）。
  final String? posterTag;

  /// 单集自身剧照 tag（`Episode` 条目的 `ImageTags.Primary`），用于横版剧集卡片。
  final String? episodeImageTag;
  final String? backdropItemId;
  final String? backdropTag;
  final String? logoItemId;
  final String? logoTag;
  final double? communityRating;
  final bool played;
  final bool favorite;
  final int? positionTicks;
  final int? unplayedItemCount;
  final String? lastPlayedDate;

  /// 条目类型/家长分级（`Fields=Genres,OfficialRating`；筛选维度
  /// `/Items/Filters` 不可用时的本地推导源）。
  final List<String> genres;
  final String? officialRating;

  /// 条目下挂载的媒体版本（`MediaSources[]`；含 strm 远程直链与多版本）。
  final List<MediaSourceData> mediaSources;

  bool get hasPrimaryImage => posterTag != null && posterTag!.isNotEmpty;
  bool get isEpisode => type == 'Episode';
  bool get isSeries => type == 'Series';
}

/// 单个媒体源版本（Emby/Jellyfin `MediaSources[]`）。
class MediaSourceData {
  const MediaSourceData({
    required this.id,
    required this.name,
    this.path,
    this.protocol,
    this.isRemote = false,
    this.container,
    this.directStreamUrl,
    this.size,
    this.bitrate,
    this.videoCodec,
    this.width,
    this.height,
  });

  final String id;
  final String name;
  final String? path;
  final String? protocol;
  final bool isRemote;
  final String? container;
  final String? directStreamUrl;
  final int? size;
  final int? bitrate;
  final String? videoCodec;
  final int? width;
  final int? height;

  /// 判断是否为 strm 指向的远程直链（如网盘 HTTP/HTTPS 直链或 m3u8）。
  String? get remoteDirectUrl {
    final p = path?.trim();
    if (p == null || p.isEmpty) return null;
    final isHttp = p.startsWith('http://') || p.startsWith('https://');
    if (!isHttp) return null;
    if (isRemote ||
        (protocol != null && protocol!.toLowerCase() == 'http') ||
        p.toLowerCase().contains('.m3u8')) {
      return p;
    }
    return p;
  }
}

/// 演职人员（条目详情 `People[]` 的一个人）。
class CatalogPersonData {
  const CatalogPersonData({
    required this.id,
    required this.name,
    required this.type,
    this.role,
    this.primaryImageTag,
  });

  final String id;
  final String name;

  /// `Actor` / `Director` / `Writer` / `Producer` / `GuestActor`…
  final String type;

  /// 饰演角色（Actor 才有）。
  final String? role;

  /// `People[].PrimaryImageTag` —— 人物头像的缓存失效键。
  final String? primaryImageTag;
}

/// 条目详情：基础条目 + 演职人员 + 类型 + 剧照 + 评分。
class CatalogItemDetailData {
  const CatalogItemDetailData({
    required this.item,
    required this.people,
    this.genres = const [],
    this.backdropImageTags = const [],
    this.communityRating,
    this.officialRating,
  });

  final CatalogItemData item;
  final List<CatalogPersonData> people;
  final List<String> genres;
  final List<String> backdropImageTags;
  final double? communityRating;
  final String? officialRating;
}

/// `GET /Items/Filters` 的结果。
class CatalogFilters {
  const CatalogFilters({
    this.genres = const [],
    this.years = const [],
    this.officialRatings = const [],
  });

  final List<String> genres;
  final List<int> years;
  final List<String> officialRatings;
}

/// 单页条目 + 总数（[JellyfinApiGateway.itemsPage] 的结果；
/// `TotalRecordCount` 缺失时以本页条数兜底）。
class ItemsPage {
  const ItemsPage({required this.items, required this.totalRecordCount});

  final List<CatalogItemData> items;
  final int totalRecordCount;

  bool get hasMore => items.length < totalRecordCount;
}

/// API 非 2xx。
class JellyfinApiException implements Exception {
  const JellyfinApiException(this.method, this.path, this.statusCode, this.body);

  final String method;
  final String path;
  final int statusCode;
  final String body;

  @override
  String toString() => 'JellyfinApiException $method $path -> $statusCode';
}

/// 认证类失败（登录被拒 / 会话失效）。
///
/// 原版在两种场景给不同文案（`contract/strings_zh_hc.txt`）：
/// * 用户名密码错 → `登录被拒绝，请检查用户名和密码。`
/// * token 过期/被吊销 → `登录已失效，请重新登录`
///
/// 源列表/详情页的兜底提示统一为 `此媒体源需要重新登录。`（见 [needsReauth]）。
class JellyfinAuthException implements Exception {
  const JellyfinAuthException(
    this.method,
    this.path,
    this.statusCode, {
    this.expired = false,
  });

  final String method;
  final String path;
  final int statusCode;

  /// true = 会话过期（token 失效）；false = 登录被拒（凭据错）。
  final bool expired;

  /// 登录被拒（凭据错）—— 契约文案。
  static String get rejectedMessage => S.loginRejected;

  /// 会话过期（token 失效）—— 契约文案。
  static String get expiredMessage => S.loginExpired;

  /// 源需要重新登录 —— 契约文案（列表/详情页兜底）。
  static String get needsReauthMessage => S.reloginRequired;

  /// 面向 UI 的文案。
  String get message => expired ? expiredMessage : rejectedMessage;

  @override
  String toString() => message;
}
