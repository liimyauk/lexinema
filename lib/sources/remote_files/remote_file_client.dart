import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// 远端文件客户端 —— 对应原版 `sources/remote_files/remote_file_client.dart`。
///
/// 与 [FileBridge] 相对：bridge 在**服务端**（本机）把远端文件暴露成本地 HTTP，
/// 本客户端则是**消费端**，按 Range 从 bridge（或任何 HTTP 端点）取字节。
class RemoteFileClient {
  RemoteFileClient({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  /// 探长度（`HEAD` 的 `Content-Length`）。
  Future<int?> length(Uri url, {Map<String, String> headers = const {}}) async {
    final res =
        await _client.send(http.Request('HEAD', url)..headers.addAll(headers));
    final value = res.headers['content-length'];
    return value == null ? null : int.tryParse(value);
  }

  /// 读 [offset] 起 [length] 字节。
  Future<Uint8List> readRange(
    Uri url, {
    required int offset,
    required int length,
    Map<String, String> headers = const {},
  }) async {
    final res = await _client.send(
      http.Request('GET', url)
        ..headers.addAll(headers)
        ..headers['Range'] = 'bytes=$offset-${offset + length - 1}',
    );
    if (res.statusCode >= 300) {
      throw StateError('Range 读取失败 HTTP ${res.statusCode}：$url');
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res.stream) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  void close() => _client.close();
}
