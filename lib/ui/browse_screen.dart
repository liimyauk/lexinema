import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../db/sources_repository.dart';
import '../l10n/app_strings.dart';
import '../sources/media_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'player_screen.dart';
import 'widgets/infuse_widgets.dart';

/// 文件源浏览器:选源 → 目录导航 → 点视频入队播放
/// (远程 HTTP 系条目自动走缓存代理)。
///
/// 视图记忆（P6 收尾：`file_browser_preferences` 接线，原版
/// `models/file_browser_view.dart` + `setFileBrowserLayout/setFileBrowserSort`）：
/// * `layout`：grid/list（DDL 默认 `grid`）；
/// * `sort`：name/size/date + 升降序（DDL 默认 `name`）；
/// * `folder_view`：目录导航 / 平铺（递归列出全部可播放文件，`flat`/`recursive`
///   AOT 词佐证）。
/// 每个源独立记忆（表主键 source_id）。
class BrowseScreen extends StatefulWidget {
  const BrowseScreen({super.key, this.initialSourceId, this.onBack});

  /// 从「文件」源列表进入时显示返回按钮（回到源列表）。
  final VoidCallback? onBack;
  final String? initialSourceId;

  @override
  State<BrowseScreen> createState() => _BrowseScreenState();
}

class _BrowseScreenState extends State<BrowseScreen> {
  String? _sourceId;
  String _path = '';
  List<RemoteEntry> _entries = const [];
  bool _loading = false;
  String _error = '';

  /// 视图偏好（内存副本；变更即落 `file_browser_preferences`）。
  FileBrowserPreferences _prefs = const FileBrowserPreferences(sourceId: 0);

