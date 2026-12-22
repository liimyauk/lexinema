/// 视频尺寸探测 —— 对应原版 `services/video_size_probe.dart`
/// （类名 `VideoSizeProbe` / `FfmpegVideoSizeProbe` / `MpvVideoSizeProbe` /
/// `DefaultVideoSizeProbe` 取自 AOT 串池）。
///
/// `FfmpegVideoSizeProbe` 走原版 `lexinema_frame_grabber.framework` 的
/// `vz_grabber_open / video_width / video_height / duration_ms`（FFI 已在
/// `frame_grabber_bindings.dart` 绑定）；`open` 是阻塞 IO，放独立 isolate 跑。
/// `MpvVideoSizeProbe`（播放中经 mpv 观测）在克隆里由播放器的
/// `videoParams` 路径覆盖，不单独实现（D5）。
library;

import 'dart:isolate';

import '../playback/frame_grabber_bindings.dart';

class VideoSize {
  const VideoSize({
    required this.width,
    required this.height,
    this.durationMs,
  });

  final int width;
  final int height;
  final int? durationMs;
}

abstract class VideoSizeProbe {
  /// 探测失败（打不开/库缺失）返回 null，不抛。
  Future<VideoSize?> probe(String pathOrUrl,
      {Map<String, String> headers = const {}});
}

class FfmpegVideoSizeProbe implements VideoSizeProbe {
  const FfmpegVideoSizeProbe({this.frameworkPath, this.timeoutMs = 10000});

  /// 测试/打包环境指定框架路径；缺省走加载候选链。
  final String? frameworkPath;
  final int timeoutMs;

  @override
  Future<VideoSize?> probe(String pathOrUrl,
      {Map<String, String> headers = const {}}) {
    final headerLine = headers.entries
        .map((e) => '${e.key}: ${e.value}')
        .join('\r\n');
    return Isolate.run(() => _probeSync(
          pathOrUrl,
          headerLine.isEmpty ? null : headerLine,
          frameworkPath,
          timeoutMs,
        ));
  }
}

/// isolate 入口：dlopen → open → 读宽高/时长 → destroy。
/// 任何一步失败都吞掉返回 null（探测是尽力而为的回填，不该打断扫描）。
VideoSize? _probeSync(
    String pathOrUrl, String? headers, String? frameworkPath, int timeoutMs) {
  FrameGrabberLibrary lib;
  try {
    lib = FrameGrabberLibrary.open(frameworkPath: frameworkPath);
  } catch (_) {
    return null;
  }
  final handle = lib.create();
  try {
    final opened = lib.openMedia(handle, pathOrUrl, headers, timeoutMs);
    if (opened != 0) return null;
    final width = lib.videoWidth(handle);
    final height = lib.videoHeight(handle);
    if (width <= 0 || height <= 0) return null;
    final duration = lib.durationMs(handle);
    return VideoSize(
      width: width,
      height: height,
      durationMs: duration > 0 ? duration : null,
    );
  } catch (_) {
    return null;
  } finally {
    lib.destroy(handle);
  }
}

/// 默认装配：FFmpeg 探测；库不可用（未打包环境）恒 null。
class DefaultVideoSizeProbe implements VideoSizeProbe {
  const DefaultVideoSizeProbe({this.frameworkPath});

  final String? frameworkPath;

  @override
  Future<VideoSize?> probe(String pathOrUrl,
          {Map<String, String> headers = const {}}) =>
      FfmpegVideoSizeProbe(frameworkPath: frameworkPath)
          .probe(pathOrUrl, headers: headers);
}
