/// `lexinema_frame_grabber` 原生库 FFI 绑定 —— 对应原版
/// `playback/frame_grabber_bindings.dart`（AOT 证据：
/// `playback/frame_grabber_bindings.dart`、
/// `vzGrabberOpen/vzGrabberGrab/vzGrabberFramePixels/…` 封装名、
/// `Preview frame grabber library unavailable: ` 加载失败文案）。
///
/// 库位置（L0 逐字节复用）：原版 `原版应用包/Contents/Frameworks/` 里的
/// `lexinema_frame_grabber.framework`（x86_64），克隆打包进同一位置
/// （`macos/Runner/Frameworks/` + pbxproj 拷贝 phase）。
///
/// 全部签名来自对本库 x86_64 反汇编 + C 探针实测（2026-10-17，探针脚本见
/// 进度文档）：
/// ```c
/// VzGrabber* vz_grabber_create(void);
/// int   vz_grabber_open(VzGrabber*, const char* path, const char* headers, int timeout_ms);
/// int64 vz_grabber_duration_ms(VzGrabber*);        // 未打开返回 -1
/// int   vz_grabber_video_width/height(VzGrabber*); // 未打开返回 0
/// int   vz_grabber_grab(VzGrabber*, int64 ts_ms, int target_width, int timeout_ms);
/// const uint8_t* vz_grabber_frame_pixels(VzGrabber*); // RGBA 紧排（stride = w*4）
/// int   vz_grabber_frame_width/height(VzGrabber*);
/// int   vz_grabber_interrupt(VzGrabber*);          // 原子置 1，返回旧值
/// void  vz_grabber_destroy(VzGrabber*);
/// char* vz_subtitle_extract(const char* path, const char* headers,
///                           int track_index, int timeout_ms, int* out_err);
/// void  vz_subtitle_free(void*);
/// ```
/// 语义要点（反汇编证据）：
/// - `open` 内部做 ffmpeg 版本门检（avutil 58 / avcodec 60 / avformat 60 / swscale 7），
///   不满足返回 -1；path 为空或已打开返回 -9；中断标志置位返回 -8。
/// - `grab` 的 target_width 会被钳到源宽度（保持纵横比缩放，不超过源尺寸），
///   输出 RGBA 紧排缓冲；ts<=0 或 width<=0 返回 -9。
/// - `vz_subtitle_extract` 按 `codec_type==subtitle` 数第 `track_index` 个文本字幕轨
///   （AV_CODEC_PROP_TEXT_SUB），非文本轨返回 -4；输出是 **ASS 文本**
///   （`[Events]\nFormat: Layer, Start, End, …` 头 + `Dialogue: 0,…` 行）。
/// - `vz_subtitle_extract_cached` / `vz_subtitle_cached_keyframe_before`（AOT 里的
///   `keyframeBefore`/`CachedKeyframe`）经反汇编确认是 ≥12 参函数且走未导出的内部
///   辅助实现，参数布局无法静态恢复（D5）：克隆不在 FFI 层绑定它们，
///   窗口缓存在 Dart 侧按同样的产物形态（`<cacheDir>/<keyframeMs>.blk`）实现。
library;

import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// 加载失败/不可用的异常（文案逐字来自原版 AOT 串）。
class FrameGrabberUnavailable implements Exception {
  FrameGrabberUnavailable(this.cause);

  /// 底层加载错误（dlopen 的报错文本）。
  final Object cause;

  @override
  String toString() => 'Preview frame grabber library unavailable: $cause';
}

/// 子系统名：原生库调用侧日志（契约 `lexinema.playback.native`）。
const String kFrameGrabberSubsystem = 'lexinema.playback.native';

/// `vz_grabber_open` / `vz_grabber_grab` / `vz_subtitle_extract` 的返回码
/// （反汇编逐条核对）。
abstract final class FrameGrabberErrors {
  /// 参数为空 / 已打开 / 轨不存在等调用方错误。
  static const badArguments = -9;

  /// ffmpeg 版本门检不过（avutil 58 / avcodec 60 / avformat 60 / swscale 7）。
  static const versionMismatch = -1;

  /// 忙（上一次操作未结束）或被中断/超时。
  static const busyOrInterrupted = -8;

  /// 媒体打开失败（avformat_open_input < 0）。
  static const openFailed = -2;

  /// 没有字幕轨（或文件里没有可匹配的流）。
  static const noSubtitleTrack = -3;

