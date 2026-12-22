import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../danmaku/danmaku_filter.dart';
import '../../../playback/danmaku_session.dart';

/// 弹幕画面层 —— 对应原版 1.2.0 `_DanmakuLayerState`。
///
/// 挂在视频上方（`IgnorePointer`，不参与命中）；优先通过 [positionListenable]
/// 局部监听播放位置推进（避免父级整树重建），未传时退回 [position] 属性。
/// 这里维护「正在画面上」的活跃列表：新弹幕从 (prev, pos] 窗口进场、到期移除；
/// 大跨度 seek 清空。
class DanmakuLayer extends StatefulWidget {
  const DanmakuLayer({
    super.key,
    required this.session,
    required this.settings,
    this.position = Duration.zero,
    this.positionListenable,
  });

  final DanmakuSession session;
  final DanmakuSettings settings;

  /// 当前播放位置（未传 [positionListenable] 时由父级刷新）。
  final Duration position;

  /// 独立播放位置源（传入后仅重绘弹幕层自身）。
  final ValueListenable<Duration>? positionListenable;

  @override
  State<DanmakuLayer> createState() => _DanmakuLayerState();
}

class _DanmakuLayerState extends State<DanmakuLayer> {
  final List<LiveDanmaku> _live = [];
  int _lastPositionMs = 0;

  /// 位置回退/大跳（>2.5s）视为 seek：清空活跃列表重放。
  static const int _seekResetMs = 2500;

  Duration get _currentPosition =>
      widget.positionListenable?.value ?? widget.position;

  @override
  void initState() {
    super.initState();
    _lastPositionMs = _currentPosition.inMilliseconds;
    widget.positionListenable?.addListener(_onPositionChanged);
  }

  @override
  void didUpdateWidget(covariant DanmakuLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.positionListenable != widget.positionListenable) {
      oldWidget.positionListenable?.removeListener(_onPositionChanged);
      widget.positionListenable?.addListener(_onPositionChanged);
    }
    if (oldWidget.session != widget.session) {
      // 换了弹幕集（重新匹配/导入）：清空重来。
      _live.clear();
      _lastPositionMs = _currentPosition.inMilliseconds;
      return;
    }
    if (widget.positionListenable == null &&
        oldWidget.position != widget.position) {
      _advanceTo(widget.position.inMilliseconds);
    }
  }

  void _onPositionChanged() {
    _advanceTo(_currentPosition.inMilliseconds);
    if (mounted) setState(() {});
  }

  void _advanceTo(int posMs) {
    final prevMs = _lastPositionMs;
    _lastPositionMs = posMs;
    final lifetime = DanmakuPainter.scrollLifetime(widget.settings);
    if (posMs < prevMs - _seekResetMs || posMs > prevMs + _seekResetMs) {
      _live.clear();
      return;
    }
    // 进场：在 _seekResetMs（2.5s）内的跳变直接覆盖完整区间，避免中间弹幕被截断丢失。
    for (final c in widget.session.commentsIn(prevMs, posMs)) {
      final lane = c.isScroll
          ? pickScrollLane(_live, posMs, lifetime)
          : pickFixedLane(_live, posMs,
              bottom: c.isBottom, settings: widget.settings);
      _live.add(LiveDanmaku(c, lane, c.time.inMilliseconds));
    }
    // 移除已滚出/停留到期的。
    _live.removeWhere((item) {
      final age = posMs - item.enteredAtMs;
      return item.comment.isScroll
          ? age > lifetime.inMilliseconds
          : age > DanmakuPainter.fixedLifetime.inMilliseconds;
    });
    if (_live.length > 80) {
      _live.removeRange(0, _live.length - 80);
    }
  }

  @override
  void dispose() {
    widget.positionListenable?.removeListener(_onPositionChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: DanmakuPainter(
            live: List.of(_live),
            settings: widget.settings,
            positionMs: _currentPosition.inMilliseconds,
            textDirection: Directionality.of(context),
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}
