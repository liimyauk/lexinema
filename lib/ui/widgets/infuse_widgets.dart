import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';
import '../../theme/lexinema_colors.dart';
import '../../theme/tokens.dart';
import 'cached_remote_image.dart';

/// Infuse / Vidzer 1.3 风格顶部 Hero 轮播单页数据。
class InfuseHeroSlide {
  const InfuseHeroSlide({
    required this.title,
    required this.onPlay,
    this.imageUrl,
    this.fallbackImageUrl,
    this.logoUrl,
    this.rating,
    this.genres = const [],
    this.officialRating,
    this.subtitle,
    this.overview,
    this.badges = const [],
    this.playLabel,
    this.onDetails,
    this.detailsLabel,
    this.progress,
    this.isFavorite = false,
    this.onToggleFavorite,
    this.sourceLabel,
    this.qualityBadge,
  });

  final String title;
  final String? imageUrl;
  final String? fallbackImageUrl;
  final String? logoUrl;
  final double? rating;
  final List<String> genres;
  final String? officialRating;
  final String? subtitle;
  final String? overview;
  final List<String> badges;
  final String? playLabel;
  final VoidCallback onPlay;
  final VoidCallback? onDetails;
  final String? detailsLabel;

  /// 0.0–1.0 续播进度（可选）。
  final double? progress;

  /// 当前条目是否已收藏（配合 [onToggleFavorite] 渲染心形按钮）。
  final bool isFavorite;
  final VoidCallback? onToggleFavorite;

  /// 聚合模式下的来源标签（如 `Emby NAS`）。
  final String? sourceLabel;

  /// 清晰度规格标签（如 `4K` / `1080p`）。
  final String? qualityBadge;
}

/// Infuse / Vidzer 1.3 风格的顶部沉浸式 Hero 剧照轮播 Banner。
///
/// * 支持多张精选轮播（悬停或应用退到后台时自动暂停轮播，降低 GPU 占用）；
/// * `fullBleed: true` 时无外边距全出血铺满顶部，底部柔和融入背景（对齐 Vidzer 1.3.1）；
/// * 支持右键菜单回调（`onSecondaryTapUp` → 关闭轮播图）与切换回调（`onSlideChanged`）。
class InfuseHeroBanner extends StatefulWidget {
  const InfuseHeroBanner({
    super.key,
    required this.slides,
    this.height = 340,
    this.autoPlayInterval = const Duration(seconds: 7),
    this.imageBuilder,
    this.fullBleed = false,
    this.onSecondaryTapUp,
    this.onSlideChanged,
    this.resetToken,
  });

  final List<InfuseHeroSlide> slides;
  final double height;
  final Duration? autoPlayInterval;

  /// 测试注入；缺省用 [CachedRemoteImage]。
  final Widget Function(BuildContext context, String url)? imageBuilder;

  /// true 时全出血铺满顶部（Vidzer 1.3.1 服务器首页形态）。
  final bool fullBleed;

  /// 右键/长按回调（如「关闭轮播图」菜单）。
  final void Function(Offset globalPosition)? onSecondaryTapUp;

  /// 当前轮播索引变化回调（用于驱动下方环境模糊背景同步切换）。
  final ValueChanged<int>? onSlideChanged;

  /// 变更时强制回到第 0 张并重置自动轮播计时器（如范围或来源模式切换）。
  final Object? resetToken;

  @override
  State<InfuseHeroBanner> createState() => _InfuseHeroBannerState();
}

