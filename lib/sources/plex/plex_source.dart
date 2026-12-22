import 'dart:async';

import 'package:http/http.dart' as http;

import '../../l10n/app_strings.dart';
import '../../services/logging/app_log.dart';
import '../../services/network_exception.dart';
import '../../services/websocket_transport.dart';
import '../media_source.dart';
import 'plex_api_client.dart';
import 'plex_connections.dart';
import 'plex_pin_auth_service.dart';
import 'plex_websocket_service.dart';

/// Plex 媒体源 —— 对应原版 `sources/plex/plex_source.dart`。
///
/// 配置约定（克隆侧，与原版语义等价）：
/// - `config.address`：Plex 服务器直连地址（如 `http://192.168.1.5:32400`）；
///   留空表示仅走 `plex.tv` 认证，服务器地址由 `/resources` 自动挑选。
/// - `config.password` 或 `extra['token']`：Plex token（`X-Plex-Token`）。
/// - `extra['connectionsJson']`：连接候选 + 首选地址（1.1.1 `connections_json`
///   列的同源数据；见 `plex_connections.dart`）。地址探活失败自动尝试其余
///   候选（`probePlexAddresses`），全部失败落「服务器的地址都连不上」。
///
/// 令牌是敏感凭据，落在 keychain（`source:<id>:password`），不进 JSON。
class PlexSource extends MediaSource {
  PlexSource(
    this.config, {
    http.Client? client,
    AppLog? log,
    WebSocketTransportFactory? webSocketConnector,
    String? tokenOverride,
    String? Function(String accountRef)? accountTokenResolver,
  })  : log = log,
        _webSocketConnector = webSocketConnector {
    api = PlexApiClient(client: client, log: log, sourceId: config.id);
    token = tokenOverride ??
        (config.extra['token']?.toString().isNotEmpty == true
            ? config.extra['token'].toString()
            : config.password);
    // 1.1.1 账户令牌通道：配置只带 `accountRef` 引用，令牌读
    // `source.account.<ref>`（跨源共享；PIN 登录后由 AppState 写入）。
    if (token.isEmpty) {
      final accountRef = config.extra['accountRef']?.toString();
      if (accountRef != null && accountRef.isNotEmpty) {
        token = accountTokenResolver?.call(accountRef) ?? '';
      }
    }
  }

  @override
  final SourceConfig config;

  final AppLog? log;
  final WebSocketTransportFactory? _webSocketConnector;

  late final PlexApiClient api;
  late String token;

  PlexWebSocketService? _socket;

  /// 可注入的 HTTP 客户端（测试用）。
  http.Client get client => api.client;
  set client(http.Client value) => api.client = value;

  /// 服务器直连地址；按「首选地址 → 手动地址 → 已存候选 → /resources 候选」
  /// 逐个探活。
  String? _resolvedServerBase;
  Future<String?> get serverBase async {
    if (_resolvedServerBase != null) return _resolvedServerBase;
    if (token.isEmpty) return null;

    final plan =
        decodePlexConnections(config.extra['connectionsJson'] as String?);
    final manual = config.address.trim();
    final stored = <String>[
      if (manual.isNotEmpty) manual,
      ...plan.ordered.where((c) => c != manual),
    ];
    if (stored.isNotEmpty) {
      final alive = await probePlexAddresses(stored, api.client, token: token);
      if (alive != null) {
        return _resolvedServerBase = alive;
      }
      // 有候选但全部连不上：契约文案（1.1.1「服务器的地址都连不上…」）。
      throw SourceUnreachableException(S.serverUnreachableAll);
    }

    // 没有已存候选：plex.tv /resources 拿连接列表并探活。
    final resources = await api.resources(token);
    final servers = resources.where((r) => r.isServer);
    for (final server in servers) {
      final fresh = planFromResources(
        server.connections.map((c) => c.uri).toList(),
        preferred: plan.preferred,
      );
      if (fresh.candidates.isEmpty) continue;
      final alive =
          await probePlexAddresses(fresh.ordered, api.client, token: token);
      if (alive != null) {
        token = server.accessToken ?? token;
        // 新鲜候选写回源配置（AppState 同步时落 `connections_json` 列）。
        config.extra['connectionsJson'] = encodePlexConnections(fresh);
        return _resolvedServerBase = alive;
      }
    }
    return null;
  }

  /// 需要登录时：`PlexPinAuthService`（PIN OAuth）。
  PlexPinAuthService pinAuth() => PlexPinAuthService(client: api);

  bool get hasToken => token.isNotEmpty;

  void applyToken(String value) {
    token = value;
    _resolvedServerBase = null;
  }

  // ---------- 媒体库 ----------

  @override
  Future<List<CatalogView>> catalogViews() async {
    final server = await serverBase;
    if (server == null) {
      throw StateError('Plex 源未配置服务器地址且没有可用 token');
    }
    final sections = await api.librarySections(server, token);
    return sections
        .map((s) => CatalogView(id: s.key, name: s.title))
        .toList();
  }

  @override
  Future<List<CatalogItem>> catalogItems(String viewId) async {
    final server = await serverBase;
    if (server == null) {
      throw StateError('Plex 源未配置服务器地址且没有可用 token');
    }
    final items = await api.sectionItems(server, token, viewId);
    return items.map((it) {
      final ref = it.partKey == null
          ? '$server/library/metadata/${it.ratingKey}?X-Plex-Token=$token'
          : api.partUrl(server, it.partKey!, token);
      return CatalogItem(
        id: it.ratingKey,
        title: it.year == null ? it.title : '${it.title} (${it.year})',
        streamRef: ref,
        posterUrl: it.thumb == null
            ? null
            : '$server${it.thumb}?X-Plex-Token=$token',
        year: it.year,
        headers: {'X-Plex-Token': token},
        positionTicks: it.viewOffsetMs == null ? null : it.viewOffsetMs! * 10000,
        runTimeTicks: it.durationMs == null ? null : it.durationMs! * 10000,
      );
    }).toList();
  }

  // ---------- 文件树（Plex 不走） ----------

  @override
  Future<List<RemoteEntry>> list(String path) async => const [];

  @override
  Future<StreamTarget> openEntry(RemoteEntry entry) async =>
      StreamTarget(url: entry.path);

  // ---------- WebSocket ----------

  Future<PlexWebSocketService?> connectWebSocket() async {
    final server = await serverBase;
    if (server == null || token.isEmpty) return null;
    final existing = _socket;
    if (existing != null && existing.isConnected) return existing;
    if (existing != null) unawaited(existing.stop());
    final socket = PlexWebSocketService(
      sourceId: config.id,
      serverBase: server,
      token: token,
      clientIdentifier: api.clientIdentifier,
      connector: _webSocketConnector,
      log: log,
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
