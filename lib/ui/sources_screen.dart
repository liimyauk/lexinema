import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../models/app_settings.dart';
import '../services/network_exception.dart';
import '../sources/media_source.dart';
import '../sources/plex/plex_connections.dart';
import '../sources/plex/plex_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'widgets/infuse_widgets.dart';

/// 源管理页的两种作用域（原版把它们分成两个顶级页）：
/// * [servers]：侧栏「服务器」——Emby / Jellyfin / Plex；
/// * [files]：侧栏「文件」——本地 / SMB / FTP / WebDAV / NFS。
enum SourceScope { servers, files }

/// 添加源时可选的类型（原版两个页面的「添加」菜单不同）。
List<SourceKind> addKindsForScope(SourceScope scope) => switch (scope) {
      SourceScope.servers => const [
          SourceKind.emby,
          SourceKind.jellyfin,
          SourceKind.plex,
        ],
      SourceScope.files => const [
          SourceKind.local,
          SourceKind.smb,
          SourceKind.ftp,
          SourceKind.webdav,
          SourceKind.nfs,
        ],
    };

/// 该源是否属于当前页面（纯函数，契约测试用）。
bool sourceMatchesScope(SourceConfig cfg, SourceScope scope) =>
    scope == SourceScope.servers
        ? isServerSourceKind(cfg.kind)
        : isFileSourceKind(cfg.kind);

/// 1.2.2：服务器/来源自定义图标库（键 → IconData）。
const Map<String, IconData> serverCustomIcons = <String, IconData>{
  'dns': Icons.dns_rounded,
  'cloud': Icons.cloud_rounded,
  'home': Icons.home_rounded,
  'tv': Icons.tv_rounded,
  'movie': Icons.movie_rounded,
  'storage': Icons.storage_rounded,
  'public': Icons.public_rounded,
  'rocket': Icons.rocket_launch_rounded,
  'star': Icons.star_rounded,
  'favorite': Icons.favorite_rounded,
  'bolt': Icons.bolt_rounded,
  'folder': Icons.folder_rounded,
};

/// 根据来源配置解析应显示的图标（优先自定义图标，否则按类型默认）。
IconData sourceIconFor(SourceConfig cfg) {
  final key = cfg.extra['customIcon']?.toString();
  if (key != null && serverCustomIcons.containsKey(key)) {
    return serverCustomIcons[key]!;
  }
  return switch (cfg.kind) {
    SourceKind.local => Icons.folder_rounded,
    SourceKind.plex ||
    SourceKind.emby ||
    SourceKind.jellyfin =>
      Icons.dns_rounded,
    _ => Icons.lan_rounded,
  };
}

/// 读取来源备注列表（1.2.2：每台服务器支持多条备注）。
List<String> sourceNotesOf(SourceConfig cfg) {
  final raw = cfg.extra['notes'];
  if (raw is List) {
    return raw
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }
  return const [];
}

enum SourceSort { added, name }

/// 服务器 / 文件源管理页。
///
/// 原版两页同构：标题（服务器 / 文件）+ 右侧「排序」+ 蓝色「添加」按钮，
/// 空态文案各自不同（真机取证：`analysis/ui_orig_collapsed_servers.png`、
/// `ui_orig_collapsed_files.png`）。克隆此前两页混在「管理服务器」里，
/// 且文件源没有添加入口（只能靠扫描本地目录自动建源）。
class SourcesScreen extends StatefulWidget {
  const SourcesScreen({
    super.key,
    this.scope = SourceScope.servers,
    this.collapsed = false,
    this.onOpenFileSource,
    this.onOpenServerSource,
  });

  final SourceScope scope;
  final bool collapsed;

  /// 文件源点击 → 打开该源的文件浏览页（由 AppShell 切内容页）。
  final ValueChanged<SourceConfig>? onOpenFileSource;

  /// 服务器源点击 → 打开该服务器的媒体库页。
  final ValueChanged<SourceConfig>? onOpenServerSource;

  @override
  State<SourcesScreen> createState() => _SourcesScreenState();
}

class _SourcesScreenState extends State<SourcesScreen> {
  SourceSort _sort = SourceSort.added;

  String get _title =>
      widget.scope == SourceScope.servers ? S.servers : S.files;

