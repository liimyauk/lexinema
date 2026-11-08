import 'dart:async';
import 'dart:typed_data';

import 'remote_file_reader.dart';

/// 远端文件桥 —— 对应原版 `sources/remote_files/bridge/file_bridge.dart`。
///
/// 职责：把实现了 [RemoteFileReader] 的远端文件（SMB/NFS/HTTP）注册成一个
/// **本地 HTTP 端点**，让 mpv 能像读本地文件一样按 Range 拖动播放。这与
/// `playback/cache/` 的分块缓存服务器是**两套东西**：bridge 只保证可读，
/// 缓存服务器负责落盘与复用。
///
/// 路由与文案来自契约：`The file bridge is unavailable`（`contract/errors.txt`）。
class FileBridge {
  FileBridge();

  /// 不可用（token 不存在/已过期）时的文案（原版逐字）。
  static const String unavailableMessage = 'The file bridge is unavailable';

  final Map<String, _BridgeEntry> _entries = {};
  int _counter = 0;

  int get entryCount => _entries.length;

  /// 注册一个远端读取器，返回本地路由路径（`/bridge/<token>`）。
  String register(
    RemoteFileReader reader, {
    String? name,
    String? contentType,
  }) {
    final token = '${(_counter++).toRadixString(36)}'
        '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    _entries[token] = _BridgeEntry(
      reader: reader,
      name: name,
      contentType: contentType,
    );
    return '/bridge/$token';
  }

  bool has(String token) => _entries.containsKey(token);

  Future<void> unregister(String token) async {
    final entry = _entries.remove(token);
    await entry?.reader.close();
  }

  Future<void> closeAll() async {
    final entries = _entries.values.toList();
    _entries.clear();
    for (final entry in entries) {
      await entry.reader.close();
    }
  }

  /// 处理一次读取请求。
  ///
  /// [method] 支持 `GET`/`HEAD`；[rangeHeader] 形如 `bytes=start-end`。
  Future<FileBridgeResponse> handle(
    String token, {
    String method = 'GET',
    String? rangeHeader,
  }) async {
    final entry = _entries[token];
    if (entry == null) {
      return const FileBridgeResponse.unavailable();
    }
    if (method != 'GET' && method != 'HEAD') {
      return const FileBridgeResponse(
        statusCode: 405,
        headers: {'Allow': 'GET, HEAD'},
      );
    }

    final total = await entry.reader.length();
    if (total <= 0) {
      return FileBridgeResponse(
        statusCode: 200,
        headers: {
          'Accept-Ranges': 'bytes',
          'Content-Length': '0',
          if (entry.contentType != null) 'Content-Type': entry.contentType!,
        },
        body: const Stream<List<int>>.empty(),
      );
    }

    final range = _parseRange(rangeHeader, total);
    final start = range?.start ?? 0;
    final end = range?.end ?? total - 1;
    final length = end - start + 1;

    final headers = <String, String>{
      'Accept-Ranges': 'bytes',
      'Content-Length': '$length',
      if (entry.contentType != null) 'Content-Type': entry.contentType!,
      if (entry.name != null)
        'Content-Disposition': 'inline; filename="${_sanitize(entry.name!)}"',
    };
    final statusCode = range != null ? 206 : 200;
    if (range != null) {
      headers['Content-Range'] = 'bytes $start-$end/$total';
    }

    if (method == 'HEAD') {
      return FileBridgeResponse(
        statusCode: statusCode,
        headers: headers,
        body: const Stream<List<int>>.empty(),
      );
    }

    return FileBridgeResponse(
      statusCode: statusCode,
      headers: headers,
      body: _readStream(entry.reader, start, length),
    );
  }

  /// 按 256 KiB 分块读，避免一次性把大文件读进内存。
  static Stream<List<int>> _readStream(
      RemoteFileReader reader, int start, int length) async* {
    const chunkSize = 256 * 1024;
    var offset = start;
    var remaining = length;
    while (remaining > 0) {
      final want = remaining < chunkSize ? remaining : chunkSize;
      final data = await reader.read(offset, want);
      if (data.isEmpty) break;
      yield data;
      offset += data.length;
      remaining -= data.length;
    }
  }

  /// 解析 `bytes=start-end`（end 可省）。非法时返回 null（视作整段）。
  static _ByteRange? _parseRange(String? header, int total) {
    if (header == null) return null;
    final match = RegExp(r'bytes=(\d*)-(\d*)').firstMatch(header);
    if (match == null) return null;
    final startText = match.group(1)!;
    final endText = match.group(2)!;
    // 后缀写法 `bytes=-N`：最后 N 字节。
    if (startText.isEmpty && endText.isNotEmpty) {
      final suffix = int.tryParse(endText);
      if (suffix == null || suffix <= 0) return null;
      final start = suffix >= total ? 0 : total - suffix;
      return _ByteRange(start, total - 1);
    }
    if (startText.isEmpty) return null;
    final start = int.tryParse(startText);
    if (start == null || start >= total) return null;
    var end = endText.isEmpty ? total - 1 : int.tryParse(endText);
    if (end == null || end >= total) end = total - 1;
    if (end < start) return null;
    return _ByteRange(start, end);
  }

  /// 文件名只保留安全字符（防响应头注入）。
  static String _sanitize(String name) =>
      name.replaceAll(RegExp(r'[\r\n"]'), '_');
}

class _BridgeEntry {
  _BridgeEntry({
    required this.reader,
    this.name,
    this.contentType,
  });

  final RemoteFileReader reader;
  final String? name;
  final String? contentType;
}

class _ByteRange {
  const _ByteRange(this.start, this.end);
  final int start;
  final int end;
}

/// bridge 响应。
class FileBridgeResponse {
  const FileBridgeResponse({
    required this.statusCode,
    this.headers = const {},
    this.body,
    this.unavailable = false,
  });

  /// 404 + `The file bridge is unavailable`。
  const FileBridgeResponse.unavailable()
      : statusCode = 404,
        headers = const {},
        body = null,
        unavailable = true;

  final int statusCode;
  final Map<String, String> headers;
  final Stream<List<int>>? body;
  final bool unavailable;

  bool get isPartial => statusCode == 206;

  /// 读取整个 body（测试用）。
  Future<Uint8List> readAll() async {
    final builder = BytesBuilder(copy: false);
    final stream = body;
    if (stream != null) {
      await for (final chunk in stream) {
        builder.add(chunk);
      }
    }
    return builder.takeBytes();
  }
}
