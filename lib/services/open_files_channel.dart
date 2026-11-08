import 'package:flutter/services.dart';

/// 打开文件 —— 对应原版 `services/open_files_channel.dart`。
///
/// 原生侧（`AppDelegate.application(_:openFiles:)`）把 LaunchServices 的
/// 「打开方式」事件（双击文件 / 拖到 Dock 图标 / `open -a`）经
/// `lexinema/open_files` 通道送到 Dart；引擎未就绪时原生先攒着。
///
/// 克隆行为：可播放的视频文件直接入队播放（`AppState.playNow` +
/// 打开播放器）；非视频文件忽略（原版精确行为无日志证据，D5）。
class OpenFilesChannel {
  OpenFilesChannel({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('lexinema/open_files');

  final MethodChannel _channel;

  /// 收到打开事件（可能分批多次到达）。
  void Function(List<String> paths)? onFiles;

  bool _listening = false;

  /// 注册回调；注册后向原生发 `ready`，原生把暂存的 openFiles 事件补发过来。
  Future<void> attach(void Function(List<String> paths) handler) async {
    onFiles = handler;
    if (_listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onFiles') {
        final paths = (call.arguments as List<Object?>? ?? const [])
            .map((e) => e.toString())
            .toList();
        if (paths.isNotEmpty) handler(paths);
      }
      return null;
    });
    try {
      await _channel.invokeMethod<void>('ready');
    } on PlatformException {
      // 无 Runner 环境
    } on MissingPluginException {
      // 同上
    }
  }
}

/// 视频扩展名（可播放判定；来自原版可见的媒体容器集合 + 常见补充）。
const Set<String> kVideoExtensions = {
  'mp4', 'm4v', 'mkv', 'avi', 'mov', 'webm', 'flv', 'ts', 'wmv', 'mpg', 'mpeg',
};

/// 从打开事件里挑出可播放的视频文件。
List<String> playableFiles(Iterable<String> paths) => paths
    .where((path) =>
        kVideoExtensions.contains(path.split('.').last.toLowerCase()))
    .toList();
