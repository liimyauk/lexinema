/// 集数路径解析 —— 对应原版 `scraper/naming/episode_path_parser.dart`。
///
/// 全部 23 条表达式与 `EpisodePathParserResult` 类名均取自 AOT 串池（逐字），
/// 与 Jellyfin `EpisodePathParser` 同源（组名 `seriesname`/`seasonnumber`/
/// `epnumber`/`endingepnumber`）。表达式全集来自原版二进制，**排列次序**
/// 在 AOT 里不可见（D5），按 Jellyfin 的「具体在前、兜底在后」次序组织。
class EpisodePathParserResult {
  const EpisodePathParserResult({
    this.seriesName,
    this.seasonNumber,
    required this.episodeNumber,
    this.endingEpisodeNumber,
  });

  final String? seriesName;

  /// null = 表达式没有季号（裸集数），由上层按「第 1 季」处理。
  final int? seasonNumber;
  final int episodeNumber;
  final int? endingEpisodeNumber;
}

const List<String> _expressions = [
  // ---- 「剧名 + s01e02 / 1x02 / S1.E2 …」全家桶（优先级最高） ----
  r'.*(\\|/)(?<seriesname>((?![sS]?[0-9]{1,4}[xX][0-9]{1,3})[^\\/])*)?([sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]{1,3}))(-[xX]?[eE]?(?<endingepnumber>[0-9]{1,3}))+[^\\/]*$',
  r'.*(\\|/)(?<seriesname>((?![sS]?[0-9]{1,4}[xX][0-9]{1,3})[^\\/])*)?([sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]{1,3}))((-| - )?[xXeE](?<endingepnumber>[0-9]{1,3}))+[^\\/]*$',
  r'.*(\\|/)(?<seriesname>((?![sS]?[0-9]{1,4}[xX][0-9]{1,3})[^\\/])*)?([sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]{1,3}))((-| - )[0-9]{1,4}[xX][eE](?<endingepnumber>[0-9]{1,3}))+[^\\/]*$',
  r'.*(\\|/)(?<seriesname>((?![sS]?[0-9]{1,4}[xX][0-9]{1,3})[^\\/])*)?([sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]+))[^\\/]*$',
  r'.*(\\|/)(?<seriesname>[^\\/]*)[sS](?<seasonnumber>[0-9]{1,4})[xX\.]?[eE](?<epnumber>[0-9]{1,3})(-[xX]?[eE]?(?<endingepnumber>[0-9]{1,3}))+[^\\/]*$',
  r'.*(\\|/)(?<seriesname>[^\\/]*)[sS](?<seasonnumber>[0-9]{1,4})[xX\.]?[eE](?<epnumber>[0-9]{1,3})((-| - )?[xXeE](?<endingepnumber>[0-9]{1,3}))+[^\\/]*$',
  r'.*(\\|/)(?<seriesname>[^\\/]*)[sS](?<seasonnumber>[0-9]{1,4})[xX\.]?[eE](?<epnumber>[0-9]+)[^\\/]*$',
  r'.*(\\|/)[sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]{1,3})(-[xE]?[eE]?(?<endingepnumber>[0-9]{1,3}))+[^\\/]*$',
  r'.*(\\|/)[sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]{1,3})((-| - )?[xXeE](?<endingepnumber>[0-9]{1,3}))+[^\\/]*$',
  r'.*(\\|/)[sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]{1,3})((-| - )[0-9]{1,4}[eExX](?<endingepnumber>[0-9]{1,3}))+[^\\/]*$',
  r'.*(\\|/)[sS]?(?<seasonnumber>[0-9]{1,4})[xX](?<epnumber>[0-9]{1,3})((-| - )[0-9]{1,4}[xX][eE](?<endingepnumber>[0-9]{1,3}))+[^\\/]*$',
  r'.*(\\|/)[sS]?(?<seasonnumber>[0-9]+)[xX](?<epnumber>[0-9]+)[^\\/]*$',
  r'.*(\\|/)[sS](?<seasonnumber>[0-9]+)[xX]?[eE](?<epnumber>[0-9]+)[^\\/]*$',
  // ---- 「Season 1 Episode 2」等自然语言形态 ----
  r'.*[\\/]((?<seriesname>[^\\/]+?)\s)?[Ss](?:eason)?\s*(?<seasonnumber>[0-9]+)\s+[Ee](?:pisode)?\s*(?<epnumber>[0-9]+).*$',
  r'.*[\\/](?<seriesname>.*?)[Ss](?<seasonnumber>[0-9]+)[\[\] ._-]*[Ee](?<epnumber>[0-9]+)([^\\/]*)$',
  r'.*[\\/](?<seriesname>[^\\/]+?)[\s_]+-[\s_]+(?<epnumber>[0-9]+)[\s_]*(?:\[.*?\]|\(.*?\))*[\s_]*(?:\.\w+)?$',
  r'.*[\\/]?(?:\[.*?\])+.*?(?<seriesname>[-\w\s]+?)[\s_]*-[\s_]*(?<epnumber>[0-9]+).*$',
  // ---- 裸集数（无季号） ----
  r'.*(\\|/)(?<epnumber>[0-9]{1,3})(-(?<endingepnumber>[0-9]{2,3}))*\.[^\\/]+$',
  r'.*(\\|/)(?<epnumber>[0-9]{1,3})(-(?<endingepnumber>[0-9]{2,3}))*\s?-\s?[^\\/]*$',
  r'.*[\\/](?<epnumber>[0-9]+)(-(?<endingepnumber>[0-9]+))*\.\w+$',
  r'.*[\\/][^\\/]* - (?<epnumber>[0-9]{1,3})(-(?<endingepnumber>[0-9]{2,3}))*[^\\/]*$',
  r'.*[\\/](?![Ee]pisode)(?<seriesname>[\w\s]+?)\s(?<epnumber>[0-9]{1,4})(-(?<endingepnumber>[0-9]{2,4}))*[^\\/x]*$',
  // ---- 「[Group] Show [12]」形态 ----
  r'(?:\[(?:[^\]]+)\]\s*)?(?<seriesname>\[[^\]]+\]|[^[\]]+)\s*\[(?<epnumber>[0-9]+)\]',
];

