import 'dart:async';
import 'dart:convert';

import '../../services/logging/app_log.dart';
import '../../services/websocket_transport.dart';

/// Plex WebSocket 通知服务 —— 对应原版 `sources/plex/plex_websocket_service.dart`。
///
/// Plex 的推送通道：`{server}/:/websockets/notifications?X-Plex-Token=…`，
/// 消息体形如 `{"type":"playing","PlaySessionStateNotification":[...]}`。
/// 建连后与原版一样在 `lexinema.source.plex` 落一行
/// `source=<id> WebSocket connected`。
class PlexWebSocketService {
  PlexWebSocketService({
    required this.sourceId,
    required this.serverBase,
    required this.token,
    this.clientIdentifier = 'lexinema-plex',
    WebSocketTransportFactory? connector,
    AppLog? log,
    this.subsystem = 'lexinema.source.plex',
  })  : _connect = connector ?? IoWebSocketTransport.connect,
        _log = log;

  final String sourceId;
  final String serverBase;
  final String token;
  final String clientIdentifier;
  final WebSocketTransportFactory _connect;
  final AppLog? _log;
  final String subsystem;

  WebSocketTransport? _transport;
  StreamSubscription<dynamic>? _sub;
  bool _closed = false;

  final _notifications = StreamController<PlexNotification>.broadcast();

  Stream<PlexNotification> get notifications => _notifications.stream;

  bool get isConnected => _transport != null;

  /// `/:/websockets/notifications?X-Plex-Token=…`（http→ws / https→wss）。
  Uri get socketUrl {
    final base = Uri.parse(serverBase);
    final scheme = base.scheme == 'https' ? 'wss' : 'ws';
    return base.replace(
      scheme: scheme,
      path: '/:/websockets/notifications',
      query: 'X-Plex-Token=$token&X-Plex-Client-Identifier=$clientIdentifier',
    );
  }

  Future<void> start() async {
    if (_transport != null) return;
    _closed = false;
    final transport = await _connect(socketUrl);
    await transport.ready;
    if (_closed) {
      await transport.close();
      return;
    }
    _transport = transport;
    _log?.info(subsystem, 'source=$sourceId WebSocket connected');
    _sub = transport.stream.listen(
      _onMessage,
      onError: (Object e) =>
          _log?.warn(subsystem, 'source=$sourceId WebSocket error: $e'),
      onDone: _onDone,
      cancelOnError: false,
    );
  }

  Future<void> stop() async {
    _closed = true;
    await _sub?.cancel();
    _sub = null;
    final transport = _transport;
    _transport = null;
    await transport?.close();
    await _notifications.close();
  }

  void _onMessage(dynamic raw) {
    if (raw is! String) return;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return;
    final data = decoded.cast<String, dynamic>();
    final type = (data['type'] ?? '').toString();
    _notifications.add(PlexNotification(type, data));
  }

  void _onDone() {
    _transport = null;
    if (!_closed) {
      _log?.warn(subsystem, 'source=$sourceId WebSocket closed');
    }
  }
}

/// 一条 Plex 通知。
class PlexNotification {
  const PlexNotification(this.type, this.data);

  /// `playing` / `timeline` / `activity` / `library.update` …
  final String type;
  final Map<String, dynamic> data;

  @override
  String toString() => 'PlexNotification($type)';
}
