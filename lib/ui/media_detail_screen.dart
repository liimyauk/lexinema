import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../models/queue_item.dart';
import '../sources/jellyfin/jellyfin_emby_source.dart';
import '../sources/media_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'person_detail_screen.dart';
import 'player_screen.dart';
import 'widgets/cached_remote_image.dart';
import 'widgets/glass_surface.dart';
import 'widgets/infuse_widgets.dart';

/// 媒体详情页（Infuse for macOS 影院风格）。
///
/// 承载两类服务端条目：
/// * **Movie**：全出血剧照 Hero（海报/标题/元信息胶囊/播放与收藏动作内嵌）+
///   简介 + 圆形演职人员横向架 + 更多类似海报架；
/// * **Series/Season**：全出血 Hero + 按季切换胶囊 + 16:9 横版剧集画廊架
///   （带集号徽章、续播进度条与已看标记）+ 简介 + 演职人员 + 更多类似。
class MediaDetailScreen extends StatefulWidget {
  const MediaDetailScreen({
    super.key,
    required this.sourceId,
    required this.item,
    this.detailLoader,
    this.episodesLoader,
    this.similarLoader,
    this.onPlayEpisode,
    this.onPlayMovie,
    this.onOpenPerson,
    this.onToggleFavorite,
    this.onTogglePlayed,
    this.coverBuilder,
  });

  final String sourceId;
  final CatalogItem item;

  /// 测试注入；缺省 `MediaSource.itemDetail`。
  final Future<CatalogItemDetail?> Function(CatalogItem item)? detailLoader;

  /// 测试注入；缺省 `MediaSource.catalogEpisodes`。
  final Future<List<CatalogItem>> Function(CatalogItem item)? episodesLoader;

  /// 测试注入；缺省 `MediaSource.similarItems`。
  final Future<List<CatalogItem>> Function(CatalogItem item)? similarLoader;

  /// 测试注入；缺省构造播放队列并打开播放器。
  final Future<void> Function(
      CatalogItem episode, List<CatalogItem> seasonEpisodes)? onPlayEpisode;

  /// 测试注入；缺省单条入队播放（[resume] 是否从服务器进度续播）。
  final Future<void> Function(CatalogItem movie, bool resume)? onPlayMovie;

  /// 测试注入；缺省压入人物详情页。
  final void Function(BuildContext context, CatalogPerson person)? onOpenPerson;

  /// 测试注入；缺省走 `MediaItemActions.toggleFavorite`。
  final Future<bool> Function(CatalogItem item, bool favorite)? onToggleFavorite;

  /// 测试注入；缺省走 `MediaItemActions.setPlayed`。
  final Future<bool> Function(CatalogItem item, bool played)? onTogglePlayed;

  /// 测试注入；缺省走 `CachedRemoteImage`（需要 AppState）。
  final Widget Function(BuildContext context, String url)? coverBuilder;

  @override
  State<MediaDetailScreen> createState() => _MediaDetailScreenState();
}

