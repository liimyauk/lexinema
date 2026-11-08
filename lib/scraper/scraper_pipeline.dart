/// 刮削管线 —— 对应原版 `scraper/scraper_pipeline.dart`（类名
/// `ScraperPipeline` / `MediaScraper` / `ScrapeResult`、私有方法
/// `_scrapeMovie` / `_scrapeEpisode` / `_enrichEntry` 均取自 AOT 串池）。
///
/// 流程：命名解析 → TMDB（无 key/未命中时 `FileFallbackScraper` 兜底）→
/// 海报落盘（`PosterStore`）→ `media_entries` / `media_versions` 落库。
/// tmdb_id 键形：电影 `<id>`、剧集 `tv.<id>`（两部作品的 TMDB 数字 id 可能
/// 相同，必须分型；原版精确键形 D5）。
library;

import 'dart:convert';

import '../db/media_repository.dart';
import '../models/scrape_status.dart';
import 'file_fallback_scraper.dart';
import 'media_name_parser.dart';
import 'poster_store.dart';
import 'tmdb_gateway.dart';

/// 输入：一个待刮削文件（对应 `scrape_queue` 一行 + 文件指纹）。
class ScrapeTarget {
  const ScrapeTarget({
    required this.sourceId,
    required this.remoteKey,
    this.container,
    this.fileSize,
    this.fileModifiedAt,
    this.fileEtag,
  });

  final int sourceId;

  /// 完整路径（命名解析需要父目录参与）。
  final String remoteKey;
  final String? container;
  final int? fileSize;
  final String? fileModifiedAt;
  final String? fileEtag;
}

class ScrapedEpisode {
  const ScrapedEpisode({required this.series, required this.episode});

  final TmdbDetail series;
  final TmdbEpisodeDetail episode;
}

/// 元数据源抽象（AOT `MediaScraper`）。null 返回值 = 未命中。
abstract class MediaScraper {
  Future<TmdbDetail?> scrapeMovie(ParsedMediaName name);
  Future<ScrapedEpisode?> scrapeEpisode(ParsedMediaName name);
}

/// TMDB 实现：搜索 → 详情（`append_to_response`）→ 剧集再取分集。
///
/// 网络不可达/超时按「未命中」处理（走 `FileFallbackScraper` 兜底）——
/// 离线扫描仍要能用；解析错误（非 200/坏 JSON）同样兜底。
class TmdbMediaScraper implements MediaScraper {
  TmdbMediaScraper(this.gateway);

  final TmdbGateway gateway;