final List<RegExp> _compiled =
    _expressions.map((e) => RegExp(e)).toList(growable: false);

/// 按全集表达式解析**完整路径**（表达式都以 `.*(\\|/)` 或 `.*[\\/]` 开头，
/// 需要父目录参与匹配）。
EpisodePathParserResult? parseEpisodePath(String path) {
  for (final regex in _compiled) {
    final match = regex.firstMatch(path);
    if (match == null) continue;
    final ep = _group(match, 'epnumber');
    if (ep == null || ep.isEmpty) continue;
    final episode = int.tryParse(ep);
    if (episode == null) continue;
    final season = int.tryParse(_group(match, 'seasonnumber') ?? '');
    // 无季号裸数字若落在 1900–2099，多为电影年份（如 1917.mkv / Blade Runner 2049.mkv），跳过。
    if (season == null && episode >= 1900 && episode <= 2099) continue;
    return EpisodePathParserResult(
      seriesName: _trimSeries(_group(match, 'seriesname')),
      seasonNumber: season,
      episodeNumber: episode,
      endingEpisodeNumber: int.tryParse(_group(match, 'endingepnumber') ?? ''),
    );
  }
  return null;
}

/// 组名不是每条表达式都有：先查 `groupNames` 再取值。
String? _group(RegExpMatch match, String name) =>
    match.groupNames.contains(name) ? match.namedGroup(name) : null;

String? _trimSeries(String? raw) {
  final name = raw?.trim();
  if (name == null || name.isEmpty) return null;
  return name;
}