  /// 找到的字幕轨不是文本字幕（无 AV_CODEC_PROP_TEXT_SUB）。
  static const notTextSubtitle = -4;

  /// 帧解码结果非法（宽高/格式非法）。
  static const badFrame = -7;

  /// 缓冲区分配失败。
  static const allocationFailed = -6;

  /// 连续 1024 个包都没解出目标帧（无帧）。
  static const noFrame = -10;

  /// 人类可读描述（用于日志与异常消息）。
  static String describe(int code) => switch (code) {
        versionMismatch => 'ffmpeg version mismatch',
        busyOrInterrupted => 'busy or interrupted',
        openFailed => 'failed to open media',
        noSubtitleTrack => 'no subtitle track',
        notTextSubtitle => 'subtitle track is not text-based',
        badArguments => 'bad arguments',
        badFrame => 'invalid frame',
        allocationFailed => 'allocation failed',
        noFrame => 'no frame',
        _ => 'error $code',
      };
}

/// 抽象库面：FFI 实现之外，测试注入假实现用。
abstract class FrameGrabberLibrary {
  /// 按默认路径加载（找不到抛 [FrameGrabberUnavailable]）。
  static FrameGrabberLibrary open({String? frameworkPath}) =>
      NativeFrameGrabberLibrary(frameworkPath: frameworkPath);

  ffi.Pointer<ffi.Void> create();

  int openMedia(ffi.Pointer<ffi.Void> handle, String path, String? headers,
      int timeoutMs);

  int durationMs(ffi.Pointer<ffi.Void> handle);

  int videoWidth(ffi.Pointer<ffi.Void> handle);

  int videoHeight(ffi.Pointer<ffi.Void> handle);

  /// 返回 0 表示成功；像素经 [framePixels] 读取（RGBA，紧排）。
  int grab(
      ffi.Pointer<ffi.Void> handle, int timestampMs, int targetWidth, int timeoutMs);

  ffi.Pointer<ffi.Uint8> framePixels(ffi.Pointer<ffi.Void> handle);

  int frameWidth(ffi.Pointer<ffi.Void> handle);

  int frameHeight(ffi.Pointer<ffi.Void> handle);

  int interrupt(ffi.Pointer<ffi.Void> handle);

  void destroy(ffi.Pointer<ffi.Void> handle);

  /// 成功返回 ASS 文本（内部已释放原生缓冲）；失败返回 null 且 `*outError`
  /// 为负错误码。
  String? subtitleExtract(String path, String? headers, int trackIndex,
      int timeoutMs, ffi.Pointer<ffi.Int32> outError);

  /// 释放 `subtitleExtract` 家族返回的原生缓冲（[subtitleExtract] 已内部调用，
  /// 这里暴露给注入实现与底层复用）。
  void freeResult(ffi.Pointer<ffi.Void> ptr);
}