  String get _emptyHint => widget.scope == SourceScope.servers
      ? S.emptyServersHint
      : S.emptyFileSourcesHint;

  List<SourceConfig> _sorted(List<SourceConfig> sources) {
    final list = List<SourceConfig>.of(sources);
    if (_sort == SourceSort.name) {
      list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    }
    return list;
  }

  Future<void> _addDialog() async {
    final app = context.read<AppState>();
    final kind = await showDialog<SourceKind>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(S.addSourceDialog),
        children: [
          for (final option in addKindsForScope(widget.scope))
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, option),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(children: [
                  Icon(
                    switch (option) {
                      SourceKind.plex ||
                      SourceKind.emby ||
                      SourceKind.jellyfin =>
                        Icons.dns,
                      SourceKind.local => Icons.folder,
                      _ => Icons.lan,
                    },
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Text(option == SourceKind.local
                      ? S.localFolder
                      : sourceKindLabel(option)),
                ]),
              ),
            ),
        ],
      ),
    );
    if (kind == null || !mounted) return;

    // 等第一个对话框的 pop 动画走完再 push 表单：同一帧里连续
    // pop+push 会让新路由被旧路由的收尾一起弹掉（真机实测）。
    await Future<void>.delayed(const Duration(milliseconds: 220));
    if (!mounted) return;

    final result = await showDialog<Map<String, String>>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _SourceForm(kind: kind),
    );
    if (result == null) return;
    if (kind == SourceKind.local &&
        (result['address'] ?? '').trim().isEmpty) {
      _toast(S.chooseFolder);
      return;
    }
    final id = '${kind.name}-${DateTime.now().millisecondsSinceEpoch}';
    final manualAddress = (result['address'] ?? '').trim();
    final preferred = (result['preferredAddress'] ?? '').trim();
    final extra = <String, dynamic>{
      if (kind == SourceKind.smb) 'share': result['share'] ?? 'share',
      if (kind == SourceKind.ftp) 'port': result['port'] ?? '21',
      if (kind == SourceKind.nfs) 'export': result['export'] ?? '/',
      // 1.1.1 服务器源多地址：初始候选 = 主地址 + 手动输入；preferred 落首选。
      if (isServerSourceKind(kind))
        'connectionsJson': encodePlexConnections(PlexConnectionPlan(
          candidates: <String>[
            if (manualAddress.isNotEmpty) manualAddress,
            ...(result['extraAddresses'] ?? '')
                .split('\n')
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty),
          ],
          preferred: preferred.isEmpty ? null : preferred,
        )),
    };
    final cfg = SourceConfig(
      id: id,
      kind: kind,
      name: result['name'] ?? sourceKindLabel(kind),
      address: result['address'] ?? '',
      username: result['username'] ?? '',
      password: result['password'] ?? '',
      extra: extra,
    );
    await app.addSource(cfg);
    // Emby/Jellyfin：添加时即校验登录（原版同样在添加时登录并落会话）。
    // 失败不删源（仍是有效配置，只是需要重新登录），只提示。
    if (kind == SourceKind.emby || kind == SourceKind.jellyfin) {
      await _login(cfg);
    }
  }

  /// 登录服务器源并在失败时按契约文案提示。
  Future<void> _login(SourceConfig cfg) async {
    final app = context.read<AppState>();
    try {
      await app.loginSource(cfg.id, force: true);
      _toast(S.signedInTo(cfg.name));
    } catch (e) {
      _toast(e is SourceUnreachableException
          ? S.cannotConnectSourceHint
          : '$e');
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  /// 源编辑（1.1.1 source_editor_dialog + 1.2.1 单源代理 + 1.2.2 备注与自定义图标）。
  Future<void> _editDialog(AppState app, SourceConfig cfg) async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _EditSourceDialog(config: cfg),
    );
    if (result == null) return;
    final nextExtra = Map<String, dynamic>.from(cfg.extra)
      ..['connectionsJson'] = result['connectionsJson']
      ..['proxyMode'] = result['proxyMode']
      ..['customIcon'] = result['customIcon']
      ..['notes'] = result['notes'];
    final updated = SourceConfig(
      id: cfg.id,
      kind: cfg.kind,
      name: result['name'] as String? ?? cfg.name,
      address: cfg.address,
      username: cfg.username,
      password: cfg.password,
      extra: nextExtra,
    );
    await app.updateSourceConfig(updated);
    _toast(S.save);
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final sources = _sorted(
      app.sourceConfigs
          .where((cfg) => sourceMatchesScope(cfg, widget.scope))
          .toList(),
    );
    return Column(
      children: [
        SizedBox(
          height: 60,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(28, 16, 24, 4),
            child: Row(
              children: [
                Text(
                  _title,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                    color: LexinemaColors.textPrimary,
                  ),
                ),
                if (sources.isNotEmpty) ...[
                  const SizedBox(width: 10),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: LexinemaColors.card,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: LexinemaColors.divider),
                    ),
                    child: Text(
                      '${sources.length}',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: LexinemaColors.textSecondary,
                      ),
                    ),
                  ),
                ],
                const Spacer(),
                _sortButton(),
                const SizedBox(width: 10),
                _addButton(),
              ],
            ),
          ),
        ),
        Expanded(
          child: sources.isEmpty
              ? InfuseEmptyState(
                  icon: widget.scope == SourceScope.servers
                      ? Icons.dns_outlined
                      : Icons.folder_open_rounded,
                  title: _emptyHint,
                  action: _addButton(),
                )
              : GridView.builder(
                  padding: const EdgeInsets.fromLTRB(28, 12, 28, 28),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 420,
                    mainAxisExtent: 120,
                    crossAxisSpacing: 14,
                    mainAxisSpacing: 14,
                  ),
                  itemCount: sources.length,
                  itemBuilder: (context, i) => _InfuseSourceCard(
                    cfg: sources[i],
                    needsReauth: isServerSourceKind(sources[i].kind) &&
                        app.sourceNeedsReauth(sources[i].id),
                    onTap: isServerSourceKind(sources[i].kind)
                        ? (widget.onOpenServerSource == null
                            ? null
                            : () => widget.onOpenServerSource!(sources[i]))
                        : (widget.onOpenFileSource == null
                            ? null
                            : () => widget.onOpenFileSource!(sources[i])),
                    onEdit: () => _editDialog(app, sources[i]),
                    onLogin: () => _login(sources[i]),
                    onLogout: () {
                      app.signOutSource(sources[i].id);
                      _toast(S.signedOut);
                    },
                    onDelete: () => app.removeSource(sources[i].id),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _sortButton() {
    return PopupMenuButton<SourceSort>(
      tooltip: S.sort,
      onSelected: (value) => setState(() => _sort = value),
      itemBuilder: (_) => [
        CheckedPopupMenuItem(
          value: SourceSort.added,
          checked: _sort == SourceSort.added,
          child: Text(S.sortByDate),
        ),
        CheckedPopupMenuItem(
          value: SourceSort.name,
          checked: _sort == SourceSort.name,
          child: Text(S.sortByName),
        ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: LexinemaColors.card,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: LexinemaColors.divider),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.swap_vert_rounded,
                size: 16, color: LexinemaColors.textSecondary),
            const SizedBox(width: 5),
            Text(
              S.sort,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: LexinemaColors.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _addButton() {
    return FilledButton.icon(
      onPressed: _addDialog,
      icon: const Icon(Icons.add_rounded, size: 18),
      label: Text(S.add, style: const TextStyle(fontSize: 13.5)),
      style: FilledButton.styleFrom(
        backgroundColor: LexinemaColors.accent,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _SourceForm extends StatefulWidget {
  const _SourceForm({required this.kind});
  final SourceKind kind;

  @override
  State<_SourceForm> createState() => _SourceFormState();
}

class _SourceFormState extends State<_SourceForm> {
  final _name = TextEditingController();
  final _address = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _share = TextEditingController(text: 'share');
  final _port = TextEditingController(text: '21');
  final _export = TextEditingController(text: '/');

  /// Plex 高级选项：连接候选（手动补充）与首选地址。
  /// plex.tv `/resources` 的其余候选在连接时自动补齐（probePlexAddresses）。
  final List<String> _extraAddresses = [];
  String? _preferredAddress; // null = 自动
  bool _advancedOpen = false;

  /// 表单校验错误（P12 #10：仅本地目录为空会提示 → 全字段校验）。
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    _username.dispose();
    _password.dispose();
    _share.dispose();
    _port.dispose();
    _export.dispose();
    super.dispose();
  }

  Future<void> _pickFolder() async {
    final path = await getDirectoryPath();
    if (path != null && path.isNotEmpty) {
      setState(() => _address.text = path);
    }
  }

  /// 「手动输入…」：把一个地址追加进候选（可被选为首选地址）。
  Future<void> _manualAddress() async {
    final controller = TextEditingController();
    final String? value;
    try {
      value = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(S.manualInput),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              labelText: S.serverAddressPlex,
              helperText: S.addressFailoverHint,
            ),
            onSubmitted: (v) => Navigator.pop(ctx, v),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(S.cancel)),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: Text(S.save),
            ),
          ],
        ),
      );
    } finally {
      controller.dispose();
    }
    if (!mounted || value == null || value.isEmpty) return;
    if (!_extraAddresses.contains(value)) {
      setState(() => _extraAddresses.add(value!));
    }
    setState(() => _preferredAddress = value!);
  }

  /// 首选地址的可选项：自动 + 主地址 + 手动候选。
  List<String> get _preferredChoices => <String>[
        if (_address.text.trim().isNotEmpty) _address.text.trim(),
        ..._extraAddresses,
      ];

  /// 表单校验（P12 #10）：地址必填与形态、FTP 端口数字、SMB 共享名必填。
  /// Plex 宽松：地址与 token 都可空（plex.tv 发现 + PIN 登录路径）。
  String? _validate() {
    final address = _address.text.trim();
    switch (widget.kind) {
      case SourceKind.local:
        if (address.isEmpty) return S.chooseFolder;
        return null;
      case SourceKind.plex:
        return null;
      case SourceKind.emby:
      case SourceKind.jellyfin:
      case SourceKind.webdav:
        if (address.isEmpty) return S.fieldRequired;
        if (!_looksLikeAddress(address)) return S.invalidAddress;
        return null;
      case SourceKind.smb:
        if (address.isEmpty) return S.fieldRequired;
        if (_share.text.trim().isEmpty) return S.fieldRequired;
        return null;
      case SourceKind.nfs:
        if (address.isEmpty) return S.fieldRequired;
        if (_export.text.trim().isEmpty) return S.fieldRequired;
        return null;
      case SourceKind.ftp:
        if (address.isEmpty) return S.fieldRequired;
        if (int.tryParse(_port.text.trim()) == null) return S.invalidPort;
        return null;
      case SourceKind.remoteFiles:
        return null;
    }
  }

  /// 宽松地址形态：host[:port]、host/path 或 http(s)://…（拒绝纯文本带空格）。
  bool _looksLikeAddress(String value) {
    if (value.contains(' ')) return false;
    if (value.startsWith('http://') || value.startsWith('https://')) {
      return value.length > 'http://'.length;
    }
    return RegExp(r'^[A-Za-z0-9._-]+(:\d+)?(/[A-Za-z0-9._\-/]*)?$')
        .hasMatch(value);
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.kind == SourceKind.local
        ? S.localFolder
        : sourceKindLabel(widget.kind);
    return AlertDialog(
      title: Text(S.addSourceKind(title)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              decoration: InputDecoration(labelText: S.displayName),
            ),
            TextField(
              controller: _address,
              decoration: InputDecoration(
                labelText: switch (widget.kind) {
                  SourceKind.webdav => S.serverAddressWebdav,
                  SourceKind.emby || SourceKind.jellyfin =>
                    S.serverAddressEmby,
                  SourceKind.plex => S.serverAddressPlex,
                  SourceKind.ftp => S.hostField,
                  SourceKind.smb => S.hostField,
                  SourceKind.nfs => S.hostField,
                  _ => S.rootPath,
                },
                suffixIcon: widget.kind == SourceKind.local
                    ? IconButton(
                        tooltip: S.chooseFolder,
                        icon: const Icon(Icons.folder_open, size: 20),
                        onPressed: _pickFolder,
                      )
                    : null,
              ),
            ),
            if (widget.kind == SourceKind.smb)
              TextField(
                  controller: _share,
                  decoration: InputDecoration(labelText: S.shareName)),
            if (widget.kind == SourceKind.nfs)
              TextField(
                  controller: _export,
                  decoration: InputDecoration(labelText: S.exportPath)),
            if (widget.kind == SourceKind.ftp)
              TextField(
                  controller: _port,
                  decoration: InputDecoration(labelText: S.portField)),
            if (widget.kind != SourceKind.local) ...[
              TextField(
                controller: _username,
                decoration: InputDecoration(labelText: S.usernameOptional),
              ),
              TextField(
                controller: _password,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: widget.kind == SourceKind.plex
                      ? S.plexTokenField
                      : S.passwordOptional,
                ),
              ),
            ],
            if (_error != null)
              Align(
                alignment: Alignment.centerLeft,
                child: Text(_error!,
                    style: TextStyle(
                        fontSize: 12, color: Colors.redAccent)),
              ),
            // 1.1.1 高级选项（服务器源多地址）：首选地址 + 手动输入候选。
            if (isServerSourceKind(widget.kind)) ...[
              ExpansionTile(
                initiallyExpanded: _advancedOpen,
                onExpansionChanged: (v) => setState(() => _advancedOpen = v),
                tilePadding: EdgeInsets.zero,
                childrenPadding: EdgeInsets.zero,
                title: Text(S.advancedOptions,
                    style: const TextStyle(fontSize: 14)),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(S.addressFailoverHint,
                          style: TextStyle(
                              fontSize: 12, color: LexinemaColors.textSecondary)),
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(child: Text(S.preferredAddress)),
                      _PreferredAddressDropdown(
                        choices: _preferredChoices,
                        value: _preferredAddress,
                        onAuto: () => setState(() => _preferredAddress = null),
                        onPick: (value) =>
                            setState(() => _preferredAddress = value),
                        onManual: _manualAddress,
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(S.cancel),
        ),
        FilledButton(
          onPressed: () {
            final error = _validate();
            if (error != null) {
              setState(() => _error = error);
              return;
            }
            Navigator.pop(context, {
              'name': _name.text.trim().isEmpty
                  ? title
                  : _name.text.trim(),
              'address': _address.text.trim(),
              'username': _username.text.trim(),
              'password': _password.text,
              'share': _share.text.trim(),
              'port': _port.text.trim(),
              'export': _export.text.trim(),
              if (isServerSourceKind(widget.kind)) ...{
                'preferredAddress': _preferredAddress ?? '',
                'extraAddresses': _extraAddresses.join('\n'),
              },
            });
          },
          child: Text(S.save),
        ),
      ],
    );
  }
}

/// 首选地址行：下拉（自动 / 已知候选 / 手动输入…）。
class _PreferredAddressDropdown extends StatelessWidget {
  const _PreferredAddressDropdown({
    required this.choices,
    required this.value,
    required this.onAuto,
    required this.onPick,
    required this.onManual,
  });

  final List<String> choices;
  final String? value;
  final VoidCallback onAuto;
  final ValueChanged<String> onPick;
  final VoidCallback onManual;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: S.preferredAddress,
      onSelected: (value) {
        if (value == '__auto__') {
          onAuto();
        } else if (value == '__manual__') {
          onManual();
        } else {
          onPick(value);
        }
      },
      itemBuilder: (ctx) => [
        PopupMenuItem(
          value: '__auto__',
          child: Row(children: [
            if (value == null) const Icon(Icons.check, size: 16),
            if (value == null) const SizedBox(width: 6),
            Text(S.preferredAddressAuto),
          ]),
        ),
        for (final choice in choices)
          PopupMenuItem(
            value: choice,
            child: Row(children: [
              if (value == choice) const Icon(Icons.check, size: 16),
              if (value == choice) const SizedBox(width: 6),
              Expanded(child: Text(choice, overflow: TextOverflow.ellipsis)),
            ]),
          ),
        const PopupMenuDivider(),
        PopupMenuItem(value: '__manual__', child: Text(S.manualInput)),
      ],
      child: Container(
        constraints: const BoxConstraints(minWidth: 120, maxWidth: 220),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          border: Border.all(color: LexinemaColors.divider),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                value ?? S.preferredAddressAuto,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13),
              ),
            ),
            const SizedBox(width: 6),
            const Icon(Icons.arrow_drop_down, size: 18),
          ],
        ),
      ),
    );
  }
}

