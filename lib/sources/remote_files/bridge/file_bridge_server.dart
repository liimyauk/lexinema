import 'dart:async';
import 'dart:io';

import '../../../services/logging/app_log.dart';
import 'file_bridge.dart';
import 'remote_file_reader.dart';

/// 文件桥 HTTP 服务器 —— 对应原版
/// `sources/remote_files/bridge/file_bridge_server.dart`。
///
/// 在 `127.0.0.1` 随机端口监听，把 [FileBridge] 里注册的远端文件按 Range 暴露
/// 给 mpv。启动即落一行（契约 `contract/errors.txt` / 日志子系统
/// `lexinema.source.bridge`）：
/// ```
/// [lexinema.source.bridge] File bridge started
/// ```
/// token 不存在时返回 404，body 为原版文案 `The file bridge is unavailable`。
class FileBridgeServer {
  FileBridgeServer({this.log});

  final AppLog? log;
  static const String subsystem = 'lexinema.source.bridge';

  /// 原版文案：桥不可用。
  static const String unavailableMessage = FileBridge.unavailableMessage;

  /// 路由前缀。
  static const String routePrefix = '/bridge/';

  final FileBridge bridge = FileBridge();

  HttpServer? _server;

  bool get running => _server != null;
  int get port => _server?.port ?? 0;
  String get baseUrl => 'http://127.0.0.1:$port';

  /// 启动并记 `File bridge started`。
  Future<void> start() async {
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle, onError: (Object _) {});
    log?.info(subsystem, 'File bridge started');
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    await bridge.closeAll();
  }

  /// 注册远端读取器，返回可直接交给播放器的本地 URL。
  String register(
    RemoteFileReader reader, {
    String? name,
    String? contentType,
  }) =>
      '$baseUrl${bridge.register(reader, name: name, contentType: contentType)}';

  Future<void> _handle(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (!path.startsWith(routePrefix)) {
        await _writeText(request, HttpStatus.notFound, unavailableMessage);
        return;
      }
      final token = path.substring(routePrefix.length);
      final response = await bridge.handle(
        token,
        method: request.method,
        rangeHeader: request.headers.value(HttpHeaders.rangeHeader),
      );
      if (response.unavailable) {
        log?.warn(subsystem, '$unavailableMessage (token=$token)');
        await _writeText(request, HttpStatus.notFound, unavailableMessage);
        return;
      }
      request.response.bufferOutput = false;
      request.response.statusCode = response.statusCode;
      response.headers.forEach(request.response.headers.set);
      final body = response.body;
      if (body != null) {
        await request.response.addStream(body);
      }
      await request.response.close();
    } catch (_) {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } catch (_) {}
    }
  }

  static Future<void> _writeText(
      HttpRequest request, int status, String text) async {
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.text
      ..write(text);
    await request.response.close();
  }
}
