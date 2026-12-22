import '../models/home_layout_config.dart';
import '../models/queue_item.dart';
import '../sources/media_source.dart';

/// 绑定了所属服务器源信息的一条远端目录条目（供聚合首页使用）。
class ScopedCatalogItem {
  const ScopedCatalogItem({
    required this.sourceId,
    required this.sourceName,
    required this.sourceKind,
    required this.item,
  });

  final String sourceId;
  final String sourceName;
  final SourceKind sourceKind;
  final CatalogItem item;

  String get uniqueKey => '$sourceId:${item.id}';
}

/// 绑定了所属服务器源信息的媒体库视图。
class HomeLibraryEntry {
  const HomeLibraryEntry({
    required this.sourceId,
    required this.sourceName,
    required this.sourceKind,
    required this.view,
    this.posterUrl,
  });

  final String sourceId;
  final String sourceName;
  final SourceKind sourceKind;
  final CatalogView view;
  final String? posterUrl;

  String get uniqueKey => '$sourceId:${view.id}';
}

/// 「待看 / 继续观看 / 接下来」统一渲染条目（支持远端与本地混合）。
class UpNextEntry {
  const UpNextEntry({
    required this.id,
    required this.title,
    required this.isNextUp,
    this.subtitle,
    this.badge,
    this.remainingText,
    this.imageUrl,
    this.fallbackImageUrl,
    this.progress,
    this.sourceBadge,
    this.remote,
    this.local,
  });

  final String id;
  final String title;
  final String? subtitle;
  final String? badge;
  final String? remainingText;
  final String? imageUrl;
  final String? fallbackImageUrl;
  final double? progress;
  final bool isNextUp;
  final String? sourceBadge;
  final ScopedCatalogItem? remote;
  final QueueItem? local;
}

/// Hero 轮播候选条目（远端或本地二选一）。
class HeroCandidate {
  const HeroCandidate.remote(ScopedCatalogItem this.remote) : local = null;
  const HeroCandidate.local(QueueItem this.local) : remote = null;

  final ScopedCatalogItem? remote;
  final QueueItem? local;

  String get uniqueKey => remote != null ? 'r:${remote!.uniqueKey}' : 'l:${local!.key}';
}

/// 单台服务器的媒体库显隐与排序偏好（兼容 `server-home-libraries-<id>`）。
class ServerLibraryPrefs {
  const ServerLibraryPrefs({
    this.order = const [],
    this.hidden = const {},
    this.showLatestByLibrary = true,
  });

  final List<String> order;
  final Set<String> hidden;
  final bool showLatestByLibrary;

  List<CatalogView> applyTo(List<CatalogView> views) {
    if (views.isEmpty) return const [];
    final ordered = List<CatalogView>.of(views);
    if (order.isNotEmpty) {
      ordered.sort((a, b) {
        final ia = order.indexOf(a.id);
        final ib = order.indexOf(b.id);
        if (ia == -1 && ib == -1) return 0;
        if (ia == -1) return 1;
        if (ib == -1) return -1;
        return ia.compareTo(ib);
      });
    }
    return ordered.where((v) => !hidden.contains(v.id)).toList(growable: false);
  }
}

/// 计算 `CatalogItem` 的续播进度（0.0–1.0；无有效进度返回 null）。
double? catalogProgressOf(CatalogItem item) {
  final total = item.runTimeTicks ?? 0;
  final pos = item.positionTicks ?? 0;
  if (total <= 0 || pos <= 0) return null;
  return (pos / total).clamp(0.0, 1.0);
}

/// 计算 `CatalogItem` 剩余观看时长文案。
String? catalogRemainingTextOf(CatalogItem item, {bool isZh = true}) {
  final total = item.runTimeTicks ?? 0;
  final pos = item.positionTicks ?? 0;
  if (total <= 0 || pos <= 0 || pos >= total) return null;
  final remainMin = ((total - pos) / 10000000 / 60).ceil();
  if (remainMin <= 0) return null;
  return isZh ? '剩余 $remainMin 分钟' : '${remainMin}m left';
}

