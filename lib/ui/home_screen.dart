import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/queue_item.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import '../l10n/app_strings.dart';
import 'app_shell.dart';

/// 本地首页（P17，G1：原版固定导航含「首页」页签，进入服务器前它是
/// 落地页——本地「继续观看 / 最近添加 / 收藏」横滑栏目；服务器分支打开后
/// 由 [ServerHomeScreen] 接管同页内容）。
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.collapsed = false});

  /// 侧栏收起时，内容区左上显示当前页标题（与视频页同规）。
  final bool collapsed;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final resume = app.libraryItems(watching: true);
    final recent = app.libraryItems(); // 已按 added_at DESC 排序
    final favorites = app.favoritesList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 12, 20, 0),
          child: SizedBox(
            height: 40,
            child: Stack(
              children: [
                if (widget.collapsed)
                  const Positioned(
                    left: 18,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: _HomeTitle(),
                    ),
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          child: resume.isEmpty && recent.isEmpty && favorites.isEmpty
              ? EmptyHint(text: S.emptyVideos)
              : ListView(
                  padding: const EdgeInsets.only(bottom: 24),
                  children: [
                    _queueSection(S.tabContinue, resume),
                    _queueSection(S.tabRecent, recent),
                    _queueSection(S.favorites, favorites),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _queueSection(String title, List<QueueItem> items) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 16, 20, 8),
          child: Text(title,
              style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: LexinemaColors.textPrimary)),
        ),
        SizedBox(
          height: 210,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            scrollDirection: Axis.horizontal,
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, i) => SizedBox(
              width: 122,
              child: PosterCard(item: items[i]),
            ),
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
    return Text(S.home,
        style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: LexinemaColors.textPrimary));
  }
}
