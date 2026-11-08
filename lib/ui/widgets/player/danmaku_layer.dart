import 'package:flutter/material.dart';

import '../../../danmaku/danmaku_filter.dart';
import '../../../playback/danmaku_session.dart';

/// 弹幕画面层 —— 对应原版 1.2.0 `_DanmakuLayerState`。
///
/// 挂在视频上方（`IgnorePointer`，不参与命中）；父级（PlayerScreen）随
/// 位置流 setState，把最新播放位置传进来。这里维护「正在画面上」的活跃
/// 列表：新弹幕从 (prev, pos] 窗口进场、到期移除；大跨度 seek 清空。
class DanmakuLayer extends StatefulWidget {
  const DanmakuLayer({
    super.key,
    required this.session,
    required this.settings,
    required this.position,
  });

  final DanmakuSession session;
  final DanmakuSettings settings;

  /// 当前播放位置（由父级随位置流刷新）。
  final Duration position;

  @override
  State<DanmakuLayer> createState() => _DanmakuLayerState();
}

class _DanmakuLayerState extends State<DanmakuLayer> {
  final List<LiveDanmaku> _live = [];
  int _lastPositionMs = 0;

  /// 位置回退/大跳（>2.5s）视为 seek：清空活跃列表重放。
  static const int _seekResetMs = 2500;

  @override
  void didUpdateWidget(covariant DanmakuLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      // 换了弹幕集（重新匹配/导入）：清空重来。
      _live.clear();
      _lastPositionMs = widget.position.inMilliseconds;
      return;
    }
    final posMs = widget.position.inMilliseconds;
    final prevMs = _lastPositionMs;
    _lastPositionMs = posMs;
    final lifetime = DanmakuPainter.scrollLifetime(widget.settings);
    if (posMs < prevMs - _seekResetMs || posMs > prevMs + _seekResetMs) {
      _live.clear();
      return;
    }
    // 进场：上一次位置到现在窗口内的新弹幕（窗口上限 1.5s，防暂停后堆积）。
    final fromMs = prevMs;
    final toMs = prevMs + 1500 < posMs ? prevMs + 1500 : posMs;
    for (final c in widget.session.commentsIn(fromMs, toMs)) {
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
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: CustomPaint(
        painter: DanmakuPainter(
          live: List.of(_live),
          settings: widget.settings,
          positionMs: widget.position.inMilliseconds,
          textDirection: Directionality.of(context),
        ),
        size: Size.infinite,
      ),
    );
  }
}