  /// 平铺模式的递归上限（防止超大目录树把 UI 卡死）。
  static const _flatLimit = 2000;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = context.watch<AppState>();
    if (_sourceId == null && app.sourceConfigs.isNotEmpty) {
      _selectSource(widget.initialSourceId ?? app.sourceConfigs.first.id);
    } else if (_sourceId != null &&
        widget.initialSourceId != null &&
        widget.initialSourceId != _sourceId) {
      _selectSource(widget.initialSourceId!);
    }
  }

  Future<void> _selectSource(String id) async {
    setState(() {
      _sourceId = id;
      _path = '';
      _loading = true;
      _error = '';
    });
    await _loadPrefs();
    await _refresh();
  }

  Future<void> _loadPrefs() async {
    final app = context.read<AppState>();
    final sourceId = _sourceId;
    if (sourceId == null) return;
    final rowId = app.sourceRowId(sourceId);
    if (rowId == null) return;
    final prefs = app.sourcesRepository.preferences(rowId);
    if (mounted) setState(() => _prefs = prefs);
  }

  Future<void> _savePrefs(FileBrowserPreferences prefs) async {
    setState(() => _prefs = prefs);
    final app = context.read<AppState>();
    final sourceId = _sourceId;
    if (sourceId == null) return;
    final rowId = app.sourceRowId(sourceId);
    if (rowId == null) return;
    // 表主键是 sources 行 id，落库时换成行 id（内存副本可能还是 0）。
    app.sourcesRepository
        .savePreferences(FileBrowserPreferences(
      sourceId: rowId,
      folderView: prefs.folderView,
      layout: prefs.layout,
      sort: prefs.sort,
      sortDescending: prefs.sortDescending,
    ));
  }

  Future<void> _refresh() async {
    final app = context.read<AppState>();
    final src = app.sourceInstance(_sourceId!);
    if (src == null) return;
    setState(() => _loading = true);
    try {
      List<RemoteEntry> entries;
      if (_prefs.folderView) {
        entries = await _listFlat(src);
      } else {
        entries = await src.list(_path);
      }
      if (!mounted) return;
      setState(() {
        _entries = _sorted(entries);
        _error = '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 平铺视图：从根（或当前路径）递归列出全部可播放文件。
  Future<List<RemoteEntry>> _listFlat(MediaSource src) async {
    final out = <RemoteEntry>[];
    final queue = <String>[_path];
    while (queue.isNotEmpty && out.length < _flatLimit) {
      final dir = queue.removeAt(0);
      final entries = await src.list(dir);
      for (final e in entries) {
        if (e.isDir) {
          queue.add(e.path);
        } else if (e.playable) {
          out.add(e);
          if (out.length >= _flatLimit) break;
        }
      }
    }
    return out;
  }

  List<RemoteEntry> _sorted(List<RemoteEntry> entries) {
    final list = [...entries];
    final desc = _prefs.sortDescending ? -1 : 1;
    int byName(RemoteEntry a, RemoteEntry b) =>
        desc * a.name.toLowerCase().compareTo(b.name.toLowerCase());
    switch (_prefs.sort) {
      case 'size':
        list.sort((a, b) {
          final d = desc * ((a.size ?? -1).compareTo(b.size ?? -1));
          return d != 0 ? d : byName(a, b);
        });
      case 'date':
        // 目录条目没有稳定时间戳（源协议多数不给）：等价按名字排。
        list.sort(byName);
      default:
        // 目录置顶 + 名字序。
        list.sort((a, b) {
          if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
          return byName(a, b);
        });
    }
    return list;
  }

  Future<void> _open(RemoteEntry e) async {
    final app = context.read<AppState>();
    final src = app.sourceInstance(_sourceId!)!;
    if (e.isDir) {
      setState(() => _path = e.path);
      await _refresh();
      return;
    }
    if (!e.playable) return;
    try {
      final target = await src.openEntry(e);
      final item = await app.makeQueueItem(
        key: '$_sourceId:${e.path}',
        title: e.name,
        target: target,
        // 溯源：播放器据此定位 sources 行（外挂字幕登记 / 轨记忆）。
        sourceId: _sourceId,
      );
      app.playNow([item]);
      if (!mounted) return;
      await openPlayerScreen(context);
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(S.openFailed('$err'))));
      }
    }
  }

  Future<void> _up() async {
    if (_path.isEmpty) return;
    setState(() {
      final idx = _path.lastIndexOf('/');
      _path = idx <= 0 ? '' : _path.substring(0, idx);
    });
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final src = _sourceId == null ? null : app.sourceInstance(_sourceId!);
    return Scaffold(
      backgroundColor: LexinemaColors.background,
      body: Column(
        children: [
          SizedBox(
            height: 60,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 24, 4),
              child: Row(
                children: [
                  if (widget.onBack != null) ...[
                    Tooltip(
                      message: S.back,
                      child: Material(
                        color: LexinemaColors.card,
                        shape: CircleBorder(
                            side: BorderSide(color: LexinemaColors.divider)),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: widget.onBack,
                          child: SizedBox(
                            width: 34,
                            height: 34,
                            child: Icon(Icons.arrow_back,
                                size: 18, color: LexinemaColors.textPrimary),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Text(
                    S.fileSources,
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                      color: LexinemaColors.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  if (app.sourceConfigs.isNotEmpty) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 3),
                      decoration: BoxDecoration(
                        color: LexinemaColors.card,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: LexinemaColors.divider),
                      ),
                      child: DropdownButton<String>(
                        value: _sourceId,
                        isDense: true,
                        underline: const SizedBox.shrink(),
                        dropdownColor: LexinemaColors.card,
                        style: TextStyle(
                            fontSize: 13, color: LexinemaColors.textPrimary),
                        items: [
                          for (final cfg in app.sourceConfigs)
                            DropdownMenuItem(
                                value: cfg.id, child: Text(cfg.name)),
                        ],
                        onChanged: (v) => v == null ? null : _selectSource(v),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Tooltip(
                    message: S.scanLocalFolder,
                    child: Material(
                      color: LexinemaColors.card,
                      shape: CircleBorder(
                          side: BorderSide(color: LexinemaColors.divider)),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () async {
                          final n =
                              await context.read<AppState>().scanLocalLibrary();
                          if (context.mounted && n > 0) {
                            ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text(S.scannedVideos('$n'))));
                          }
                        },
                        child: SizedBox(
                          width: 34,
                          height: 34,
                          child: Icon(Icons.create_new_folder_outlined,
                              size: 18, color: LexinemaColors.textPrimary),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 10),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: LexinemaColors.card,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: LexinemaColors.divider),
              ),
              child: Row(
                children: [
                  IconButton(
                    onPressed: _up,
                    iconSize: 18,
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.arrow_upward_rounded,
                        color: LexinemaColors.textPrimary),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      _prefs.folderView ? S.flatAllFiles : '/$_path',
                      style: TextStyle(
                        fontFamily: 'Menlo',
                        fontSize: 12,
                        color: LexinemaColors.textSecondary,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  _viewMenu(),
                  IconButton(
                    onPressed: _refresh,
                    iconSize: 18,
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.refresh_rounded,
                        color: LexinemaColors.textSecondary),
                  ),
                ],
              ),
            ),
          ),
          if (_error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(_error,
                  style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : _entries.isEmpty
                    ? InfuseEmptyState(
                        icon: Icons.folder_open_rounded,
                        title: S.noVideosInDir,
                      )
                    : _prefs.layout == 'grid'
                        ? _gridView()
                        : _listView(),
          ),
          if (src != null &&
              (src.kind == SourceKind.emby || src.kind == SourceKind.jellyfin))
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(S.embyBrowseHint,
                  style: TextStyle(
                      fontSize: 11, color: LexinemaColors.textSecondary)),
            ),
        ],
      ),
    );
  }

  /// 视图菜单：平铺开关 / 布局 / 排序（全部落 `file_browser_preferences`）。
  Widget _viewMenu() {
    return PopupMenuButton<String>(
      tooltip: S.viewMenu,
      icon: const Icon(Icons.tune, size: 20),
      onSelected: (v) async {
        switch (v) {
          case 'flat':
            await _savePrefs(_prefs.copyWith(folderView: !_prefs.folderView));
            await _refresh();
          case 'layout':
            await _savePrefs(_prefs.copyWith(
                layout: _prefs.layout == 'grid' ? 'list' : 'grid'));
          case 'order':
            await _savePrefs(
                _prefs.copyWith(sortDescending: !_prefs.sortDescending));
            await _refresh();
          default:
            if (v.startsWith('sort:')) {
              await _savePrefs(_prefs.copyWith(sort: v.substring(5)));
              await _refresh();
            }
        }
      },
      itemBuilder: (context) => [
        CheckedPopupMenuItem(
          value: 'flat',
          checked: _prefs.folderView,
          child: Text(S.flatRecursive),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          enabled: false,
          child: Text(S.layoutWith(_prefs.layout == 'grid' ? S.layoutGrid : S.layoutList),
              style: TextStyle(fontSize: 12, color: LexinemaColors.textSecondary)),
        ),
        PopupMenuItem(value: 'layout', child: Text(S.toggleGridList)),
        const PopupMenuDivider(),
        for (final sort in [('name', S.sortByName), ('size', S.sortBySize), ('date', S.sortByDate)])
          CheckedPopupMenuItem(
            value: 'sort:${sort.$1}',
            checked: _prefs.sort == sort.$1,
            child: Text(sort.$2),
          ),
        PopupMenuItem(
          value: 'order',
          child: Text(_prefs.sortDescending ? S.sortDescending : S.sortAscending),
        ),
      ],
    );
  }

  Widget _gridView() {
    return GridView.builder(
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 150,
        childAspectRatio: 1.15,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
      ),
      itemCount: _entries.length,
      itemBuilder: (context, i) {
        final e = _entries[i];
        return InkWell(
          onTap: () => _open(e),
          onSecondaryTapUp: (details) =>
              _revealMenu(e, details.globalPosition),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            decoration: BoxDecoration(
              color: LexinemaColors.card,
              borderRadius: BorderRadius.circular(10),
            ),
            padding: const EdgeInsets.all(10),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  e.isDir
                      ? Icons.folder
                      : e.playable
                          ? Icons.play_circle_outline
                          : Icons.insert_drive_file_outlined,
                  size: 34,
                  color: e.playable
                      ? Theme.of(context).colorScheme.primary
                      : LexinemaColors.textSecondary,
                ),
                const SizedBox(height: 6),
                Text(
                  e.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 12, color: LexinemaColors.textPrimary),
                ),
                if (e.size != null)
                  Text('${(e.size! / 1024 / 1024).toStringAsFixed(1)} MB',
                      style: TextStyle(
                          fontSize: 10, color: LexinemaColors.textSecondary)),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _listView() {
    return ListView.builder(
      itemCount: _entries.length,
      itemBuilder: (context, i) {
        final e = _entries[i];
        return GestureDetector(
          onSecondaryTapUp: (details) =>
              _revealMenu(e, details.globalPosition),
          child: ListTile(
            leading: Icon(
              e.isDir
                  ? Icons.folder
                  : e.playable
                      ? Icons.play_circle_outline
                      : Icons.insert_drive_file_outlined,
              color:
                  e.playable ? Theme.of(context).colorScheme.primary : null,
            ),
            title: Text(e.name),
            subtitle: e.size != null
                ? Text('${(e.size! / 1024 / 1024).toStringAsFixed(1)} MB',
                    style: const TextStyle(fontSize: 11))
                : null,
            onTap: () => _open(e),
          ),
        );
      },
    );
  }

  /// 右键菜单：本地文件夹源的条目可以「在 Finder 中显示」
  /// （1.1.1 `services/reveal_in_file_manager.dart`；远程源无对应语义）。
  Future<void> _revealMenu(RemoteEntry entry, Offset position) async {
    final app = context.read<AppState>();
    final sourceId = _sourceId;
    if (sourceId == null) return;
    if (app.sourceInstance(sourceId)?.kind != SourceKind.local) return;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox;
    final overlayRect = Offset.zero & overlay.size;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        position & const Size(1, 1),
        overlayRect,
      ),
      items: [
        PopupMenuItem(value: 'reveal', child: Text(S.revealInFileManager)),
      ],
    );
    if (action == 'reveal') {
      await app.revealService.reveal(entry.path);
    }
  }
}