/// 真实 FFI 实现。
class NativeFrameGrabberLibrary implements FrameGrabberLibrary {
  NativeFrameGrabberLibrary({String? frameworkPath}) {
    try {
      _lib = _openLibrary(frameworkPath);
    } catch (e) {
      throw FrameGrabberUnavailable(e);
    }
    _create = _lib.lookupFunction<
        ffi.Pointer<ffi.Void> Function(),
        ffi.Pointer<ffi.Void> Function()>('vz_grabber_create');
    _open = _lib.lookupFunction<
        ffi.Int32 Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint8>,
            ffi.Pointer<ffi.Uint8>, ffi.Int32),
        int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint8>,
            ffi.Pointer<ffi.Uint8>, int)>('vz_grabber_open');
    _durationMs = _lib.lookupFunction<
        ffi.Int64 Function(ffi.Pointer<ffi.Void>),
        int Function(ffi.Pointer<ffi.Void>)>('vz_grabber_duration_ms');
    _videoWidth = _lib.lookupFunction<
        ffi.Int32 Function(ffi.Pointer<ffi.Void>),
        int Function(ffi.Pointer<ffi.Void>)>('vz_grabber_video_width');
    _videoHeight = _lib.lookupFunction<
        ffi.Int32 Function(ffi.Pointer<ffi.Void>),
        int Function(ffi.Pointer<ffi.Void>)>('vz_grabber_video_height');
    _grab = _lib.lookupFunction<
        ffi.Int32 Function(ffi.Pointer<ffi.Void>, ffi.Int64, ffi.Int32, ffi.Int32),
        int Function(ffi.Pointer<ffi.Void>, int, int, int)>('vz_grabber_grab');
    _framePixels = _lib.lookupFunction<
        ffi.Pointer<ffi.Uint8> Function(ffi.Pointer<ffi.Void>),
        ffi.Pointer<ffi.Uint8> Function(
            ffi.Pointer<ffi.Void>)>('vz_grabber_frame_pixels');
    _frameWidth = _lib.lookupFunction<
        ffi.Int32 Function(ffi.Pointer<ffi.Void>),
        int Function(ffi.Pointer<ffi.Void>)>('vz_grabber_frame_width');
    _frameHeight = _lib.lookupFunction<
        ffi.Int32 Function(ffi.Pointer<ffi.Void>),
        int Function(ffi.Pointer<ffi.Void>)>('vz_grabber_frame_height');
    _interrupt = _lib.lookupFunction<
        ffi.Int32 Function(ffi.Pointer<ffi.Void>),
        int Function(ffi.Pointer<ffi.Void>)>('vz_grabber_interrupt');
    _destroy = _lib.lookupFunction<ffi.Void Function(ffi.Pointer<ffi.Void>),
        void Function(ffi.Pointer<ffi.Void>)>('vz_grabber_destroy');
    _subtitleExtract = _lib.lookupFunction<
        ffi.Pointer<ffi.Uint8> Function(
            ffi.Pointer<ffi.Uint8>,
            ffi.Pointer<ffi.Uint8>,
            ffi.Int32,
            ffi.Int32,
            ffi.Pointer<ffi.Int32>),
        ffi.Pointer<ffi.Uint8> Function(
            ffi.Pointer<ffi.Uint8>,
            ffi.Pointer<ffi.Uint8>,
            int,
            int,
            ffi.Pointer<ffi.Int32>)>('vz_subtitle_extract');
    _subtitleFree = _lib.lookupFunction<
        ffi.Void Function(ffi.Pointer<ffi.Void>),
        void Function(
            ffi.Pointer<ffi.Void>)>('vz_subtitle_free');
  }

  late final ffi.DynamicLibrary _lib;
  late final ffi.Pointer<ffi.Void> Function() _create;
  late final int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint8>,
      ffi.Pointer<ffi.Uint8>, int) _open;
  late final int Function(ffi.Pointer<ffi.Void>) _durationMs;
  late final int Function(ffi.Pointer<ffi.Void>) _videoWidth;
  late final int Function(ffi.Pointer<ffi.Void>) _videoHeight;
  late final int Function(ffi.Pointer<ffi.Void>, int, int, int) _grab;
  late final ffi.Pointer<ffi.Uint8> Function(ffi.Pointer<ffi.Void>) _framePixels;
  late final int Function(ffi.Pointer<ffi.Void>) _frameWidth;
  late final int Function(ffi.Pointer<ffi.Void>) _frameHeight;
  late final int Function(ffi.Pointer<ffi.Void>) _interrupt;
  late final void Function(ffi.Pointer<ffi.Void>) _destroy;
  late final ffi.Pointer<ffi.Uint8> Function(ffi.Pointer<ffi.Uint8>,
      ffi.Pointer<ffi.Uint8>, int, int,
      ffi.Pointer<ffi.Int32>) _subtitleExtract;
  late final void Function(ffi.Pointer<ffi.Void>) _subtitleFree;

  @override
  ffi.Pointer<ffi.Void> create() => _create();

  @override
  int openMedia(
      ffi.Pointer<ffi.Void> handle, String path, String? headers, int timeoutMs) {
    final pathPtr = path.toNativeUtf8().cast<ffi.Uint8>();
    final headersPtr = (headers == null || headers.isEmpty)
        ? ffi.Pointer<ffi.Uint8>.fromAddress(0)
        : headers.toNativeUtf8().cast<ffi.Uint8>();
    try {
      return _open(handle, pathPtr, headersPtr, timeoutMs);
    } finally {
      malloc.free(pathPtr);
      if (headersPtr.address != 0) malloc.free(headersPtr);
    }
  }

  @override
  int durationMs(ffi.Pointer<ffi.Void> handle) => _durationMs(handle);

  @override
  int videoWidth(ffi.Pointer<ffi.Void> handle) => _videoWidth(handle);

  @override
  int videoHeight(ffi.Pointer<ffi.Void> handle) => _videoHeight(handle);

  @override
  int grab(ffi.Pointer<ffi.Void> handle, int timestampMs, int targetWidth,
          int timeoutMs) =>
      _grab(handle, timestampMs, targetWidth, timeoutMs);

  @override
  ffi.Pointer<ffi.Uint8> framePixels(ffi.Pointer<ffi.Void> handle) =>
      _framePixels(handle);

  @override
  int frameWidth(ffi.Pointer<ffi.Void> handle) => _frameWidth(handle);

  @override
  int frameHeight(ffi.Pointer<ffi.Void> handle) => _frameHeight(handle);

  @override
  int interrupt(ffi.Pointer<ffi.Void> handle) => _interrupt(handle);

  @override
  void destroy(ffi.Pointer<ffi.Void> handle) => _destroy(handle);

  @override
  String? subtitleExtract(String path, String? headers, int trackIndex,
      int timeoutMs, ffi.Pointer<ffi.Int32> outError) {
    final pathPtr = path.toNativeUtf8().cast<ffi.Uint8>();
    final headersPtr = (headers == null || headers.isEmpty)
        ? ffi.Pointer<ffi.Uint8>.fromAddress(0)
        : headers.toNativeUtf8().cast<ffi.Uint8>();
    try {
      final result = _subtitleExtract(
          pathPtr, headersPtr, trackIndex, timeoutMs, outError);
      if (result.address == 0) return null;
      try {
        return result.cast<Utf8>().toDartString();
      } finally {
        // 原生结果是 malloc 缓冲，读完或解码失败都必须 free（对应 vz_subtitle_free）。
        _subtitleFree(result.cast<ffi.Void>());
      }
    } finally {
      malloc.free(pathPtr);
      if (headersPtr.address != 0) malloc.free(headersPtr);
    }
  }

  @override
  void freeResult(ffi.Pointer<ffi.Void> ptr) => _subtitleFree(ptr);
}

