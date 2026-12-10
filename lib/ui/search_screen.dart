import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../models/queue_item.dart';
import '../sources/jellyfin/jellyfin_emby_source.dart';
import '../sources/media_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'app_shell.dart';
import 'server_item_actions.dart';
import 'widgets/catalog_card.dart';

/// 跨源统一搜索页：本地资料库即时过滤 + 250ms 防抖异步聚合所有
/// Emby / Jellyfin 服务器搜索结果并按来源分组展示。
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _controller = TextEditingController();
  Timer? _debounce;
  int _seq = 0;

  String _query = '';
  List<QueueItem> _localResults = const [];
  final Map<String, ({String name, List<CatalogItem> items})> _remoteResults =
      {};
  bool _searchingRemote = false;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String raw) {
    final q = raw.trim();
    _debounce?.cancel();
    if (q.isEmpty) {
      _seq++;
      setState(() {
        _query = '';
        _localResults = const [];
        _remoteResults.clear();
        _searchingRemote = false;
      });
      return;
    }
    // 本地资料库立即响应；远端服务器走 250ms 防抖避免击穿接口。
    setState(() {
      _query = q;
      _localResults = context.read<AppState>().searchLibrary(q);
    });
    _debounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted) _searchRemoteSources(q);
    });
  }

  Future<void> _searchRemoteSources(String q) async {
    final seq = ++_seq;
    final app = context.read<AppState>();
    final servers = app.sourceConfigs
        .where((c) => isServerSourceKind(c.kind))
        .toList(growable: false);
    if (servers.isEmpty) {
      if (mounted) setState(() => _searchingRemote = false);
      return;
    }

    setState(() {
      _searchingRemote = true;
      _remoteResults.clear();
    });

    await Future.wait(servers.map((cfg) async {
      final src = app.sourceInstance(cfg.id);
      if (src is! JellyfinEmbySource) return;
      try {
        await app.loginSource(cfg.id);
        final hits = await app.catalogService.search(src, q);
        if (!mounted || seq != _seq) return;
        if (hits.isNotEmpty) {
          setState(() {
            _remoteResults[cfg.id] = (name: cfg.name, items: hits);
          });
        }
      } catch (_) {
        // 单台服务器离线或鉴权失败不影响其余来源结果。
      }
    }));

    if (mounted && seq == _seq) {
      setState(() => _searchingRemote = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isZh = S.locale.languageCode == 'zh';
    final hasAnyResult =
        _localResults.isNotEmpty || _remoteResults.isNotEmpty;

    return Column(
      children: [
        SizedBox(
          height: 48,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(28, 12, 20, 0),
            child: Row(
              children: [
                Text(
                  S.search,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: LexinemaColors.textPrimary,
                  ),
                ),
                if (_searchingRemote) ...[
                  const SizedBox(width: 10),
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 1.8),
                  ),
                ],
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 4, 20, 4),
          child: SizedBox(
            height: 44,
            child: TextField(
              controller: _controller,
              autofocus: true,
              onSubmitted: (v) {
                _debounce?.cancel();
                final q = v.trim();
                if (q.isEmpty) return;
                setState(() {
                  _query = q;
                  _localResults = context.read<AppState>().searchLibrary(q);
                });
                _searchRemoteSources(q);
              },
              onChanged: _onChanged,
              style: TextStyle(fontSize: 15, color: LexinemaColors.textPrimary),
              decoration: InputDecoration(
                hintText: S.searchInAllSources,
                hintStyle: TextStyle(
                  color: LexinemaColors.textSecondary,
                  fontSize: 14,
                ),
                prefixIcon: Icon(
                  Icons.search,
                  size: 20,
                  color: LexinemaColors.textSecondary,
                ),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: S.clearFilters,
                        icon: Icon(
                          Icons.close,
                          size: 16,
                          color: LexinemaColors.textSecondary,
                        ),
                        onPressed: () {
                          _controller.clear();
                          _onChanged('');
                        },
                      ),
                filled: true,
                fillColor: LexinemaColors.card,
                contentPadding: const EdgeInsets.symmetric(vertical: 8),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: _query.isEmpty
              ? EmptyHint(
                  text: S.searchInAllSources,
                  icon: Icons.search_rounded,
                )
              : !hasAnyResult && !_searchingRemote
                  ? EmptyHint(
                      text: isZh ? '未找到匹配内容' : 'No matching items found',
                      icon: Icons.search_off_rounded,
                    )
                  : ListView(
                      padding: const EdgeInsets.only(bottom: 28),
                      children: [
                        if (_localResults.isNotEmpty)
                          _localSection(
                            isZh
                                ? '本地资料库 (${_localResults.length})'
                                : 'Local Library (${_localResults.length})',
                            _localResults,
                          ),
                        for (final entry in _remoteResults.entries)
                          _remoteSection(
                            sourceId: entry.key,
                            title:
                                '${entry.value.name} (${entry.value.items.length})',
                            items: entry.value.items,
                          ),
                      ],
                    ),
        ),
      ],
    );
  }

  Widget _localSection(String title, List<QueueItem> items) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 16, 20, 8),
          child: Text(
            title,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: LexinemaColors.textPrimary,
            ),
          ),
        ),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 28),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 170,
            childAspectRatio: 0.60,
            crossAxisSpacing: 14,
            mainAxisSpacing: 16,
          ),
          itemCount: items.length,
          itemBuilder: (context, i) => PosterCard(item: items[i]),
        ),
      ],
    );
  }

  Widget _remoteSection({
    required String sourceId,
    required String title,
    required List<CatalogItem> items,
  }) {
    final actions = ServerItemActions(
      context,
      sourceId,
      () async => _searchRemoteSources(_query),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 18, 20, 8),
          child: Text(
            title,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: LexinemaColors.textPrimary,
            ),
          ),
        ),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 28),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 170,
            childAspectRatio: 0.60,
            crossAxisSpacing: 14,
            mainAxisSpacing: 16,
          ),
          itemCount: items.length,
          itemBuilder: (context, i) => CatalogCard(
            item: items[i],
            onOpen: () => actions.open(items[i]),
            onToggleFavorite: () => actions.toggleFavorite(items[i]),
            onTogglePlayed: () => actions.togglePlayed(items[i]),
          ),
        ),
      ],
    );
  }
}