/// 源编辑对话框（1.1.1 `screens/settings/source_editor_dialog.dart` 的克隆面）：
/// 改名 + 连接设置（候选地址 / 首选地址 / 手动输入…）+ Plex 账户登录（PIN）。
/// 保存走 [AppState.updateSourceConfig]（同步 `connections_json` 列）。
class _EditSourceDialog extends StatefulWidget {
  const _EditSourceDialog({required this.config});

  final SourceConfig config;

  @override
  State<_EditSourceDialog> createState() => _EditSourceDialogState();
}

class _EditSourceDialogState extends State<_EditSourceDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.config.name);
  late List<String> _candidates;
  late String? _preferred;
  late SourceProxyMode _proxyMode;
  late String? _customIcon;
  late List<String> _notes;
  final TextEditingController _noteInput = TextEditingController();
  bool _advancedOpen = false;
  bool _pinWaiting = false;

  @override
  void initState() {
    super.initState();
    final plan = decodePlexConnections(
        widget.config.extra['connectionsJson'] as String?);
    _candidates = [...plan.candidates];
    _preferred = plan.preferred;
    _proxyMode =
        SourceProxyMode.fromWire(widget.config.extra['proxyMode']?.toString());
    _customIcon = widget.config.extra['customIcon']?.toString();
    _notes = List<String>.of(sourceNotesOf(widget.config));
  }

  @override
  void dispose() {
    _name.dispose();
    _noteInput.dispose();
    super.dispose();
  }

  void _addNote(String text) {
    final clean = text.trim();
    if (clean.isEmpty || _notes.contains(clean)) return;
    setState(() {
      _notes.add(clean);
      _noteInput.clear();
    });
  }

  Future<void> _manualAddress() async {
    final controller = TextEditingController();
    final String? value;
    try {
      value = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(S.manualInput),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              labelText: S.serverAddressPlex,
              helperText: S.addressFailoverHint,
            ),
            onSubmitted: (v) => Navigator.pop(ctx, v),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(S.cancel)),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: Text(S.save),
            ),
          ],
        ),
      );
    } finally {
      controller.dispose();
    }
    if (!mounted || value == null || value.isEmpty) return;
    if (!_candidates.contains(value)) {
      setState(() => _candidates.add(value!));
    }
    setState(() => _preferred = value!);
  }

  /// Plex 账户登录（PIN OAuth）：begin → 打开授权页 → 轮询。
  /// 成功后令牌写 `source.account.<ref>`（1.1.1 账户令牌通道，跨源共享），
  /// 源配置只落 `accountRef` 引用。
  Future<void> _plexPinLogin() async {
    final app = context.read<AppState>();
    final source = app.sourceInstance(widget.config.id);
    if (source is! PlexSource) return;
    setState(() => _pinWaiting = true);
    try {
      final service = source.pinAuth();
      final challenge = await service.begin();
      await Process.run('open', [challenge.authorizationUrl]);
      final pin = await service.waitForToken();
      final token = pin.authToken;
      if (token == null || token.isEmpty) {
        throw StateError('empty plex auth token');
      }
      const accountRef = 'plex';
      await app.writeAccountToken(accountRef, token);
      final extra = Map<String, dynamic>.from(widget.config.extra)
        ..['accountRef'] = accountRef
        ..remove('token');
      if (!mounted) return;
      setState(() {
        widget.config.extra = extra;
        _pinWaiting = false;
      });
      _toastSnack(S.plexPinDone);
    } catch (_) {
      if (!mounted) return;
      setState(() => _pinWaiting = false);
      _toastSnack(S.updateCheckFailed);
    }
  }

  void _toastSnack(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.config;
    return AlertDialog(
      title: Text(S.editAction),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              decoration: InputDecoration(labelText: S.displayName),
            ),
            if (isServerSourceKind(cfg.kind)) ...[
              ExpansionTile(
                initiallyExpanded: _advancedOpen,
                onExpansionChanged: (v) => setState(() => _advancedOpen = v),
                tilePadding: EdgeInsets.zero,
                childrenPadding: EdgeInsets.zero,
                title: Text(S.advancedOptions,
                    style: const TextStyle(fontSize: 14)),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(S.addressFailoverHint,
                          style: TextStyle(
                              fontSize: 12,
                              color: LexinemaColors.textSecondary)),
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(child: Text(S.preferredAddress)),
                      _PreferredAddressDropdown(
                        choices: _candidates,
                        value: _preferred,
                        onAuto: () => setState(() => _preferred = null),
                        onPick: (value) =>
                            setState(() => _preferred = value),
                        onManual: _manualAddress,
                      ),
                    ],
                  ),
                  if (cfg.kind == SourceKind.plex) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            cfg.extra['accountRef'] == null
                                ? S.plexTokenField
                                : S.plexPinDone,
                            style: TextStyle(
                                fontSize: 12,
                                color: LexinemaColors.textSecondary),
                          ),
                        ),
                        TextButton(
                          onPressed: _pinWaiting ? null : _plexPinLogin,
                          child: Text(_pinWaiting
                              ? S.plexPinWaiting
                              : S.plexPinOpenPage),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ],
            const SizedBox(height: 12),
            // 1.2.1：单源代理覆盖
            Row(
              children: [
                Expanded(
                  child: Text(
                    S.locale.languageCode == 'zh' ? '网络代理' : 'Network Proxy',
                    style: const TextStyle(fontSize: 13.5),
                  ),
                ),
                DropdownButton<SourceProxyMode>(
                  value: _proxyMode,
                  isDense: true,
                  items: [
                    for (final m in SourceProxyMode.values)
                      DropdownMenuItem(value: m, child: Text(m.label)),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _proxyMode = v);
                  },
                ),
              ],
            ),
            const SizedBox(height: 12),
            // 1.2.2：自定义图标选择
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                S.locale.languageCode == 'zh' ? '自定义图标' : 'Custom Icon',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: LexinemaColors.textSecondary,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final entry in serverCustomIcons.entries)
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => setState(() => _customIcon =
                        _customIcon == entry.key ? null : entry.key),
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: _customIcon == entry.key
                            ? LexinemaColors.accent.withValues(alpha: 0.2)
                            : LexinemaColors.card,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: _customIcon == entry.key
                              ? LexinemaColors.accent
                              : LexinemaColors.divider,
                        ),
                      ),
                      child: Icon(
                        entry.value,
                        size: 18,
                        color: _customIcon == entry.key
                            ? LexinemaColors.accent
                            : LexinemaColors.textSecondary,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            // 1.2.2：备注管理（支持多条备注与快捷备注）
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                S.locale.languageCode == 'zh' ? '备注管理' : 'Manage Notes',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: LexinemaColors.textSecondary,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _noteInput,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: S.locale.languageCode == 'zh'
                          ? '添加备注…'
                          : 'Add a note…',
                    ),
                    onSubmitted: _addNote,
                  ),
                ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: S.add,
                  icon: const Icon(Icons.add_circle_outline, size: 20),
                  onPressed: () => _addNote(_noteInput.text),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final quick in S.locale.languageCode == 'zh'
                    ? const ['主力服', '备用', '4K', '直连', '代理']
                    : const ['Primary', 'Backup', '4K', 'Direct', 'Proxy'])
                  ActionChip(
                    label: Text(quick, style: const TextStyle(fontSize: 11)),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _addNote(quick),
                  ),
              ],
            ),
            if (_notes.isNotEmpty) ...[
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final note in _notes)
                    InputChip(
                      label: Text(note, style: const TextStyle(fontSize: 11.5)),
                      visualDensity: VisualDensity.compact,
                      onDeleted: () => setState(() => _notes.remove(note)),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(S.cancel),
        ),
        FilledButton(
          onPressed: () {
            final plan = PlexConnectionPlan(
              candidates: _candidates,
              preferred: _preferred,
            );
            Navigator.pop(context, <String, dynamic>{
              'name': _name.text.trim().isEmpty
                  ? widget.config.name
                  : _name.text.trim(),
              'connectionsJson': _candidates.isEmpty && _preferred == null
                  ? null
                  : encodePlexConnections(plan),
              'proxyMode': _proxyMode.wire,
              'customIcon': _customIcon,
              'notes': _notes,
            });
          },
          child: Text(S.save),
        ),
      ],
    );
  }
}

