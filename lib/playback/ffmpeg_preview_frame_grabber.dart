/// FFmpeg 取帧器（`lexinema_frame_grabber` 的长驻 worker 封装）—— 对应原版
/// `playback/ffmpeg_preview_frame_grabber.dart`。
///
/// AOT 证据：`FfmpegPreviewFrameGrabber`、`_GrabberWorker`/`_runGrabberWorker`
/// （取帧跑在**独立 isolate**）、`Failed to start preview frame grabber isolate`、
/// `Preview frame grabber failed to open media: error <code>`、
/// `Failed to grab preview frame`。
///
/// 结构：worker isolate 内 create+open 一次，然后串行处理 `{ts,width,timeout}`
/// 取帧请求（原生侧本身有 busy 标志与超时中断，天然串行化）。主 isolate 通过
/// 序号匹配应答。`extract_cached`/`keyframe_before` 不在绑定面（D5），故这里
/// 不做原生窗口缓存——悬停预览的节流在 `playback_preview.dart` 做。
library;

import 'dart:async';
import 'dart:isolate';

import 'frame_grabber_bindings.dart';
import 'seek_preview_source.dart';

/// worker 引导消息（create + open 一次）。
class _WorkerBoot {
  _WorkerBoot(this.replies, this.path, this.timeoutMs, this.libraryPath);

  final SendPort replies;
  final String path;
  final int timeoutMs;

  /// null = 打包在 app 内的默认路径。
  final String? libraryPath;
}

/// worker → 主 isolate 的应答。
class _WorkerReply {
  _WorkerReply({
    this.opened,
    this.code,
    this.ready,
    this.requests,
    this.durationMs,
    this.videoWidth,
    this.videoHeight,
    this.grabSeq,
    this.frame,
  });

  /// open 的结果（null=还不是 open 应答）。
  final bool? opened;
  final int? code;

  /// 请求通道就绪。
  final bool? ready;
  final SendPort? requests;

  final int? durationMs;
  final int? videoWidth;
  final int? videoHeight;

  /// grab 应答序号 + 结果。
  final int? grabSeq;
  final GrabbedFrame? frame;
}

/// 主 → worker 的取帧请求。
class _WorkerGrab {
  _WorkerGrab(this.seq, this.timestampMs, this.targetWidth, this.timeoutMs);

  final int seq;
  final int timestampMs;
  final int targetWidth;
  final int timeoutMs;
}

/// 主 → worker 的退出指令（destroy 原生句柄后退出 isolate）。
class _WorkerDispose {
  const _WorkerDispose();
}

Future<void> _grabberWorkerMain(_WorkerBoot boot) async {
  FrameGrabberLibrary lib;
  try {
    lib = boot.libraryPath == null
        ? FrameGrabberLibrary.open()
        : FrameGrabberLibrary.open(frameworkPath: boot.libraryPath);
  } catch (e) {
    boot.replies.send(_WorkerReply(opened: false, code: -1));
    return;
  }
  final handle = lib.create();
  final code = lib.openMedia(handle, boot.path, null, boot.timeoutMs);
  if (code != 0) {
    lib.destroy(handle);
    boot.replies.send(_WorkerReply(opened: false, code: code));
    return;
  }
  boot.replies.send(_WorkerReply(
    opened: true,
    code: 0,
    durationMs: lib.durationMs(handle),
    videoWidth: lib.videoWidth(handle),
    videoHeight: lib.videoHeight(handle),
  ));
  final requests = ReceivePort();
  boot.replies.send(_WorkerReply(ready: true, requests: requests.sendPort));
  await for (final msg in requests) {
    if (msg is _WorkerDispose) {
      lib.destroy(handle);
      requests.close();
      break;
    }
    if (msg is! _WorkerGrab) continue;
    final c = lib.grab(handle, msg.timestampMs, msg.targetWidth, msg.timeoutMs);
    if (c != 0) {
      boot.replies.send(_WorkerReply(grabSeq: msg.seq, code: c));
      continue;
    }
    final frame =
        copyGrabbedFrame(lib, handle, timestampMs: msg.timestampMs);
    boot.replies.send(_WorkerReply(grabSeq: msg.seq, code: 0, frame: frame));
  }
}

/// 原生取帧器实现。
class FfmpegPreviewFrameGrabber implements SeekPreviewSource {
  FfmpegPreviewFrameGrabber._(this._replies, this._isolate) {
    // 同一 ReceivePort 只允许一次订阅：boot 握手与取帧应答都走这条管道，
    // 由 [_onMessage] 按 boot 是否完成分流。
    _replies.listen(_onMessage, onDone: _onWorkerGone);
  }

