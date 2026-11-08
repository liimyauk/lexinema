import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../services/logging/app_log.dart';

/// Plex REST 客户端 —— 对应原版 `sources/plex/plex_api_client.dart`。
///
/// 端点契约（`contract/hosts_paths.txt`）：`https://plex.tv/api/v2/`、
/// `https://app.plex.tv/auth`、`https://discover.provider.plex.tv`。
///
/// 三段职责：
/// 1. **PIN 认证**（`/pins`、`/pins/{id}`）—— 用户到 `app.plex.tv/auth` 授权；
/// 2. **资源发现**（`/resources`）—— 拿到用户的服务器列表与直连地址；
/// 3. **媒体库**（服务器上的 `/library/sections`、`/library/sections/{k}/all`）。
class PlexApiClient {
  PlexApiClient({
    http.Client? client,
    this.log,
    this.sourceId = '',
    this.clientIdentifier = 'lexinema-plex',
    this.product = 'Lexinema',
    this.version = '1.0.0',
    this.platform = 'macOS',
    this.device = 'Mac',
    String baseUrl = plexTvBase,
    this.subsystem = 'lexinema.source.plex',
  })  : base = _normalize(baseUrl),
        client = client ?? http.Client();

  /// `https://plex.tv/api/v2/`（注意契约里带尾斜杠）。
  static const String plexTvBase = 'https://plex.tv/api/v2/';

  /// 授权页（用户在浏览器里完成登录授权）。
  static const String authPage = 'https://app.plex.tv/auth';

  /// 内容发现服务（Plex 的 discover 聚合）。
  static const String discoverBase = 'https://discover.provider.plex.tv';

  final String base;
  final String sourceId;
  final String clientIdentifier;
  final String product;
  final String version;
  final String platform;
  final String device;
  final String subsystem;

  /// 可注入（测试用 MockClient；生产装配日志+重试链）。
  http.Client client;
  final AppLog? log;

  String get prefix => sourceId.isEmpty ? '' : 'source=$sourceId ';

  /// 覆盖到的 plex.tv 端点（含路径模板；断言用）。
  static const List<String> contractPaths = <String>[
    '/pins',
    '/pins/{id}',
    '/resources',
    '/library/sections',
    '/library/sections/{key}/all',
  ];

  /// Plex 标准请求头。
  Map<String, String> get headers => <String, String>{
        'Accept': 'application/json',
        'X-Plex-Client-Identifier': clientIdentifier,
        'X-Plex-Product': product,
        'X-Plex-Version': version,
        'X-Plex-Platform': platform,
        'X-Plex-Device': device,
      };

  Uri uri(String path, [Map<String, String>? query]) {
    // base 已去掉尾斜杠，这里统一补一个分隔符（路径可带可不带头斜杠）。
    final clean = path.startsWith('/') ? path.substring(1) : path;
    final resolved = Uri.parse('$base/$clean');
    return query == null || query.isEmpty
        ? resolved
        : resolved.replace(queryParameters: query);
  }

  // ---------- PIN 认证 ----------

  /// `POST /pins?strong=true`。
  Future<PlexPin> createPin() async {
    final res = await client.post(
      uri('pins', {'strong': 'true'}),
      headers: headers,
    );
    _expectOk('POST', '/pins', res);
    final data = _json(res.body);
    return PlexPin(
      id: (data['id'] ?? '').toString(),
      code: (data['code'] ?? '').toString(),
      authToken: _emptyToNull(data['authToken']),
    );
  }

  /// `GET /pins/{id}`（轮询直到 `authToken` 出现）。
  Future<PlexPin> checkPin(String id) async {
    final res = await client.get(uri('pins/$id'), headers: headers);
    _expectOk('GET', '/pins/{id}', res);
    final data = _json(res.body);
    return PlexPin(
      id: (data['id'] ?? id).toString(),
      code: (data['code'] ?? '').toString(),
      authToken: _emptyToNull(data['authToken']),
    );
  }

