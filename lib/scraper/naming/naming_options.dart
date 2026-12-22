/// 命名解析选项 —— 对应原版 `scraper/naming/naming_options.dart`。
///
/// 证据：AOT 串池两条「季文件夹」表达式（逐字）：
/// * `(.*(\\|/))*(?<seriesname>.+)[\. _\-]+[sS](eason)?[\. _\-]*(?<seasonnumber>[0-9]+)`
/// * `(.*(\\|/))*(?<seriesname>.+)/[Ss](eason)?[\. _\-]*(?<seasonnumber>[0-9]+)`
///
/// 其余 Jellyfin `NamingOptions` 字段（表达式开关等）在 AOT 串池里不可见（D5），
/// 克隆按默认全开落地。
class NamingOptions {
  const NamingOptions({
    this.seasonExpressions = defaultSeasonExpressions,
    this.specialsFolderName = 'specials',
  });

  /// 从「Season 01 / S01 / 第 1 季」风格文件夹名里提取剧集名的表达式。
  final List<String> seasonExpressions;

  /// 原版 Jellyfin 语义：specials 文件夹 = 0 季。
  final String specialsFolderName;

  static const List<String> defaultSeasonExpressions = [
    r'(?:.*[\\/])?(?<seriesname>.+)[\. _\-]+[sS](eason)?[\. _\-]*(?<seasonnumber>[0-9]+)',
    r'(?:.*[\\/])?(?<seriesname>.+)/[Ss](eason)?[\. _\-]*(?<seasonnumber>[0-9]+)',
  ];
}