/// 按候选链加载库。
///
/// GUI 进程的工作目录不可依赖（通常是 `/`），裸的
/// `lexinema_frame_grabber.framework/…` 不一定解析得到，所以依次尝试：
/// 指定路径 → 裸名（开发机/测试进程）→ `@executable_path/../Frameworks`
/// （打包后的 app 内位置，与 ffmpeg 框架同目录，@rpath 依赖同样落在这里）。
ffi.DynamicLibrary _openLibrary(String? frameworkPath) {
  final candidates = <String>[
    if (frameworkPath != null) frameworkPath,
    'lexinema_frame_grabber.framework/lexinema_frame_grabber',
    '@executable_path/../Frameworks/lexinema_frame_grabber.framework/'
        'lexinema_frame_grabber',
  ];
  Object? lastError;
  for (final path in candidates) {
    try {
      return ffi.DynamicLibrary.open(path);
    } catch (e) {
      lastError = e;
    }
  }
  throw StateError('dlopen failed: $lastError');
}

/// 一次抓帧结果（像素已拷出原生缓冲，可安全跨 isolate 传递）。
class GrabbedFrame {
  const GrabbedFrame({
    required this.timestampMs,
    required this.width,
    required this.height,
    required this.rgba,
  });

  final int timestampMs;
  final int width;
  final int height;

  /// RGBA8888 紧排像素（stride = width * 4）。
  final Uint8List rgba;
}

/// 把原生帧缓冲拷贝成 Dart [Uint8List]（在持有 handle 的 isolate 内调用）。
GrabbedFrame copyGrabbedFrame(
  FrameGrabberLibrary lib,
  ffi.Pointer<ffi.Void> handle, {
  required int timestampMs,
}) {
  final w = lib.frameWidth(handle);
  final h = lib.frameHeight(handle);
  if (w <= 0 || h <= 0) {
    return GrabbedFrame(
      timestampMs: timestampMs,
      width: 0,
      height: 0,
      rgba: Uint8List(0),
    );
  }
  final px = lib.framePixels(handle);
  if (px.address == 0) {
    return GrabbedFrame(
      timestampMs: timestampMs,
      width: 0,
      height: 0,
      rgba: Uint8List(0),
    );
  }
  final size = w * h * 4;
  final out = Uint8List(size);
  out.setAll(0, px.asTypedList(size));
  return GrabbedFrame(
    timestampMs: timestampMs,
    width: w,
    height: h,
    rgba: out,
  );
}