  /// 授权页 URL：客户端标识 + code，用户授权后回到 `/pins/{id}` 拿 token。
  String authorizationUrl(String code) {
    final query = <String, String>{
      'clientID': clientIdentifier,
      'code': code,
      'context[device][product]': product,
    };
    return '$authPage#?${Uri(queryParameters: query).query}';
  }

  // ---------- 资源发现 ----------

  /// `GET /resources?includeHttps=1&includeRelay=1`。
  Future<List<PlexResource>> resources(String token) async {
    final res = await client.get(
      uri('/resources', {'includeHttps': '1', 'includeRelay': '1'}),
      headers: {...headers, 'X-Plex-Token': token},
    );
    _expectOk('GET', '/resources', res);
    final list = _jsonList(res.body);
    return list.map(PlexResource.fromJson).toList();
  }

  // ---------- 媒体库（服务器侧） ----------

  /// `GET {server}/library/sections`。
  Future<List<PlexSection>> librarySections(String serverBase, String token) async {
    final res = await client.get(
      Uri.parse('${_normalize(serverBase)}/library/sections')
          .replace(queryParameters: {'X-Plex-Token': token}),
      headers: headers,
    );
    _expectOk('GET', '/library/sections', res);
    return _directoryList(res.body);
  }

  /// `GET {server}/library/sections/{key}/all`。
  Future<List<PlexItem>> sectionItems(
    String serverBase,
    String token,
    String key, {
    int? start,
    int? size,
  }) async {
    final res = await client.get(
      Uri.parse('${_normalize(serverBase)}/library/sections/$key/all')
          .replace(queryParameters: {
        'X-Plex-Token': token,
        if (start != null) 'X-Plex-Container-Start': '$start',
        if (size != null) 'X-Plex-Container-Size': '$size',
      }),
      headers: headers,
    );
    _expectOk('GET', '/library/sections/{key}/all', res);
    return _metadataList(res.body);
  }

  /// 直连播放地址（`/library/parts/{partKey}?download=1` 由 item 的 Media.Part.key 给出）。
  String partUrl(String serverBase, String partKey, String token) =>
      '${_normalize(serverBase)}$partKey?X-Plex-Token=$token';

  // ---------- 内部 ----------

  static String _normalize(String raw) {
    var value = raw.trim();
    if (value.isEmpty) return value;
    if (!value.startsWith('http://') && !value.startsWith('https://')) {
      value = 'https://$value';
    }
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  static Map<String, dynamic> _json(String body) {
    if (body.isEmpty) return const {};
    final decoded = jsonDecode(body);
    return decoded is Map ? decoded.cast<String, dynamic>() : const {};
  }

  static List<Map<String, dynamic>> _jsonList(String body) {
    if (body.isEmpty) return const [];
    final decoded = jsonDecode(body);
    if (decoded is List) {
      return decoded.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    }
    // Plex 也会返回 `{"MediaContainer": {...}}` 形态。
    return _containerItems(decoded);
  }

  static List<PlexSection> _directoryList(String body) =>
      _containerItems(_json(body)).map(PlexSection.fromJson).toList();

  static List<PlexItem> _metadataList(String body) =>
      _containerItems(_json(body)).map(PlexItem.fromJson).toList();

  static List<Map<String, dynamic>> _containerItems(Object? decoded) {
    if (decoded is! Map) return const [];
    final container = decoded['MediaContainer'];
    if (container is! Map) return const [];
    final directory = container['Directory'];
    if (directory is List) {
      return directory.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    }
    final metadata = container['Metadata'];
    if (metadata is List) {
      return metadata.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    }
    return const [];
  }

  static String? _emptyToNull(Object? value) {
    if (value == null) return null;
    final text = value.toString();
    return text.isEmpty ? null : text;
  }

  void _expectOk(String method, String path, http.Response res) {
    if (res.statusCode >= 300) {
      throw PlexApiException(method, path, res.statusCode, res.body);
    }
  }
}

/// PIN 状态。
class PlexPin {
  const PlexPin({required this.id, required this.code, this.authToken});

