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

/// 媒体详情页 —— 对应原版 `screens/library/media_detail_screen.dart` +
/// `remote_media_detail_screen.dart`（服务端条目）。
///
/// 承载三类条目：
/// * **Movie**：头部（封面/年份/评分/类型/简介）+ 播放动作（恢复播放/从头播放）+
///   收藏/已看 + 演职人员（`People[]`，点头像进人物页）+ 更多类似
///   （`/Items/{id}/Similar`）；
/// * **Series/Season**：头部 + 按季分组剧集列表（`catalogEpisodes`）+ 演职人员 +
///   更多类似；
/// * 数据端点见 `JellyfinApiGateway.itemDetail/similar`（契约前缀 `/Users/`、
///   `/Items/`，真机 Emby 10.0.0.6 实测 200）。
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

  MediaSource? get _source => context.read<AppState>().sourceInstance(widget.sourceId);

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final folder = _item.isFolder;
    final detailFuture = _loadDetail();
    final episodesFuture = folder ? _loadEpisodes() : Future.value(const <CatalogItem>[]);
    try {
      final results = await Future.wait([detailFuture, episodesFuture]);
      if (!mounted) return;
      _detail = results[0] as CatalogItemDetail?;
      final episodes = results[1] as List<CatalogItem>;
      if (_detail != null) _item = _detail!.item;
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
    final loader =
        widget.episodesLoader ?? _loadEpisodesFromSource;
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
        ((item) async => await _source?.similarItems(item.id) ?? const <CatalogItem>[]);
    return loader(_item);
  }

  static List<int> _seasonNumbers(List<CatalogItem> episodes) {
    final set = <int>{};
    for (final e in episodes) {
      final n = e.seasonNumber;
      if (n != null) set.add(n);
    }
    final out = set.toList()..sort();
    return out;
  }

  List<CatalogItem> get _visibleEpisodes {
    final season = _selectedSeason;
    if (season == null) return _episodes;
    return _episodes.where((e) => e.seasonNumber == season).toList();
  }

  // ---------- 播放 ----------

  Future<void> _playMovie(CatalogItem item, {required bool resume}) async {
    if (widget.onPlayMovie != null) {
      await widget.onPlayMovie!(item, resume);
      return;
    }
    final app = context.read<AppState>();
    final qi = await app.makeQueueItem(
      key: '${widget.sourceId}:${item.id}',
      title: item.title,
      target: StreamTarget(url: item.streamRef, headers: item.headers),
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
        posterUrl: e.posterUrl,
        sourceId: widget.sourceId,
        remoteItemId: e.id,
        // 只对被点的那集续播；队列其余集从 0 开始。
        startPosition: e.id == episode.id ? _ticksToDuration(e.positionTicks) : null,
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
      body: SafeArea(
        child: Column(
          children: [
            _topBar(),
            Expanded(child: _body()),
          ],
        ),
      ),
    );
  }

  Widget _topBar() {
    return SizedBox(
      height: 56,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 20, 0),
        child: Row(
          children: [
            IconButton(
              tooltip: S.back,
              onPressed: () => Navigator.of(context).maybePop(),
              icon: Icon(Icons.arrow_back,
                  size: 20, color: LexinemaColors.textPrimary),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                _item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: LexinemaColors.textPrimary),
              ),
            ),
          ],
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
            Text(_error!,
                style: TextStyle(
                    fontSize: 13, color: LexinemaColors.textSecondary)),
            const SizedBox(height: 10),
            TextButton(onPressed: _load, child: Text(S.retry)),
          ],
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 32),
      children: [
        _header(),
        _actions(),
        if (_item.isFolder) ..._episodesSection(),
        if (_overviewText.isNotEmpty) _overviewSection(),
        if (_detail?.people.isNotEmpty ?? false) _castSection(),
        if (_similar.isNotEmpty) _similarSection(),
      ],
    );
  }

  Widget _header() {
    final item = _item;
    final backdrops = _detail?.backdropUrls ?? const <String>[];
    final heroUrl =
        backdrops.isNotEmpty ? backdrops.first : item.posterUrl;
    final blurHero = backdrops.isEmpty;
    final bg = LexinemaColors.background;
    final pills = _metaPills();

    return Stack(
      children: [
        if (heroUrl != null)
          Positioned.fill(
            child: ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  widget.coverBuilder?.call(context, heroUrl) ??
                      CachedRemoteImage(url: heroUrl, fit: BoxFit.cover),
                  if (blurHero)
                    BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                      child: const SizedBox.expand(),
                    ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: const [0.0, 0.55, 1.0],
                        colors: [
                          bg.withValues(alpha: LexinemaColors.isLight ? 0.58 : 0.42),
                          bg.withValues(alpha: LexinemaColors.isLight ? 0.86 : 0.78),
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
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Container(
                width: 132,
                height: 192,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: LexinemaColors.divider),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: LexinemaColors.isLight ? 0.16 : 0.45,
                      ),
                      blurRadius: 20,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(9.5),
                  child: item.posterUrl == null
                      ? ColoredBox(
                          color: LexinemaColors.card,
                          child: Icon(Icons.movie_outlined,
                              size: 36, color: LexinemaColors.textSecondary),
                        )
                      : (widget.coverBuilder?.call(context, item.posterUrl!) ??
                          CachedRemoteImage(url: item.posterUrl!)),
                ),
              ),
              const SizedBox(width: 20),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      item.title,
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                        color: LexinemaColors.textPrimary,
                      ),
                    ),
                    if (pills.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: pills,
                      ),
                    ],
                    if (_item.isFolder) ...[
                      const SizedBox(height: 8),
                      Text(
                        S.episodesCount('${_episodes.length}'),
                        style: TextStyle(
                          fontSize: 12.5,
                          color: LexinemaColors.textSecondary,
                        ),
                      ),
                    ],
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
    }
    return pills;
  }

  Widget _metaBadge(String label, {IconData? icon, Color? iconColor}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: LexinemaColors.card.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: LexinemaColors.divider),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: iconColor ?? LexinemaColors.textSecondary),
            const SizedBox(width: 3),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              color: LexinemaColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }


  Widget _actions() {
    final hasResume = _item.hasResume;
    final playable = !_item.isFolder;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
      child: Row(
        children: [
          if (playable) ...[
            FilledButton(
              onPressed: () => _playMovie(_item, resume: hasResume),
              style: FilledButton.styleFrom(
                backgroundColor: LexinemaColors.accent,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.play_arrow, size: 18),
                  const SizedBox(width: 4),
                  Text(hasResume ? S.resumePlayback : S.play),
                ],
              ),
            ),
            if (hasResume) ...[
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: () => _playMovie(_item, resume: false),
                style: OutlinedButton.styleFrom(
                  foregroundColor: LexinemaColors.textPrimary,
                  side: BorderSide(color: LexinemaColors.textSecondary.withValues(alpha: 0.3)),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                ),
                child: Text(S.playFromStart),
              ),
            ],
          ],
          const Spacer(),
          _actionIcon(
            icon: _item.favorite ? Icons.favorite : Icons.favorite_border,
            active: _item.favorite,
            tooltip: _item.favorite ? S.unfavoriteAction : S.favoriteAction,
            onTap: _toggleFavorite,
          ),
          const SizedBox(width: 6),
          _actionIcon(
            icon: _item.played ? Icons.check_circle : Icons.check_circle_outline,
            active: _item.played,
            tooltip: _item.played ? S.unwatchedAction : S.markWatched,
            onTap: _togglePlayed,
          ),
        ],
      ),
    );
  }

  Widget _actionIcon({
    required IconData icon,
    required bool active,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: _toggling ? null : onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: LexinemaColors.card,
            shape: BoxShape.circle,
          ),
          child: Icon(icon,
              size: 18,
              color: active ? LexinemaColors.accent : LexinemaColors.textPrimary),
        ),
      ),
    );
  }

  // ---------- 剧集分区（Series/Season） ----------

  List<Widget> _episodesSection() {
    return [
      if (_seasonNumbers(_episodes).length > 1) _seasonChips(),
      const SizedBox(height: 4),
      _visibleEpisodes.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Text(
                  S.noEpisodes,
                  style: TextStyle(
                      fontSize: 13, color: LexinemaColors.textSecondary),
                ),
              ),
            )
          : ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              itemCount: _visibleEpisodes.length,
              separatorBuilder: (_, __) => Divider(
                  height: 1, thickness: 1, color: LexinemaColors.divider),
              itemBuilder: (context, i) => _episodeRow(_visibleEpisodes[i]),
            ),
    ];
  }

  Widget _seasonChips() {
    final seasons = _seasonNumbers(_episodes);
    return SizedBox(
      height: 34,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        itemCount: seasons.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final season = seasons[i];
          final selected = season == _selectedSeason;
          return InkWell(
            borderRadius: BorderRadius.circular(15),
            onTap: () => setState(() => _selectedSeason = season),
            child: Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: selected ? LexinemaColors.tabSelected : Colors.transparent,
                borderRadius: BorderRadius.circular(15),
              ),
              child: Text(
                S.seasonTitle('$season'),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected
                      ? LexinemaColors.textPrimary
                      : LexinemaColors.textSecondary,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _episodeRow(CatalogItem episode) {
    final progress = _progress(episode);
    final number = _episodeLabel(episode);
    return InkWell(
      onTap: () => _play(episode),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        child: Row(
          children: [
            SizedBox(
              width: 62,
              child: Text(
                number,
                style: TextStyle(
                    fontSize: 11.5, color: LexinemaColors.textSecondary),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _episodeTitle(episode),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13.5, color: LexinemaColors.textPrimary),
                  ),
                  if (progress != null) ...[
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 3,
                        backgroundColor: Colors.white12,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 12),
            Text(
              _runtime(episode.runTimeTicks),
              style: TextStyle(
                  fontSize: 11, color: LexinemaColors.textSecondary),
            ),
            if (episode.played) ...[
              const SizedBox(width: 8),
              Icon(Icons.check_circle,
                  size: 15, color: LexinemaColors.textSecondary),
            ],
          ],
        ),
      ),
    );
  }

  // ---------- 简介 / 演员 / 更多类似 ----------

  String get _overviewText =>
      (_detail?.item.overview ?? _item.overview ?? '').trim();

  Widget _sectionHeader(String title) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 10),
        child: Text(
          title,
          style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: LexinemaColors.textPrimary),
        ),
      );

  Widget _overviewSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader(S.overviewSection),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
          child: Text(
            _overviewText,
            style: TextStyle(
                fontSize: 12.5,
                height: 1.5,
                color: LexinemaColors.textSecondary),
          ),
        ),
      ],
    );
  }

  Widget _castSection() {
    final people = _detail!.people;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader(S.castSection),
        SizedBox(
          height: 132,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            itemCount: people.length,
            separatorBuilder: (_, __) => const SizedBox(width: 14),
            itemBuilder: (context, i) => _personTile(people[i]),
          ),
        ),
      ],
    );
  }

  Widget _personTile(CatalogPerson person) {
    void open() {
      final handler =
          widget.onOpenPerson ?? _openPersonScreen;
      handler(context, person);
    }

    return InkWell(
      onTap: open,
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 72,
        child: Column(
          children: [
            ClipOval(
              child: SizedBox(
                width: 64,
                height: 64,
                child: person.imageUrl == null
                    ? ColoredBox(
                        color: LexinemaColors.card,
                        child: Icon(Icons.person_outline,
                            size: 28, color: LexinemaColors.textSecondary),
                      )
                    : (widget.coverBuilder?.call(context, person.imageUrl!) ??
                        CachedRemoteImage(url: person.imageUrl!)),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              person.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 11.5, color: LexinemaColors.textPrimary),
            ),
            const SizedBox(height: 2),
            Text(
              person.role ?? person.typeLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 10.5, color: LexinemaColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  void _openPersonScreen(BuildContext context, CatalogPerson person) {
    Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => PersonDetailScreen(sourceId: widget.sourceId, person: person),
    ));
  }

  Widget _similarSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader(S.similarSection),
        SizedBox(
          height: 210,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            itemCount: _similar.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, i) => _similarCard(_similar[i]),
          ),
        ),
      ],
    );
  }

  Widget _similarCard(CatalogItem item) {
    void open() {
      Navigator.of(context).push<void>(MaterialPageRoute<void>(
        builder: (_) => MediaDetailScreen(
          sourceId: widget.sourceId,
          item: item,
        ),
      ));
    }

    return InkWell(
      onTap: open,
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 104,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 104,
                height: 148,
                child: item.posterUrl == null
                    ? ColoredBox(
                        color: LexinemaColors.card,
                        child: Icon(Icons.movie_outlined,
                            size: 28, color: LexinemaColors.textSecondary),
                      )
                    : (widget.coverBuilder?.call(context, item.posterUrl!) ??
                        CachedRemoteImage(url: item.posterUrl!)),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              item.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 11.5,
                  height: 1.25,
                  color: LexinemaColors.textPrimary),
            ),
          ],
        ),
      ),
    );
  }

  /// 剧集标题在目录里是 `Series · SxxExx Name`；列表左侧已有代号，
  /// 这里去掉重复的 `Series · SxxExx ` 前缀。
  static String _episodeTitle(CatalogItem e) {
    final code = _episodeLabel(e);
    if (code.isEmpty) return e.title;
    final marker = ' · $code ';
    final index = e.title.indexOf(marker);
    if (index >= 0) return e.title.substring(index + marker.length);
    return e.title;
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
