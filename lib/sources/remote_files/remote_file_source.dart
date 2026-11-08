import '../media_source.dart';

/// 远端文件源 —— 对应原版 `sources/remote_files/remote_file_source.dart`。
///
/// 这是**内部源**：它不提供文件树，而是把已经由 [FileBridge]（SMB/NFS 的出口）
/// 或外部提供的 HTTP 远端文件引用直接当作可播放项。`source_type` 落
/// `remote_files`（见 [sourceKindWire]）。
///
/// 用途：SMB/NFS 播放路径需要「远端文件 → 本地 HTTP」的中间表示，这个源就是
/// 那个表示在源枚举里的落点，便于播放队列与差分报告统一溯源。
class RemoteFileSource extends MediaSource {
  RemoteFileSource(this.config);

  @override
  final SourceConfig config;

  /// `config.address` 为 bridge 基址（如 `http://127.0.0.1:52341`）。
  String get bridgeBase =>
      config.address.endsWith('/')
          ? config.address.substring(0, config.address.length - 1)
          : config.address;

  @override
  Future<List<RemoteEntry>> list(String path) async => const [];

  @override
  Future<StreamTarget> openEntry(RemoteEntry entry) async {
    final value = entry.path;
    if (value.startsWith('http://') || value.startsWith('https://')) {
      return StreamTarget(url: value);
    }
    return StreamTarget(url: '$bridgeBase$value');
  }
}
