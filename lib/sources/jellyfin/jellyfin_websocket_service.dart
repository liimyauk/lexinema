import 'dart:async';
import 'dart:convert';

import '../../services/logging/app_log.dart';
import '../../services/websocket_transport.dart';

export '../../services/websocket_transport.dart'
    show WebSocketTransport, WebSocketTransportFactory, IoWebSocketTransport;

/// 会话消息。
class JellyfinSocketMessage {
  const JellyfinSocketMessage(this.type, this.data);

  /// `MessageType`（`KeepAlive` / `ForceKeepAlive` / `LibraryChanged` /
  /// `UserDataChanged` / `Sessions` / `Playstate` …）。
  final String type;
  final Map<String, dynamic> data;

  @override
  String toString() => 'JellyfinSocketMessage($type)';
}

/// Emby/Jellyfin WebSocket —— 对应原版
/// `sources/jellyfin/jellyfin_websocket_service.dart`。
///
/// 原版证据：启动日志一行
/// ```
/// [lexinema.source.jellyfin] source=1 WebSocket connected
/// ```
/// 以及 `/socket` 上的 `Sessions`/`LibraryChanged` 推送。这里复刻同一路径与
/// 同一行日志，并把服务端 `ForceKeepAlive` 回以 `KeepAlive`（协议要求）。
class JellyfinWebSocketService {
  JellyfinWebSocketService({
    required this.sourceId,
    required this.baseUrl,
    required this.accessToken,
    this.deviceId = 'lexinema',
    WebSocketTransportFactory? connector,
    AppLog? log,
    this.subsystem = 'lexinema.source.jellyfin',
    this.keepAliveTimeout = const Duration(seconds: 60),
  }) : _connect = connector ?? IoWebSocketTransport.connect,
       _log = log;

  /// 源 id（日志 `source=<id>` 与进度上报里用）。
  final String sourceId;
  final String baseUrl;
  final String accessToken;
  final String deviceId;
  final WebSocketTransportFactory _connect;
  final AppLog? _log;
  final String subsystem;

  /// 收到 `ForceKeepAlive` 后多久没再收到就主动重连（原版用 60s）。
  final Duration keepAliveTimeout;

  WebSocketTransport? _transport;
  StreamSubscription<dynamic>? _sub;
  Timer? _keepAliveTimer;
  bool _closed = false;

  StreamController<JellyfinSocketMessage> _messages =
      StreamController<JellyfinSocketMessage>.broadcast();

  /// 已解析的会话消息流。
  Stream<JellyfinSocketMessage> get messages => _messages.stream;

  bool get isConnected => _transport != null;

  /// `{base}/socket?api_key=…&deviceId=…`（http→ws / https→wss，保留反代子路径）。
  Uri get socketUrl {
    final base = Uri.parse(baseUrl);
    final scheme = base.scheme == 'https' ? 'wss' : 'ws';
    final prefix = base.path.endsWith('/')
        ? base.path.substring(0, base.path.length - 1)
        : base.path;
    return base.replace(
      scheme: scheme,
      path: '$prefix/socket',
      queryParameters: {
        'api_key': accessToken,
        'deviceId': deviceId,
      },
    );
  }

  /// 建连并记 `source=<id> WebSocket connected`。
  Future<void> start() async {
    if (_transport != null) return;
    if (_messages.isClosed) {
      _messages = StreamController<JellyfinSocketMessage>.broadcast();
    }
    _closed = false;
    final transport = await _connect(socketUrl);
    await transport.ready;
    if (_closed) {
      // 建连过程中被 stop()：直接关掉，不记连接行。
      await transport.close();
      return;
    }
    _transport = transport;
    _log?.info(subsystem, 'source=$sourceId WebSocket connected');
    _sub = transport.stream.listen(
      _onMessage,
      onError: _onError,
      onDone: () => _onDone(expected: transport),
      cancelOnError: false,
    );
  }

  Future<void> stop() async {
    _closed = true;
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
    await _sub?.cancel();
    _sub = null;
    final transport = _transport;
    _transport = null;
    await transport?.close();
    if (!_messages.isClosed) await _messages.close();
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
    final type = (data['MessageType'] ?? '').toString();
    if (type == 'ForceKeepAlive') {
      // 服务端要求按间隔回 KeepAlive；回一条并重置看门狗。
      _send({'MessageType': 'KeepAlive'});
      _armKeepAliveWatchdog();
    }
    if (!_messages.isClosed) {
      _messages.add(JellyfinSocketMessage(type, data));
    }
  }

  void _armKeepAliveWatchdog() {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = Timer(keepAliveTimeout, () {
      // 超时未见下一拍：视为半开连接，先主动关闭旧连接再触发清理。
      _onError(TimeoutException('keep-alive timeout', keepAliveTimeout));
      final stale = _transport;
      final staleSub = _sub;
      _sub = null;
      if (staleSub != null) unawaited(staleSub.cancel());
      if (stale != null) unawaited(stale.close().catchError((_) {}));
      _onDone(expected: stale);
    });
  }

  void _send(Map<String, dynamic> data) => _transport?.add(jsonEncode(data));

  void _onError(Object error, [StackTrace? _]) {
    _log?.warn(subsystem, 'source=$sourceId WebSocket error: $error');
  }

  void _onDone({WebSocketTransport? expected}) {
    if (expected != null && _transport != null && !identical(_transport, expected)) {
      return;
    }
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
    _transport = null;
    _sub = null;
    if (!_closed) {
      _log?.warn(subsystem, 'source=$sourceId WebSocket closed');
    }
  }
}
