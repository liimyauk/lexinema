import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_strings.dart';
import '../../learning/vocab_store.dart';
import '../../models/home_layout_config.dart';
import '../../sources/media_source.dart';
import '../../theme/lexinema_colors.dart';
import '../home_aggregator.dart';
import '../vocab_screen.dart';
import 'cached_remote_image.dart';
import 'glass_surface.dart';
import 'infuse_widgets.dart';

/// 范围切换菜单项（全局首页顶栏左侧胶囊）。
class HomeScopeOption {
  const HomeScopeOption({
    required this.id,
    required this.label,
    this.kind,
    this.online = true,
    this.needsReauth = false,
  });

  final String id; // 'all' | 'local' | serverSourceId
  final String label;
  final SourceKind? kind;
  final bool online;
  final bool needsReauth;
}

/// 顶栏中供「自定义弹窗」管理媒体库的服务器组。
class HomeServerLibraryGroup {
  const HomeServerLibraryGroup({
    required this.sourceId,
    required this.sourceName,
    required this.views,
    required this.prefs,
  });

  final String sourceId;
  final String sourceName;
  final List<CatalogView> views;
  final ServerLibraryPrefs prefs;
}

/// `HomeLayoutDialog` 的保存结果。
class HomeLayoutDialogResult {
  const HomeLayoutDialogResult({
    required this.layout,
    required this.libraryPrefs,
  });

  final HomeLayoutConfig layout;
  final Map<String, ServerLibraryPrefs> libraryPrefs;
}

/// 品牌图标（Emby / Jellyfin / Plex / 本地 / 全部）。
Widget buildHomeSourceIcon(SourceKind? kind, {double size = 14}) {
  switch (kind) {
    case SourceKind.emby:
      return Transform.rotate(
        angle: 0.785398,
        child: Container(
          width: size - 1,
          height: size - 1,
          decoration: BoxDecoration(
            color: const Color(0xFF52B54B),
            borderRadius: BorderRadius.circular(3),
          ),
          child: Transform.rotate(
            angle: -0.785398,
            child: Icon(
              Icons.play_arrow_rounded,
              size: size - 4,
              color: Colors.white,
            ),
          ),
        ),
      );
    case SourceKind.jellyfin:
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFFAA5CC3), Color(0xFF00A4DC)],
          ),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Icon(
          Icons.play_arrow_rounded,
          size: size - 3,
          color: Colors.white,
        ),
      );
    case SourceKind.plex:
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: const Color(0xFFE5A00D),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Icon(
          Icons.chevron_right_rounded,
          size: size - 2,
          color: Colors.black,
        ),
      );
    case SourceKind.local:
      return Icon(
        Icons.folder_rounded,
        size: size + 1,
        color: LexinemaColors.accent,
      );
    default:
      return Icon(
        Icons.auto_awesome_mosaic_rounded,
        size: size + 1,
        color: LexinemaColors.accent,
      );
  }
}

/// 悬浮三段式玻璃顶栏：左范围快切 / 锁定服务器名、中胶囊分段、右状态与工具钮。
class HomeTopBar extends StatelessWidget {
  const HomeTopBar({
    super.key,
    required this.activeTab,
    required this.onTabChanged,
    required this.selectedScope,
    required this.scopeOptions,
    required this.onScopeChanged,
    required this.onOpenSearch,
    required this.onOpenLayout,
    required this.onRefresh,
    this.locked = false,
    this.lockedTitle,
    this.lockedKind,
    this.onBackToAll,
    this.issueCount = 0,
    this.needsReauth = false,
    this.issueTooltip,
    this.onIssueTap,
    this.refreshing = false,
  });

  final int activeTab;
  final ValueChanged<int> onTabChanged;
  final String selectedScope;
  final List<HomeScopeOption> scopeOptions;
  final ValueChanged<String> onScopeChanged;
  final VoidCallback onOpenSearch;
  final VoidCallback onOpenLayout;
  final VoidCallback onRefresh;
  final bool locked;
  final String? lockedTitle;
  final SourceKind? lockedKind;
  final VoidCallback? onBackToAll;
  final int issueCount;
  final bool needsReauth;
  final String? issueTooltip;
  final VoidCallback? onIssueTap;
  final bool refreshing;