/// 季集编号徽章（如 `S01E03`）。
String? formatEpisodeCode(int? season, int? episode) {
  if (season == null || episode == null) return null;
  return 'S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}';
}

/// 剥离标题里重复的「剧名 · SxxExx」前缀，得到干净的单集副标题。
String cleanCatalogEpisodeName(CatalogItem it, {bool isZh = true}) {
  var text = it.title.trim();
  final code = formatEpisodeCode(it.seasonNumber, it.episodeNumber);
  if (code != null) {
    final marker = ' · $code';
    final idx = text.indexOf(marker);
    if (idx >= 0) {
      text = text.substring(idx + marker.length).trim();
    } else if (text.startsWith(code)) {
      text = text.substring(code.length).trim();
    }
  }
  if (it.seriesName != null &&
      it.seriesName!.isNotEmpty &&
      text.startsWith('${it.seriesName!} · ')) {
    text = text.substring(it.seriesName!.length + 3).trim();
  }
  if (text.isEmpty && it.episodeNumber != null) {
    return isZh ? '第 ${it.episodeNumber} 集' : 'Episode ${it.episodeNumber}';
  }
  return text;
}

String? _localSubtitleOf(QueueItem it) {
  final parts = <String>[];
  if (it.seriesName != null &&
      it.seriesName!.isNotEmpty &&
      it.seriesName != it.title) {
    parts.add(it.seriesName!);
  }
  if (it.seasonNumber != null && it.episodeNumber != null) {
    parts.add(
      'S${it.seasonNumber.toString().padLeft(2, '0')} · E${it.episodeNumber.toString().padLeft(2, '0')}',
    );
  } else if (it.year != null && it.year! > 0) {
    parts.add('${it.year}');
  }
  return parts.isEmpty ? null : parts.join(' · ');
}

int _compareLastPlayedDesc(ScopedCatalogItem a, ScopedCatalogItem b) {
  final da = a.item.lastPlayedDate;
  final db = b.item.lastPlayedDate;
  if ((da == null || da.isEmpty) && (db == null || db.isEmpty)) return 0;
  if (da == null || da.isEmpty) return 1;
  if (db == null || db.isEmpty) return -1;
  final pa = DateTime.tryParse(da);
  final pb = DateTime.tryParse(db);
  if (pa != null && pb != null) return pb.compareTo(pa);
  return db.compareTo(da);
}

UpNextEntry _remoteToUpNext(
  ScopedCatalogItem s, {
  required bool isNextUp,
  required bool showSourceBadge,
  required bool isZh,
}) {
  final it = s.item;
  final hasSeries = it.seriesName != null && it.seriesName!.isNotEmpty;
  return UpNextEntry(
    id: 'r:${s.uniqueKey}',
    title: hasSeries ? it.seriesName! : it.title,
    subtitle: hasSeries
        ? cleanCatalogEpisodeName(it, isZh: isZh)
        : (it.year != null && it.year! > 0 ? '${it.year}' : null),
    badge: formatEpisodeCode(it.seasonNumber, it.episodeNumber),
    remainingText: catalogRemainingTextOf(it, isZh: isZh),
    imageUrl: it.stillUrl ?? it.backdropUrl ?? it.posterUrl,
    fallbackImageUrl: it.posterUrl,
    progress: catalogProgressOf(it),
    isNextUp: isNextUp,
    sourceBadge: showSourceBadge ? s.sourceName : null,
    remote: s,
  );
}

UpNextEntry _localToUpNext(
  QueueItem it, {
  required bool showSourceBadge,
  required bool isZh,
}) {
  return UpNextEntry(
    id: 'l:${it.key}',
    title: it.title,
    subtitle: _localSubtitleOf(it),
    badge: formatEpisodeCode(it.seasonNumber, it.episodeNumber),
    imageUrl: it.posterUrl,
    isNextUp: false,
    sourceBadge: showSourceBadge ? (isZh ? '本地' : 'Local') : null,
    local: it,
  );
}

