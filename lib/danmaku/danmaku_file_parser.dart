import 'dart:math' as math;

import '../services/logging/app_log.dart';
import 'danmaku_comment.dart';

/// 弹幕文件解析 —— 对应原版 1.2.0 `danmaku/danmaku_file_parser.dart`。
///
/// 解析 Bilibili/AcFun 通用的 XML 格式：`<d p="time,mode,size,color,…">文本</d>`
/// （`p` 逗号分段：0=秒 1=类型 3=颜色十进制）。解析失败的条目跳过；
/// **一个可读条目都没有**时抛 [DanmakuFileParseException]（契约文案
/// 「无法解析这个弹幕文件。」，错误串 `Could not parse this danmaku file`）。
class DanmakuFileParseException implements Exception {
  const DanmakuFileParseException();
}

class DanmakuFileParser {
  /// 弹幕日志子系统（原版 `lexinema.danmaku`）。
  static const String subsystem = 'lexinema.danmaku';

  final RegExp _dTag = RegExp(
    r'<d\b[^>]*p="([^"]*)"[^>]*>(.*?)</d>',
    dotAll: true,
  );
  final RegExp _entity = RegExp(r'&(amp|lt|gt|quot|apos|#x?[0-9a-fA-F]+);');

  /// 解析 XML 弹幕文件内容，按出现时间排序返回。
  List<DanmakuComment> parse(String source) {
    final out = <DanmakuComment>[];
    for (final match in _dTag.allMatches(source)) {
      final p = _unescape(match.group(1) ?? '');
      final text = _unescape(match.group(2) ?? '').trim();
      if (text.isEmpty) continue;
      final parts = p.split(',');
      final seconds = double.tryParse(parts.first);
      if (seconds == null) continue;
      final mode = parts.length > 1 ? int.tryParse(parts[1]) ?? 1 : 1;
      final color = parts.length > 3 ? int.tryParse(parts[3]) ?? 0 : 0;
      out.add(DanmakuComment(
        time: Duration(milliseconds: (seconds * 1000).round()),
        mode: mode,
        color: color,
        text: text,
      ));
    }
    if (out.isEmpty) {
      AppLog.w(subsystem, 'Could not parse this danmaku file');
      throw const DanmakuFileParseException();
    }
    out.sort((a, b) => a.time.compareTo(b.time));
    return out;
  }

  String _unescape(String raw) => raw.replaceAllMapped(_entity, (m) {
        final name = m.group(1)!;
        return switch (name) {
          'amp' => '&',
          'lt' => '<',
          'gt' => '>',
          'quot' => '"',
          'apos' => "'",
          _ => () {
              // 数字实体（#123 / #x1F）
              final digits = name.startsWith('#x') || name.startsWith('#X')
                  ? int.tryParse(name.substring(2), radix: 16)
                  : int.tryParse(name.substring(1));
              return digits == null || digits > 0x10FFFF
                  ? ''
                  : String.fromCharCode(digits);
            }(),
        };
      });

  /// 供测试/调用方核对的容量上限（超大文件防抖；原版上限未取证 D5）。
  static int get maxComments => math.pow(2, 17).toInt();
}
