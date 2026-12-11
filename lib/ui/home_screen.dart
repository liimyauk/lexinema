import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../models/queue_item.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'app_shell.dart';
import 'player_screen.dart';
import 'widgets/infuse_widgets.dart';

/// Infuse 风格本地首页：顶部沉浸式 Hero 剧照轮播 + 16:9 横版「继续观看」+
/// 2:3 竖版「最近添加 / 收藏」海报行。
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.collapsed = false});

  /// 侧栏收起时，内容区左上显示当前页标题。
  final bool collapsed;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  Future<void> _playItem(QueueItem item) async {
    final app = context.read<AppState>();
    final queue = await app.playbackQueueFor(item);
    if (queue.isEmpty) return;
    app.playNow(queue);
    if (mounted) openPlayerScreen(context);
  }

  List<InfuseHeroSlide> _buildHeroSlides(
    List<QueueItem> resume,
    List<QueueItem> recent,
  ) {
    final pool = <QueueItem>[];
    final seen = <String>{};
    for (final it in [...resume, ...recent]) {
      if (seen.add(it.key)) pool.add(it);
      if (pool.length >= 5) break;
    }
    final isZh = S.locale.languageCode == 'zh';
    return [
      for (final it in pool)
        InfuseHeroSlide(
          title: it.title,
          imageUrl: it.posterUrl,
          subtitle: _subtitleOf(it),
          overview: it.overview,
          badges: [
            if (it.year != null && it.year! > 0) '${it.year}',
            if (it.seasonNumber != null && it.episodeNumber != null)
              'S${it.seasonNumber.toString().padLeft(2, '0')}E${it.episodeNumber.toString().padLeft(2, '0')}',
          ],
          playLabel: (it.startPosition != null &&
                  it.startPosition! > Duration.zero)
              ? (isZh ? '继续播放' : 'Resume')
              : S.play,
          onPlay: () => _playItem(it),
        ),
    ];
  }

  static String? _subtitleOf(QueueItem it) {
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

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final resume = app.libraryItems(watching: true);
    final recent = app.libraryItems();
    final favorites = app.favoritesList();
    final heroSlides = _buildHeroSlides(resume, recent);

    return Column(
      children: [
        if (widget.collapsed)
          const Padding(
            padding: EdgeInsets.fromLTRB(28, 14, 20, 2),
            child: Align(
              alignment: Alignment.centerLeft,
              child: _HomeTitle(),
            ),
          )
        else
          const SizedBox(height: 10),
        Expanded(
          child: resume.isEmpty && recent.isEmpty && favorites.isEmpty
              ? EmptyHint(
                  text: S.emptyVideos,
                  icon: Icons.movie_creation_outlined,
                )
              : ListView(
                  padding: const EdgeInsets.only(bottom: 32),
                  children: [
                    if (heroSlides.isNotEmpty)
                      InfuseHeroBanner(slides: heroSlides),
                    if (resume.isNotEmpty)
                      InfuseShelf(
                        title: S.tabContinue,
                        height: 204,
                        itemCount: resume.length,
                        itemBuilder: (context, i) {
                          final it = resume[i];
                          return InfuseLandscapeCard(
                            title: it.title,
                            subtitle: _subtitleOf(it),
                            badge: it.seasonNumber != null &&
                                    it.episodeNumber != null
                                ? 'S${it.seasonNumber.toString().padLeft(2, '0')}E${it.episodeNumber.toString().padLeft(2, '0')}'
                                : null,
                            imageUrl: it.posterUrl,
                            onTap: () => _playItem(it),
                          );
                        },
                      ),
                    if (recent.isNotEmpty)
                      InfuseShelf(
                        title: S.tabRecent,
                        height: 224,
                        itemCount: recent.length,
                        itemBuilder: (context, i) => SizedBox(
                          width: 128,
                          child: PosterCard(item: recent[i]),
                        ),
                      ),
                    if (favorites.isNotEmpty)
                      InfuseShelf(
                        title: S.favorites,
                        height: 224,
                        itemCount: favorites.length,
                        itemBuilder: (context, i) => SizedBox(
                          width: 128,
                          child: PosterCard(item: favorites[i]),
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _HomeTitle extends StatelessWidget {
  const _HomeTitle();

  @override
  Widget build(BuildContext context) {
    return Text(
      S.home,
      style: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w700,
        color: LexinemaColors.textPrimary,
      ),
    );
  }
}