/// 合并并去重多源「继续观看 + 本地续播 + 接下来」。
///
/// 排序规则：
/// 1. 远端继续观看（按 `lastPlayedDate` 倒序，无时间则保序排后）；
/// 2. 本地继续观看（排除与远端同 `sourceId:remoteItemId` 的重复项）；
/// 3. 远端 NextUp（排除同 `sourceId:itemId` 与同 `sourceId:seriesId`）。
List<UpNextEntry> mergeUpNextItems({
  required List<ScopedCatalogItem> remoteResume,
  required List<ScopedCatalogItem> remoteNextUp,
  required List<QueueItem> localWatching,
  bool showSourceBadge = false,
  bool isZh = true,
}) {
  final out = <UpNextEntry>[];
  final seenRemoteIds = <String>{};
  final seenSeriesKeys = <String>{};

  final sortedResume = List<ScopedCatalogItem>.of(remoteResume);
  sortedResume.sort(_compareLastPlayedDesc);

  for (final s in sortedResume) {
    if (!seenRemoteIds.add(s.uniqueKey)) continue;
    if (s.item.seriesId != null && s.item.seriesId!.isNotEmpty) {
      seenSeriesKeys.add('${s.sourceId}:${s.item.seriesId}');
    }
    out.add(_remoteToUpNext(
      s,
      isNextUp: false,
      showSourceBadge: showSourceBadge,
      isZh: isZh,
    ));
  }

  for (final it in localWatching) {
    if (it.sourceId != null && it.remoteItemId != null) {
      final remoteKey = '${it.sourceId}:${it.remoteItemId}';
      if (seenRemoteIds.contains(remoteKey)) continue;
    }
    out.add(_localToUpNext(
      it,
      showSourceBadge: showSourceBadge,
      isZh: isZh,
    ));
  }

  for (final s in remoteNextUp) {
    if (seenRemoteIds.contains(s.uniqueKey)) continue;
    final seriesId = s.item.seriesId;
    if (seriesId != null &&
        seriesId.isNotEmpty &&
        seenSeriesKeys.contains('${s.sourceId}:$seriesId')) {
      continue;
    }
    seenRemoteIds.add(s.uniqueKey);
    if (seriesId != null && seriesId.isNotEmpty) {
      seenSeriesKeys.add('${s.sourceId}:$seriesId');
    }
    out.add(_remoteToUpNext(
      s,
      isNextUp: true,
      showSourceBadge: showSourceBadge,
      isZh: isZh,
    ));
  }

  return out;
}

/// 拆分模式下的「接下来」去重列表。
List<UpNextEntry> buildNextUpOnly({
  required List<ScopedCatalogItem> remoteResume,
  required List<ScopedCatalogItem> remoteNextUp,
  bool showSourceBadge = false,
  bool isZh = true,
}) {
  final seenIds = <String>{for (final r in remoteResume) r.uniqueKey};
  final seenSeries = <String>{
    for (final r in remoteResume)
      if (r.item.seriesId != null && r.item.seriesId!.isNotEmpty)
        '${r.sourceId}:${r.item.seriesId}',
  };
  final out = <UpNextEntry>[];
  for (final s in remoteNextUp) {
    if (!seenIds.add(s.uniqueKey)) continue;
    final sid = s.item.seriesId;
    if (sid != null && sid.isNotEmpty && !seenSeries.add('${s.sourceId}:$sid')) {
      continue;
    }
    out.add(_remoteToUpNext(
      s,
      isNextUp: true,
      showSourceBadge: showSourceBadge,
      isZh: isZh,
    ));
  }
  return out;
}

/// 仅继续观看列表（远端 + 本地去重）。
List<UpNextEntry> buildResumeOnly({
  required List<ScopedCatalogItem> remoteResume,
  required List<QueueItem> localWatching,
  bool showSourceBadge = false,
  bool isZh = true,
}) =>
    mergeUpNextItems(
      remoteResume: remoteResume,
      remoteNextUp: const [],
      localWatching: localWatching,
      showSourceBadge: showSourceBadge,
      isZh: isZh,
    );

bool _hasWideArt(CatalogItem it) =>
    (it.backdropUrl != null && it.backdropUrl!.isNotEmpty) ||
    (it.stillUrl != null && it.stillUrl!.isNotEmpty);

