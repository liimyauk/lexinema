import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../sources/media_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'media_detail_screen.dart';
import 'widgets/cached_remote_image.dart';
import 'widgets/infuse_widgets.dart';

/// 人物详情页（Infuse 影院风格：柔焦人物背景 Hero + 圆形头像 + 悬停缩放参演网格）。
class PersonDetailScreen extends StatefulWidget {
  const PersonDetailScreen({
    super.key,
    required this.sourceId,
    required this.person,
    this.itemsLoader,
    this.onOpenItem,
    this.coverBuilder,
  });

  final String sourceId;
  final CatalogPerson person;

  /// 测试注入；缺省 `MediaSource.personItems`。
  final Future<List<CatalogItem>> Function(CatalogPerson person)? itemsLoader;

  /// 测试注入；缺省压入 `MediaDetailScreen`。
  final void Function(BuildContext context, CatalogItem item)? onOpenItem;

  /// 测试注入；缺省走 `CachedRemoteImage`（需要 AppState）。
  final Widget Function(BuildContext context, String url)? coverBuilder;

  @override
  State<PersonDetailScreen> createState() => _PersonDetailScreenState();
}

class _PersonDetailScreenState extends State<PersonDetailScreen> {
  List<CatalogItem>? _items;
  String? _error;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _load();
  }

  Future<void> _load() async {
    try {
      final loader = widget.itemsLoader ?? _loadFromSource;
      final items = await loader(widget.person);
      if (mounted) setState(() => _items = items);
    } catch (e) {
      if (mounted) {
        setState(() => _error = S.detailLoadFailed);
      }
    }
  }

  Future<List<CatalogItem>> _loadFromSource(CatalogPerson person) async {
    final source = context.read<AppState>().sourceInstance(widget.sourceId);
    if (source == null) {
      throw StateError('media source ${widget.sourceId} not found');
    }
    return source.personItems(person.id);
  }

  void _open(CatalogItem item) {
    final handler = widget.onOpenItem ?? _openDetailScreen;
    handler(context, item);
  }

  void _openDetailScreen(BuildContext context, CatalogItem item) {
    Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => MediaDetailScreen(
        sourceId: widget.sourceId,
        item: item,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final person = widget.person;
    return Scaffold(
      backgroundColor: LexinemaColors.background,
      body: Stack(
        children: [
          Positioned.fill(child: _body(person)),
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
    return ClipOval(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Material(
          color: isLight
              ? Colors.white.withValues(alpha: 0.78)
              : Colors.black.withValues(alpha: 0.48),
          shape: CircleBorder(
            side: BorderSide(
              color: isLight
                  ? Colors.black.withValues(alpha: 0.1)
                  : Colors.white.withValues(alpha: 0.18),
            ),
          ),
          child: Tooltip(
            message: S.back,
            child: InkWell(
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
      ),
    );
  }

  Widget _body(CatalogPerson person) {
    if (_error != null) {
      return InfuseEmptyState(
        icon: Icons.error_outline_rounded,
        title: _error!,
        action: FilledButton(
          onPressed: _load,
          style: FilledButton.styleFrom(
            backgroundColor: LexinemaColors.accent,
            foregroundColor: Colors.white,
          ),
          child: Text(S.retry),
        ),
      );
    }
    final items = _items;
    if (items == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    return Column(
      children: [
        _heroHeader(person, items.length),
        Expanded(
          child: items.isEmpty
              ? InfuseEmptyState(
                  icon: Icons.movie_outlined,
                  title: S.noPersonItems,
                )
              : GridView.builder(
                  padding: const EdgeInsets.fromLTRB(28, 12, 28, 28),
                  gridDelegate:
                      const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 170,
                    childAspectRatio: 0.60,
                    crossAxisSpacing: 14,
                    mainAxisSpacing: 16,
                  ),
                  itemCount: items.length,
                  itemBuilder: (context, i) => _InfusePersonItemCard(
                    item: items[i],
                    coverBuilder: widget.coverBuilder,
                    onTap: () => _open(items[i]),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _heroHeader(CatalogPerson person, int count) {
    final bg = LexinemaColors.background;
    final isLight = LexinemaColors.isLight;
    final topInset = MediaQuery.of(context).padding.top;

    return Stack(
      children: [
        if (person.imageUrl != null)
          Positioned.fill(
            child: ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  widget.coverBuilder?.call(context, person.imageUrl!) ??
                      CachedRemoteImage(
                          url: person.imageUrl!,
                          fit: BoxFit.cover,
                          maxWidth: 480),
                  BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 30, sigmaY: 30),
                    child: const SizedBox.expand(),
                  ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: const [0.0, 0.55, 1.0],
                        colors: [
                          bg.withValues(alpha: isLight ? 0.52 : 0.45),
                          bg.withValues(alpha: isLight ? 0.85 : 0.80),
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
            children: [
              Container(
                width: 92,
                height: 92,
                padding: const EdgeInsets.all(2.5),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: isLight
                        ? LexinemaColors.divider
                        : Colors.white.withValues(alpha: 0.2),
                    width: 1.5,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: isLight ? 0.14 : 0.42,
                      ),
                      blurRadius: 18,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: ClipOval(
                  child: person.imageUrl == null
                      ? ColoredBox(
                          color: LexinemaColors.card,
                          child: Icon(Icons.person_outline,
                              size: 38, color: LexinemaColors.textSecondary),
                        )
                      : (widget.coverBuilder?.call(context, person.imageUrl!) ??
                          CachedRemoteImage(
                              url: person.imageUrl!,
                              fit: BoxFit.cover,
                              maxWidth: 480)),
                ),
              ),
              const SizedBox(width: 20),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      person.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 25,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                        color: LexinemaColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 3.5),
                          decoration: BoxDecoration(
                            color: LexinemaColors.card.withValues(alpha: 0.85),
                            borderRadius: BorderRadius.circular(7),
                            border: Border.all(color: LexinemaColors.divider),
                          ),
                          child: Text(
                            person.role ?? person.typeLabel,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: LexinemaColors.textSecondary,
                            ),
                          ),
                        ),
                        if (count > 0)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 9, vertical: 3.5),
                            decoration: BoxDecoration(
                              color:
                                  LexinemaColors.card.withValues(alpha: 0.85),
                              borderRadius: BorderRadius.circular(7),
                              border: Border.all(color: LexinemaColors.divider),
                            ),
                            child: Text(
                              '$count',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: LexinemaColors.textSecondary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _InfusePersonItemCard extends StatefulWidget {
  const _InfusePersonItemCard({
    required this.item,
    required this.onTap,
    this.coverBuilder,
  });

  final CatalogItem item;
  final VoidCallback onTap;
  final Widget Function(BuildContext context, String url)? coverBuilder;

  @override
  State<_InfusePersonItemCard> createState() => _InfusePersonItemCardState();
}

class _InfusePersonItemCardState extends State<_InfusePersonItemCard> {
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: _hovered
                        ? LexinemaColors.accent.withValues(alpha: 0.6)
                        : LexinemaColors.divider,
                    width: _hovered ? 1.5 : 1,
                  ),
                  boxShadow: _hovered
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: LexinemaColors.isLight ? 0.16 : 0.44,
                            ),
                            blurRadius: 16,
                            offset: const Offset(0, 6),
                          ),
                        ]
                      : const [],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(11),
                  child: AnimatedScale(
                    scale: _hovered ? 1.04 : 1.0,
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    child: Container(
                      color: LexinemaColors.card,
                      child: item.posterUrl != null
                          ? (widget.coverBuilder
                                  ?.call(context, item.posterUrl!) ??
                              CachedRemoteImage(
                                  url: item.posterUrl!,
                                  fit: BoxFit.cover,
                                  maxWidth: 480))
                          : Center(
                              child: Icon(Icons.movie_outlined,
                                  size: 36,
                                  color: LexinemaColors.textSecondary)),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              item.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                height: 1.25,
                color: LexinemaColors.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
