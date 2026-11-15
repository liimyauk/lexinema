import 'package:flutter/material.dart';

import '../danmaku/chinese_converter.dart';
import '../danmaku/danmaku_comment.dart';
import '../danmaku/danmaku_filter.dart';

/// 弹幕渲染层 —— 对应原版 1.2.0 `playback/danmaku_session.dart` +
/// `_DanmakuLayerState`/`_DanmakuPainter(s)`（自绘 CustomPaint）。
///
/// * 滚动弹幕：从右缘进场、匀速滚出（寿命 = 8s / 速度倍率）；
/// * 顶部/底部弹幕：居中固定显示 5s；固定（精确）弹幕按顶部处理；
/// * 轨道分配：同一竖带里上一条**完全进入画面**后才放下一条（防叠字）；
/// * 显示区域/字号/不透明度/类型过滤全部来自 [DanmakuSettings] 快照；
/// * 简繁转换：设置开时用本地字符表转换（原版 `chinese_converter.dart`
///   的裁剪表口径），不再依赖服务端 `chConvert`。
class DanmakuSession {
  DanmakuSession({required this.settings, required List<DanmakuComment> comments})
      : _filtered = DanmakuFilter(settings).apply(
          _prepare(comments, settings),
        );

  /// 按设置做简繁转换 + 时间偏移（两者都为默认值时原样返回，不复制列表）。
  ///
  /// 偏移为**弹幕整体平移**（正数 = 弹幕延后出现），等价于原版「弹幕偏移」
  /// 面板对 `danmaku_selections.offset_ms` 的语义；负偏移把开头的弹幕挤到
  /// 0 之前，直接丢掉（《0 的弹幕永远不会进场）。
  static List<DanmakuComment> _prepare(
      List<DanmakuComment> comments, DanmakuSettings settings) {
    final needsConversion = settings.conversion;
    final offset = settings.offsetMs;
    if ((!needsConversion && offset == 0) || comments.isEmpty) return comments;
    final direction = DanmakuConversion.fromEnabled(needsConversion);
    final out = <DanmakuComment>[];
    for (final c in comments) {
      final shiftedMs = c.time.inMilliseconds + offset;
      if (shiftedMs < 0) continue;
      final text =
          needsConversion ? ChineseConverter.convert(c.text, direction) : c.text;
      out.add(DanmakuComment(
        time: Duration(milliseconds: shiftedMs),
        mode: c.mode,
        color: c.color,
        text: text,
      ));
    }
    return out;
  }

  final DanmakuSettings settings;

  /// 已过滤、按时间排序的全量弹幕。
  final List<DanmakuComment> _filtered;

  int get count => _filtered.length;

  int get _startMs => _filtered.isEmpty ? 0 : _filtered.first.time.inMilliseconds;
  int get _endMs =>
      _filtered.isEmpty ? 0 : _filtered.last.time.inMilliseconds;

  /// 返回 (positionMs, positionMs + windowMs) 区间内新出现的弹幕。
  List<DanmakuComment> commentsIn(int fromMs, int toMs) {
    if (_filtered.isEmpty) return const [];
    final lo = fromMs.clamp(_startMs - 1, _endMs + 1);
    final hi = toMs.clamp(_startMs - 1, _endMs + 1);
    if (hi <= lo) return const [];
    // 线性扫描即可：每 tick 的窗口很小，二分带来的复杂度不划算。
    return [
      for (final c in _filtered)
        if (c.time.inMilliseconds >= lo && c.time.inMilliseconds < hi) c,
    ];
  }
}

/// 一条正在画面上的弹幕（布局状态）。
class LiveDanmaku {
  LiveDanmaku(this.comment, this.lane, this.enteredAtMs);
  final DanmakuComment comment;
  final int lane;

  /// 进入画面的播放时刻（ms）。
  final int enteredAtMs;
}

/// 弹幕绘制（`_DanmakuPainter` 同位）。
class DanmakuPainter extends CustomPainter {
  DanmakuPainter({
    required this.live,
    required this.settings,
    required this.positionMs,
    required this.textDirection,
  });

