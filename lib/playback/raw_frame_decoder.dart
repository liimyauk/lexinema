/// 原始 RGBA 帧缓冲 → `ui.Image`。
///
/// 对应原版 `playback/raw_frame_decoder.dart`（AOT 证据：
/// `Failed to decode trickplay imager`——拖动预览帧解码失败文案，
/// `ExtractedFrame`/`player_progress_preview_image` 等符号）。
///
/// `lexinema_frame_grabber` 输出 RGBA8888 紧排像素（反汇编确认 dstFormat =
/// AV_PIX_FMT_RGBA，且样例片实测 R 随 x、G 随 y 变化、第 4 字节恒 255），
/// 经 `decodeImageFromPixels` 解码后交给预览气泡显示。
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

/// 解码失败异常（对应原版「Failed to decode trickplay image」一族的失败路径）。
class FrameDecodeException implements Exception {
  FrameDecodeException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 解码 RGBA8888 紧排缓冲；宽高非法/缓冲过小同步抛 [FrameDecodeException]。
Future<ui.Image> decodeRgbaFrame(Uint8List rgba, int width, int height) {
  if (width <= 0 || height <= 0) {
    throw FrameDecodeException('Failed to decode trickplay image: '
        'invalid size ${width}x$height');
  }
  if (rgba.length < width * height * 4) {
    throw FrameDecodeException('Failed to decode trickplay image: '
        'buffer too small (${rgba.length} < ${width * height * 4})');
  }
  final completer = Completer<ui.Image>();
  try {
    ui.decodeImageFromPixels(
      rgba,
      width,
      height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
  } catch (e) {
    return Future.error(FrameDecodeException(
        'Failed to decode trickplay image: $e'));
  }
  return completer.future;
}
