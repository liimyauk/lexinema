/// 弹幕条目模型 —— 对应原版 1.2.0 `danmaku/danmaku_comment.dart`。
///
/// 类型（dandanplay/Bilibili 通用口径）：1=滚动 4=底部 5=顶部 6=逆向
/// 7=精确（固定）。原版的四个显示开关（showScroll/showTop/showBottom/
/// showFixed）与彩色开关（showColored）按下面的分类过滤。
class DanmakuComment {
  const DanmakuComment({
    required this.time,
    required this.mode,
    required this.color,
    required this.text,
  });

  /// 出现时刻（相对媒体起点）。
  final Duration time;

  /// 类型码（dandanplay `p` 段第二位 / Bilibili XML `p` 第二位）。
  final int mode;

  /// 文字颜色（0xRRGGBB；0 或缺失 = 白）。
  final int color;

  final String text;

  bool get isScroll => mode == 1 || mode == 6;
  bool get isTop => mode == 5;
  bool get isBottom => mode == 4;
  bool get isFixed => mode == 7;

  /// 彩色弹幕：非白即彩（设置里的 showColored=false 表示只看白色）。
  bool get isColored => color != 0 && color != 0xFFFFFF;

  /// dandanplay API `p` 段（`time,mode,color,…`）→ 条目。
  static DanmakuComment fromDandanplay(String p, String text) {
    final parts = p.split(',');
    final t = double.tryParse(parts.first) ?? 0;
    final mode = parts.length > 1 ? int.tryParse(parts[1]) ?? 1 : 1;
    final color = parts.length > 2 ? int.tryParse(parts[2]) ?? 0 : 0;
    return DanmakuComment(
      time: Duration(milliseconds: (t * 1000).round()),
      mode: mode,
      color: color,
      text: text,
    );
  }
}

/// dandanplay 匹配结果（`/api/v2/match` 的 `matches[]` 条目精简面）。
class DanmakuMatch {
  const DanmakuMatch({
    required this.episodeId,
    required this.animeTitle,
    required this.episodeTitle,
  });

  final int episodeId;
  final String animeTitle;
  final String episodeTitle;

  String get label => animeTitle.isEmpty
      ? episodeTitle
      : (episodeTitle.isEmpty ? animeTitle : '$animeTitle · $episodeTitle');
}
