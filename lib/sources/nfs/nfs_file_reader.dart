import 'dart:typed_data';

import '../remote_files/bridge/remote_file_reader.dart';
import 'nfs_client.dart';

/// NFS 随机读文件 —— 对应原版 `sources/nfs/nfs_file_reader.dart`。
///
/// 把 [NfsClient.read] 包装成 [RemoteFileReader]，再交给文件桥暴露给 mpv。
/// NFS 是无状态协议，`close()` 无需释放连接，但保留接口以统一生命周期。
class NfsFileReader implements RemoteFileReader {
  NfsFileReader({
    required this.client,
    required this.handle,
    this.chunkSize = 256 * 1024,
  });

  final NfsClient client;
  final NfsFileHandle handle;

  /// 单次 READ 的期望字节数（服务端可能返回更少）。
  final int chunkSize;

  int? _length;

  @override
  String? get contentType => null;

  @override
  Future<int> length() async =>
      _length ??= (await client.getattr(handle)).size;

  @override
  Future<Uint8List> read(int offset, int length) async {
    if (length <= 0) return Uint8List(0);
    final builder = BytesBuilder(copy: false);
    var position = offset;
    var remaining = length;
    while (remaining > 0) {
      final count = remaining < chunkSize ? remaining : chunkSize;
      final result = await client.read(handle, offset: position, count: count);
      if (result.data.isEmpty) break;
      builder.add(result.data);
      position += result.data.length;
      remaining -= result.data.length;
      if (result.eof) break;
      // 服务端一次读回的比请求少且未到 EOF，继续读。
    }
    return builder.takeBytes();
  }

  @override
  Future<void> close() async {
    // NFSv3 无状态，无连接需释放。
  }
}
