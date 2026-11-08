import 'dart:math';

import '../sources/emby_source.dart';
import '../sources/media_source.dart';

/// Emby/Jellyfin 播放进度上报(对应原版 /Sessions/Playing、
/// /Sessions/Playing/Progress、/Sessions/Playing/Stopped)。
///
/// 语义:fire-and-forget —— 所有网络错误静默吞掉,绝不阻塞或打断播放;
/// Progress 按 10 秒节流,暂停/恢复切换立即上报一次。
class PlaybackReporter {
  PlaybackReporter._(
    this._source,
    this._itemId, {
    int Function()? now,
  }) : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const progressIntervalMs = 10000;

  final EmbySource _source;
  final String _itemId;
  final int Function() _now;

  /// Emby 的 `/Sessions/Playing` 必填；同一次播放的 start/progress/stopped 用同一个。
  final String _playSessionId = _newPlaySessionId();

  static String _newPlaySessionId() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  int? _lastSentMs;
  bool? _lastPaused;
  Duration _position = Duration.zero;
  Duration? _duration;
  Future<void>? _pendingFlush;

  /// 等待在途上报完成(仅测试用;tick 本身 fire-and-forget)。
  Future<void> get idle => _pendingFlush ?? Future<void>.value();

  /// 仅 Emby/Jellyfin 源 + 带 remoteItemId 的队列项才上报,其余返回 null。
  static PlaybackReporter? tryCreate(MediaSource? source, String remoteItemId) {
    if (source is EmbySource && remoteItemId.isNotEmpty) {
      return PlaybackReporter._(source, remoteItemId);
    }
    return null;
  }

  /// 开始播放时调用一次。
  Future<void> start({Duration? resumeAt}) async {
    _lastSentMs = null;
    _lastPaused = null;
    try {
      await _source.reportStart(_itemId,
          positionTicks: ticksOf(resumeAt), playSessionId: _playSessionId);
    } catch (_) {}
  }

  /// 播放器 position/playing 流每次到达时调用;内部节流。
  void tick({
    required Duration position,
    required Duration? duration,
    required bool paused,
  }) {
    final pauseChanged = _lastPaused != null && _lastPaused != paused;
    _lastPaused = paused;
    _position = position;
    _duration = duration;
    final now = _now();
    final due =
        _lastSentMs == null || now - _lastSentMs! >= progressIntervalMs;
    if (!due && !pauseChanged) return;
    _lastSentMs = now;
    _pendingFlush = _flush();
  }

  /// 停止/换片/播放完成时调用。
  Future<void> stop({required Duration position}) async {
    try {
      await _source.reportStopped(_itemId,
          positionTicks: ticksOf(position), playSessionId: _playSessionId);
    } catch (_) {}
  }

  Future<void> _flush() async {
    try {
      await _source.reportProgress(
        _itemId,
        positionTicks: ticksOf(_position),
        durationTicks: ticksOf(_duration),
        isPaused: _lastPaused ?? false,
        playSessionId: _playSessionId,
      );
    } catch (_) {}
  }

  /// Emby/Jellyfin ticks:100 纳秒单位(毫秒 × 10⁴)。
  static int? ticksOf(Duration? d) =>
      d == null ? null : d.inMilliseconds * 10000;
}
