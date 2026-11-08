/// 「片名 + 年份」清洗 —— 对应原版 `scraper/naming/clean_string_parser.dart`。
///
/// 两条表达式与 `CleanStringResult` 类名均取自 AOT 串池（逐字）：
/// * `(.+[^_,\.\(\)\[\]\-])[ _\.\(\)\[\]\-]+(19[0-9]{2}|20[0-9]{2})…`
/// * `(.+[^_,\.\(\)\[\]\-])[_\.\(\)\[\]\-](19[0-9]{2}|20[0-9]{2})…`
/// （同 Jellyfin `CleanStringParser`：组 1 = 片名，组 2 = 年份。）
class CleanStringResult {
  const CleanStringResult({required this.name, this.year});

  final String name;
  final int? year;
}

const List<String> _expressions = [
  r'(.+[^_,\.\(\)\[\]\-])[ _\.\(\)\[\]\-]+(19[0-9]{2}|20[0-9]{2})(?![0-9]+|\W[0-9]{2}\W[0-9]{2})([ _,\.\(\)\[\]\-][^0-9]|).*(19[0-9]{2}|20[0-9]{2})*',
  r'(.+[^_,\.\(\)\[\]\-])[_\.\(\)\[\]\-](19[0-9]{2}|20[0-9]{2})(?![0-9]+|\W[0-9]{2}\W[0-9]{2})([ _,\.\(\)\[\]\-][^0-9]|).*(19[0-9]{2}|20[0-9]{2})*',
];

/// 从文件名/文件夹名里分离「片名」与「年份」。
///
/// 不带年份时返回整串（去首尾空白），年份为 null —— Jellyfin 同语义。
CleanStringResult cleanString(String input) {
  for (final expression in _expressions) {
    final match = RegExp(expression).firstMatch(input);
    if (match == null) continue;
    final name = match.group(1)?.trim();
    final year = int.tryParse(match.group(2) ?? '');
    if (name != null && name.isNotEmpty) {
      return CleanStringResult(name: name, year: year);
    }
  }
  return CleanStringResult(name: input.trim());
}