class _InfuseHeroBannerState extends State<InfuseHeroBanner>
    with WidgetsBindingObserver {
  Timer? _timer;
  int _index = 0;
  bool _hovered = false;
  bool _appActive = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _armAutoPlay();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 1.3.0 GPU 优化：应用不在前台时暂停轮播图自动翻页。
    _appActive = state == AppLifecycleState.resumed;
  }

  @override
  void didUpdateWidget(InfuseHeroBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    final resetChanged = oldWidget.resetToken != widget.resetToken;
    if (resetChanged && widget.slides.isNotEmpty) {
      _index = 0;
      _armAutoPlay();
      return;
    }
    if (_index >= widget.slides.length && widget.slides.isNotEmpty) {
      _index = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onSlideChanged?.call(0);
      });
    }
    if (oldWidget.slides.length != widget.slides.length ||
        oldWidget.autoPlayInterval != widget.autoPlayInterval) {
      _armAutoPlay();
    }
  }

  void _armAutoPlay() {
    _timer?.cancel();
    final interval = widget.autoPlayInterval;
    if (interval == null || widget.slides.length <= 1) return;
    _timer = Timer.periodic(interval, (_) {
      if (!mounted || !_appActive || _hovered || widget.slides.length <= 1) {
        return;
      }
      _goTo(_index + 1);
    });
  }

  void _goTo(int target, {bool fromUser = false}) {
    if (widget.slides.isEmpty) return;
    final wrapped = (target + widget.slides.length) % widget.slides.length;
    if (wrapped == _index) return;
    setState(() => _index = wrapped);
    if (fromUser) _armAutoPlay();
    widget.onSlideChanged?.call(wrapped);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.slides.isEmpty) return const SizedBox.shrink();
    final multiple = widget.slides.length > 1;

    final content = MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onSecondaryTapUp: widget.onSecondaryTapUp == null
            ? null
            : (d) => widget.onSecondaryTapUp!(d.globalPosition),
        onHorizontalDragEnd: !multiple
            ? null
            : (d) {
                final v = d.primaryVelocity ?? 0;
                if (v < -220) {
                  _goTo(_index + 1, fromUser: true);
                } else if (v > 220) {
                  _goTo(_index - 1, fromUser: true);
                }
              },
        child: Container(
          height: widget.height,
          decoration: widget.fullBleed
              ? null
              : BoxDecoration(
                  borderRadius:
                      BorderRadius.circular(LexinemaColors.panelRadius),
                  border: Border.all(color: LexinemaColors.glassBorder),
                  boxShadow: LexinemaColors.isClassic
                      ? const []
                      : [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: LexinemaColors.isLight ? 0.12 : 0.42,
                            ),
                            blurRadius: 24,
                            offset: const Offset(0, 10),
                          ),
                        ],
                ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(
              widget.fullBleed ? 0 : LexinemaColors.panelRadius - 0.5,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 550),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  layoutBuilder: (currentChild, previousChildren) => Stack(
                    fit: StackFit.expand,
                    children: [
                      ...previousChildren,
                      if (currentChild != null) currentChild,
                    ],
                  ),
                  child: () {
                    final clamped = _index.clamp(0, widget.slides.length - 1);
                    final currentSlide = widget.slides[clamped];
                    return KeyedSubtree(
                      key: ValueKey<String>(
                        '$clamped:${currentSlide.title}:${currentSlide.imageUrl ?? ''}',
                      ),
                      child: _buildSlide(currentSlide),
                    );
                  }(),
                ),
                if (multiple) ...[
                  Positioned(
                    left: 14,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: AnimatedOpacity(
                        opacity: _hovered ? 1 : 0,
                        duration: const Duration(milliseconds: 180),
                        child: _navArrow(
                          icon: Icons.chevron_left_rounded,
                          onTap: () => _goTo(_index - 1, fromUser: true),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    right: 14,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: AnimatedOpacity(
                        opacity: _hovered ? 1 : 0,
                        duration: const Duration(milliseconds: 180),
                        child: _navArrow(
                          icon: Icons.chevron_right_rounded,
                          onTap: () => _goTo(_index + 1, fromUser: true),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    right: 26,
                    bottom: widget.fullBleed ? 24 : 20,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < widget.slides.length; i++)
                          GestureDetector(
                            onTap: () => _goTo(i, fromUser: true),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 220),
                              curve: Curves.easeOutCubic,
                              margin: const EdgeInsets.only(left: 6),
                              width: i == _index ? 20 : 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: i == _index
                                    ? (widget.fullBleed && LexinemaColors.isLight
                                        ? const Color(0xFF1D1D1F)
                                        : Colors.white)
                                    : (widget.fullBleed && LexinemaColors.isLight
                                        ? Colors.black.withValues(alpha: 0.28)
                                        : Colors.white.withValues(alpha: 0.35)),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );

    if (widget.fullBleed) return content;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 8, 28, 8),
      child: content,
    );
  }

  Widget _buildSlide(InfuseHeroSlide slide) {
    final bg = LexinemaColors.background;
    final lightBleed = widget.fullBleed && LexinemaColors.isLight;
    final primaryText = lightBleed ? const Color(0xFF1D1D1F) : Colors.white;
    final secondaryText = lightBleed ? const Color(0xFF3A3A3C) : Colors.white70;

    return Stack(
      fit: StackFit.expand,
      children: [
        if (slide.imageUrl != null)
          widget.imageBuilder?.call(context, slide.imageUrl!) ??
              CachedRemoteImage(
                url: slide.imageUrl!,
                fallbackUrl: slide.fallbackImageUrl,
                fit: BoxFit.cover,
                maxWidth: 1440,
              )
        else
          Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF1F2230), Color(0xFF0E1016)],
              ),
            ),
          ),
        // 左侧与底部影院级渐变；fullBleed 模式平滑融入底部页面背景色（对齐 Vidzer 1.3.1）
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              stops: const [0.0, 0.52, 1.0],
              colors: lightBleed
                  ? [
                      bg.withValues(alpha: 0.88),
                      bg.withValues(alpha: 0.42),
                      Colors.transparent,
                    ]
                  : [
                      Colors.black.withValues(alpha: 0.80),
                      Colors.black.withValues(alpha: 0.36),
                      Colors.black.withValues(alpha: 0.08),
                    ],
            ),
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: widget.fullBleed
                  ? const [0.0, 0.58, 0.88, 1.0]
                  : const [0.0, 0.55, 1.0],
              colors: widget.fullBleed
                  ? [
                      Colors.transparent,
                      Colors.transparent,
                      bg.withValues(alpha: 0.82),
                      bg,
                    ]
                  : [
                      Colors.transparent,
                      Colors.black.withValues(alpha: 0.18),
                      Colors.black.withValues(alpha: 0.82),
                    ],
            ),
          ),
        ),
        // 左下角影院信息与主操作
        Padding(
          padding: EdgeInsets.fromLTRB(
              28, widget.fullBleed ? 64 : 24, 120, widget.fullBleed ? 22 : 26),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (slide.sourceLabel != null &&
                  slide.sourceLabel!.isNotEmpty) ...[
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                  decoration: BoxDecoration(
                    color: lightBleed
                        ? Colors.black.withValues(alpha: 0.08)
                        : Colors.white.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: lightBleed
                          ? Colors.black.withValues(alpha: 0.12)
                          : Colors.white.withValues(alpha: 0.20),
                    ),
                  ),
                  child: Text(
                    slide.sourceLabel!,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: primaryText,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              // 1.3.1：优先展示透明片名 Logo；无 Logo 时展示大标题
              if (slide.logoUrl != null && widget.imageBuilder == null)
                ConstrainedBox(
                  constraints:
                      const BoxConstraints(maxHeight: 74, maxWidth: 280),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: CachedRemoteImage(
                      url: slide.logoUrl!,
                      fit: BoxFit.contain,
                      maxWidth: 560,
                    ),
                  ),
                )
              else ...[
                if (slide.badges.isNotEmpty && !widget.fullBleed) ...[
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final b in slide.badges)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.18),
                            ),
                          ),
                          child: Text(
                            b,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                ],
                Text(
                  slide.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    height: 1.15,
                    letterSpacing: -0.3,
                    color: primaryText,
                    shadows: lightBleed
                        ? null
                        : const [
                            Shadow(color: Color(0x88000000), blurRadius: 12),
                          ],
                  ),
                ),
              ],
              // 评分 · 类型 · 分级 · 规格行（对齐 Vidzer 1.3.1 截图）
              if (slide.rating != null ||
                  slide.genres.isNotEmpty ||
                  (slide.officialRating != null &&
                      slide.officialRating!.isNotEmpty) ||
                  (slide.qualityBadge != null &&
                      slide.qualityBadge!.isNotEmpty)) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (slide.rating != null && slide.rating! > 0)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.star_rounded,
                              size: 16, color: Color(0xFFFF3B30)),
                          const SizedBox(width: 3),
                          Text(
                            slide.rating!.toStringAsFixed(1),
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: primaryText,
                            ),
                          ),
                        ],
                      ),
                    if (slide.genres.isNotEmpty)
                      Text(
                        slide.genres.take(3).join(' · '),
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: primaryText,
                        ),
                      ),
                    if (slide.officialRating != null &&
                        slide.officialRating!.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(
                            color: secondaryText.withValues(alpha: 0.65),
                          ),
                        ),
                        child: Text(
                          slide.officialRating!,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: primaryText,
                          ),
                        ),
                      ),
                    if (slide.qualityBadge != null &&
                        slide.qualityBadge!.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: lightBleed
                              ? Colors.black.withValues(alpha: 0.06)
                              : Colors.white.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(
                            color: secondaryText.withValues(alpha: 0.55),
                          ),
                        ),
                        child: Text(
                          slide.qualityBadge!,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: primaryText,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              if (slide.subtitle != null && slide.subtitle!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  slide.subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: secondaryText,
                  ),
                ),
              ],
              if (slide.overview != null && slide.overview!.isNotEmpty) ...[
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 500),
                  child: Text(
                    slide.overview!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.45,
                      color: secondaryText,
                    ),
                  ),
                ),
              ],
              if (slide.progress != null && slide.progress! > 0) ...[
                const SizedBox(height: 12),
                SizedBox(
                  width: 200,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: slide.progress!.clamp(0.0, 1.0),
                      minHeight: 4,
                      backgroundColor: lightBleed
                          ? Colors.black12
                          : Colors.white24,
                      valueColor: AlwaysStoppedAnimation<Color>(
                        LexinemaColors.accent,
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FilledButton.icon(
                    onPressed: slide.onPlay,
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: const Color(0xFF111114),
                      elevation: lightBleed ? 2 : 0,
                      shadowColor: Colors.black26,
                      padding: EdgeInsets.symmetric(
                          horizontal: widget.fullBleed ? 36 : 20, vertical: 13),
                      shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(LexinemaColors.pillRadius),
                      ),
                    ),
                    icon: const Icon(Icons.play_arrow_rounded, size: 20),
                    label: Text(
                      slide.playLabel ?? S.play,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (slide.onDetails != null) ...[
                    const SizedBox(width: 10),
                    _heroGlassButton(
                      child: TextButton.icon(
                        onPressed: slide.onDetails,
                        style: TextButton.styleFrom(
                          backgroundColor: LexinemaColors.glassSurface,
                          foregroundColor: primaryText,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                                LexinemaColors.pillRadius),
                            side: BorderSide(
                              color: LexinemaColors.glassBorder,
                            ),
                          ),
                        ),
                        icon: const Icon(Icons.info_outline_rounded, size: 17),
                        label: Text(
                          slide.detailsLabel ??
                              (S.locale.languageCode == 'zh'
                                  ? '查看详情'
                                  : 'Details'),
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (slide.onToggleFavorite != null) ...[
                    const SizedBox(width: 10),
                    Tooltip(
                      message: slide.isFavorite
                          ? S.unfavoriteAction
                          : S.favoriteAction,
                      child: _heroGlassButton(
                        borderRadius: BorderRadius.circular(22),
                        child: Material(
                          color: LexinemaColors.glassSurface,
                          shape: CircleBorder(
                            side: BorderSide(color: LexinemaColors.glassBorder),
                          ),
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: slide.onToggleFavorite,
                            child: SizedBox(
                              width: 42,
                              height: 42,
                              child: Icon(
                                slide.isFavorite
                                    ? Icons.favorite_rounded
                                    : Icons.favorite_border_rounded,
                                size: 19,
                                color: slide.isFavorite
                                    ? LexinemaColors.accent
                                    : primaryText,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _heroGlassButton({
    required Widget child,
    BorderRadius? borderRadius,
  }) {
    final radius =
        borderRadius ?? BorderRadius.circular(LexinemaColors.pillRadius);
    final sigma = LexinemaColors.glassBlurSigma;
    if (sigma <= 0) {
      return ClipRRect(borderRadius: radius, child: child);
    }
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: child,
      ),
    );
  }

  Widget _navArrow({required IconData icon, required VoidCallback onTap}) {
    final sigma = LexinemaColors.glassBlurSigma;
    final btn = Material(
      color: LexinemaColors.playerOverlaySurface,
      shape: CircleBorder(
        side: BorderSide(color: LexinemaColors.playerOverlayBorder),
      ),
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          width: 36,
          height: 36,
          child: Icon(icon, color: Colors.white, size: 22),
        ),
      ),
    );
    if (sigma <= 0) return ClipOval(child: btn);
    return ClipOval(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: btn,
      ),
    );
  }
}

/// Infuse 风格的横向栏目架：标题 + 可选「查看全部」+ 鼠标悬停显示左右翻页箭头。
class InfuseShelf extends StatefulWidget {
  const InfuseShelf({
    super.key,
    required this.title,
    required this.height,
    required this.itemCount,
    required this.itemBuilder,
    this.itemSpacing = 14,
    this.onViewAll,
    this.showHeader = true,
    this.headerLeading,
    this.headerTrailing,
  });

  final String title;
  final double height;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double itemSpacing;
  final VoidCallback? onViewAll;
  final bool showHeader;

  /// 标题左侧可选装饰组件（如库图标）。
  final Widget? headerLeading;

  /// 「查看全部」左侧可选操作组件（如「换一批」按钮）。
  final Widget? headerTrailing;

  @override
  State<InfuseShelf> createState() => _InfuseShelfState();
}

class _InfuseShelfState extends State<InfuseShelf> {
  final ScrollController _controller = ScrollController();
  bool _hovered = false;
  bool _canScrollLeft = false;
  bool _canScrollRight = true;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_updateArrows);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateArrows());
  }

  void _updateArrows() {
    if (!mounted || !_controller.hasClients) return;
    final pos = _controller.position;
    final left = pos.pixels > 8;
    final right = pos.pixels < pos.maxScrollExtent - 8;
    if (left != _canScrollLeft || right != _canScrollRight) {
      setState(() {
        _canScrollLeft = left;
        _canScrollRight = right;
      });
    }
  }

  void _scrollBy(double delta) {
    if (!_controller.hasClients) return;
    final target = (_controller.offset + delta)
        .clamp(0.0, _controller.position.maxScrollExtent);
    _controller.animateTo(
      target,
      duration: const Duration(milliseconds: 340),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
    _controller.removeListener(_updateArrows);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.itemCount <= 0) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showHeader)
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 20, 24, 10),
          child: Row(
            children: [
              if (widget.headerLeading != null) ...[
                widget.headerLeading!,
                const SizedBox(width: 8),
              ],
              Text(
                widget.title,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                  color: LexinemaColors.textPrimary,
                ),
              ),
              const Spacer(),
              if (widget.headerTrailing != null) ...[
                widget.headerTrailing!,
                if (widget.onViewAll != null) const SizedBox(width: 6),
              ],
              if (widget.onViewAll != null)
                TextButton(
                  onPressed: widget.onViewAll,
                  style: TextButton.styleFrom(
                    foregroundColor: LexinemaColors.textSecondary,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(S.viewAll, style: const TextStyle(fontSize: 13)),
                      const SizedBox(width: 2),
                      const Icon(Icons.chevron_right_rounded, size: 17),
                    ],
                  ),
                ),
            ],
          ),
        ),
        MouseRegion(
          onEnter: (_) {
            setState(() => _hovered = true);
            _updateArrows();
          },
          onExit: (_) => setState(() => _hovered = false),
          child: SizedBox(
            height: widget.height,
            child: Stack(
              children: [
                ListView.separated(
                  controller: _controller,
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  scrollDirection: Axis.horizontal,
                  itemCount: widget.itemCount,
                  separatorBuilder: (_, __) =>
                      SizedBox(width: widget.itemSpacing),
                  itemBuilder: widget.itemBuilder,
                ),
                if (_hovered && _canScrollLeft)
                  Positioned(
                    left: 8,
                    top: 0,
                    bottom: 36,
                    child: Center(
                      child: _shelfArrow(
                        icon: Icons.chevron_left_rounded,
                        onTap: () => _scrollBy(-420),
                      ),
                    ),
                  ),
                if (_hovered && _canScrollRight)
                  Positioned(
                    right: 8,
                    top: 0,
                    bottom: 36,
                    child: Center(
                      child: _shelfArrow(
                        icon: Icons.chevron_right_rounded,
                        onTap: () => _scrollBy(420),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _shelfArrow({required IconData icon, required VoidCallback onTap}) {
    return ClipOval(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Material(
          color: Colors.black.withValues(alpha: 0.52),
          shape: CircleBorder(
            side: BorderSide(color: Colors.white.withValues(alpha: 0.18)),
          ),
          child: InkWell(
            onTap: onTap,
            child: SizedBox(
              width: 34,
              height: 34,
              child: Icon(icon, color: Colors.white, size: 22),
            ),
          ),
        ),
      ),
    );
  }
}

/// Infuse 风格的 16:9 横版「继续观看 / 接下来」剧照卡片。
///
/// 与下方 2:3 竖版海报形成鲜明视觉层次：顶部集号徽章 + 底部进度条 + 悬停微缩放与播放钮。
class InfuseLandscapeCard extends StatefulWidget {
  const InfuseLandscapeCard({
    super.key,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.badge,
    this.remainingText,
    this.imageUrl,
    this.fallbackImageUrl,
    this.progress,
    this.played = false,
    this.width = 256,
    this.imageBuilder,
    this.sourceBadge,
    this.isNextUp = false,
  });

  final String title;
  final String? subtitle;
  final String? badge;
  final String? remainingText;
  final String? imageUrl;
  final String? fallbackImageUrl;
  final double? progress;
  final bool played;
  final double width;
  final VoidCallback onTap;
  final Widget Function(BuildContext context, String url)? imageBuilder;

  /// 聚合模式下的来源角标（右上角，位于已看勾左侧）。
  final String? sourceBadge;

  /// true 且无播放进度时在左下角显示「下一集」角标。
  final bool isNextUp;

  @override
  State<InfuseLandscapeCard> createState() => _InfuseLandscapeCardState();
}

class _InfuseLandscapeCardState extends State<InfuseLandscapeCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.progress;
    return SizedBox(
      width: widget.width,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: AnimatedContainer(
                  duration: LexMotion.fast,
                  curve: LexMotion.enter,
                  decoration: BoxDecoration(
                    borderRadius:
                        BorderRadius.circular(LexinemaColors.cardRadius),
                    border: Border.all(
                      color: LexinemaColors.cardBorderColor(hovered: _hovered),
                      width: LexinemaColors.cardBorderWidth,
                    ),
                    boxShadow:
                        LexinemaColors.cardHoverShadows(hovered: _hovered),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(
                      LexinemaColors.cardRadius -
                          LexinemaColors.cardBorderWidth,
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        AnimatedScale(
                          scale: _hovered ? 1.04 : 1.0,
                          duration: LexMotion.base,
                          curve: LexMotion.enter,
                          child: Container(
                            color: LexinemaColors.card,
                            child: widget.imageUrl != null
                                ? (widget.imageBuilder
                                        ?.call(context, widget.imageUrl!) ??
                                    CachedRemoteImage(
                                      url: widget.imageUrl!,
                                      fallbackUrl: widget.fallbackImageUrl,
                                      maxWidth: 480,
                                      fit: BoxFit.cover,
                                    ))
                                : Center(
                                    child: Icon(
                                      Icons.movie_outlined,
                                      size: 34,
                                      color: LexinemaColors.textSecondary,
                                    ),
                                  ),
                          ),
                        ),
                        // 底部暗角让进度条和剩余时长清晰可读
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: const [0.45, 1.0],
                              colors: [
                                Colors.transparent,
                                Colors.black.withValues(alpha: 0.68),
                              ],
                            ),
                          ),
                        ),
                        // 悬停毛玻璃播放按钮（仅悬停且非 Classic 模式时挂载 BackdropFilter）
                        if (_hovered)
                          IgnorePointer(
                            child: Center(
                              child: TweenAnimationBuilder<double>(
                                tween: Tween(begin: 0.0, end: 1.0),
                                duration: LexMotion.fast,
                                curve: LexMotion.enter,
                                builder: (_, t, child) => Opacity(
                                  opacity: t,
                                  child: Transform.scale(
                                    scale: 0.9 + 0.1 * t,
                                    child: child,
                                  ),
                                ),
                                child: _landscapePlayOrb(),
                              ),
                            ),
                          ),
                        if (widget.badge != null && widget.badge!.isNotEmpty)
                          Positioned(
                            top: 8,
                            left: 8,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 7, vertical: 2.5),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.62),
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.16),
                                ),
                              ),
                              child: Text(
                                widget.badge!,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        if ((widget.sourceBadge != null &&
                                widget.sourceBadge!.isNotEmpty) ||
                            widget.played)
                          Positioned(
                            top: 8,
                            right: 8,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (widget.sourceBadge != null &&
                                    widget.sourceBadge!.isNotEmpty)
                                  Container(
                                    constraints: BoxConstraints(
                                      maxWidth: widget.width * 0.5,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6.5, vertical: 2),
                                    decoration: BoxDecoration(
                                      color:
                                          Colors.black.withValues(alpha: 0.58),
                                      borderRadius: BorderRadius.circular(5),
                                      border: Border.all(
                                        color: Colors.white
                                            .withValues(alpha: 0.16),
                                      ),
                                    ),
                                    child: Text(
                                      widget.sourceBadge!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                if (widget.sourceBadge != null &&
                                    widget.sourceBadge!.isNotEmpty &&
                                    widget.played)
                                  const SizedBox(width: 5),
                                if (widget.played)
                                  Container(
                                    width: 22,
                                    height: 22,
                                    decoration: BoxDecoration(
                                      color:
                                          Colors.black.withValues(alpha: 0.62),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Colors.white
                                            .withValues(alpha: 0.22),
                                      ),
                                    ),
                                    child: const Icon(
                                      Icons.check_rounded,
                                      size: 14,
                                      color: Colors.white,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        if (widget.isNextUp && (p == null || p <= 0))
                          Positioned(
                            left: 8,
                            bottom: 8,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 7, vertical: 2.5),
                              decoration: BoxDecoration(
                                color: LexinemaColors.accent
                                    .withValues(alpha: 0.88),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                S.locale.languageCode == 'zh'
                                    ? '下一集'
                                    : 'Next Up',
                                style: const TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        if (widget.remainingText != null &&
                            widget.remainingText!.isNotEmpty)
                          Positioned(
                            right: 8,
                            bottom: p != null && p > 0 ? 11 : 8,
                            child: Text(
                              widget.remainingText!,
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                                shadows: [
                                  Shadow(
                                      color: Color(0x99000000), blurRadius: 4),
                                ],
                              ),
                            ),
                          ),
                        if (p != null && p > 0)
                          Positioned(
                            left: 8,
                            right: 8,
                            bottom: 6,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(2),
                              child: LinearProgressIndicator(
                                value: p.clamp(0.0, 1.0),
                                minHeight: 3.5,
                                backgroundColor: Colors.white24,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  LexinemaColors.accent,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: LexinemaColors.textPrimary,
                ),
              ),
              if (widget.subtitle != null && widget.subtitle!.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  widget.subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: LexinemaColors.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
  Widget _landscapePlayOrb() {
    final orb = Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
      ),
      child: const Icon(
        Icons.play_arrow_rounded,
        color: Colors.white,
        size: 26,
      ),
    );
    if (LexinemaColors.glassBlurSigma <= 0) return ClipOval(child: orb);
    return ClipOval(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: orb,
      ),
    );
  }
}

/// Infuse 风格分段胶囊切换器（视频页 / 收藏页共用）。
class InfuseSegmentedControl extends StatelessWidget {
  const InfuseSegmentedControl({
    super.key,
    required this.labels,
    required this.selectedIndex,
    required this.onChanged,
  });

  final List<String> labels;
  final int selectedIndex;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 38,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: LexinemaColors.tabContainer,
        borderRadius: BorderRadius.circular(19),
        border: Border.all(color: LexinemaColors.divider),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < labels.length; i++)
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => onChanged(i),
                behavior: HitTestBehavior.opaque,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 15),
                  decoration: BoxDecoration(
                    color: i == selectedIndex
                        ? LexinemaColors.tabSelected
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(15),
                    boxShadow: i == selectedIndex
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(
                                alpha: LexinemaColors.isLight ? 0.08 : 0.28,
                              ),
                              blurRadius: 6,
                              offset: const Offset(0, 1),
                            ),
                          ]
                        : const [],
                  ),
                  child: Text(
                    labels[i],
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1,
                      color: i == selectedIndex
                          ? LexinemaColors.textPrimary
                          : LexinemaColors.tabUnselectedText,
                      fontWeight:
                          i == selectedIndex ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Infuse 风格居中空态组件（圆形图标徽章 + 主文案 + 可选副文案与主按钮）。
class InfuseEmptyState extends StatelessWidget {
  const InfuseEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: LexinemaColors.card,
                  shape: BoxShape.circle,
                  border: Border.all(color: LexinemaColors.divider),
                ),
                child: Icon(
                  icon,
                  size: 28,
                  color: LexinemaColors.textSecondary,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  height: 1.4,
                  color: LexinemaColors.textPrimary,
                ),
              ),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  subtitle!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.45,
                    color: LexinemaColors.textSecondary,
                  ),
                ),
              ],
              if (action != null) ...[
                const SizedBox(height: 18),
                action!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}