class _MediaDetailScreenState extends State<MediaDetailScreen> {
  late CatalogItem _item;
  CatalogItemDetail? _detail;
  List<CatalogItem> _episodes = const [];
  List<CatalogItem> _similar = const [];
  bool _loading = true;
  bool _toggling = false;
  String? _error;
  int? _selectedSeason;
  int _selectedVersionIndex = 0;
  bool _episodesExpanded = false;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _item = widget.item;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _load();
  }

  MediaSource? get _source =>
      context.read<AppState>().sourceInstance(widget.sourceId);

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final folder = _item.isFolder;
    final detailFuture = _loadDetail();
    final episodesFuture =
        folder ? _loadEpisodes() : Future.value(const <CatalogItem>[]);
    try {
      final results = await Future.wait([detailFuture, episodesFuture]);
      if (!mounted) return;
      _detail = results[0] as CatalogItemDetail?;
      final episodes = results[1] as List<CatalogItem>;
      if (_detail != null) {
        _item = _detail!.item;
        _selectedVersionIndex = 0;
      }
      final seasons = _seasonNumbers(episodes);
      setState(() {
        _episodes = episodes;
        _selectedSeason = seasons.isEmpty ? null : seasons.first;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = folder ? S.episodeLoadFailed : S.detailLoadFailed;
      });
    }
    // 相似推荐独立加载：失败只影响该分区（不阻塞主体）。
    try {
      final similar = await _loadSimilar();
      if (mounted) setState(() => _similar = similar);
    } catch (_) {}
  }

  /// 详情是增强信息（People/评分/简介全文）：加载失败不阻塞主体，
  /// 头部/简介回退列表条目自带的数据。
  Future<CatalogItemDetail?> _loadDetail() async {
    final loader = widget.detailLoader ?? _loadDetailFromSource;
    try {
      return await loader(_item);
    } catch (_) {
      return null;
    }
  }

  Future<CatalogItemDetail?> _loadDetailFromSource(CatalogItem item) async {
    return _source?.itemDetail(item.id);
  }

  Future<List<CatalogItem>> _loadEpisodes() async {
    final loader = widget.episodesLoader ?? _loadEpisodesFromSource;
    return loader(_item);
  }

  Future<List<CatalogItem>> _loadEpisodesFromSource(CatalogItem item) async {
    final source = _source;
    if (source == null) {
      throw StateError('media source ${widget.sourceId} not found');
    }
    return source.catalogEpisodes(item.id, recursive: item.isSeries);
  }

  Future<List<CatalogItem>> _loadSimilar() async {
    final loader = widget.similarLoader ??
        ((item) async =>
            await _source?.similarItems(item.id) ?? const <CatalogItem>[]);
    return loader(_item);
  }

  static List<int> _seasonNumbers(List<CatalogItem> episodes) {
    final set = <int>{};
    for (final e in episodes) {
      final n = e.seasonNumber;
      if (n != null) set.add(n);
    }
    // 正片季（1, 2, ...）优先排在前面，特别篇（Season 0）排在末尾，
    // 避免带特别篇的剧集默认落到第 0 季。
    final out = set.toList()
      ..sort((a, b) {
        if (a == 0 && b != 0) return 1;
        if (b == 0 && a != 0) return -1;
        return a.compareTo(b);
      });
    return out;
  }

  static int _compareEpisodes(CatalogItem a, CatalogItem b) {
    final sa = a.seasonNumber ?? 0x7fffffff;
    final sb = b.seasonNumber ?? 0x7fffffff;
    if (sa != sb) return sa.compareTo(sb);
    final ea = a.episodeNumber ?? 0x7fffffff;
    final eb = b.episodeNumber ?? 0x7fffffff;
    if (ea != eb) return ea.compareTo(eb);
    return a.title.compareTo(b.title);
  }

  List<CatalogItem> get _visibleEpisodes {
    final season = _selectedSeason;
    final list = season == null
        ? List<CatalogItem>.of(_episodes)
        : _episodes.where((e) => e.seasonNumber == season).toList();
    list.sort(_compareEpisodes);
    return list;
  }

  CatalogItem? get _primaryEpisode {
    final eps = _visibleEpisodes;
    if (eps.isEmpty) return null;
    for (final e in eps) {
      if (e.hasResume) return e;
    }
    for (final e in eps) {
      if (!e.played) return e;
    }
    return eps.first;
  }

  // ---------- 播放 ----------

  MediaVersion? get _selectedVersion {
    if (_item.mediaVersions.isEmpty) return null;
    final idx = _selectedVersionIndex.clamp(0, _item.mediaVersions.length - 1);
    return _item.mediaVersions[idx];
  }

  Future<void> _playMovie(CatalogItem item, {required bool resume}) async {
    if (widget.onPlayMovie != null) {
      await widget.onPlayMovie!(item, resume);
      return;
    }
    final app = context.read<AppState>();
    final version = _selectedVersion;
    final qi = await app.makeQueueItem(
      key: '${widget.sourceId}:${item.id}',
      title: item.title,
      target: StreamTarget(
        url: version?.streamRef ?? item.streamRef,
        headers: version?.headers ?? item.headers,
      ),
      posterUrl: item.posterUrl,
      sourceId: widget.sourceId,
      remoteItemId: item.id,
      startPosition: resume ? _ticksToDuration(item.positionTicks) : null,
      // P7：目录元数据随播放落 media_entries。
      entryKind: item.type,
      year: item.year,
      overview: item.overview,
      seriesId: item.seriesId,
      seriesName: item.seriesName,
      seasonNumber: item.seasonNumber,
      episodeNumber: item.episodeNumber,
    );
    app.playNow([qi]);
    if (mounted) openPlayerScreen(context);
  }

  Future<void> _play(CatalogItem episode) async {
    final episodes = _visibleEpisodes;
    if (widget.onPlayEpisode != null) {
      await widget.onPlayEpisode!(episode, episodes);
      return;
    }
    final app = context.read<AppState>();
    final queue = <QueueItem>[];
    for (final e in episodes) {
      queue.add(await app.makeQueueItem(
        key: '${widget.sourceId}:${e.id}',
        title: e.title,
        target: StreamTarget(url: e.streamRef, headers: e.headers),
        posterUrl: e.stillUrl ?? e.posterUrl,
        sourceId: widget.sourceId,
        remoteItemId: e.id,
        // 1.3.1：每集都保留各自显示的续播进度，从播放列表切换也能接着播。
        startPosition: _ticksToDuration(e.positionTicks),
        // P7：目录元数据随播放落 media_entries。
        entryKind: e.type,
        year: e.year,
        overview: e.overview,
        seriesId: e.seriesId,
        seriesName: e.seriesName,
        seasonNumber: e.seasonNumber,
        episodeNumber: e.episodeNumber,
      ));
    }
    final index = episodes.indexWhere((e) => e.id == episode.id);
    app.playNow(queue, index: index < 0 ? 0 : index);
    if (mounted) openPlayerScreen(context);
  }

  static Duration? _ticksToDuration(int? ticks) {
    if (ticks == null || ticks <= 0) return null;
    return Duration(microseconds: ticks ~/ 10);
  }

  // ---------- 收藏 / 已看 ----------

  Future<void> _toggleFavorite() async {
    if (_toggling) return;
    final target = !_item.favorite;
    setState(() => _toggling = true);
    try {
      final ok = await (widget.onToggleFavorite ??
          ((item, favorite) async {
            final app = context.read<AppState>();
            final src = _source;
            if (src is! JellyfinEmbySource) return false;
            final rowId = app.sourceRowId(widget.sourceId);
            if (rowId == null) return false;
            await app.mediaItemActions.toggleFavorite(
              source: src,
              sourceRowId: rowId,
              itemId: item.id,
              favorite: favorite,
            );
            app.catalogService.invalidate(widget.sourceId);
            return true;
          }))(_item, target);
      if (mounted && ok) {
        setState(() => _item = _copyWith(favorite: target));
      }
    } catch (_) {
      // 服务端失败：保持原状态（目录卡同款语义）。
    } finally {
      if (mounted) setState(() => _toggling = false);
    }
  }

  Future<void> _togglePlayed() async {
    if (_toggling) return;
    final target = !_item.played;
    setState(() => _toggling = true);
    try {
      final ok = await (widget.onTogglePlayed ??
          ((item, played) async {
            final app = context.read<AppState>();
            final src = _source;
            if (src is! JellyfinEmbySource) return false;
            await app.mediaItemActions.setPlayed(
              source: src,
              itemId: item.id,
              played: played,
            );
            app.catalogService.invalidate(widget.sourceId);
            return true;
          }))(_item, target);
      if (mounted && ok) {
        setState(() => _item = _copyWith(played: target));
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _toggling = false);
    }
  }

  CatalogItem _copyWith({bool? favorite, bool? played}) => CatalogItem(
        id: _item.id,
        title: _item.title,
        streamRef: _item.streamRef,
        posterUrl: _item.posterUrl,
        year: _item.year,
        headers: _item.headers,
        played: played ?? _item.played,
        favorite: favorite ?? _item.favorite,
        positionTicks: _item.positionTicks,
        runTimeTicks: _item.runTimeTicks,
        type: _item.type,
        seriesId: _item.seriesId,
        seriesName: _item.seriesName,
        seasonNumber: _item.seasonNumber,
        episodeNumber: _item.episodeNumber,
        overview: _item.overview,
      );

  // ---------- 布局 ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: LexinemaColors.background,
      body: Stack(
        children: [
          Positioned.fill(child: _body()),
          Positioned(
            top: MediaQuery.of(context).padding.top + 12,
            left: 16,
            child: _floatingBackButton(),
          ),
        ],
      ),
    );
  }

  Widget _floatingBackButton() {
    final isLight = LexinemaColors.isLight;
    final radius = BorderRadius.circular(LexinemaColors.isClassic ? 8 : 18);
    return Tooltip(
      message: S.back,
      child: GlassSurface(
        borderRadius: radius,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: radius,
            onTap: () => Navigator.of(context).maybePop(),
            child: SizedBox(
              width: 36,
              height: 36,
              child: Icon(
                Icons.arrow_back,
                size: 19,
                color: isLight ? LexinemaColors.textPrimary : Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _error!,
              style:
                  TextStyle(fontSize: 13, color: LexinemaColors.textSecondary),
            ),
            const SizedBox(height: 10),
            TextButton(onPressed: _load, child: Text(S.retry)),
          ],
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 44),
      children: [
        _heroHeader(),
        if (_item.isFolder) ..._episodesSection(),
        if (_overviewText.isNotEmpty) _overviewSection(),
        if (_detail?.people.isNotEmpty ?? false) _castSection(),
        if (_similar.isNotEmpty) _similarSection(),
      ],
    );
  }

  // ---------- 全出血 Infuse Hero 头部 ----------

  Widget _heroHeader() {
    final item = _item;
    final backdrops = _detail?.backdropUrls ?? const <String>[];
    final heroUrl = backdrops.isNotEmpty ? backdrops.first : item.posterUrl;
    final blurHero = backdrops.isEmpty;
    final bg = LexinemaColors.background;
    final isLight = LexinemaColors.isLight;
    final pills = _metaPills();
    final topInset = MediaQuery.of(context).padding.top;

    return Stack(
      children: [
        if (heroUrl != null)
          Positioned.fill(
            child: ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  widget.coverBuilder?.call(context, heroUrl) ??
                      CachedRemoteImage(
                          url: heroUrl, fit: BoxFit.cover, maxWidth: 1440),
                  if (blurHero)
                    BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
                      child: const SizedBox.expand(),
                    ),
                  // 左侧轻暗角让标题与元信息更锐利
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        stops: const [0.0, 0.65, 1.0],
                        colors: [
                          bg.withValues(alpha: isLight ? 0.56 : 0.44),
                          bg.withValues(alpha: isLight ? 0.24 : 0.16),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                  // 底部多段平滑渐变无缝融入页面背景
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: const [0.0, 0.45, 0.82, 1.0],
                        colors: [
                          bg.withValues(alpha: isLight ? 0.46 : 0.28),
                          bg.withValues(alpha: isLight ? 0.70 : 0.54),
                          bg.withValues(alpha: isLight ? 0.94 : 0.90),
                          bg,
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        Padding(
          padding: EdgeInsets.fromLTRB(28, topInset + 56, 28, 18),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              // 影院大海报
              Container(
                width: 138,
                height: 204,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isLight
                        ? LexinemaColors.divider
                        : Colors.white.withValues(alpha: 0.14),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: isLight ? 0.18 : 0.52,
                      ),
                      blurRadius: 24,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(11.5),
                  child: item.posterUrl == null
                      ? ColoredBox(
                          color: LexinemaColors.card,
                          child: Icon(Icons.movie_outlined,
                              size: 38, color: LexinemaColors.textSecondary),
                        )
                      : (widget.coverBuilder?.call(context, item.posterUrl!) ??
                          CachedRemoteImage(
                              url: item.posterUrl!,
                              fit: BoxFit.cover,
                              maxWidth: 480)),
                ),
              ),
              const SizedBox(width: 22),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                        height: 1.15,
                        color: LexinemaColors.textPrimary,
                      ),
                    ),
                    if (pills.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 7,
                        runSpacing: 6,
                        children: pills,
                      ),
                    ],
                    const SizedBox(height: 14),
                    _heroActions(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _metaPills() {
    final pills = <Widget>[];
    if (_item.year != null && _item.year! > 0) {
      pills.add(_metaBadge('${_item.year}'));
    }
    final rating = _detail?.communityRating;
    if (rating != null) {
      pills.add(_metaBadge(
        rating.toStringAsFixed(1),
        icon: Icons.star_rounded,
        iconColor: const Color(0xFFFFB300),
      ));
    }
    final official = _detail?.officialRating;
    if (official != null && official.isNotEmpty) {
      pills.add(_metaBadge(official));
    }
    final genres = _detail?.genres ?? const <String>[];
    if (genres.isNotEmpty) {
      pills.add(_metaBadge(genres.take(3).join(' / ')));
    }
    if (!_item.isFolder) {
      final runtime = _runtime(_item.runTimeTicks);
      if (runtime.isNotEmpty) pills.add(_metaBadge(runtime));
      // 1.3.0：电影详情页突出展示导演。
      final directors = (_detail?.people ?? const <CatalogPerson>[])
          .where((p) => p.type.toLowerCase() == 'director')
          .map((p) => p.name)
          .where((n) => n.isNotEmpty)
          .take(2)
          .toList();
      if (directors.isNotEmpty) {
        final zh = S.locale.languageCode == 'zh';
        pills.add(_metaBadge(
          '${zh ? '导演' : 'Director'}: ${directors.join(' / ')}',
        ));
      }
    } else if (_episodes.isNotEmpty) {
      pills.add(_metaBadge(S.episodesCount('${_episodes.length}')));
    }
    return pills;
  }

  Widget _metaBadge(String label, {IconData? icon, Color? iconColor}) {
    final isLight = LexinemaColors.isLight;
    final isClassic = LexinemaColors.isClassic;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: isClassic
            ? (isLight ? LexinemaColors.card : const Color(0xFF2B2B30))
            : LexinemaColors.glassSurface,
        gradient: LexinemaColors.liquidSpecularGradient,
        borderRadius: BorderRadius.circular(
          LexinemaColors.isLiquidGlass ? 16 : LexinemaColors.controlRadius,
        ),
        border: Border.all(
          color: isClassic ? LexinemaColors.divider : LexinemaColors.glassBorder,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon,
                size: 13.5, color: iconColor ?? LexinemaColors.textSecondary),
            const SizedBox(width: 3),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: LexinemaColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _heroActions() {
    final hasResume = _item.hasResume;
    final playableMovie = !_item.isFolder;
    final primaryEp = _item.isFolder ? _primaryEpisode : null;

    return Wrap(
      spacing: 10,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (playableMovie) ...[
          FilledButton(
            onPressed: () => _playMovie(_item, resume: hasResume),
            style: FilledButton.styleFrom(
              backgroundColor: LexinemaColors.accent,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 11),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(LexinemaColors.pillRadius),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.play_arrow_rounded, size: 20),
                const SizedBox(width: 4),
                Text(
                  hasResume ? S.resumePlayback : S.play,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (hasResume && _progress(_item) != null) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      '${(_progress(_item)! * 100).round()}%',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (hasResume)
            OutlinedButton(
              onPressed: () => _playMovie(_item, resume: false),
              style: OutlinedButton.styleFrom(
                foregroundColor: LexinemaColors.textPrimary,
                backgroundColor: LexinemaColors.glassSurface,
                side: BorderSide(color: LexinemaColors.glassBorder),
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                shape: RoundedRectangleBorder(
                  borderRadius:
                      BorderRadius.circular(LexinemaColors.pillRadius),
                ),
              ),
              child: Text(
                S.playFromStart,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ] else if (primaryEp != null) ...[
          FilledButton(
            onPressed: () => _play(primaryEp),
            style: FilledButton.styleFrom(
              backgroundColor: LexinemaColors.accent,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(LexinemaColors.pillRadius),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.play_arrow_rounded, size: 20),
                const SizedBox(width: 4),
                Text(
                  primaryEp.hasResume ? S.resumePlayback : S.play,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ],
        _actionIcon(
          icon: _item.favorite ? Icons.favorite : Icons.favorite_border,
          active: _item.favorite,
          tooltip: _item.favorite ? S.unfavoriteAction : S.favoriteAction,
          onTap: _toggleFavorite,
        ),
        _actionIcon(
          icon: _item.played ? Icons.check_circle : Icons.check_circle_outline,
          active: _item.played,
          tooltip: _item.played ? S.unwatchedAction : S.markWatched,
          onTap: _togglePlayed,
        ),
        if (_item.mediaVersions.length > 1) _versionSelector(),
        _actionIcon(
          icon: Icons.travel_explore_rounded,
          active: false,
          tooltip: S.locale.languageCode == 'zh'
              ? '搜索其他版本'
              : 'Search other versions',
          onTap: _openSearchOtherVersions,
        ),
      ],
    );
  }

  /// 1.2.2：多视频版本切换器（仅在条目存在多个 MediaSources 时显示）。
  Widget _versionSelector() {
    final versions = _item.mediaVersions;
    final idx = _selectedVersionIndex.clamp(0, versions.length - 1);
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: LexinemaColors.glassSurface,
        gradient: LexinemaColors.liquidSpecularGradient,
        borderRadius: BorderRadius.circular(LexinemaColors.controlRadius),
        border: Border.all(color: LexinemaColors.glassBorder),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: idx,
          isDense: true,
          dropdownColor: LexinemaColors.card,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: LexinemaColors.textPrimary,
          ),
          icon: Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 16,
            color: LexinemaColors.textSecondary,
          ),
          items: [
            for (var i = 0; i < versions.length; i++)
              DropdownMenuItem<int>(
                value: i,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220),
                  child: Text(
                    versions[i].displayLabel,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
          ],
          onChanged: (next) {
            if (next != null) setState(() => _selectedVersionIndex = next);
          },
        ),
      ),
    );
  }

  /// 1.2.2：「搜索其他版本」—— 在其他已配置的媒体服务器上查找同一部电影或剧集。
  Future<void> _openSearchOtherVersions() async {
    final app = context.read<AppState>();
    final otherServers = app.sourceConfigs
        .where((s) =>
            s.id != widget.sourceId &&
            (s.kind == SourceKind.emby || s.kind == SourceKind.jellyfin))
        .toList();
    final zh = S.locale.languageCode == 'zh';
    final query = _item.seriesName?.isNotEmpty == true
        ? _item.seriesName!
        : _item.title;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _OtherVersionsDialog(
        query: query,
        otherServers: otherServers,
        zh: zh,
        onSelect: (sourceId, item) {
          Navigator.pop(ctx);
          Navigator.of(context).push<void>(MaterialPageRoute<void>(
            builder: (_) => MediaDetailScreen(
              sourceId: sourceId,
              item: item,
            ),
          ));
        },
      ),
    );
  }

  Widget _actionIcon({
    required IconData icon,
    required bool active,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    final radius = BorderRadius.circular(LexinemaColors.isClassic ? 8 : 19);
    return Tooltip(
      message: tooltip,
      child: GlassSurface(
        borderRadius: radius,
        color: active
            ? LexinemaColors.accent.withValues(alpha: 0.20)
            : LexinemaColors.glassSurface,
        borderColor: active
            ? LexinemaColors.accent.withValues(alpha: 0.55)
            : LexinemaColors.glassBorder,
        showShadow: LexinemaColors.isLiquidGlass,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: _toggling ? null : onTap,
            borderRadius: radius,
            child: SizedBox(
              width: 38,
              height: 38,
              child: Icon(
                icon,
                size: 18,
                color:
                    active ? LexinemaColors.accent : LexinemaColors.textPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---------- 剧集分区（Infuse 16:9 横版画廊） ----------

  List<Widget> _episodesSection() {
    final seasons = _seasonNumbers(_episodes);
    final eps = _visibleEpisodes;
    final primary = _primaryEpisode;
    final zh = S.locale.languageCode == 'zh';

    return [
      if (seasons.length > 1)
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 12, 0, 8),
          child: _seasonChips(seasons),
        )
      else
        const SizedBox(height: 10),
      if (eps.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 0, 24, 10),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // 1.3.0：可展开整季选集面板按钮 + 跳到第一集/最后一集按钮
              OutlinedButton.icon(
                onPressed: () =>
                    setState(() => _episodesExpanded = !_episodesExpanded),
                style: OutlinedButton.styleFrom(
                  foregroundColor: LexinemaColors.textPrimary,
                  backgroundColor: LexinemaColors.isClassic
                      ? Colors.transparent
                      : LexinemaColors.glassSurface,
                  side: BorderSide(color: LexinemaColors.glassBorder),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  visualDensity: VisualDensity.compact,
                  shape: RoundedRectangleBorder(
                      borderRadius:
                          BorderRadius.circular(LexinemaColors.controlRadius)),
                ),
                icon: Icon(
                  _episodesExpanded
                      ? Icons.unfold_less_rounded
                      : Icons.grid_view_rounded,
                  size: 15,
                ),
                label: Text(
                  _episodesExpanded
                      ? (zh ? '收起整季选集' : 'Collapse season')
                      : (zh
                          ? '全部 ${eps.length} 集'
                          : 'All ${eps.length} episodes'),
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              if (eps.length > 1) ...[
                TextButton(
                  onPressed: () => _play(eps.first),
                  style: TextButton.styleFrom(
                    foregroundColor: LexinemaColors.textSecondary,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    visualDensity: VisualDensity.compact,
                  ),
                  child: Text(
                    zh ? '跳到第 1 集' : 'First episode',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                TextButton(
                  onPressed: () => _play(eps.last),
                  style: TextButton.styleFrom(
                    foregroundColor: LexinemaColors.textSecondary,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    visualDensity: VisualDensity.compact,
                  ),
                  child: Text(
                    zh ? '跳到最后一集' : 'Last episode',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ],
          ),
        ),
      if (eps.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 28),
          child: Center(
            child: Text(
              S.noEpisodes,
              style:
                  TextStyle(fontSize: 13, color: LexinemaColors.textSecondary),
            ),
          ),
        )
      else if (_episodesExpanded)
        // 1.3.0 / 1.3.1 整季展开选集面板：当前集高亮边框留足内边距，不压住标题和时长。
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 2, 28, 8),
          child: LayoutBuilder(
            builder: (context, constraints) {
              const spacing = 12.0;
              final cols = (constraints.maxWidth / 250).floor().clamp(1, 5);
              final tileWidth =
                  (constraints.maxWidth - spacing * (cols - 1)) / cols;
              return Wrap(
                spacing: spacing,
                runSpacing: 12,
                children: [
                  for (final ep in eps)
                    _buildExpandedEpisodeTile(
                      ep: ep,
                      width: tileWidth,
                      isCurrent: primary?.id == ep.id,
                    ),
                ],
              );
            },
          ),
        )
      else
        InfuseShelf(
          key: ValueKey('episodes-season-$_selectedSeason'),
          title: '',
          showHeader: false,
          height: 190,
          itemSpacing: 14,
          itemCount: eps.length,
          itemBuilder: (context, i) {
            final ep = eps[i];
            final seriesBackdrop = (_detail?.backdropUrls.isNotEmpty ?? false)
                ? _detail!.backdropUrls.first
                : null;
            final primaryImg = ep.stillUrl ?? seriesBackdrop ?? ep.posterUrl;
            final fallbackImg = ep.stillUrl != null
                ? (seriesBackdrop ?? ep.posterUrl)
                : (seriesBackdrop != null ? ep.posterUrl : null);
            return InfuseLandscapeCard(
              width: 240,
              title: _episodeTitle(ep),
              badge: _episodeLabel(ep),
              remainingText: _runtime(ep.runTimeTicks),
              progress: _progress(ep),
              played: ep.played,
              imageUrl: primaryImg,
              fallbackImageUrl: fallbackImg,
              imageBuilder: widget.coverBuilder,
              onTap: () => _play(ep),
            );
          },
        ),
    ];
  }

  /// 整季选集面板单集卡片（1.3.1：高亮边框包裹外容器并留足内边距，绝不遮挡标题与时长）。
  Widget _buildExpandedEpisodeTile({
    required CatalogItem ep,
    required double width,
    required bool isCurrent,
  }) {
    final runtime = _runtime(ep.runTimeTicks);
    final progress = _progress(ep);
    final code = _episodeLabel(ep);
    final tileRadius = LexinemaColors.controlRadius + 1;
    return SizedBox(
      width: width,
      child: Material(
        color: isCurrent
            ? LexinemaColors.accent.withValues(alpha: 0.14)
            : (LexinemaColors.isClassic
                ? LexinemaColors.card
                : LexinemaColors.styledSettingsCard),
        borderRadius: BorderRadius.circular(tileRadius),
        child: InkWell(
          borderRadius: BorderRadius.circular(tileRadius),
          onTap: () => _play(ep),
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(
              gradient: isCurrent ? null : LexinemaColors.liquidSpecularGradient,
              borderRadius: BorderRadius.circular(tileRadius),
              border: Border.all(
                color: isCurrent
                    ? LexinemaColors.accent
                    : LexinemaColors.glassBorder,
                width: isCurrent ? 1.8 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    if (code.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: isCurrent
                              ? LexinemaColors.accent
                              : LexinemaColors.divider,
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          code,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: isCurrent
                                ? Colors.white
                                : LexinemaColors.textPrimary,
                          ),
                        ),
                      ),
                    const Spacer(),
                    if (runtime.isNotEmpty)
                      Text(
                        runtime,
                        style: TextStyle(
                          fontSize: 11,
                          color: LexinemaColors.textSecondary,
                        ),
                      ),
                    if (ep.played) ...[
                      const SizedBox(width: 5),
                      Icon(Icons.check_circle_rounded,
                          size: 14, color: LexinemaColors.accent),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  _episodeTitle(ep),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: LexinemaColors.textPrimary,
                  ),
                ),
                if (progress != null && progress > 0) ...[
                  const SizedBox(height: 7),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 3,
                      backgroundColor: LexinemaColors.divider,
                      valueColor:
                          AlwaysStoppedAnimation<Color>(LexinemaColors.accent),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _seasonChips(List<int> seasons) {
    return SizedBox(
      height: 34,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 28),
        itemCount: seasons.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final season = seasons[i];
          final selected = season == _selectedSeason;
          return Material(
            color: selected
                ? LexinemaColors.accent
                : LexinemaColors.card.withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(17),
            child: InkWell(
              borderRadius: BorderRadius.circular(17),
              onTap: () => setState(() => _selectedSeason = season),
              child: Container(
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 15),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(17),
                  border: Border.all(
                    color: selected
                        ? LexinemaColors.accent
                        : LexinemaColors.divider,
                  ),
                ),
                child: Text(
                  season == 0
                      ? (S.locale.languageCode == 'zh' ? '特别篇' : 'Specials')
                      : S.seasonTitle('$season'),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected
                        ? Colors.white
                        : LexinemaColors.textSecondary,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ---------- 简介 / 演员 / 更多类似 ----------

  String get _overviewText =>
      (_detail?.item.overview ?? _item.overview ?? '').trim();

  Widget _overviewSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 16, 28, 8),
          child: Text(
            S.overviewSection,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.2,
              color: LexinemaColors.textPrimary,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Text(
              _overviewText,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.6,
                color: LexinemaColors.textSecondary,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _castSection() {
    final people = _detail!.people;
    return InfuseShelf(
      title: S.castSection,
      height: 126,
      itemSpacing: 16,
      itemCount: people.length,
      itemBuilder: (context, i) {
        final person = people[i];
        return _InfusePersonCard(
          person: person,
          coverBuilder: widget.coverBuilder,
          onTap: () {
            final handler = widget.onOpenPerson ?? _openPersonScreen;
            handler(context, person);
          },
        );
      },
    );
  }

  void _openPersonScreen(BuildContext context, CatalogPerson person) {
    Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) =>
          PersonDetailScreen(sourceId: widget.sourceId, person: person),
    ));
  }

  Widget _similarSection() {
    return InfuseShelf(
      title: S.similarSection,
      height: 218,
      itemSpacing: 14,
      itemCount: _similar.length,
      itemBuilder: (context, i) {
        final item = _similar[i];
        return _InfuseSimilarCard(
          item: item,
          coverBuilder: widget.coverBuilder,
          onTap: () {
            Navigator.of(context).push<void>(MaterialPageRoute<void>(
              builder: (_) => MediaDetailScreen(
                sourceId: widget.sourceId,
                item: item,
              ),
            ));
          },
        );
      },
    );
  }

  /// 剧集标题在目录里是 `Series · SxxExx Name` 或 `SxxExx Name`；
  /// 徽章已有代号，这里去掉重复前缀，避免标题为空时回退到集数文案。
  static String _episodeTitle(CatalogItem e) {
    final code = _episodeLabel(e);
    var title = e.title.trim();
    if (code.isNotEmpty) {
      final marker = ' · $code';
      final index = title.indexOf(marker);
      if (index >= 0) {
        title = title.substring(index + marker.length).trim();
      } else if (title.startsWith(code)) {
        title = title.substring(code.length).trim();
      }
    }
    if (title.isEmpty && e.episodeNumber != null) {
      return S.locale.languageCode == 'zh'
          ? '第 ${e.episodeNumber} 集'
          : 'Episode ${e.episodeNumber}';
    }
    return title.isEmpty ? e.title : title;
  }

  static String _episodeLabel(CatalogItem e) {
    final season = e.seasonNumber;
    final number = e.episodeNumber;
    if (season != null && number != null) {
      return 'S${season.toString().padLeft(2, '0')}'
          'E${number.toString().padLeft(2, '0')}';
    }
    if (number != null) return 'E${number.toString().padLeft(2, '0')}';
    return '';
  }

  static String _runtime(int? ticks) {
    if (ticks == null || ticks <= 0) return '';
    final minutes = (ticks / 600000000).round();
    if (minutes >= 60) {
      final h = minutes ~/ 60;
      final m = minutes % 60;
      return m == 0 ? S.hoursDuration('$h') : S.hoursMinutesDuration('$h', '$m');
    }
    return S.minutesDuration('$minutes');
  }

  static double? _progress(CatalogItem e) {
    final position = e.positionTicks ?? 0;
    final total = e.runTimeTicks ?? 0;
    if (position <= 0 || total <= 0) return null;
    return (position / total).clamp(0.0, 1.0);
  }
}

/// Infuse 风格圆形演职人员卡片（悬停轻缩放 + 主题色描边）。
class _InfusePersonCard extends StatefulWidget {
  const _InfusePersonCard({
    required this.person,
    required this.onTap,
    this.coverBuilder,
  });

  final CatalogPerson person;
  final VoidCallback onTap;
  final Widget Function(BuildContext context, String url)? coverBuilder;

  @override
  State<_InfusePersonCard> createState() => _InfusePersonCardState();
}

class _InfusePersonCardState extends State<_InfusePersonCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final person = widget.person;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: 74,
          child: Column(
            children: [
              // 1.3.0：演职人员头像改为圆角方形，一屏能展示更多演员。
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                width: 68,
                height: 68,
                padding: const EdgeInsets.all(1.5),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(
                    color: _hovered
                        ? LexinemaColors.accent
                        : LexinemaColors.divider,
                    width: _hovered ? 1.8 : 1,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(11),
                  child: person.imageUrl == null
                      ? ColoredBox(
                          color: LexinemaColors.card,
                          child: Icon(Icons.person_outline,
                              size: 26, color: LexinemaColors.textSecondary),
                        )
                      : (widget.coverBuilder?.call(context, person.imageUrl!) ??
                          CachedRemoteImage(
                              url: person.imageUrl!,
                              maxWidth: 200,
                              fit: BoxFit.cover)),
                ),
              ),
              const SizedBox(height: 7),
              Text(
                person.name,
                maxLines: 1,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: LexinemaColors.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                person.role ?? person.typeLabel,
                maxLines: 1,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  color: LexinemaColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Infuse 风格「更多类似」2:3 悬停缩放海报卡。
class _InfuseSimilarCard extends StatefulWidget {
  const _InfuseSimilarCard({
    required this.item,
    required this.onTap,
    this.coverBuilder,
  });

  final CatalogItem item;
  final VoidCallback onTap;
  final Widget Function(BuildContext context, String url)? coverBuilder;

  @override
  State<_InfuseSimilarCard> createState() => _InfuseSimilarCardState();
}

class _InfuseSimilarCardState extends State<_InfuseSimilarCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: 114,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                width: 114,
                height: 164,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: _hovered
                        ? LexinemaColors.accent.withValues(alpha: 0.65)
                        : LexinemaColors.divider,
                    width: _hovered ? 1.5 : 1,
                  ),
                  boxShadow: _hovered
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: LexinemaColors.isLight ? 0.16 : 0.44,
                            ),
                            blurRadius: 14,
                            offset: const Offset(0, 6),
                          ),
                        ]
                      : const [],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(9),
                  child: AnimatedScale(
                    scale: _hovered ? 1.04 : 1.0,
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    child: item.posterUrl == null
                        ? ColoredBox(
                            color: LexinemaColors.card,
                            child: Icon(Icons.movie_outlined,
                                size: 30, color: LexinemaColors.textSecondary),
                          )
                        : (widget.coverBuilder?.call(context, item.posterUrl!) ??
                            CachedRemoteImage(
                                url: item.posterUrl!,
                                fit: BoxFit.cover,
                                maxWidth: 480)),
                  ),
                ),
              ),
              const SizedBox(height: 7),
              Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  height: 1.25,
                  color: LexinemaColors.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 1.2.2：「搜索其他版本」对话框 —— 并发检索其余媒体服务器上的同名影片/剧集。
class _OtherVersionsDialog extends StatefulWidget {
  const _OtherVersionsDialog({
    required this.query,
    required this.otherServers,
    required this.zh,
    required this.onSelect,
  });

  final String query;
  final List<SourceConfig> otherServers;
  final bool zh;
  final void Function(String sourceId, CatalogItem item) onSelect;

  @override
  State<_OtherVersionsDialog> createState() => _OtherVersionsDialogState();
}

class _OtherVersionsDialogState extends State<_OtherVersionsDialog> {
  bool _loading = true;
  final List<({SourceConfig server, CatalogItem item})> _hits = [];

  @override
  void initState() {
    super.initState();
    _search();
  }

  Future<void> _search() async {
    if (widget.otherServers.isEmpty) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final app = context.read<AppState>();
    await Future.wait([
      for (final server in widget.otherServers)
        () async {
          try {
            final src = app.sourceInstance(server.id);
            if (src is! JellyfinEmbySource) return;
            await app.loginSource(server.id);
            final results =
                await app.catalogService.search(src, widget.query);
            for (final item in results) {
              if (item.type == 'Movie' || item.type == 'Series') {
                _hits.add((server: server, item: item));
              }
            }
          } catch (_) {}
        }(),
    ]);
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final zh = widget.zh;
    return AlertDialog(
      title: Text(zh ? '搜索其他版本' : 'Search other versions'),
      content: SizedBox(
        width: 440,
        height: 320,
        child: widget.otherServers.isEmpty
            ? Center(
                child: Text(
                  zh
                      ? '还没有添加其他媒体服务器。'
                      : 'No other media servers configured.',
                  style: TextStyle(color: LexinemaColors.textSecondary),
                ),
              )
            : _loading
                ? const Center(
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : _hits.isEmpty
                    ? Center(
                        child: Text(
                          zh
                              ? '未在其他服务器上找到「${widget.query}」。'
                              : 'No matches for "${widget.query}" on other servers.',
                          style: TextStyle(color: LexinemaColors.textSecondary),
                        ),
                      )
                    : ListView.separated(
                        itemCount: _hits.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final hit = _hits[i];
                          final meta = [
                            hit.server.name,
                            if (hit.item.year != null) '${hit.item.year}',
                            if (hit.item.mediaVersions.isNotEmpty &&
                                hit.item.mediaVersions.first.specLabel
                                    .isNotEmpty)
                              hit.item.mediaVersions.first.specLabel,
                          ].join(' · ');
                          return ListTile(
                            leading: Icon(
                              hit.item.isSeries
                                  ? Icons.tv_rounded
                                  : Icons.movie_outlined,
                              size: 20,
                            ),
                            title: Text(
                              hit.item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              meta,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: LexinemaColors.textSecondary,
                              ),
                            ),
                            trailing: const Icon(Icons.chevron_right, size: 18),
                            onTap: () =>
                                widget.onSelect(hit.server.id, hit.item),
                          );
                        },
                      ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(S.cancel),
        ),
      ],
    );
  }
}
