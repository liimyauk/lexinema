import 'dart:typed_data';

import '../remote_files/bridge/remote_file_reader.dart';
import 'smb_client.dart';

/// SMB 随机读文件 —— 对应原版 `sources/smb/smb_file_reader.dart`。
///
/// 把 [SmbClient.read] 包装成 [RemoteFileReader]，交给文件桥暴露给 mpv。
class SmbFileReader implements RemoteFileReader {
  SmbFileReader({
    required this.client,
    required this.fileId,
    required this.size,
    this.chunkSize = 1 << 20,
  });

  final SmbClient client;
  final Smb2FileId fileId;
  final int size;

  /// 单次 READ 的期望字节数（受服务端 MaxReadSize 限制，默认 1 MiB）。
  final int chunkSize;

  @override
  String? get contentType => null;

  @override
  Future<int> length() async => size;

  @override
  Future<Uint8List> read(int offset, int length) async {
    if (length <= 0) return Uint8List(0);
    final builder = BytesBuilder(copy: false);
    var position = offset;
    var remaining = length;
    while (remaining > 0) {
      final count = remaining < chunkSize ? remaining : chunkSize;
      final result = await client.read(fileId, offset: position, length: count);
      if (result.data.isEmpty) break;
      builder.add(result.data);
      position += result.data.length;
      remaining -= result.data.length;
      if (result.dataRemaining == 0 && result.data.length < count) break;
    }
    return builder.takeBytes();
  }

  @override
  Future<void> close() => client.closeHandle(fileId);
}
