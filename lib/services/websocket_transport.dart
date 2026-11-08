import 'dart:async';
import 'dart:io';

/// WebSocket 传输抽象（媒体源 WebSocket 共用）。
///
/// 生产实现直接包 `dart:io` 的 [WebSocket]；测试注入内存实现即可断言
/// 「建连 → 收消息」行为，不依赖真实 socket。
abstract class WebSocketTransport {
  /// 已连接（连接失败会以 error 结束）。
  Future<void> get ready;

  /// 对端消息（Text 为 String，二进制为 `List<int>`）。
  Stream<dynamic> get stream;

  /// 发一条文本消息。
  void add(String data);

  /// 关闭。
  Future<void> close([int? code, String? reason]);
}

/// 建连函数（测试注入用）。
typedef WebSocketTransportFactory = Future<WebSocketTransport> Function(
  Uri url, {
  Map<String, dynamic>? headers,
});

/// `dart:io` 实现。
class IoWebSocketTransport implements WebSocketTransport {
  IoWebSocketTransport(this._socket);

  /// 默认连接器（`http(s)` → `ws(s)` 由调用方负责）。
  static Future<WebSocketTransport> connect(
    Uri url, {
    Map<String, dynamic>? headers,
  }) async {
    final socket = headers == null || headers.isEmpty
        ? await WebSocket.connect(url.toString())
        : await WebSocket.connect(url.toString(), headers: headers);
    return IoWebSocketTransport(socket);
  }

  final WebSocket _socket;

  @override
  Future<void> get ready => Future<void>.value();

  @override
  Stream<dynamic> get stream => _socket;

  @override
  void add(String data) => _socket.add(data);

  @override
  Future<void> close([int? code, String? reason]) =>
      _socket.close(code, reason);
}
