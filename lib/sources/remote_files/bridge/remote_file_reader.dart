import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// 随机访问的远端文件读取器抽象 —— 对应原版
/// `sources/remote_files/bridge/remote_file_reader.dart`。
///
/// SMB / NFS / 远端 HTTP 都实现它，再由 [FileBridgeServer] 暴露成本地 HTTP 端点
/// 给 mpv 消费（mpv 只会读本地文件或 HTTP，不会讲 SMB/NFS）。
abstract class RemoteFileReader {
  /// 总长度（字节）。
  Future<int> length();

  /// 从 [offset] 读 [length] 字节（可短于请求，表示读到文件尾）。
  Future<Uint8List> read(int offset, int length);

  /// 释放底层连接/句柄。
  Future<void> close();

  /// 内容类型提示（可空，bridge 据此设置 `Content-Type`）。
  String? get contentType => null;
}

/// 基于 HTTP Range 的读取器（原版 `HttpRangeReader`）。
///
/// 用于把「已经是 HTTP」的远端（WebDAV/Emby 直链/其它 bridge）再包一层随机读，
/// 从而与 SMB/NFS 走同一套 bridge 出口。
class HttpRangeReader implements RemoteFileReader {
  HttpRangeReader({
    required this.url,
    this.headers = const {},
    http.Client? client,
  }) : _client = client ?? http.Client();

  final Uri url;
  final Map<String, String> headers;
  final http.Client _client;

  int? _length;

  @override
  String? get contentType => null;

  @override
  Future<int> length() async {
    final cached = _length;
    if (cached != null) return cached;
    final res = await _client.send(http.Request('HEAD', url)..headers.addAll(headers));
    final value = res.headers['content-length'];
    final parsed = value == null ? null : int.tryParse(value);
    if (parsed == null) {
      throw StateError('远端未返回 Content-Length：$url');
    }
    return _length = parsed;
  }

  @override
  Future<Uint8List> read(int offset, int length) async {
    if (length <= 0) return Uint8List(0);
    final request = http.Request('GET', url)
      ..headers.addAll(headers)
      ..headers['Range'] = 'bytes=$offset-${offset + length - 1}';
    final res = await _client.send(request);
    if (res.statusCode >= 300) {
      throw StateError('Range 读取失败 HTTP ${res.statusCode}：$url');
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res.stream) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  @override
  Future<void> close() async => _client.close();
}
