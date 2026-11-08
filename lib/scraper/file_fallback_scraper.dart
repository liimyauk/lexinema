/// 文件名兜底刮削 —— 对应原版 `scraper/file_fallback_scraper.dart`
/// （类名 `FileFallbackScraper` 取自 AOT 串池）。
///
/// TMDB 未命中（`unmatched`）或无 API key 时，用命名解析结果直接建条目：
/// 电影 = 清洗后的片名（+ 年份）；剧集 = `剧名 S01E02`。
library;

import 'dart:convert';

import 'media_name_parser.dart';

class FileFallbackEntry {
  const FileFallbackEntry({
    required this.kind,
    required this.title,
    this.year,
    this.seasonNumber,
    this.episodeNumber,
  });

  /// `movie` | `episode`（平铺条目，无父子层级）。
  final String kind;
  final String title;
  final int? year;
  final int? seasonNumber;
  final int? episodeNumber;
}

FileFallbackEntry fileFallbackFor(ParsedMediaName name) {
  if (name.isEpisode) {
    final s = (name.season ?? 1).toString().padLeft(2, '0');
    final e = name.episode.toString().padLeft(2, '0');
    return FileFallbackEntry(
      kind: 'episode',
      title: '${name.title} S${s}E$e',
      year: name.year,
      seasonNumber: name.season,
      episodeNumber: name.episode,
    );
  }
  return FileFallbackEntry(kind: 'movie', title: name.title, year: name.year);
}

/// 兜底条目的 `people_json` 恒为空数组（无演职人员数据）。
String fallbackPeopleJson() => jsonEncode(const <String>[]);
