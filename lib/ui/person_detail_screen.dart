import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../sources/media_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'media_detail_screen.dart';
import 'widgets/cached_remote_image.dart';

/// 人物详情页 —— 对应原版 `screens/library/person_detail_screen.dart`。
///
/// 头像 + 姓名（+ 饰演角色），下方网格列出该人物参演的 Movie/Series
/// （`GET /Users/{uid}/Items?PersonIds=…&Recursive=true`，契约内端点）；
/// 点条目进对应媒体详情页。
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
      body: SafeArea(
        child: Column(
          children: [
            _topBar(person.name),
            Expanded(child: _body(person)),
          ],
        ),
      ),
    );
  }

  Widget _topBar(String title) {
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
                title,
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

  Widget _body(CatalogPerson person) {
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
    final items = _items;
    if (items == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    return Column(
      children: [
        _header(person),
        Expanded(
          child: items.isEmpty
              ? Center(
                  child: Text(
                    S.noPersonItems,
                    style: TextStyle(
                        fontSize: 13, color: LexinemaColors.textSecondary),
                  ),
                )
              : GridView.builder(
                  padding: const EdgeInsets.fromLTRB(28, 12, 28, 24),
                  gridDelegate:
                      const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 170,
                    childAspectRatio: 0.60,
                    crossAxisSpacing: 14,
                    mainAxisSpacing: 16,
                  ),
                  itemCount: items.length,
                  itemBuilder: (context, i) => _itemCard(items[i]),
                ),
        ),
      ],
    );
  }

  Widget _header(CatalogPerson person) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      child: Row(
        children: [
          ClipOval(
            child: SizedBox(
              width: 88,
              height: 88,
              child: person.imageUrl == null
                  ? ColoredBox(
                      color: LexinemaColors.card,
                      child: Icon(Icons.person_outline,
                          size: 36, color: LexinemaColors.textSecondary),
                    )
                  : (widget.coverBuilder?.call(context, person.imageUrl!) ??
                      CachedRemoteImage(url: person.imageUrl!)),
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  person.name,
                  style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: LexinemaColors.textPrimary),
                ),
                const SizedBox(height: 6),
                Text(
                  person.role ?? person.typeLabel,
                  style: TextStyle(
                      fontSize: 12, color: LexinemaColors.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _itemCard(CatalogItem item) {
    return InkWell(
      onTap: () => _open(item),
      borderRadius: BorderRadius.circular(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Container(
                color: LexinemaColors.card,
                child: item.posterUrl != null
                    ? (widget.coverBuilder?.call(context, item.posterUrl!) ??
                        CachedRemoteImage(url: item.posterUrl!))
                    : Center(
                        child: Icon(Icons.movie_outlined,
                            size: 36, color: LexinemaColors.textSecondary)),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(item.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 13,
                  height: 1.25,
                  color: LexinemaColors.textPrimary)),
        ],
      ),
    );
  }
}
