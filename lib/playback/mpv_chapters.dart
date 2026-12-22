/// mpv 章节表（对应原版 `playback/mpv_chapters.dart`）。
///
/// mpv 的 `chapter-list` 属性是 **node array**，`mpv_get_property_string` 把它序列化成
/// 一段非 JSON 的实现相关文本，形如：
///
/// ```text
/// [{title=Opening,time=0.000000},{title=Part 2,time=60.500000}]
/// ```
///
/// 原版同样是从这条属性读章节（模块树里有 `playback/mpv_chapters.dart`，
/// 且 UI 文案存在 `章节` / `这个视频没有章节。`）。media_kit 没有类型化的章节 API，
/// 这里直接解析属性文本；解析器对 `=` / `:`、带引号 / 不带引号、键序颠倒都容忍，
/// 因为不同 libmpv 版本的序列化细节并不完全一致。
class MpvChapter {
  const MpvChapter({required this.start, this.title = ''});

  /// 章节起点（`time` 字段，秒）。
  final Duration start;

  /// 章节名；mpv 未给标题时是空串（UI 用「第 N 章」补齐）。
  final String title;

  @override
  bool operator ==(Object other) =>
      other is MpvChapter && other.start == start && other.title == title;

  @override
  int get hashCode => Object.hash(start, title);

  @override
  String toString() => 'MpvChapter(${start.inMilliseconds}ms, "$title")';
}

/// 解析 mpv `chapter-list` 属性文本。
///
/// 空值 / `[]` / 解析不出任何条目 → 空列表（调用方据此显示「这个视频没有章节」）。
List<MpvChapter> parseMpvChapters(String? raw) {
  if (raw == null) return const <MpvChapter>[];
  final text = raw.trim();
  if (text.isEmpty || text == '[]') return const <MpvChapter>[];

  final chapters = <MpvChapter>[];
  for (final body in _mapBodies(text)) {
    final fields = _fields(body);
    final seconds = _doubleValue(fields['time']);
    if (seconds == null || !seconds.isFinite) continue;
    chapters.add(MpvChapter(
      start: Duration(milliseconds: (seconds * 1000).round()),
      title: _stringValue(fields['title']) ?? '',
    ));
  }
  chapters.sort((a, b) => a.start.compareTo(b.start));
  return chapters;
}

/// 顶层 `{...}` 块（数组里每个章节一个），跳过字符串内的括号。
Iterable<String> _mapBodies(String text) sync* {
  var depth = 0;
  var start = -1;
  var quote = '';
  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (quote.isNotEmpty) {
      if (ch == '\\') {
        i++; // 跳过转义字符
      } else if (ch == quote) {
        quote = '';
      }
      continue;
    }
    if (ch == '"' || ch == "'") {
      quote = ch;
      continue;
    }
    if (ch == '{') {
      if (depth == 0) start = i + 1;
      depth++;
    } else if (ch == '}') {
      depth--;
      if (depth == 0 && start >= 0) {
        yield text.substring(start, i);
        start = -1;
      }
      if (depth < 0) depth = 0;
    }
  }
}

/// 块内顶层 `key=value`（或 `key:value`）→ 小写键 → 原文值。
Map<String, String> _fields(String body) {
  final result = <String, String>{};
  final parts = <String>[];
  var current = StringBuffer();
  var depth = 0;
  var quote = '';
  for (var i = 0; i < body.length; i++) {
    final ch = body[i];
    if (quote.isNotEmpty) {
      current.write(ch);
      if (ch == '\\' && i + 1 < body.length) {
        current.write(body[++i]);
      } else if (ch == quote) {
        quote = '';
      }
      continue;
    }
    if (ch == '"' || ch == "'") {
      quote = ch;
      current.write(ch);
      continue;
    }
    if (ch == '{' || ch == '[') depth++;
    if (ch == '}' || ch == ']') depth--;
    if (ch == ',' && depth == 0) {
      parts.add(current.toString());
      current = StringBuffer();
      continue;
    }
    current.write(ch);
  }
  if (current.isNotEmpty) parts.add(current.toString());

  for (final part in parts) {
    final separator = _separatorIndex(part);
    if (separator <= 0) continue;
    final key = _unquote(part.substring(0, separator).trim()).toLowerCase();
    final value = part.substring(separator + 1).trim();
    if (key.isNotEmpty) result[key] = value;
  }
  return result;
}

/// 顶层 `=`（优先）或 `:` 的位置；跳过字符串内的分隔符。
int _separatorIndex(String part) {
  var quote = '';
  for (var i = 0; i < part.length; i++) {
    final ch = part[i];
    if (quote.isNotEmpty) {
      if (ch == '\\') {
        i++;
      } else if (ch == quote) {
        quote = '';
      }
      continue;
    }
    if (ch == '"' || ch == "'") {
      quote = ch;
      continue;
    }
    if (ch == '=') return i;
  }
  // 没有 `=` 再找 `:`（JSON 风格）
  quote = '';
  for (var i = 0; i < part.length; i++) {
    final ch = part[i];
    if (quote.isNotEmpty) {
      if (ch == '\\') {
        i++;
      } else if (ch == quote) {
        quote = '';
      }
      continue;
    }
    if (ch == '"' || ch == "'") {
      quote = ch;
      continue;
    }
    if (ch == ':') return i;
  }
  return -1;
}

double? _doubleValue(String? raw) {
  if (raw == null) return null;
  final text = _unquote(raw);
  if (text.isEmpty) return null;
  return double.tryParse(text);
}

String? _stringValue(String? raw) {
  if (raw == null) return null;
  final text = _unquote(raw).trim();
  return text.isEmpty ? null : text;
}

String _unquote(String raw) {
  var text = raw.trim();
  if (text.length >= 2) {
    final first = text[0];
    final last = text[text.length - 1];
    if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
      text = text.substring(1, text.length - 1);
    }
  }
  return text
      .replaceAll(r'\"', '"')
      .replaceAll(r"\'", "'")
      .replaceAll(r'\\', r'\');
}
