import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../services/network_exception.dart';
import '../sources/jellyfin/jellyfin_api_gateway.dart'
    show JellyfinAuthException;
import '../sources/jellyfin/jellyfin_emby_source.dart';
import '../sources/media_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'app_shell.dart';
import 'server_item_actions.dart';
import 'widgets/catalog_card.dart';
import 'widgets/infuse_widgets.dart';

/// 「查看全部」全量列表页（Infuse 风格顶栏 + 媒体海报网格）。
class SectionItemsScreen extends StatefulWidget {
  const SectionItemsScreen({
    super.key,
    required this.sourceId,
    required this.title,
    required this.loader,
  });

  final String sourceId;
  final String title;

  /// 栏目数据（进入时取一次；刷新按钮重取）。
  final Future<List<CatalogItem>> Function() loader;

  @override
  State<SectionItemsScreen> createState() => _SectionItemsScreenState();
}

class _SectionItemsScreenState extends State<SectionItemsScreen> {
  List<CatalogItem>? _items;
  String _error = '';
  bool _needsReauth = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  AppState get _app => context.read<AppState>();

  JellyfinEmbySource? get _source {
    final src = _app.sourceInstance(widget.sourceId);
    return src is JellyfinEmbySource ? src : null;
  }

  ServerItemActions _actions() => ServerItemActions(
      context, widget.sourceId, () async => _load(force: true));

  void _handleError(Object e) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (e is JellyfinAuthException) {
        _error = e.message;
        _needsReauth = true;
      } else if (e is SourceUnreachableException) {
        _error = S.cannotConnectSourceHint;
      } else {
        _error = S.serverUnavailable;
      }
    });
  }

  Future<void> _load({bool force = false}) async {
    if (_source == null) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await _app.loginSource(widget.sourceId);
      _needsReauth = false;
      final items = await widget.loader();
      if (!mounted) return;
      setState(() {
        _items = items;
        _busy = false;
      });
    } catch (e) {
      _handleError(e);
    }
  }

  Future<void> _relogin() async {
    try {
      await _app.loginSource(widget.sourceId, force: true);
      _needsReauth = false;
      await _load(force: true);
    } catch (e) {
      _handleError(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        PageHeader(
          title: widget.title,
          leading: _circleButton(
            tooltip: S.back,
            icon: Icons.arrow_back,
            onTap: () => Navigator.of(context).maybePop(),
          ),
          actions: [
            if (_needsReauth) ...[
              TextButton(onPressed: _relogin, child: Text(S.relogin)),
              const SizedBox(width: 6),
            ],
            _circleButton(
              tooltip: S.refresh,
              icon: Icons.refresh_rounded,
              onTap: () => _load(force: true),
            ),
          ],
        ),
        Expanded(child: _body()),
      ],
    );
  }

  Widget _circleButton({
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: LexinemaColors.card,
        shape: CircleBorder(side: BorderSide(color: LexinemaColors.divider)),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 34,
            height: 34,
            child: Icon(icon, size: 18, color: LexinemaColors.textPrimary),
          ),
        ),
      ),
    );
  }

  Widget _body() {
    if (_error.isNotEmpty) {
      return InfuseEmptyState(
        icon: Icons.cloud_off_rounded,
        title: _error,
        action: _needsReauth
            ? FilledButton(
                onPressed: _relogin,
                style: FilledButton.styleFrom(
                  backgroundColor: LexinemaColors.accent,
                  foregroundColor: Colors.white,
                ),
                child: Text(S.relogin),
              )
            : null,
      );
    }
    final items = _items;
    if (_busy && items == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (items == null) return const SizedBox.shrink();
    if (items.isEmpty) {
      return InfuseEmptyState(
        icon: Icons.movie_filter_outlined,
        title: S.emptyVideos,
      );
    }
    return CatalogGrid(
      items: items,
      onOpen: (item) => _actions().open(context, item),
      onToggleFavorite: (item) => _actions().toggleFavorite(item),
      onTogglePlayed: (item) => _actions().togglePlayed(item),
    );
  }
}
