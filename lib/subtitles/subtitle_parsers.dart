/// 字幕解析:SRT / VTT / ASS(对应 learning/subtitle_cues.dart、
/// learning/embedded_subtitle_reader.dart 的文件侧等价物)。
library;

class SubtitleCue {
  const SubtitleCue({required this.start, required this.end, required this.text});
  final Duration start;
  final Duration end;
  final String text;

  String get plainText =>
      text.replaceAll(RegExp(r'<[^>]+>'), '').replaceAll('\\N', ' ').trim();
}

Duration _parseClock(String h, String m, String s, {String sep = ','}) =>
    Duration(
      hours: int.parse(h),
      minutes: int.parse(m),
      seconds: int.parse(s.split(sep).first),
      milliseconds: int.parse(s.split(sep).length > 1 ? s.split(sep).last : '0'),
    );

List<SubtitleCue> parseSrt(String raw) {
  final body = raw.startsWith('WEBVTT')
      ? raw.replaceFirst(RegExp(r'^WEBVTT.*\n'), '')
      : raw;
  final cues = <SubtitleCue>[];
  final blockRe = RegExp(
      r'(\d{1,2}):(\d{2}):(\d{2}[,.]\d{1,3})\s*-->\s*(\d{1,2}):(\d{2}):(\d{2}[,.]\d{1,3})',
      multiLine: true);
  final matches = blockRe.allMatches(body).toList();
  for (var i = 0; i < matches.length; i++) {
    final m = matches[i];
    final start = _parseClock(m.group(1)!, m.group(2)!, m.group(3)!,
        sep: m.group(3)!.contains('.') ? '.' : ',');
    final end = _parseClock(m.group(4)!, m.group(5)!, m.group(6)!,
        sep: m.group(6)!.contains('.') ? '.' : ',');
    final textStart = m.end;
    final textEnd = i + 1 < matches.length ? matches[i + 1].start : body.length;
    final text = body
        .substring(textStart, textEnd)
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !RegExp(r'^\d+$').hasMatch(l))
        .join('\n');
    if (text.isNotEmpty) {
      cues.add(SubtitleCue(start: start, end: end, text: text));
    }
  }
  return cues;
}

List<SubtitleCue> parseAss(String raw) {
  final cues = <SubtitleCue>[];
  for (final line in raw.split('\n')) {
    if (!line.startsWith('Dialogue:')) continue;
    final parts = line.substring('Dialogue:'.length).split(',');
    if (parts.length < 10) continue;
    Duration parseAssTime(String t) {
      final m = RegExp(r'(\d+):(\d+):(\d+)\.(\d+)').firstMatch(t.trim());
      if (m == null) return Duration.zero;
      return Duration(
        hours: int.parse(m.group(1)!),
        minutes: int.parse(m.group(2)!),
        seconds: int.parse(m.group(3)!),
        milliseconds: int.parse(m.group(4)!.padRight(3, '0').substring(0, 3)),
      );
    }

    final start = parseAssTime(parts[1]);
    final end = parseAssTime(parts[2]);
    final text = parts.sublist(9).join(',');
    final stripped =
        text.replaceAll(RegExp(r'\{[^}]*\}'), '').replaceAll(RegExp(r'\\N|\\n'), '\n').trim();
    if (stripped.isNotEmpty) {
      cues.add(SubtitleCue(start: start, end: end, text: stripped));
    }
  }
  return cues;
}

List<SubtitleCue> parseSubtitleFile(String path, String content) {
  final lower = path.toLowerCase();
  if (lower.endsWith('.ass') || lower.endsWith('.ssa')) return parseAss(content);
  return parseSrt(content);
}

/// 定位当前播放位置的 cue。
SubtitleCue? cueAt(List<SubtitleCue> cues, Duration pos) {
  var lo = 0;
  var hi = cues.length - 1;
  while (lo <= hi) {
    final mid = (lo + hi) ~/ 2;
    final c = cues[mid];
    if (pos < c.start) {
      hi = mid - 1;
    } else if (pos > c.end) {
      lo = mid + 1;
    } else {
      return c;
    }
  }
  return null;
}