  final List<LiveDanmaku> live;
  final DanmakuSettings settings;
  final int positionMs;
  final TextDirection textDirection;

  /// 滚动弹幕寿命（8s / 速度倍率）；固定弹幕停留 5s。
  static Duration scrollLifetime(DanmakuSettings settings) =>
      Duration(milliseconds: (8000 / settings.speed).round());
  static const Duration fixedLifetime = Duration(seconds: 5);

  @override
  void paint(Canvas canvas, Size size) {
    final fontSize = settings.fontSize.toDouble();
    final opacity = (settings.opacity / 100).clamp(0.0, 1.0);
    final usableHeight = size.height * (settings.area / 100);
    final lifetimeMs = scrollLifetime(settings).inMilliseconds;
    final scrollBand = fontSize * 1.35;
    final maxScrollLanes = (usableHeight / scrollBand).floor().clamp(1, 64);

    for (final item in live) {
      final c = item.comment;
      final style = TextStyle(
        fontSize: fontSize,
        color: (c.isColored ? Color(0xFF000000 | c.color) : Colors.white)
            .withValues(alpha: opacity),
      );
      final tp = TextPainter(
        text: TextSpan(text: c.text, style: style),
        textDirection: textDirection,
      )..layout(maxWidth: size.width);

      if (c.isScroll) {
        final elapsed = (positionMs - item.enteredAtMs) / lifetimeMs;
        if (elapsed < 0 || elapsed > 1) continue;
        final x = size.width - elapsed * (size.width + tp.width);
        final y = (item.lane % maxScrollLanes) * scrollBand;
        tp.paint(canvas, Offset(x, y.clamp(0.0, size.height - fontSize)));
        continue;
      }
      // 固定类：顶部/底部/精确，停留 fixedLifetime。
      final shown = positionMs - item.enteredAtMs;
      if (shown < 0 || shown > fixedLifetime.inMilliseconds) continue;
      final band = fontSize * 1.35;
      final lanesInArea = (usableHeight / band).floor().clamp(1, 64);
      final y = c.isBottom
          ? usableHeight - (item.lane % lanesInArea + 1) * band
          : (item.lane % lanesInArea) * band;
      tp.paint(
        canvas,
        Offset((size.width - tp.width) / 2, y.clamp(0.0, size.height - fontSize)),
      );
    }
  }

  @override
  bool shouldRepaint(covariant DanmakuPainter old) =>
      old.positionMs != positionMs ||
      old.live.length != live.length ||
      old.settings != settings;
}

/// 滚动弹幕轨道分配器：找一条「上一条已完全进场」的轨道。
int pickScrollLane(List<LiveDanmaku> live, int nowMs, Duration lifetime) {
  var maxLane = -1;
  for (final item in live) {
    if (!item.comment.isScroll) continue;
    if (maxLane < item.lane) maxLane = item.lane;
  }
  for (var lane = 0; lane <= maxLane + 1; lane++) {
    final occupied = live.any((item) =>
        item.comment.isScroll &&
        item.lane == lane &&
        nowMs - item.enteredAtMs < lifetime.inMilliseconds * 0.55);
    if (!occupied) return lane;
  }
  return maxLane + 1;
}

/// 固定类（顶部/底部）轨道分配器：同带互斥，占用 5s。
int pickFixedLane(
  List<LiveDanmaku> live,
  int nowMs, {
  required bool bottom,
  required DanmakuSettings settings,
}) {
  var maxLane = -1;
  for (final item in live) {
    if (item.comment.isBottom != bottom) continue;
    if (item.comment.isScroll) continue;
    if (maxLane < item.lane) maxLane = item.lane;
  }
  for (var lane = 0; lane <= maxLane + 1; lane++) {
    final occupied = live.any((item) =>
        !item.comment.isScroll &&
        item.comment.isBottom == bottom &&
        item.lane == lane &&
        nowMs - item.enteredAtMs < DanmakuPainter.fixedLifetime.inMilliseconds);
    if (!occupied) return lane;
  }
  return maxLane + 1;
}