/// Infuse 风格媒体服务器 / 文件源卡片（带协议徽章、状态提示与悬停高亮）。
class _InfuseSourceCard extends StatefulWidget {
  const _InfuseSourceCard({
    required this.cfg,
    required this.needsReauth,
    required this.onTap,
    required this.onEdit,
    required this.onLogin,
    required this.onLogout,
    required this.onDelete,
  });

  final SourceConfig cfg;
  final bool needsReauth;
  final VoidCallback? onTap;
  final VoidCallback onEdit;
  final VoidCallback onLogin;
  final VoidCallback onLogout;
  final VoidCallback onDelete;

  @override
  State<_InfuseSourceCard> createState() => _InfuseSourceCardState();
}

class _InfuseSourceCardState extends State<_InfuseSourceCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final cfg = widget.cfg;
    final server = isServerSourceKind(cfg.kind);
    final badgeColor = switch (cfg.kind) {
      SourceKind.emby ||
      SourceKind.jellyfin ||
      SourceKind.plex =>
        LexinemaColors.accent,
      SourceKind.local => const Color(0xFFE59B38),
      _ => const Color(0xFF4A90E2),
    };
    final addressText = '${cfg.address}'
        '${cfg.kind == SourceKind.smb ? '/${cfg.extra['share'] ?? ''}' : ''}'
        '${cfg.kind == SourceKind.nfs ? ':${cfg.extra['export'] ?? '/'}' : ''}';

    return MouseRegion(
      cursor: widget.onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.fromLTRB(16, 14, 10, 14),
          decoration: BoxDecoration(
            color: LexinemaColors.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _hovered
                  ? LexinemaColors.accent.withValues(alpha: 0.5)
                  : LexinemaColors.divider,
            ),
            boxShadow: _hovered
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: LexinemaColors.isLight ? 0.10 : 0.30,
                      ),
                      blurRadius: 14,
                      offset: const Offset(0, 5),
                    ),
                  ]
                : const [],
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: badgeColor.withValues(alpha: 0.3)),
                ),
                child: Icon(
                  sourceIconFor(cfg),
                  size: 22,
                  color: badgeColor,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            cfg.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: LexinemaColors.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: LexinemaColors.background
                                .withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(color: LexinemaColors.divider),
                          ),
                          child: Text(
                            sourceKindLabel(cfg.kind),
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: LexinemaColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      addressText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: LexinemaColors.textSecondary,
                      ),
                    ),
                    if (sourceNotesOf(cfg).isNotEmpty) ...[
                      const SizedBox(height: 5),
                      SizedBox(
                        height: 20,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          children: [
                            for (final note in sourceNotesOf(cfg))
                              Container(
                                margin: const EdgeInsets.only(right: 5),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 1),
                                decoration: BoxDecoration(
                                  color: LexinemaColors.accent
                                      .withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  note,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: LexinemaColors.accent,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                    if (widget.needsReauth) ...[
                      const SizedBox(height: 4),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.error_outline_rounded,
                              size: 13, color: Colors.orangeAccent),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              S.reloginRequired,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: Colors.orangeAccent,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PopupMenuButton<String>(
                    tooltip: S.editAction,
                    icon: Icon(Icons.more_horiz_rounded,
                        size: 20, color: LexinemaColors.textSecondary),
                    onSelected: (value) {
                      switch (value) {
                        case 'edit':
                          widget.onEdit();
                        case 'login':
                          widget.onLogin();
                        case 'logout':
                          widget.onLogout();
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'edit', child: Text(S.editAction)),
                      // Plex 登录走编辑对话框里的 PIN 流；这里只给 emby/jellyfin。
                      if (server &&
                          (cfg.kind == SourceKind.emby ||
                              cfg.kind == SourceKind.jellyfin)) ...[
                        PopupMenuItem(value: 'login', child: Text(S.relogin)),
                        PopupMenuItem(value: 'logout', child: Text(S.signOut)),
                      ],
                    ],
                  ),
                  IconButton(
                    icon: Icon(Icons.delete_outline_rounded,
                        size: 19, color: LexinemaColors.textSecondary),
                    onPressed: widget.onDelete,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
