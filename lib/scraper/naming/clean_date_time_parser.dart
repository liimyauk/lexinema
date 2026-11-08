/// 日期时间清洗 —— 对应原版 `scraper/naming/clean_date_time_parser.dart`。
///
/// 两条表达式取自 AOT 串池（逐字；同 Jellyfin `CleanDateTimeParser`）：
/// * `(?<year>[0-9]{4})[._ -](?<month>[0-9]{2})[._ -](?<day>[0-9]{2})`
/// * `(?<day>[0-9]{2})[._ -](?<month>[0-9]{2})[._ -](?<year>[0-9]{4})`
class CleanDateTime {
  const CleanDateTime({required this.year, required this.month, required this.day});

  final int year;
  final int month;
  final int day;
}

const List<String> _expressions = [
  r'(?<year>[0-9]{4})[._ -](?<month>[0-9]{2})[._ -](?<day>[0-9]{2})',
  r'(?<day>[0-9]{2})[._ -](?<month>[0-9]{2})[._ -](?<year>[0-9]{4})',
];

/// 提取名串里的日历日期（年-月-日 / 日-月-年 两种次序）。
CleanDateTime? cleanDateTime(String input) {
  for (final expression in _expressions) {
    final match = RegExp(expression).firstMatch(input);
    if (match == null) continue;
    final year = int.tryParse(match.namedGroup('year') ?? '');
    final month = int.tryParse(match.namedGroup('month') ?? '');
    final day = int.tryParse(match.namedGroup('day') ?? '');
    if (year == null || month == null || day == null) continue;
    return CleanDateTime(year: year, month: month, day: day);
  }
  return null;
}
