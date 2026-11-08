/// 进度条悬停预览控制器 —— 对应原版 `playback/playback_preview.dart`
/// （AOT 证据：`PlaybackPreview`、`_PreviewBubble`、`_requestPreview`/
/// `_updatePreview`/`clearPreview`、`player_progress_preview{,_image,_time,
/// _loading}` 状态符号、`TrickplayFramePainter`）。
///
/// 取帧两级来源、latest-wins 单飞：
/// 1. BIF（trickplay）命中 → 直接用 JPEG 帧（零解码）；
/// 2. 无 BIF 且本地文件可抓帧 → `FfmpegPreviewFrameGrabber`（独立 isolate）
///    现抓 + `decodeRgbaFrame` 解码；
/// 悬停快速移动时只保留最后一次请求的结果，陈旧应答直接丢弃。
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'bif_file.dart';
import 'raw_frame_decoder.dart';
import 'seek_preview_source.dart';

/// 一张预览缩略图：BIF 来的是 JPEG 字节，原生抓帧来的是解码后的 [ui.Image]。
class PreviewThumb {
  const PreviewThumb.jpeg(this.timestampMs, this.jpegBytes)
      : image = null;

  const PreviewThumb._image(this.timestampMs, this.image) : jpegBytes = null;

  const PreviewThumb._loading(this.timestampMs)
      : jpegBytes = null,
        image = null;

  final int timestampMs;
  final Uint8List? jpegBytes;
  final ui.Image? image;

  /// 占位（原版 `player_progress_preview_loading` 态）。
  static const loading = PreviewThumb._loading(0);
}

/// 悬停预览控制器。attach 后反复调 [frameAt]；[dispose] 释放原生抓帧器。
class PlaybackPreview {
  PlaybackPreview({
    this.targetWidth = 160,
    this.grabTimeoutMs = 5000,
    Future<ui.Image> Function(Uint8List rgba, int width, int height)?
        frameDecoder,
  }) : _frameDecoder = frameDecoder ?? decodeRgbaFrame;

  final Future<ui.Image> Function(Uint8List rgba, int width, int height)
      _frameDecoder;

  /// 预览帧目标宽度（原版预览气泡 ~160pt）。
  final int targetWidth;
  final int grabTimeoutMs;


  BifFile? _bif;
  SeekPreviewSource? _grabber;

  /// 原生抓帧器惰性创建（首次悬停才 open 媒体，失败降级为仅 BIF）。
  Future<SeekPreviewSource?> Function()? _grabberFactory;
  bool _grabberFailed = false;
  Future<SeekPreviewSource?>? _grabberCreating;

  /// 关联预览来源（换片时重调；旧的原生抓帧器会被释放）。
  void attach({
    BifFile? bif,
    Future<SeekPreviewSource?> Function()? grabber,
  }) {
    _bif = bif;
    _grabberFactory = grabber;
    _grabberFailed = false;
    _grabberCreating = null;
    _grabber?.dispose();
    _grabber = null;
  }

  /// BIF 已就绪或原生抓帧可能可用（UI 据此决定是否响应悬停）。
  bool get hasSource =>
      (_bif != null && _bif!.entries.isNotEmpty) ||
      (_bif == null && _grabberFactory != null) ||
      _grabber != null;

  /// 取 [positionMs] 处的缩略图。BIF 命中同步返回；
  /// 原生抓帧是异步且 latest-wins：返回 null 表示本次请求已被更新的请求
  /// 取代或来源不可用。
  Future<PreviewThumb?> frameAt(int positionMs) async {
    final bif = _bif;
    if (bif != null && bif.entries.isNotEmpty) {
      final entry = bif.nearest(positionMs);
      if (entry != null) {
        return PreviewThumb.jpeg(entry.timestampMs, entry.jpeg);
      }
    }
    final grabber = await _ensureGrabber();
    if (grabber == null) return null;
    final seq = ++_seq;
    try {
      final frame = await grabber
          .grab(positionMs, targetWidth: targetWidth, timeoutMs: grabTimeoutMs);
      if (seq != _seq) return null; // 已被更新的悬停请求取代
      if (frame == null) return null;
      final image = await _frameDecoder(frame.rgba, frame.width, frame.height);
      if (seq != _seq) {
        image.dispose();
        return null;
      }
      return PreviewThumb._image(frame.timestampMs, image);
    } on PreviewGrabException {
      // 单点抓帧失败（码点在无帧区间等）：不降级整个功能。
      return null;
    } catch (e) {
      // 来源坏了（isolate 崩溃/打开失败族）：本片禁用原生抓帧。
      if (seq == _seq) _grabberFailed = true;
      return null;
    }
  }

  var _seq = 0;

  Future<SeekPreviewSource?> _ensureGrabber() async {
    final existing = _grabber;
    if (existing != null) return existing;
    if (_grabberFailed) return null;
    final factory = _grabberFactory;
    if (factory == null) return null;
    return _grabberCreating ??= () async {
      try {
        final g = await factory();
        if (g == null) {
          _grabberFailed = true;
          return null;
        }
        _grabber = g;
        return g;
      } catch (_) {
        _grabberFailed = true;
        return null;
      } finally {
        _grabberCreating = null;
      }
    }();
  }

  void dispose() {
    _grabber?.dispose();
    _grabber = null;
    _grabberFactory = null;
    _bif = null;
    _seq++; // 让在途请求作废
  }
}
