/// 字幕取词/查词的词形归一化与例句匹配 —— 供播放器悬停浮卡（WordHoverCard）
/// 与学习字幕条/取词弹窗共用。
///
/// 真实字幕里撇号常见两种形态：ASCII `'` 与排版弯引号 `’`（U+2019）/`‘`
/// （U+2018）。此前两处各自用 `[^A-Za-z'-]` 清洗，会把 `don’t` 拆成 `dont`
/// 并在例句高亮时匹配不到；这里统一归一化成 ASCII `'`，并处理单引号包裹词
/// （`'hello'`）与连字符词（`in-law`）的词边界。
library;

/// 常见撇号变体（含 U+02BC 修饰字母撇号、全角撇号）。
final RegExp _apostrophesRe = RegExp('[\u2018\u2019\u02BC\uFF07]');

/// 保留字符：ASCII 字母、撇号、连字符。
final RegExp _nonWordRe = RegExp(r"[^A-Za-z'-]");

/// 词首/词尾的引号与连字符（`'hello'`、`-well-`）不属于词本身。
final RegExp _edgePunctRe = RegExp(r"^['-]+|['-]+$");

/// 把原始 token 归一化成可查词/可收藏/可高亮的目标词。
String normalizeWordToken(String raw) {
  final normalized = raw.replaceAll(_apostrophesRe, "'");
  return normalized.replaceAll(_nonWordRe, '').replaceAll(_edgePunctRe, '');
}

bool _isAsciiLetter(String ch) {
  final c = ch.codeUnitAt(0);
  return (c >= 0x41 && c <= 0x5A) || // A-Z
      (c >= 0x61 && c <= 0x7A); // a-z
}

bool _isWordChar(String ch) {
  return _isAsciiLetter(ch) || ch == '-';
}

bool _blocksLeft(String text, int index) {
  if (index <= 0) return false;
  final prev = text[index - 1];
  if (_isWordChar(prev)) return true;
  // 词内撇号（O'Brien 的 '）：前面是字母时撇号属于词，不是边界。
  if (prev == "'" && index >= 2 && _isAsciiLetter(text[index - 2])) return true;
  return false;
}

bool _blocksRight(String text, int end) {
  if (end >= text.length) return false;
  final next = text[end];
  if (_isWordChar(next)) return true;
  // 词内撇号（don't 的 '）：后面还有字母时撇号属于词，不是边界。
  if (next == "'" && end + 1 < text.length && _isAsciiLetter(text[end + 1])) {
    return true;
  }
  return false;
}

/// 在 [sentence] 里找出 [word] 的所有整词出现位置（大小写不敏感）。
///
/// 匹配前把句中弯引号归一化为 ASCII `'`（单字符替换，索引与原文一一对应）；
/// 返回的 `start`/`end` 可直接切原始 [sentence] 做高亮。
List<({int start, int end})> findWordOccurrences(String sentence, String word) {
  if (sentence.isEmpty) return const [];
  final need = normalizeWordToken(word).toLowerCase();
  if (need.isEmpty || need.length > sentence.length) return const [];
  final hay = sentence.replaceAll(_apostrophesRe, "'");
  final out = <({int start, int end})>[];
  for (var i = 0; i <= hay.length - need.length; i++) {
    if (_blocksLeft(hay, i)) continue;
    final end = i + need.length;
    if (_blocksRight(hay, end)) continue;
    if (hay.substring(i, end).toLowerCase() != need) continue;
    out.add((start: i, end: end));
    i = end - 1;
  }
  return out;
}