  @override
  Future<TmdbDetail?> scrapeMovie(ParsedMediaName name) async {
    try {
      final hit = await gateway.searchMovie(name.title, year: name.year);
      if (hit == null) return null;
      return await gateway.movieDetail(hit.tmdbId);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<ScrapedEpisode?> scrapeEpisode(ParsedMediaName name) async {
    try {
      final series = await gateway.searchTv(name.title, year: name.year);
      if (series == null) return null;
      final detail = await gateway.tvDetail(series.tmdbId);
      final episode = await gateway.episodeDetail(
          detail.tmdbId, name.season ?? 1, name.episode!);
      if (episode == null) return null;
      return ScrapedEpisode(series: detail, episode: episode);
    } catch (_) {
      return null;
    }
  }
}

class ScraperPipeline {
  ScraperPipeline({
    required this.media,
    required this.posters,
    this.scraper,
  });

  final MediaRepository media;
  final PosterStore posters;

  /// null = 无 API key，全部走文件名兜底。
  final MediaScraper? scraper;

  /// 处理一个文件；返回结果分类（异常上抛给 runner 记 failed）。
  Future<ScrapeOutcome> process(ScrapeTarget target) async {
    final parsed = parseMediaPath(target.remoteKey);
    if (parsed.isEpisode) {
      return _scrapeEpisode(target, parsed);
    }
    return _scrapeMovie(target, parsed);
  }

  Future<ScrapeOutcome> _scrapeMovie(
      ScrapeTarget target, ParsedMediaName parsed) async {
    final match = await scraper?.scrapeMovie(parsed);
    if (match == null) {
      _upsertFallback(target, fileFallbackFor(parsed));
      return ScrapeOutcome.fallback;
    }

    final tmdbKey = match.tmdbId;
    var entry = media.entryByTmdb(tmdbKey);
    final posterRef =
        entry?.posterRef ?? await _savePoster(match.posterPath);
    if (entry == null) {
      final id = media.insertEntry(EntryRow(
        kind: 'movie',
        tmdbId: tmdbKey,
        imdbId: match.imdbId,
        title: match.title,
        year: match.year,
        communityRating: match.rating,
        overview: match.overview,
        posterRef: posterRef,
        backdropRef: await _savePoster(match.backdropPath),
        peopleJson: _peopleJson(match.people),
        runtimeMs: match.runtimeMinutes == null
            ? null
            : match.runtimeMinutes! * 60000,
      ));
      entry = media.entryById(id);
    } else {
      await _enrichEntry(entry, match, posterRef: posterRef);
    }
    _upsertVersion(target, entry!.id!);
    return ScrapeOutcome.matched;
  }

  Future<ScrapeOutcome> _scrapeEpisode(
      ScrapeTarget target, ParsedMediaName parsed) async {
    final match = await scraper?.scrapeEpisode(parsed);
    if (match == null) {
      _upsertFallback(target, fileFallbackFor(parsed));
      return ScrapeOutcome.fallback;
    }

    // 剧 → 季 → 集 三级（与 Emby 层级同构；season 行是剧集的轻量分组）。
    final seriesKey = 'tv.${match.series.tmdbId}';
    final season = parsed.season ?? 1;
    var series = media.entryByTmdb(seriesKey);
    if (series == null) {
      final id = media.insertEntry(EntryRow(
        kind: 'series',
        tmdbId: seriesKey,
        title: match.series.title,
        year: match.series.year,
        communityRating: match.series.rating,
        overview: match.series.overview,
        posterRef: await _savePoster(match.series.posterPath),
        backdropRef: await _savePoster(match.series.backdropPath),
        peopleJson: _peopleJson(match.series.people),
      ));
      series = media.entryById(id);
    } else {
      await _enrichEntry(series, match.series);
    }
    final seriesId = series!.id!;

    var seasonEntry = _seasonEntry(seriesId, season);
    if (seasonEntry == null) {
      final id = media.insertEntry(EntryRow(
        kind: 'season',
        title: 'Season $season',
        parentEntryId: seriesId,
        indexNumber: season,
        posterRef: series.posterRef,
      ));
      seasonEntry = media.entryById(id);
    }

    final episodeNumber = parsed.episode!;
    final episodeTitle = match.episode.name.isEmpty
        ? 'Episode $episodeNumber'
        : match.episode.name;
    var episode = _episodeEntry(seasonEntry!.id!, episodeNumber);
    if (episode == null) {
      final id = media.insertEntry(EntryRow(
        kind: 'episode',
        title: episodeTitle,
        parentEntryId: seasonEntry.id,
        indexNumber: episodeNumber,
        overview: match.episode.overview,
        communityRating: match.episode.rating,
        backdropRef: await _savePoster(match.episode.stillPath),
        runtimeMs: match.episode.runtimeMinutes == null
            ? null
            : match.episode.runtimeMinutes! * 60000,
      ));
      episode = media.entryById(id);
    } else {
      media.updateEntryMetadata(episode.id!,
          title: episodeTitle,
          overview: match.episode.overview,
          communityRating: match.episode.rating,
          runtimeMs: match.episode.runtimeMinutes == null
              ? null
              : match.episode.runtimeMinutes! * 60000);
    }
    _upsertVersion(target, episode!.id!);
    return ScrapeOutcome.matched;
  }

  /// 已有条目补齐缺失字段（对应原版 `_enrichEntry`）。
  Future<void> _enrichEntry(EntryRow entry, TmdbDetail detail,
      {String? posterRef}) async {
    media.updateEntryMetadata(
      entry.id!,
      title: detail.title.isNotEmpty ? detail.title : null,
      year: detail.year,
      communityRating: detail.rating,
      overview: detail.overview,
      posterRef: posterRef ?? entry.posterRef,
      backdropRef: entry.backdropRef ?? await _savePoster(detail.backdropPath),
      peopleJson: _peopleJson(detail.people),
      runtimeMs: detail.runtimeMinutes == null
          ? null
          : detail.runtimeMinutes! * 60000,
    );
  }

  EntryRow? _seasonEntry(int seriesId, int season) {
    final rows = media.children(seriesId);
    for (final row in rows) {
      if (row.kind == 'season' && row.indexNumber == season) return row;
    }
    return null;
  }

  EntryRow? _episodeEntry(int seasonId, int episodeNumber) {
    for (final row in media.children(seasonId)) {
      if (row.indexNumber == episodeNumber) return row;
    }
    return null;
  }

  void _upsertFallback(ScrapeTarget target, FileFallbackEntry fallback) {
    final existing = media.versionFor(target.sourceId, target.remoteKey);
    int entryId;
    if (existing != null) {
      entryId = existing.entryId;
      media.updateEntryMetadata(entryId, title: fallback.title);
    } else {
      entryId = media.insertEntry(EntryRow(
        kind: fallback.kind,
        title: fallback.title,
        year: fallback.year,
      ));
    }
    _upsertVersion(target, entryId);
  }

  void _upsertVersion(ScrapeTarget target, int entryId) {
    media.upsertVersion(VersionRow(
      entryId: entryId,
      sourceId: target.sourceId,
      remoteKey: target.remoteKey,
      container: target.container,
      fileSize: target.fileSize,
      fileModifiedAt: target.fileModifiedAt,
      fileEtag: target.fileEtag,
    ));
  }

  Future<String?> _savePoster(String? tmdbPath) async {
    if (tmdbPath == null || tmdbPath.isEmpty) return null;
    return posters.save(tmdbImageUrl(tmdbPath));
  }

  static String _peopleJson(List<TmdbPerson> people) =>
      jsonEncode([for (final p in people) p.toJson()]);
}
