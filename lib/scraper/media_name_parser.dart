/// 媒体名解析组合入口 —— 对应原版 `scraper/media_name_parser.dart`。
///
/// 组合 `naming/` 三件套（AOT 证据逐字）：
/// * 剧集：`episode_path_parser` 打完整路径（组名 `seriesname`/`seasonnumber`…），
///   季文件夹名用 `naming_options` 的两条表达式剥掉「Season N」；
/// * 电影：`clean_string_parser` 分离片名与年份。
library;

import 'naming/clean_string_parser.dart';
import 'naming/episode_path_parser.dart';
import 'naming/naming_options.dart';

class ParsedMediaName {
  const ParsedMediaName({
    required this.title,
    this.year,
    this.season,
    this.episode,
    this.endingEpisode,
  });

  /// 电影名 / 剧集名（已做分隔符归一）。
  final String title;
  final int? year;

  /// 非 null 即剧集；0 = specials。
  final int? season;
  final int? episode;
  final int? endingEpisode;

  bool get isEpisode => episode != null;
}

/// 解析**完整路径**。刮削管线（`scraper_pipeline`）统一走这里。
ParsedMediaName parseMediaPath(
  String path, {
  NamingOptions options = const NamingOptions(),
}) {
  final episode = parseEpisodePath(path);
  if (episode != null) {
    final seriesName = episode.seriesName ?? _seriesFromFolders(path, options);
    final cleaned = cleanString(_normalizeSeparators(seriesName));
    final season = episode.seasonNumber ??
        _seasonFromFolders(path, options) ??
        (_hasSpecialsSegment(path, options) ? 0 : 1);
    return ParsedMediaName(
      title: cleaned.name.isEmpty ? seriesName.trim() : cleaned.name,
      year: cleaned.year,
      season: season,
      episode: episode.episodeNumber,
      endingEpisode: episode.endingEpisodeNumber,
    );
  }
  final stem = _basenameWithoutExtension(path);
  final cleaned = cleanString(_normalizeSeparators(stem));
  return ParsedMediaName(title: cleaned.name, year: cleaned.year);
}

/// 裸文件名入口（等价于把文件名挂到根目录下解析）——旧调用点/测试用。
ParsedMediaName parseMediaName(String fileName) => parseMediaPath('/$fileName');

/// 表达式没给出剧名时，从父文件夹回溯：跳过「Season N / S01 / specials」
/// 形态的文件夹，取第一个普通文件夹名（再尝试剥掉「剧名 Season N」后缀）。
String _seriesFromFolders(String path, NamingOptions options) {
  var folder = _parentPath(path);
  for (var depth = 0; depth < 3 && folder.isNotEmpty; depth++) {
    final name = _lastSegment(folder);
    if (name.isEmpty) break;
    if (_isSeasonLikeFolder(name, options)) {
      folder = _parentPath(folder);
      continue;
    }
    final stripped = _stripSeasonFolder(name, options);
    if (stripped != null && stripped.isNotEmpty) return stripped;
    return name;
  }
  return _lastSegment(_parentPath(path));
}

bool _isSeasonLikeFolder(String name, NamingOptions options) {
  final trimmed = name.trim();
  if (trimmed.toLowerCase() == options.specialsFolderName) return true;
  return RegExp(r'^[s](eason)?[\. _\-]*[0-9]+$', caseSensitive: false)
      .hasMatch(trimmed);
}

/// 表达式没给季号时，从「Season N / S02 / specials」文件夹补季号
/// （Jellyfin `SeasonPathParser` 同语义；遇到普通文件夹即停）。
int? _seasonFromFolders(String path, NamingOptions options) {
  final name = _lastSegment(_parentPath(path)).trim();
  if (name.isEmpty) return null;
  if (name.toLowerCase() == options.specialsFolderName) return 0;
  final match =
      RegExp(r'^[s](eason)?[\. _\-]*([0-9]+)$', caseSensitive: false)
          .firstMatch(name);
  return match == null ? null : int.tryParse(match.group(2) ?? '');
}

String? _stripSeasonFolder(String folderName, NamingOptions options) {
  for (final expression in options.seasonExpressions) {
    final match = RegExp(expression).firstMatch(folderName);
    if (match == null) continue;
    return match.namedGroup('seriesname')?.trim();
  }
  return null;
}

bool _hasSpecialsSegment(String path, NamingOptions options) =>
    path.split(RegExp(r'[\\/]'))
        .any((s) => s.trim().toLowerCase() == options.specialsFolderName);

/// `.`/`_` 与表达式分隔符集（`[ _\.\(\)\[\]\-]`）同为词分隔，归一成空格。
String _normalizeSeparators(String input) => input
    .replaceAll('.', ' ')
    .replaceAll('_', ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

String _basenameWithoutExtension(String path) {
  final base = _lastSegment(path);
  final dot = base.lastIndexOf('.');
  return dot > 0 ? base.substring(0, dot) : base;
}

String _lastSegment(String path) {
  final parts = path.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty);
  return parts.isEmpty ? '' : parts.last;
}

String _parentPath(String path) {
  final idx = path.lastIndexOf(RegExp(r'[\\/]'));
  return idx <= 0 ? '' : path.substring(0, idx);
}