  final String id;
  final String code;
  final String? authToken;

  bool get authorized => authToken != null && authToken!.isNotEmpty;
}

/// `/resources` 里的一台服务器。
class PlexResource {
  const PlexResource({
    required this.name,
    required this.clientIdentifier,
    required this.provides,
    this.accessToken,
    this.connections = const [],
  });

  final String name;
  final String clientIdentifier;
  final String provides;
  final String? accessToken;
  final List<PlexConnection> connections;

  bool get isServer => provides.contains('server');

  /// 首选直连地址（https 优先，其次 http）。
  PlexConnection? get bestConnection {
    if (connections.isEmpty) return null;
    final https = connections.where((c) => c.uri.startsWith('https://'));
    if (https.isNotEmpty) return https.first;
    return connections.first;
  }

  factory PlexResource.fromJson(Map<String, dynamic> j) => PlexResource(
        name: (j['name'] ?? '').toString(),
        clientIdentifier: (j['clientIdentifier'] ?? '').toString(),
        provides: (j['provides'] ?? '').toString(),
        accessToken: (j['accessToken'] as String?)?.isEmpty == true
            ? null
            : j['accessToken'] as String?,
        connections: (j['connections'] is List)
            ? (j['connections'] as List)
                .whereType<Map>()
                .map((e) => PlexConnection.fromJson(e.cast<String, dynamic>()))
                .toList()
            : const [],
      );
}

/// 服务器连接。
class PlexConnection {
  const PlexConnection({required this.uri, this.local = false, this.relay = false});

  final String uri;
  final bool local;
  final bool relay;

  factory PlexConnection.fromJson(Map<String, dynamic> j) => PlexConnection(
        uri: (j['uri'] ?? '').toString(),
        local: j['local'] == true,
        relay: j['relay'] == true,
      );
}

/// 媒体库分区。
class PlexSection {
  const PlexSection({required this.key, required this.title, required this.type});

  final String key;
  final String title;
  final String type;

  factory PlexSection.fromJson(Map<String, dynamic> j) => PlexSection(
        key: (j['key'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        type: (j['type'] ?? '').toString(),
      );
}

/// 媒体库条目。
class PlexItem {
  const PlexItem({
    required this.ratingKey,
    required this.title,
    this.type,
    this.year,
    this.thumb,
    this.partKey,
    this.durationMs,
    this.viewOffsetMs,
  });

  final String ratingKey;
  final String title;
  final String? type;
  final int? year;
  final String? thumb;
  final String? partKey;
  final int? durationMs;
  final int? viewOffsetMs;

  bool get hasResume => (viewOffsetMs ?? 0) > 0;

  factory PlexItem.fromJson(Map<String, dynamic> j) {
    String? partKey;
    final media = j['Media'];
    if (media is List && media.isNotEmpty) {
      final parts = (media.first as Map)['Part'];
      if (parts is List && parts.isNotEmpty) {
        partKey = ((parts.first as Map)['key'] ?? '').toString();
      }
    }
    return PlexItem(
      ratingKey: (j['ratingKey'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      type: j['type']?.toString(),
      year: int.tryParse('${j['year'] ?? ''}'),
      thumb: j['thumb']?.toString(),
      partKey: (partKey == null || partKey.isEmpty) ? null : partKey,
      durationMs: int.tryParse('${j['duration'] ?? ''}'),
      viewOffsetMs: int.tryParse('${j['viewOffset'] ?? ''}'),
    );
  }
}

/// Plex API 非 2xx。
class PlexApiException implements Exception {
  const PlexApiException(this.method, this.path, this.statusCode, this.body);

  final String method;
  final String path;
  final int statusCode;
  final String body;

  @override
  String toString() => 'PlexApiException $method $path -> $statusCode';
}
