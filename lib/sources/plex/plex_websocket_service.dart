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

  StreamController<PlexNotification> _notifications =
      StreamController<PlexNotification>.broadcast();

  Stream<PlexNotification> get notifications => _notifications.stream;

  bool get isConnected => _transport != null;

  /// `{server}/:/websockets/notifications?X-Plex-Token=…`（http→ws / https→wss，保留反代子路径）。
  Uri get socketUrl {
    final base = Uri.parse(serverBase);
    final scheme = base.scheme == 'https' ? 'wss' : 'ws';
    final prefix = base.path.endsWith('/')
        ? base.path.substring(0, base.path.length - 1)
        : base.path;
    return base.replace(
      scheme: scheme,
      path: '$prefix/:/websockets/notifications',
      queryParameters: {
        'X-Plex-Token': token,
        'X-Plex-Client-Identifier': clientIdentifier,
      },
    );
  }

  Future<void> start() async {
    if (_transport != null) return;
    if (_notifications.isClosed) {
      _notifications = StreamController<PlexNotification>.broadcast();
    }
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
      onDone: () => _onDone(expected: transport),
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
    if (!_notifications.isClosed) await _notifications.close();
  }

  void _onMessage(dynamic raw) {
    if (raw is! String) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      _log?.warn(subsystem, 'source=$sourceId WebSocket invalid JSON frame');
      return;
    }
    if (decoded is! Map) return;
    final data = decoded.cast<String, dynamic>();
    final type = (data['type'] ?? '').toString();
    if (!_notifications.isClosed) {
      _notifications.add(PlexNotification(type, data));
    }
  }

  void _onDone({WebSocketTransport? expected}) {
    if (expected != null && _transport != null && !identical(_transport, expected)) {
      return;
    }
    _transport = null;
    _sub = null;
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