List<ScopedCatalogItem> _preferWideArt(List<ScopedCatalogItem> items) {
  final wide = <ScopedCatalogItem>[];
  final rest = <ScopedCatalogItem>[];
  for (final s in items) {
    if (_hasWideArt(s.item)) {
      wide.add(s);
    } else {
      rest.add(s);
    }
  }
  return [...wide, ...rest];
}

/// 根据用户选择的 Hero 轮播来源构建精选池（最多 [limit] 项）。
List<HeroCandidate> buildHeroPool({
  required HomeHeroSource mode,
  required List<ScopedCatalogItem> latest,
  required List<ScopedCatalogItem> resume,
  required List<ScopedCatalogItem> nextUp,
  required List<ScopedCatalogItem> randomPicks,
  required List<QueueItem> localResume,
  required List<QueueItem> localRecent,
  int limit = 8,
}) {
  if (mode == HomeHeroSource.off || limit <= 0) return const [];

  final seen = <String>{};
  final out = <HeroCandidate>[];

  void addRemote(ScopedCatalogItem s) {
    if (out.length >= limit) return;
    final key = 'r:${s.uniqueKey}';
    if (seen.add(key)) out.add(HeroCandidate.remote(s));
  }

  void addLocal(QueueItem it) {
    if (out.length >= limit) return;
    if (it.sourceId != null && it.remoteItemId != null) {
      if (seen.contains('r:${it.sourceId}:${it.remoteItemId}')) return;
    }
    final key = 'l:${it.key}';
    if (seen.add(key)) out.add(HeroCandidate.local(it));
  }

  if (mode == HomeHeroSource.upNext) {
    for (final s in _preferWideArt([...resume, ...nextUp])) {
      addRemote(s);
    }
    for (final it in localResume) {
      addLocal(it);
    }
    for (final s in _preferWideArt(latest)) {
      addRemote(s);
    }
    for (final it in localRecent) {
      addLocal(it);
    }
    return out;
  }

  if (mode == HomeHeroSource.random) {
    for (final s in _preferWideArt(randomPicks)) {
      addRemote(s);
    }
    for (final s in _preferWideArt(latest)) {
      addRemote(s);
    }
    for (final it in [...localRecent, ...localResume]) {
      addLocal(it);
    }
    return out;
  }

  // featured：交替展示最新电影与剧集，优先有横版背景图/剧照的条目。
  final movies = <ScopedCatalogItem>[];
  final shows = <ScopedCatalogItem>[];
  final others = <ScopedCatalogItem>[];
  final bucketSeen = <String>{};
  for (final s in [...latest, ...resume, ...nextUp]) {
    if (!bucketSeen.add(s.uniqueKey)) continue;
    final it = s.item;
    if (it.type == 'Movie') {
      movies.add(s);
    } else if (it.isSeries || it.isEpisode) {
      shows.add(s);
    } else {
      others.add(s);
    }
  }
  final orderedMovies = _preferWideArt(movies);
  final orderedShows = _preferWideArt(shows);
  final orderedOthers = _preferWideArt(others);

  var mi = 0;
  var si = 0;
  while (out.length < limit &&
      (mi < orderedMovies.length || si < orderedShows.length)) {
    if (mi < orderedMovies.length) addRemote(orderedMovies[mi++]);
    if (out.length < limit && si < orderedShows.length) {
      addRemote(orderedShows[si++]);
    }
  }
  for (final s in orderedOthers) {
    addRemote(s);
  }
  for (final it in [...localResume, ...localRecent]) {
    addLocal(it);
  }
  return out;
}

/// 「因为你看过」推荐种子的来源条目（Movie 或 Series）。
class SimilarSeed {
  const SimilarSeed({
    required this.sourceId,
    required this.sourceName,
    required this.sourceKind,
    required this.itemId,
    required this.title,
    this.lastPlayedDate,
  });

  final String sourceId;
  final String sourceName;
  final SourceKind sourceKind;
  final String itemId;
  final String title;
  final String? lastPlayedDate;