  GrabberMediaInfo? info;
  final Completer<GrabberMediaInfo> _boot = Completer<GrabberMediaInfo>();

  SendPort? _requests;
  final ReceivePort _replies;
  final Isolate? _isolate;
  final Map<int, Completer<ExtractedFrame?>> _pending = {};
  var _seq = 0;
  var _disposed = false;

  /// 打开媒体（worker 内 create+open）。失败抛
  /// [PreviewIsolateException] / [PreviewOpenException]。
  static Future<FfmpegPreviewFrameGrabber> openMedia(
    String path, {
    int timeoutMs = 5000,
    String? libraryPath,
  }) async {
    final replies = ReceivePort();
    final boot = _WorkerBoot(replies.sendPort, path, timeoutMs, libraryPath);
    late Isolate isolate;
    try {
      isolate = await Isolate.spawn(
        _grabberWorkerMain,
        boot,
        onError: replies.sendPort,
        onExit: replies.sendPort,
      );
    } catch (e) {
      replies.close();
      throw PreviewIsolateException(e);
    }
    final grabber = FfmpegPreviewFrameGrabber._(replies, isolate);
    try {
      grabber.info = await grabber._boot.future
          .timeout(Duration(milliseconds: timeoutMs * 2 + 1000));
      return grabber;
    } on TimeoutException {
      grabber.dispose();
      throw PreviewIsolateException('open timed out');
    } catch (_) {
      grabber.dispose();
      rethrow;
    }
  }

  void _onMessage(dynamic msg) {
    if (msg is! _WorkerReply) {
      // onError/onExit 通道的消息（worker 崩了）。
      final error = PreviewIsolateException(msg);
      if (!_boot.isCompleted) {
        _boot.completeError(error);
        return;
      }
      if (!_disposed) {
        _disposed = true;
        _failed = true;
        _requests = null;
        final pending = _pending.values.toList();
        _pending.clear();
        for (final c in pending) {
          if (!c.isCompleted) c.completeError(error);
        }
        _replies.close();
      }
      return;
    }
    if (!_boot.isCompleted) {
      if (msg.opened == false) {
        _boot.completeError(PreviewOpenException(msg.code ?? -1));
        return;
      }
      if (msg.ready == true && msg.requests != null) {
        _requests = msg.requests;
        _boot.complete(GrabberMediaInfo(
          durationMs: msg.durationMs ?? -1,
          videoWidth: msg.videoWidth ?? 0,
          videoHeight: msg.videoHeight ?? 0,
        ));
      }
      return;
    }
    _onReply(msg);
  }

  void _onReply(dynamic msg) {
    if (_disposed || msg is! _WorkerReply) return;
    final seq = msg.grabSeq;
    if (seq == null) return;
    final completer = _pending.remove(seq);
    if (completer == null) return;
    if (msg.code != 0 || msg.frame == null) {
      completer.completeError(PreviewGrabException(msg.code ?? -1));
      return;
    }
    final f = msg.frame!;
    completer.complete(ExtractedFrame(
      timestampMs: f.timestampMs,
      width: f.width,
      height: f.height,
      rgba: f.rgba,
    ));
  }

  void _onWorkerGone() {
    for (final c in _pending.values) {
      c.completeError(PreviewIsolateException());
    }
    _pending.clear();
  }

  bool _failed = false;

  @override
  Future<ExtractedFrame?> grab(
    int timestampMs, {
    int targetWidth = 160,
    int timeoutMs = 5000,
  }) {
    if (_failed) {
      return Future.error(PreviewIsolateException('preview worker exited'));
    }
    final requests = _requests;
    if (_disposed || requests == null) return Future.value(null);
    final seq = _seq++;
    final completer = Completer<ExtractedFrame?>();
    _pending[seq] = completer;
    requests.send(_WorkerGrab(seq, timestampMs, targetWidth, timeoutMs));
    return completer.future.timeout(Duration(milliseconds: timeoutMs + 2000),
        onTimeout: () {
      _pending.remove(seq);
      return null;
    });
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (!_boot.isCompleted) {
      _boot.completeError(PreviewIsolateException('disposed'));
    }
    final pending = _pending.values.toList();
    _pending.clear();
    for (final c in pending) {
      if (!c.isCompleted) c.complete(null);
    }
    _requests?.send(const _WorkerDispose());
    _requests = null;
    // 给 worker 一点时间处理 destroy，然后兜底杀掉。
    Future<void>.delayed(const Duration(milliseconds: 500), () {
      _isolate?.kill(priority: Isolate.immediate);
      _replies.close();
    });
  }
}
