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

Duration _parseClock(String? h, String m, String s, {String sep = ','}) {
  final parts = s.split(sep);
  final frac = parts.length > 1 ? parts.last : '0';
  final ms = int.parse(frac.padRight(3, '0').substring(0, 3));
  return Duration(
    hours: h == null ? 0 : int.parse(h),
    minutes: int.parse(m),
    seconds: int.parse(parts.first),
    milliseconds: ms,
  );
}

List<SubtitleCue> parseSrt(String raw) {
  final body = raw.startsWith('WEBVTT')
      ? raw.replaceFirst(RegExp(r'^WEBVTT.*\n'), '')
      : raw;
  final cues = <SubtitleCue>[];
  final blockRe = RegExp(
      r'(?:(\d{1,2}):)?(\d{2}):(\d{2}[,.]\d{1,3})\s*-->\s*(?:(\d{1,2}):)?(\d{2}):(\d{2}[,.]\d{1,3})',
      multiLine: true);
  final matches = blockRe.allMatches(body).toList();
  for (var i = 0; i < matches.length; i++) {
    final m = matches[i];
    final start = _parseClock(m.group(1), m.group(2)!, m.group(3)!,
        sep: m.group(3)!.contains('.') ? '.' : ',');
    final end = _parseClock(m.group(4), m.group(5)!, m.group(6)!,
        sep: m.group(6)!.contains('.') ? '.' : ',');
    final textStart = m.end;
    final textEnd = i + 1 < matches.length ? matches[i + 1].start : body.length;
    final rawLines = body
        .substring(textStart, textEnd)
        .split('\n')
        .map((l) => l.trim())
        .toList();
    if (i + 1 < matches.length) {
      // matches[i + 1].start 位于下一条时间戳行首，其前面最后一个 '\n' 之后为空串。
      if (rawLines.isNotEmpty && rawLines.last.isEmpty) {
        rawLines.removeLast();
      }
      // 仅剥离紧邻下一条时间戳、且前面有空行分隔的纯数字序号行，保留 "3" / "1984" 等纯数字对白。
      if (rawLines.length >= 3 &&
          RegExp(r'^\d+$').hasMatch(rawLines.last) &&
          rawLines[rawLines.length - 2].isEmpty) {
        rawLines.removeLast();
      }
    }
    final text = rawLines.where((l) => l.isNotEmpty).join('\n');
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
