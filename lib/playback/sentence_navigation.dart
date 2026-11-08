import '../subtitles/subtitle_parsers.dart';

/// 字幕「句子导航」——对应原版 `_canSeekSentence` / `seekSentence` /
/// `_indexedSentenceTarget`（播放器控制栏的上一句/下一句按钮）。
///
/// 这一层只做纯计算（给定 cue 表与当前播放位置 → 目标时间点），
/// 便于契约测试；真正的 `seek` 由播放器执行。

/// 当前位置对应的 cue 下标：**最后一个 `start <= position` 的 cue**。
///
/// 落在两句之间的空隙时返回上一句的下标；在第一句之前返回 `-1`。
int sentenceIndexAt(List<SubtitleCue> cues, Duration position) {
  var lo = 0;
  var hi = cues.length - 1;
  var result = -1;
  while (lo <= hi) {
    final mid = (lo + hi) ~/ 2;
    if (cues[mid].start <= position) {
      result = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return result;
}

/// 「上一句」目标：
/// * 当前句已经播了超过 [revisitThreshold] → 回到**本句**开头（重听）；
/// * 否则 → 上一句开头；已经是第一句时回到第一句开头；
/// * 第一句之前没有目标（按钮禁用）。
Duration? previousSentenceTarget(
  List<SubtitleCue> cues,
  Duration position, {
  Duration revisitThreshold = const Duration(milliseconds: 1200),
}) {
  if (cues.isEmpty) return null;
  final index = sentenceIndexAt(cues, position);
  if (index < 0) return null;
  final current = cues[index];
  // 已经播完这一句（落在句间空隙 / 片尾）→ 回到这一句开头。
  if (position >= current.end) return current.start;
  // 句中已播过阈值 → 重听本句；否则退到上一句。
  if (position - current.start > revisitThreshold) return current.start;
  if (index == 0) return current.start;
  return cues[index - 1].start;
}

/// 「下一句」目标：当前位置之后的第一个 cue 开头；已是最后一句返回 null。
Duration? nextSentenceTarget(List<SubtitleCue> cues, Duration position) {
  if (cues.isEmpty) return null;
  final index = sentenceIndexAt(cues, position);
  final next = index + 1;
  if (next < 0 || next >= cues.length) return null;
  return cues[next].start;
}