  @override
  Widget build(BuildContext context) {
    final zh = S.locale.languageCode == 'zh';
    final sigma = LexinemaColors.glassBlurSigma;
    final tabs = [S.home, S.favorites, S.search];
    final currentOption = scopeOptions.firstWhere(
      (o) => o.id == selectedScope,
      orElse: () => HomeScopeOption(
        id: 'all',
        label: zh ? '全部媒体源' : 'All Sources',
      ),
    );

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final narrow = constraints.maxWidth < 580;
            return Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: locked
                            ? _lockedPill(sigma)
                            : _scopeSwitcher(sigma, currentOption, zh),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (narrow)
                  _glassPill(
                    sigma: sigma,
                    child: PopupMenuButton<int>(
                      tooltip: tabs[activeTab],
                      initialValue: activeTab,
                      onSelected: onTabChanged,
                      itemBuilder: (_) => [
                        for (var i = 0; i < tabs.length; i++)
                          CheckedPopupMenuItem<int>(
                            value: i,
                            checked: activeTab == i,
                            child: Text(tabs[i]),
                          ),
                      ],
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 7),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              tabs[activeTab],
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: LexinemaColors.textPrimary,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 16,
                              color: LexinemaColors.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  _glassPill(
                    sigma: sigma,
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var i = 0; i < tabs.length; i++)
                            MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                onTap: () => onTabChanged(i),
                                behavior: HitTestBehavior.opaque,
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  curve: Curves.easeOutCubic,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 16, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: activeTab == i
                                        ? (LexinemaColors.isLight
                                            ? Colors.black
                                                .withValues(alpha: 0.09)
                                            : Colors.white
                                                .withValues(alpha: 0.16))
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(
                                      LexinemaColors.isLiquidGlass
                                          ? 18
                                          : (LexinemaColors.isClassic ? 5 : 10),
                                    ),
                                  ),
                                  child: Text(
                                    tabs[i],
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: activeTab == i
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: LexinemaColors.textPrimary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(width: 8),
                Expanded(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if ((issueCount > 0 || needsReauth) &&
                          onIssueTap != null) ...[
                        Flexible(
                          child: _issuePill(sigma, zh),
                        ),
                        const SizedBox(width: 8),
                      ],
                      if (!narrow) ...[
                        _glassCircleButton(
                          sigma: sigma,
                          tooltip: zh ? '搜索 (⌘K)' : 'Search (⌘K)',
                          icon: Icons.search_rounded,
                          onTap: onOpenSearch,
                        ),
                        const SizedBox(width: 8),
                      ],
                      _glassCircleButton(
                        sigma: sigma,
                        tooltip: zh ? '自定义首页' : 'Customize Home',
                        icon: Icons.tune_rounded,
                        onTap: onOpenLayout,
                      ),
                      const SizedBox(width: 8),
                      _glassCircleButton(
                        sigma: sigma,
                        tooltip: zh ? '刷新 (⌘R)' : 'Refresh (⌘R)',
                        icon: refreshing
                            ? Icons.hourglass_top_rounded
                            : Icons.refresh_rounded,
                        onTap: onRefresh,
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _lockedPill(double sigma) {
    return _glassPill(
      sigma: sigma,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (onBackToAll != null) ...[
              InkWell(
                onTap: onBackToAll,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: Icon(
                    Icons.arrow_back_rounded,
                    size: 15,
                    color: LexinemaColors.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
            ],
            buildHomeSourceIcon(lockedKind, size: 14),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                lockedTitle ?? S.servers,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: LexinemaColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _scopeSwitcher(double sigma, HomeScopeOption current, bool zh) {
    return _glassPill(
      sigma: sigma,
      child: PopupMenuButton<String>(
        tooltip: zh ? '切换媒体源范围' : 'Switch source scope',
        initialValue: selectedScope,
        onSelected: onScopeChanged,
        itemBuilder: (_) => [
          for (final opt in scopeOptions)
            PopupMenuItem<String>(
              value: opt.id,
              child: Row(
                children: [
                  SizedBox(
                    width: 18,
                    child: Center(child: buildHomeSourceIcon(opt.kind, size: 13)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      opt.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: opt.id == selectedScope
                            ? FontWeight.w700
                            : FontWeight.w400,
                        color: LexinemaColors.textPrimary,
                      ),
                    ),
                  ),
                  if (opt.kind != null && opt.kind != SourceKind.local) ...[
                    const SizedBox(width: 8),
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: opt.needsReauth
                            ? Colors.orangeAccent
                            : (opt.online
                                ? const Color(0xFF32D74B)
                                : Colors.redAccent),
                      ),
                    ),
                  ],
                  if (opt.id == selectedScope) ...[
                    const SizedBox(width: 6),
                    Icon(
                      Icons.check_rounded,
                      size: 16,
                      color: LexinemaColors.accent,
                    ),
                  ],
                ],
              ),
            ),
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              buildHomeSourceIcon(current.kind, size: 14),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  current.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: LexinemaColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 16,
                color: LexinemaColors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _issuePill(double sigma, bool zh) {
    final tint = needsReauth ? Colors.orangeAccent : Colors.redAccent;
    final label = needsReauth
        ? S.relogin
        : (zh ? '$issueCount 个源离线' : '$issueCount offline');
    return Tooltip(
      message: issueTooltip ?? label,
      child: _glassPill(
        sigma: sigma,
        child: InkWell(
          borderRadius: BorderRadius.circular(LexinemaColors.pillRadius),
          onTap: onIssueTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  needsReauth
                      ? Icons.key_rounded
                      : Icons.cloud_off_rounded,
                  size: 14,
                  color: tint,
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: tint,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _glassPill({required double sigma, required Widget child}) {
    return GlassSurface(
      sigma: sigma,
      borderRadius: BorderRadius.circular(LexinemaColors.pillRadius),
      child: child,
    );
  }

  Widget _glassCircleButton({
    required double sigma,
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    final radius = BorderRadius.circular(LexinemaColors.isClassic ? 8 : 18);
    return Tooltip(
      message: tooltip,
      child: GlassSurface(
        sigma: sigma,
        borderRadius: radius,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: radius,
            onTap: onTap,
            child: SizedBox(
              width: 36,
              height: 36,
              child: Icon(icon, size: 18, color: LexinemaColors.textPrimary),
            ),
          ),
        ),
      ),
    );
  }
}

/// 根据媒体库类型选取图标。
IconData homeLibraryIcon(String? collectionType) => switch (collectionType) {
      'tvshows' => Icons.tv_rounded,
      'music' => Icons.music_note_rounded,
      'movies' => Icons.movie_rounded,
      'photos' => Icons.photo_library_rounded,
      'books' => Icons.menu_book_rounded,
      'boxsets' => Icons.collections_bookmark_rounded,
      _ => Icons.video_library_rounded,
    };

/// 双形态「我的媒体」库入口：紧凑玻璃胶囊条 / 经典 16:9 封面大卡。
class HomeLibrariesBar extends StatelessWidget {
  const HomeLibrariesBar({
    super.key,
    required this.entries,
    required this.style,
    required this.onTapLibrary,
    this.showSourceName = false,
    this.onManage,
  });

  final List<HomeLibraryEntry> entries;
  final HomeLibraryStyle style;
  final ValueChanged<HomeLibraryEntry> onTapLibrary;
  final bool showSourceName;
  final VoidCallback? onManage;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) return const SizedBox.shrink();
    if (style == HomeLibraryStyle.cards) {
      return InfuseShelf(
        title: S.myMedia,
        height: 136,
        itemCount: entries.length,
        headerTrailing: onManage == null
            ? null
            : IconButton(
                tooltip: S.locale.languageCode == 'zh'
                    ? '管理媒体库'
                    : 'Manage libraries',
                icon: Icon(
                  Icons.tune_rounded,
                  size: 17,
                  color: LexinemaColors.textSecondary,
                ),
                onPressed: onManage,
              ),
        itemBuilder: (context, i) => _HomeLibraryCoverCard(
          entry: entries[i],
          showSourceName: showSourceName,
          onTap: () => onTapLibrary(entries[i]),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 2),
      child: SizedBox(
        height: 44,
        child: Row(
          children: [
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(28, 2, 16, 2),
                scrollDirection: Axis.horizontal,
                itemCount: entries.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, i) => _HomeLibraryChip(
                  entry: entries[i],
                  showSourceName: showSourceName,
                  onTap: () => onTapLibrary(entries[i]),
                ),
              ),
            ),
            if (onManage != null)
              Padding(
                padding: const EdgeInsets.only(right: 22),
                child: Tooltip(
                  message: S.locale.languageCode == 'zh'
                      ? '管理媒体库'
                      : 'Manage libraries',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: onManage,
                    child: Padding(
                      padding: const EdgeInsets.all(7),
                      child: Icon(
                        Icons.tune_rounded,
                        size: 16,
                        color: LexinemaColors.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _HomeLibraryChip extends StatefulWidget {
  const _HomeLibraryChip({
    required this.entry,
    required this.showSourceName,
    required this.onTap,
  });

  final HomeLibraryEntry entry;
  final bool showSourceName;
  final VoidCallback onTap;

  @override
  State<_HomeLibraryChip> createState() => _HomeLibraryChipState();
}

class _HomeLibraryChipState extends State<_HomeLibraryChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final view = widget.entry.view;
    final count = view.childCount;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 13),
          decoration: BoxDecoration(
            color: _hovered
                ? LexinemaColors.accent.withValues(
                    alpha: LexinemaColors.isLight ? 0.14 : 0.22,
                  )
                : (LexinemaColors.isClassic
                    ? LexinemaColors.card
                    : LexinemaColors.styledSettingsCard),
            borderRadius: BorderRadius.circular(LexinemaColors.pillRadius),
            border: Border.all(
              color: _hovered
                  ? LexinemaColors.accent.withValues(alpha: 0.65)
                  : LexinemaColors.glassBorder,
              width: _hovered ? 1.2 : 0.8,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                homeLibraryIcon(view.collectionType),
                size: 15,
                color: _hovered
                    ? LexinemaColors.accent
                    : LexinemaColors.textSecondary,
              ),
              const SizedBox(width: 7),
              Text(
                view.name,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: LexinemaColors.textPrimary,
                ),
              ),
              if (widget.showSourceName) ...[
                const SizedBox(width: 5),
                Text(
                  widget.entry.sourceName,
                  style: TextStyle(
                    fontSize: 11,
                    color: LexinemaColors.textSecondary,
                  ),
                ),
              ],
              if (count != null && count > 0) ...[
                const SizedBox(width: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                  decoration: BoxDecoration(
                    color: LexinemaColors.isLight
                        ? Colors.black.withValues(alpha: 0.06)
                        : Colors.white.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: LexinemaColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _HomeLibraryCoverCard extends StatefulWidget {
  const _HomeLibraryCoverCard({
    required this.entry,
    required this.showSourceName,
    required this.onTap,
  });

  final HomeLibraryEntry entry;
  final bool showSourceName;
  final VoidCallback onTap;

  @override
  State<_HomeLibraryCoverCard> createState() => _HomeLibraryCoverCardState();
}

class _HomeLibraryCoverCardState extends State<_HomeLibraryCoverCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final view = entry.view;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          width: 224,
          decoration: BoxDecoration(
            color: LexinemaColors.card,
            borderRadius: BorderRadius.circular(LexinemaColors.cardRadius),
            border: Border.all(
              color: _hovered
                  ? LexinemaColors.accent.withValues(alpha: 0.6)
                  : LexinemaColors.divider,
              width: _hovered ? 1.5 : 1,
            ),
            boxShadow: _hovered && !LexinemaColors.isClassic
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: LexinemaColors.isLight ? 0.14 : 0.4,
                      ),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ]
                : const [],
          ),
          child: ClipRRect(
            borderRadius:
                BorderRadius.circular(LexinemaColors.cardRadius - 1),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (entry.posterUrl != null)
                  AnimatedScale(
                    scale: _hovered ? 1.04 : 1.0,
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    child: CachedRemoteImage(
                      url: entry.posterUrl!,
                      fit: BoxFit.cover,
                      maxWidth: 480,
                    ),
                  )
                else
                  Center(
                    child: Icon(
                      homeLibraryIcon(view.collectionType),
                      size: 36,
                      color: LexinemaColors.textSecondary,
                    ),
                  ),
                if (widget.showSourceName)
                  Positioned(
                    top: 8,
                    left: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.58),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        entry.sourceName,
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(12, 22, 12, 10),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          Colors.black.withValues(alpha: 0.84),
                        ],
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            view.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        if (view.childCount != null && view.childCount! > 0)
                          Text(
                            '${view.childCount}',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: Colors.white70,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 首次加载时的脉冲骨架屏（无第三方依赖）。
class HomeSkeletonView extends StatefulWidget {
  const HomeSkeletonView({
    super.key,
    this.showHero = true,
    this.topPadding = 0,
  });

  final bool showHero;
  final double topPadding;

  @override
  State<HomeSkeletonView> createState() => _HomeSkeletonViewState();
}

class _HomeSkeletonViewState extends State<HomeSkeletonView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = LexinemaColors.isLight
        ? const Color(0xFFE5E5EA)
        : const Color(0xFF28282D);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final alpha = 0.50 + _controller.value * 0.35;
        final color = base.withValues(alpha: alpha);
        return ListView(
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.only(top: widget.topPadding, bottom: 24),
          children: [
            if (widget.showHero)
              Container(
                height: 360,
                color: color,
              ),
            const SizedBox(height: 16),
            SizedBox(
              height: 38,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 28),
                scrollDirection: Axis.horizontal,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: 5,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, i) => Container(
                  width: 84 + (i % 3) * 18.0,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(19),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 24),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  width: 116,
                  height: 18,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 150,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 28),
                scrollDirection: Axis.horizontal,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: 4,
                separatorBuilder: (_, __) => const SizedBox(width: 14),
                itemBuilder: (_, __) => Container(
                  width: 264,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius:
                        BorderRadius.circular(LexinemaColors.cardRadius),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 26),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  width: 140,
                  height: 18,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 204,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 28),
                scrollDirection: Axis.horizontal,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: 6,
                separatorBuilder: (_, __) => const SizedBox(width: 14),
                itemBuilder: (_, __) => Container(
                  width: 136,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius:
                        BorderRadius.circular(LexinemaColors.cardRadius),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Lexinema 专属轻量学习条（无生词时自动隐藏）。
class HomeLearningStrip extends StatelessWidget {
  const HomeLearningStrip({super.key});

  @override
  Widget build(BuildContext context) {
    final vocab = context.watch<VocabStore>();
    final entries = vocab.entries;
    if (entries.isEmpty) return const SizedBox.shrink();
    final zh = S.locale.languageCode == 'zh';
    final recent = entries.take(6).toList(growable: false);

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 22, 28, 4),
      child: GlassSurface(
        borderRadius: BorderRadius.circular(LexinemaColors.panelRadius),
        color: LexinemaColors.isClassic
            ? LexinemaColors.card
            : LexinemaColors.styledSettingsCard,
        showShadow: false,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: LexinemaColors.accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                Icons.translate_rounded,
                size: 18,
                color: LexinemaColors.accent,
              ),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  zh ? '精听与生词本' : 'Vocabulary',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: LexinemaColors.textPrimary,
                  ),
                ),
                Text(
                  zh ? '已收藏 ${entries.length} 个词' : '${entries.length} saved',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: LexinemaColors.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 16),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final e in recent)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: LexinemaColors.isLight
                                ? Colors.black.withValues(alpha: 0.05)
                                : Colors.white.withValues(alpha: 0.07),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                e.word,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: LexinemaColors.textPrimary,
                                ),
                              ),
                              if (e.translation.isNotEmpty) ...[
                                const SizedBox(width: 5),
                                ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(maxWidth: 96),
                                  child: Text(
                                    e.translation,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: LexinemaColors.textSecondary,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: () {
                Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => Scaffold(
                      backgroundColor: LexinemaColors.background,
                      body: const VocabScreen(
                        collapsed: true,
                        showBackButton: true,
                      ),
                    ),
                  ),
                );
              },
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    zh ? '打开生词本' : 'Open',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                  const SizedBox(width: 2),
                  const Icon(Icons.chevron_right_rounded, size: 16),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 首页布局与媒体库管理弹窗。
class HomeLayoutDialog extends StatefulWidget {
  const HomeLayoutDialog({
    super.key,
    required this.initialLayout,
    this.libraryGroups = const [],
    this.initialTab = 0,
  });

  final HomeLayoutConfig initialLayout;
  final List<HomeServerLibraryGroup> libraryGroups;
  final int initialTab;

  @override
  State<HomeLayoutDialog> createState() => _HomeLayoutDialogState();
}

class _HomeLayoutDialogState extends State<HomeLayoutDialog> {
  late int _tab;
  late HomeHeroSource _heroSource;
  late HomeLibraryStyle _libraryStyle;
  late HomeCardDensity _density;
  late bool _mergeUpNext;
  late bool _groupLatestByLibrary;
  late List<HomeSectionId> _sectionOrder;
  late Set<HomeSectionId> _hiddenSections;

  late String? _selectedSourceId;
  late Map<String, List<CatalogView>> _orderedViews;
  late Map<String, Set<String>> _hiddenViews;

  @override
  void initState() {
    super.initState();
    final l = widget.initialLayout;
    _heroSource = l.heroSource;
    _libraryStyle = l.libraryStyle;
    _density = l.density;
    _mergeUpNext = l.mergeUpNext;
    _groupLatestByLibrary = l.groupLatestByLibrary;
    _sectionOrder = List<HomeSectionId>.of(l.normalizedOrder);
    _hiddenSections = Set<HomeSectionId>.of(l.hiddenSections);

    _orderedViews = {};
    _hiddenViews = {};
    for (final g in widget.libraryGroups) {
      final list = List<CatalogView>.of(g.views);
      if (g.prefs.order.isNotEmpty) {
        list.sort((a, b) {
          final ia = g.prefs.order.indexOf(a.id);
          final ib = g.prefs.order.indexOf(b.id);
          if (ia == -1 && ib == -1) return 0;
          if (ia == -1) return 1;
          if (ib == -1) return -1;
          return ia.compareTo(ib);
        });
      }
      _orderedViews[g.sourceId] = list;
      _hiddenViews[g.sourceId] = Set<String>.of(g.prefs.hidden);
    }
    _selectedSourceId = widget.libraryGroups.isNotEmpty
        ? widget.libraryGroups.first.sourceId
        : null;
    _tab = widget.libraryGroups.isNotEmpty && widget.initialTab == 1 ? 1 : 0;
  }

  void _resetDefaults() {
    setState(() {
      const d = HomeLayoutConfig.defaults;
      _heroSource = d.heroSource;
      _libraryStyle = d.libraryStyle;
      _density = d.density;
      _mergeUpNext = d.mergeUpNext;
      _groupLatestByLibrary = d.groupLatestByLibrary;
      _sectionOrder = List<HomeSectionId>.of(d.normalizedOrder);
      _hiddenSections = {};
    });
  }

  HomeLayoutDialogResult _buildResult() {
    final layout = HomeLayoutConfig(
      heroSource: _heroSource,
      libraryStyle: _libraryStyle,
      density: _density,
      mergeUpNext: _mergeUpNext,
      groupLatestByLibrary: _groupLatestByLibrary,
      sectionOrder: List<HomeSectionId>.unmodifiable(_sectionOrder),
      hiddenSections: Set<HomeSectionId>.unmodifiable(_hiddenSections),
    );
    final prefs = <String, ServerLibraryPrefs>{};
    for (final g in widget.libraryGroups) {
      prefs[g.sourceId] = ServerLibraryPrefs(
        order: [for (final v in _orderedViews[g.sourceId] ?? const []) v.id],
        hidden: Set<String>.of(_hiddenViews[g.sourceId] ?? const {}),
        showLatestByLibrary: _groupLatestByLibrary,
      );
    }
    return HomeLayoutDialogResult(layout: layout, libraryPrefs: prefs);
  }

  @override
  Widget build(BuildContext context) {
    final zh = S.locale.languageCode == 'zh';
    final hasLibTab = widget.libraryGroups.isNotEmpty;

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(22, 18, 22, 10),
      contentPadding: const EdgeInsets.fromLTRB(22, 4, 22, 12),
      title: Row(
        children: [
          Text(
            zh ? '自定义首页' : 'Customize Home',
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
          const Spacer(),
          if (hasLibTab)
            InfuseSegmentedControl(
              labels: [
                zh ? '布局与样式' : 'Layout',
                zh ? '媒体库' : 'Libraries',
              ],
              selectedIndex: _tab,
              onChanged: (i) => setState(() => _tab = i),
            ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: _tab == 0 ? _buildLayoutTab(zh) : _buildLibrariesTab(zh),
      ),
      actions: [
        if (_tab == 0)
          TextButton(
            onPressed: _resetDefaults,
            child: Text(zh ? '恢复默认' : 'Reset'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(S.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_buildResult()),
          child: Text(S.save),
        ),
      ],
    );
  }

  Widget _buildLayoutTab(bool zh) {
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _optionRow<HomeHeroSource>(
            label: zh ? '精选轮播' : 'Hero Banner',
            values: HomeHeroSource.values,
            selected: _heroSource,
            labelOf: (v) => v.label,
            onChanged: (v) => setState(() => _heroSource = v),
          ),
          const SizedBox(height: 10),
          _optionRow<HomeLibraryStyle>(
            label: zh ? '媒体库样式' : 'Libraries',
            values: HomeLibraryStyle.values,
            selected: _libraryStyle,
            labelOf: (v) => v.label,
            onChanged: (v) => setState(() => _libraryStyle = v),
          ),
          const SizedBox(height: 10),
          _optionRow<HomeCardDensity>(
            label: zh ? '卡片密度' : 'Card Density',
            values: HomeCardDensity.values,
            selected: _density,
            labelOf: (v) => v.label,
            onChanged: (v) => setState(() => _density = v),
          ),
          const Divider(height: 22),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(
              zh ? '合并「继续观看」与「接下来」为待看' : 'Merge Continue Watching & Next Up',
              style: const TextStyle(fontSize: 13),
            ),
            value: _mergeUpNext,
            onChanged: (v) => setState(() => _mergeUpNext = v),
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(
              zh ? '按媒体库分行展示最近添加' : 'Group latest items by library',
              style: const TextStyle(fontSize: 13),
            ),
            value: _groupLatestByLibrary,
            onChanged: (v) => setState(() => _groupLatestByLibrary = v),
          ),
          const Divider(height: 20),
          Text(
            zh ? '模块顺序与显隐（拖拽调整）' : 'Section Order & Visibility',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: LexinemaColors.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: ReorderableListView.builder(
              shrinkWrap: true,
              itemCount: _sectionOrder.length,
              onReorderItem: (oldIndex, newIndex) {
                setState(() {
                  final moved = _sectionOrder.removeAt(oldIndex);
                  _sectionOrder.insert(newIndex, moved);
                });
              },
              itemBuilder: (_, i) {
                final id = _sectionOrder[i];
                final visible = !_hiddenSections.contains(id);
                return ListTile(
                  key: ValueKey(id.wire),
                  dense: true,
                  contentPadding: const EdgeInsets.only(right: 4),
                  leading: Checkbox(
                    value: visible,
                    onChanged: (checked) {
                      setState(() {
                        if (checked == true) {
                          _hiddenSections.remove(id);
                        } else {
                          _hiddenSections.add(id);
                        }
                      });
                    },
                  ),
                  title: Text(
                    id.label,
                    style: const TextStyle(fontSize: 13),
                  ),
                  trailing: const Icon(Icons.drag_handle_rounded, size: 18),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLibrariesTab(bool zh) {
    final sourceId = _selectedSourceId;
    if (sourceId == null) return const SizedBox.shrink();
    final views = _orderedViews[sourceId] ?? const [];
    final hidden = _hiddenViews[sourceId] ?? {};

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.libraryGroups.length > 1) ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final g in widget.libraryGroups)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(g.sourceName),
                      selected: g.sourceId == sourceId,
                      onSelected: (_) =>
                          setState(() => _selectedSourceId = g.sourceId),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 320),
          child: ReorderableListView.builder(
            shrinkWrap: true,
            itemCount: views.length,
            onReorderItem: (oldIndex, newIndex) {
              setState(() {
                final list = _orderedViews[sourceId]!;
                final moved = list.removeAt(oldIndex);
                list.insert(newIndex, moved);
              });
            },
            itemBuilder: (_, i) {
              final v = views[i];
              final visible = !hidden.contains(v.id);
              return ListTile(
                key: ValueKey('$sourceId:${v.id}'),
                dense: true,
                contentPadding: const EdgeInsets.only(right: 4),
                leading: Checkbox(
                  value: visible,
                  onChanged: (checked) {
                    setState(() {
                      final set = _hiddenViews[sourceId]!;
                      if (checked == true) {
                        set.remove(v.id);
                      } else {
                        set.add(v.id);
                      }
                    });
                  },
                ),
                title: Text(v.name, style: const TextStyle(fontSize: 13)),
                subtitle: v.childCount != null
                    ? Text(
                        zh ? '${v.childCount} 项' : '${v.childCount} items',
                        style: const TextStyle(fontSize: 11),
                      )
                    : null,
                trailing: const Icon(Icons.drag_handle_rounded, size: 18),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _optionRow<T>({
    required String label,
    required List<T> values,
    required T selected,
    required String Function(T value) labelOf,
    required ValueChanged<T> onChanged,
  }) {
    return Row(
      children: [
        SizedBox(
          width: 78,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: LexinemaColors.textSecondary,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: InfuseSegmentedControl(
              labels: [for (final v in values) labelOf(v)],
              selectedIndex: values.indexOf(selected).clamp(0, values.length - 1),
              onChanged: (i) => onChanged(values[i]),
            ),
          ),
        ),
      ],
    );
  }
}
