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
import 'widgets/infuse_widgets.dart';

/// 跨源统一搜索页（Infuse 风格搜索框 + 分源结果网格）：
/// 本地资料库即时过滤 + 250ms 防抖异步聚合所有 Emby / Jellyfin 服务器结果。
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
        PageHeader(
          title: S.search,
          actions: [
            if (_searchingRemote)
              const Padding(
                padding: EdgeInsets.only(right: 6),
                child: SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 6, 24, 6),
          child: SizedBox(
            height: 44,
            child: TextField(
              controller: _controller,
              autofocus: true,
              onSubmitted: (v) {
                _debounce?.cancel();
                final q = v.trim();
                if (q.isEmpty) return;
                unawaited(
                    context.read<AppState>().saveSetting((s) => s.addSearchHistory(q)));
                setState(() {
                  _query = q;
                  _localResults = context.read<AppState>().searchLibrary(q);
                });
                _searchRemoteSources(q);
              },
              onChanged: _onChanged,
              style: TextStyle(fontSize: 14.5, color: LexinemaColors.textPrimary),
              decoration: InputDecoration(
                hintText: S.searchInAllSources,
                hintStyle: TextStyle(
                  color: LexinemaColors.textSecondary,
                  fontSize: 14,
                ),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  size: 20,
                  color: LexinemaColors.textSecondary,
                ),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: S.clearFilters,
                        icon: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: LexinemaColors.textSecondary,
                        ),
                        onPressed: () {
                          _controller.clear();
                          _onChanged('');
                        },
                      ),
                filled: true,
                fillColor: LexinemaColors.isClassic
                    ? LexinemaColors.card
                    : LexinemaColors.styledSettingsCard,
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
                enabledBorder: OutlineInputBorder(
                  borderRadius:
                      BorderRadius.circular(LexinemaColors.pillRadius),
                  borderSide: BorderSide(color: LexinemaColors.glassBorder),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius:
                      BorderRadius.circular(LexinemaColors.pillRadius),
                  borderSide:
                      BorderSide(color: LexinemaColors.accent, width: 1.5),
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: _query.isEmpty
              ? _buildSearchHistory(context, isZh)
              : !hasAnyResult && !_searchingRemote
                  ? InfuseEmptyState(
                      icon: Icons.search_off_rounded,
                      title: isZh ? '未找到匹配内容' : 'No matching items found',
                    )
                  : ListView(
                      padding: const EdgeInsets.only(bottom: 32),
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

  Widget _buildSearchHistory(BuildContext context, bool isZh) {
    final app = context.watch<AppState>();
    final history = app.settings.searchHistory;
    if (history.isEmpty) {
      return InfuseEmptyState(
        icon: Icons.search_rounded,
        title: S.searchInAllSources,
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 14, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                isZh ? '搜索历史' : 'Search History',
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: LexinemaColors.textPrimary,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: () =>
                    app.saveSetting((s) => s.clearSearchHistory()),
                child: Text(
                  isZh ? '清空全部' : 'Clear All',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: LexinemaColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final term in history)
                InputChip(
                  label: Text(
                    term,
                    style: TextStyle(
                      fontSize: 13,
                      color: LexinemaColors.textPrimary,
                    ),
                  ),
                  backgroundColor: LexinemaColors.isClassic
                      ? LexinemaColors.card
                      : LexinemaColors.styledSettingsCard,
                  shape: RoundedRectangleBorder(
                    borderRadius:
                        BorderRadius.circular(LexinemaColors.pillRadius),
                  ),
                  side: BorderSide(color: LexinemaColors.glassBorder),
                  deleteIconColor: LexinemaColors.textSecondary,
                  onPressed: () {
                    _controller.text = term;
                    _controller.selection =
                        TextSelection.collapsed(offset: term.length);
                    _debounce?.cancel();
                    unawaited(
                        app.saveSetting((s) => s.addSearchHistory(term)));
                    setState(() {
                      _query = term;
                      _localResults = app.searchLibrary(term);
                    });
                    _searchRemoteSources(term);
                  },
                  onDeleted: () =>
                      app.saveSetting((s) => s.removeSearchHistory(term)),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _localSection(String title, List<QueueItem> items) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 18, 24, 10),
          child: Text(
            title,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.2,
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
          padding: const EdgeInsets.fromLTRB(28, 20, 24, 10),
          child: Text(
            title,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.2,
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
            onOpen: () => actions.open(context, items[i]),
            onToggleFavorite: () => actions.toggleFavorite(items[i]),
            onTogglePlayed: () => actions.togglePlayed(items[i]),
          ),
        ),
      ],
    );
  }
}
