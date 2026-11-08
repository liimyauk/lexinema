/// 进度条悬停取帧源抽象 —— 对应原版 `playback/seek_preview_source.dart`
/// （AOT 证据：`SeekPreviewSource`、`PreviewFrameGrabber`、`ExtractedFrame`、
/// `GrabberMediaInfor`、`player_progress_preview`/`_image`/`_time` 状态符号）。
///
/// 两个来源（与原版同构）：
/// 1. **Trickplay/BIF**：同目录 `<stem>.bif`（或 `Trickplay/index.bif`）——
///    零解码成本，命中即显示；
/// 2. **`FfmpegPreviewFrameGrabber`**：无 BIF 时用 `lexinema_frame_grabber`
///    原生库现抓（独立 isolate，`_GrabberWorker` 证据）。
library;

import 'dart:async';
import 'dart:typed_data';

import 'frame_grabber_bindings.dart';


/// 一次取帧结果（`ExtractedFrame`）。
class ExtractedFrame {
  const ExtractedFrame({
    required this.timestampMs,
    required this.width,
    required this.height,
    required this.rgba,
  });

  final int timestampMs;
  final int width;
  final int height;

  /// RGBA8888 紧排像素。
  final Uint8List rgba;
}

/// 媒体元信息（打开成功后可读；对应原版 `GrabberMediaInfor`）。
class GrabberMediaInfo {
  const GrabberMediaInfo({
    required this.durationMs,
    required this.videoWidth,
    required this.videoHeight,
  });

  final int durationMs;
  final int videoWidth;
  final int videoHeight;
}

/// 取帧源。
abstract class SeekPreviewSource {
  /// 抓 [timestampMs] 处的预览帧（宽度按 [targetWidth] 缩放，纵横比保持）。
  Future<ExtractedFrame?> grab(
    int timestampMs, {
    int targetWidth = 160,
    int timeoutMs = 5000,
  });

  void dispose();
}

/// 打开失败（原生库打开媒体错误）。
class PreviewOpenException implements Exception {
  PreviewOpenException(this.code)
      : message = 'Preview frame grabber failed to open media: error $code';

  final int code;
  final String message;

  @override
  String toString() => message;
}

/// isolate 启动失败（原版文案 `Failed to start preview frame grabber isolate`）。
class PreviewIsolateException implements Exception {
  PreviewIsolateException([this.cause]);

  final Object? cause;

  @override
  String toString() =>
      'Failed to start preview frame grabber isolate'
      '${cause == null ? '' : ': $cause'}';
}

/// 取帧失败（`Failed to grab preview frame`）。
class PreviewGrabException implements Exception {
  PreviewGrabException(this.code) : message = 'Failed to grab preview frame';

  final int code;
  final String message;

  @override
  String toString() => '$message (${FrameGrabberErrors.describe(code)})';
}