  String get uniqueKey => '$sourceId:$itemId';
}

int _compareSeedLastPlayedDesc(SimilarSeed a, SimilarSeed b) {
  final da = a.lastPlayedDate;
  final db = b.lastPlayedDate;
  if ((da == null || da.isEmpty) && (db == null || db.isEmpty)) return 0;
  if (da == null || da.isEmpty) return 1;
  if (db == null || db.isEmpty) return -1;
  final pa = DateTime.tryParse(da);
  final pb = DateTime.tryParse(db);
  if (pa != null && pb != null) return pb.compareTo(pa);
  return db.compareTo(da);
}

/// 按优先级收集「因为你看过」推荐种子（最多 [maxSeeds] 条）：
/// 1. `recentlyPlayed`（Movie / Series，按 `lastPlayedDate` 倒序）；
/// 2. `resume`（Movie 取自身；Episode 归并至所属剧集）；
/// 3. `favorites`（Movie / Series）。
List<SimilarSeed> collectSimilarSeeds({
  required List<ScopedCatalogItem> recentlyPlayed,
  required List<ScopedCatalogItem> resume,
  required List<ScopedCatalogItem> favorites,
  int maxSeeds = 8,
}) {
  if (maxSeeds <= 0) return const [];
  final out = <SimilarSeed>[];
  final seen = <String>{};

  void addSeed(SimilarSeed seed) {
    if (out.length >= maxSeeds) return;
    if (seed.itemId.isEmpty) return;
    if (seen.add(seed.uniqueKey)) out.add(seed);
  }

  final playedSorted = [
    for (final s in recentlyPlayed)
      if (s.item.type == 'Movie' || s.item.isSeries)
        SimilarSeed(
          sourceId: s.sourceId,
          sourceName: s.sourceName,
          sourceKind: s.sourceKind,
          itemId: s.item.id,
          title: s.item.title,
          lastPlayedDate: s.item.lastPlayedDate,
        ),
  ]..sort(_compareSeedLastPlayedDesc);
  for (final seed in playedSorted) {
    addSeed(seed);
  }

  for (final s in resume) {
    final it = s.item;
    if (it.type == 'Movie' || it.isSeries) {
      addSeed(SimilarSeed(
        sourceId: s.sourceId,
        sourceName: s.sourceName,
        sourceKind: s.sourceKind,
        itemId: it.id,
        title: it.title,
        lastPlayedDate: it.lastPlayedDate,
      ));
    } else if (it.isEpisode &&
        it.seriesId != null &&
        it.seriesId!.isNotEmpty) {
      addSeed(SimilarSeed(
        sourceId: s.sourceId,
        sourceName: s.sourceName,
        sourceKind: s.sourceKind,
        itemId: it.seriesId!,
        title: (it.seriesName != null && it.seriesName!.isNotEmpty)
            ? it.seriesName!
            : it.title,
        lastPlayedDate: it.lastPlayedDate,
      ));
    }
  }

  for (final s in favorites) {
    if (s.item.type == 'Movie' || s.item.isSeries) {
      addSeed(SimilarSeed(
        sourceId: s.sourceId,
        sourceName: s.sourceName,
        sourceKind: s.sourceKind,
        itemId: s.item.id,
        title: s.item.title,
        lastPlayedDate: s.item.lastPlayedDate,
      ));
    }
  }

  return out;
}

/// 按评分降序排列「高分未看」条目（缺失评分排在后面，相同评分保序）。
List<ScopedCatalogItem> sortTopRatedItems(List<ScopedCatalogItem> items) {
  final indexed = items.asMap().entries.toList();
  indexed.sort((a, b) {
    final ra = a.value.item.communityRating;
    final rb = b.value.item.communityRating;
    final hasA = ra != null && ra > 0;
    final hasB = rb != null && rb > 0;
    if (hasA && hasB) {
      final cmp = rb.compareTo(ra);
      return cmp != 0 ? cmp : a.key.compareTo(b.key);
    }
    if (hasA) return -1;
    if (hasB) return 1;
    return a.key.compareTo(b.key);
  });
  return [for (final e in indexed) e.value];
}
