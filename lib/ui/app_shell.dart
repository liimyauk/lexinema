import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:provider/provider.dart';

import '../models/queue_item.dart';
import '../sources/media_source.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'browse_screen.dart';
import 'favorites_screen.dart';
import 'home_screen.dart';
import 'search_screen.dart';
import 'server_home_screen.dart';
import 'sources_screen.dart';
import 'player_screen.dart';
import 'videos_screen.dart';
import 'widgets/cached_remote_image.dart';
import 'widgets/glass_surface.dart';
import '../l10n/app_strings.dart';

/// 侧栏导航项(对齐原版:首页/视频/收藏/搜索/服务器/文件 + 底部设置)。
/// 设置自多窗口体系起是独立窗口,不再作为内容区页签。
///
/// P17(G1):补「首页」页签并落地 openSourceBranch 语义——进入 Emby 服务器
/// 不再切独立页签,而是把服务器分支叠加在「首页」内(原版 ServerBranchesRoute
/// /AppBarHomeButton 符号证据);「服务器」分组头仍进管理页。
enum NavTarget { home, videos, favorites, search, servers, files }

/// 复刻原版 app_shell:自绘深色侧栏(220pt,选中块 #464545 36pt 高,
/// iconsax 图标)+ fullSizeContentView 布局。
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final GlobalKey<NavigatorState> _contentNavKey = GlobalKey<NavigatorState>();
  NavTarget _nav = NavTarget.home;
  bool _expanded = true;
  double _sidebarWidth = 220.0;
  bool _resizingSidebar = false;
  String? _serverSourceId;
  String? _fileSourceId;
  int _homeSearchTrigger = 0;
  final Set<String> _expandedGroups = {'servers', 'files'};

  void _triggerQuickSearch() {
    if (_nav == NavTarget.home) {
      _contentNavKey.currentState?.popUntil((route) => route.isFirst);
      setState(() => _homeSearchTrigger++);
    } else {
      _selectNav(NavTarget.search);
    }
  }

  void _selectNav(
    NavTarget target, {
    String? serverSourceId,
    String? fileSourceId,
  }) {
    _contentNavKey.currentState?.popUntil((route) => route.isFirst);
    setState(() {
      _nav = target;
      _serverSourceId = serverSourceId;
      _fileSourceId = fileSourceId;
    });
  }

  /// P5:App 菜单动作 / 打开文件的事件承接。
  VoidCallback? _uiEventListen;
  AppState? _boundApp;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final app = context.read<AppState>();
      // G9:分组展开态持久化(原版 sidebar-servers-toggle / sidebar-files-toggle)。
      _applyGroupPref(app, 'sidebar-servers-toggle', 'servers');
      _applyGroupPref(app, 'sidebar-files-toggle', 'files');
      _sidebarWidth = app.settings.sidebarWidth;
      if (mounted) setState(() {});
      _boundApp = app;
      _uiEventListen = () => _onUiEvent(app);
      app.uiEvent.addListener(_uiEventListen!);
      // bootstrap 先于 UI 启动：openFiles 等事件可能在监听挂上前就发出
      // （ValueNotifier 不补发旧值），挂上后把当前值补处理一次。
      _onUiEvent(app);
    });
  }

  /// 读回分组展开态；键缺失按展开处理（与克隆此前默认一致）。
  void _applyGroupPref(AppState app, String key, String groupKey) {
    final raw = app.settings.raw(key);
    final open = raw is bool ? raw : raw?.toString() != 'false';
    open ? _expandedGroups.add(groupKey) : _expandedGroups.remove(groupKey);
  }

  @override
  void dispose() {
    final listener = _uiEventListen;
    if (listener != null) {
      _boundApp?.uiEvent.removeListener(listener);
      _uiEventListen = null;
    }
    _boundApp = null;
    super.dispose();
  }

  void _onUiEvent(AppState app) {
    final event = app.uiEvent.value;
    if (event.type.isEmpty) return;
    switch (event.type) {
      case 'play':
        if (mounted) openPlayerScreen(context);
      default:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
            _triggerQuickSearch,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: LexinemaColors.background,
          body: AmbientStyleBackdrop(
            baseColor: LexinemaColors.background,
            child: Row(
              children: [
                if (!app.theaterMode) ...[
                  _buildSidebar(app),
                  _buildSidebarResizeHandle(app),
                ],
                Expanded(
                  // 内容区内导航（原版 catalog_navigation/library_detail 形态）：
                  // 详情/人物页在**内容区**内推进,侧栏保持可见;
                  // 切换分区时 pages 收缩,内层已推入的详情页自动出栈。
                  child: Navigator(
                    key: _contentNavKey,
                    pages: [
                      MaterialPage(
                        key: const ValueKey('app-shell-root'),
                        child: KeyedSubtree(
                          key: ValueKey('${_nav.name}:$_serverSourceId:$_fileSourceId:'
                              '${S.locale.languageCode}:'
                              '${LexinemaColors.isLight ? 'light' : 'dark'}:'
                              '${LexinemaColors.interfaceStyle.wire}'),
                          child: switch (_nav) {
                            NavTarget.home => _serverSourceId != null
                                ? ServerHomeScreen(
                                    sourceId: _serverSourceId!,
                                    searchTrigger: _homeSearchTrigger,
                                    onCloseBranch: () =>
                                        setState(() => _serverSourceId = null),
                                  )
                                : HomeScreen(
                                    collapsed: !_expanded,
                                    searchTrigger: _homeSearchTrigger,
                                    onOpenServers: () =>
                                        _selectNav(NavTarget.servers),
                                    onOpenFiles: () =>
                                        _selectNav(NavTarget.files),
                                  ),
                            NavTarget.videos =>
                              VideosScreen(collapsed: !_expanded),
                            NavTarget.favorites =>
                              FavoritesScreen(collapsed: !_expanded),
                            NavTarget.search => const SearchScreen(),
                            // 服务器分组头:管理页(分支打开走「首页」,见 openSourceBranch)。
                            NavTarget.servers => SourcesScreen(
                                collapsed: !_expanded,
                                onOpenServerSource: (cfg) => _selectNav(
                                  NavTarget.home,
                                  serverSourceId: cfg.id,
                                ),
                              ),
                            NavTarget.files => _fileSourceId == null
                                ? SourcesScreen(
                                    scope: SourceScope.files,
                                    collapsed: !_expanded,
                                    onOpenFileSource: (cfg) => _selectNav(
                                      NavTarget.files,
                                      fileSourceId: cfg.id,
                                    ),
                                  )
                                : BrowseScreen(
                                    initialSourceId: _fileSourceId,
                                    onBack: () => _selectNav(NavTarget.files),
                                  ),
                          },
                        ),
                      ),
                    ],
                    onDidRemovePage: (page) {},
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 1.3.0：拖动侧边栏右边缘调整宽度，双击恢复默认宽度（220pt）。
  Widget _buildSidebarResizeHandle(AppState app) {
    final isLiquid = LexinemaColors.isLiquidGlass;
    if (!_expanded) {
      if (isLiquid) return const SizedBox(width: 8);
      return VerticalDivider(width: 1, color: LexinemaColors.divider);
    }
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: (_) => setState(() => _resizingSidebar = true),
        onHorizontalDragUpdate: (details) {
          setState(() {
            _sidebarWidth = (_sidebarWidth + details.delta.dx).clamp(170.0, 340.0);
          });
        },
        onHorizontalDragEnd: (_) {
          setState(() => _resizingSidebar = false);
          app.saveSetting((s) => s.setSidebarWidth(_sidebarWidth));
        },
        onDoubleTap: () {
          setState(() => _sidebarWidth = 220.0);
          app.saveSetting((s) => s.setSidebarWidth(220.0));
        },
        child: SizedBox(
          width: isLiquid ? 10 : 5,
          child: Center(
            child: Container(
              width: _resizingSidebar ? 2 : 1,
              height: isLiquid ? (_resizingSidebar ? 120 : 40) : double.infinity,
              decoration: BoxDecoration(
                borderRadius: isLiquid ? BorderRadius.circular(2) : null,
                color: _resizingSidebar
                    ? LexinemaColors.accent
                    : (isLiquid
                        ? Colors.transparent
                        : LexinemaColors.divider),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSidebar(AppState app) {
    final width = _expanded ? _sidebarWidth : 82.0;
    final isLiquid = LexinemaColors.isLiquidGlass;
    final isClassic = LexinemaColors.isClassic;
    final serverSources = app.sourceConfigs
        .where((s) => isServerSourceKind(s.kind))
        .where((s) => _sidebarVisible(app, s, isServer: true))
        .toList();
    final fileSources = app.sourceConfigs
        .where((s) => isFileSourceKind(s.kind))
        .where((s) => _sidebarVisible(app, s, isServer: false))
        .toList();

    final sidebarColumn = Column(
      children: [
        // 展开：44pt 顶栏，折叠按钮在右上角（原版同款方框+「<」图标）。
        // 收起：顶栏 88pt，按钮变成**居中汉堡图标**（原版收起态实测：
        // 汉堡 17×10pt、中心 (41,68)，首项从 y=90 起）。
        if (_expanded)
          SizedBox(
            height: isLiquid ? 36 : 44,
            child: Row(
              children: [
                const Spacer(),
                InkWell(
                  onTap: () => setState(() => _expanded = false),
                  borderRadius:
                      BorderRadius.circular(LexinemaColors.controlRadius),
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: _sidebarToggleIcon(),
                  ),
                ),
                const SizedBox(width: 10),
              ],
            ),
          )
        else
          SizedBox(
            height: isLiquid ? 52 : 88,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: InkWell(
                  onTap: () => setState(() => _expanded = true),
                  borderRadius:
                      BorderRadius.circular(LexinemaColors.controlRadius),
                  child: const Padding(
                    padding: EdgeInsets.all(8),
                    child: _SidebarHamburgerIcon(),
                  ),
                ),
              ),
            ),
          ),
        Expanded(
          child: SingleChildScrollView(
            child: Column(
              children: [
                _navItem(
                  icon: IconsaxPlusLinear.home_2,
                  iconSelected: IconsaxPlusBold.home_2,
                  label: S.home,
                  target: NavTarget.home,
                ),
                _navItem(
                  icon: IconsaxPlusLinear.play,
                  iconSelected: IconsaxPlusBold.play, // 原版选中态为实心播放
                  label: S.videos,
                  target: NavTarget.videos,
                ),
                _navItem(
                  icon: IconsaxPlusLinear.heart,
                  iconSelected: IconsaxPlusBold.heart,
                  label: S.favorites,
                  target: NavTarget.favorites,
                ),
                _navItem(
                  icon: IconsaxPlusLinear.search_normal,
                  iconSelected: IconsaxPlusBold.search_normal,
                  label: S.search,
                  target: NavTarget.search,
                ),
                _groupItem(
                  icon: IconsaxPlusLinear.driver, // 原版为双横条机架形
                  label: S.servers,
                  groupKey: 'servers',
                  onOpen: () => _selectNav(NavTarget.servers),
                  // G9:分组头长按/右键管理每源显隐。
                  onVisibilityMenu: (pos) =>
                      _showVisibilityMenu(context, pos, app, serverSources,
                          isServer: true),
                  children: [
                    ...serverSources.map((s) => _subItem(
                        s.name,
                        () => _selectNav(
                              NavTarget.home,
                              serverSourceId: s.id,
                            ),
                        selected:
                            _nav == NavTarget.home && _serverSourceId == s.id,
                        leadingIcon: _serverBrandIcon(s.kind),
                        onHide: () => _setSidebarVisible(app, s, false,
                            isServer: true),
                        onManage: () => _selectNav(NavTarget.servers),
                        onRefresh: () => app.catalogService.invalidate(s.id),
                        onDelete: () async {
                          if (_serverSourceId == s.id) {
                            _selectNav(NavTarget.home);
                          }
                          await app.removeSource(s.id);
                        })),
                    // 固定入口:管理/删除服务器(否则无删除路径)
                    _subItem(
                        S.manageServers,
                        () => _selectNav(NavTarget.servers),
                        selected: _nav == NavTarget.servers),
                  ],
                ),
                _groupItem(
                  icon: IconsaxPlusLinear.folder_2,
                  label: S.files,
                  groupKey: 'files',
                  onOpen: () => _selectNav(NavTarget.files),
                  onVisibilityMenu: (pos) =>
                      _showVisibilityMenu(context, pos, app, fileSources,
                          isServer: false),
                  children: fileSources
                      .map((s) => _subItem(
                          s.name,
                          () => _selectNav(
                                NavTarget.files,
                                fileSourceId: s.id,
                              ),
                          selected: _nav == NavTarget.files &&
                              _fileSourceId == s.id,
                          onHide: () => _setSidebarVisible(app, s, false,
                              isServer: false),
                          onManage: () => _selectNav(NavTarget.files),
                          onDelete: () async {
                            if (_fileSourceId == s.id) {
                              _selectNav(NavTarget.files);
                            }
                            await app.removeSource(s.id);
                          }))
                      .toList(),
                ),
              ],
            ),
          ),
        ),
        // 底部固定:设置(独立窗口,对应原版菜单 ⌘, 的 900×820 设置窗口)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _settingsButton(app),
        ),
      ],
    );

    final Widget panel;
    if (isClassic) {
      panel = ColoredBox(
        color: LexinemaColors.sidebar,
        child: sidebarColumn,
      );
    } else if (isLiquid) {
      // 液态玻璃：macOS 26 悬浮圆角玻璃侧栏岛（top=34 让开红黄绿交通灯，不压边框）
      panel = Padding(
        padding: const EdgeInsets.fromLTRB(10, 34, 0, 10),
        child: GlassSurface(
          borderRadius: BorderRadius.circular(LexinemaColors.panelRadius),
          color: LexinemaColors.styledSidebarSurface,
          child: sidebarColumn,
        ),
      );
    } else {
      // 毛玻璃：贴边柔雾磨砂侧栏
      panel = GlassSurface(
        borderRadius: BorderRadius.zero,
        color: LexinemaColors.styledSidebarSurface,
        showShadow: false,
        border: false,
        child: sidebarColumn,
      );
    }

    return AnimatedContainer(
      duration: _resizingSidebar
          ? Duration.zero
          : const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      width: isLiquid ? width + 10 : width,
      child: panel,
    );
  }

  // ---------- G9:侧栏持久化 ----------

  /// 每源显隐（原版 `server-sidebar-visible-<id>` /
  /// `file-source-sidebar-visible-<id>`）；键缺失视为显示。
  bool _sidebarVisible(AppState app, SourceConfig s, {required bool isServer}) {
    final key =
        '${isServer ? 'server' : 'file-source'}-sidebar-visible-${s.id}';
    return app.settings.raw(key)?.toString() != 'false';
  }

  Future<void> _setSidebarVisible(
    AppState app,
    SourceConfig s,
    bool visible, {
    required bool isServer,
  }) async {
    final key =
        '${isServer ? 'server' : 'file-source'}-sidebar-visible-${s.id}';
    await app.settings.setValue(key, visible);
    if (!visible) {
      // 隐藏正打开的源时关掉对应分支,内容区回落到该页的本地形态。
      if (isServer && _serverSourceId == s.id) _serverSourceId = null;
      if (!isServer && _fileSourceId == s.id) _fileSourceId = null;
    }
    if (mounted) setState(() {});
  }

  Future<void> _showVisibilityMenu(
    BuildContext context,
    Offset position,
    AppState app,
    List<SourceConfig> sources, {
    required bool isServer,
  }) async {
    if (sources.isEmpty) return;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox;
    final menuPosition = RelativeRect.fromLTRB(
      position.dx,
      position.dy,
      overlay.size.width - position.dx,
      overlay.size.height - position.dy,
    );
    final action = await showMenu<String>(
      context: context,
      position: menuPosition,
      items: [
        for (final s in sources)
          CheckedPopupMenuItem<String>(
            value: s.id,
            checked: _sidebarVisible(app, s, isServer: isServer),
            child: Text(s.name,
                style: TextStyle(
                    fontSize: 13, color: LexinemaColors.textPrimary)),
          ),
      ],
    );
    if (action == null) return;
    final s = sources.firstWhere((e) => e.id == action);
    await _setSidebarVisible(
      app,
      s,
      !_sidebarVisible(app, s, isServer: isServer),
      isServer: isServer,
    );
  }

  /// 原版侧栏折叠按钮:圆角方框 + 左侧竖分隔线 + 「<」箭头(自绘)。
  Widget _sidebarToggleIcon() {
    final c = LexinemaColors.sidebarText;
    return SizedBox(
      width: 23,
      height: 19,
      child: CustomPaint(painter: _SidebarTogglePainter(color: c)),
    );
  }

  /// 原版分组折叠箭头:纯 V 形(无杆无外框)。
  Widget _chevron({required bool open}) {
    return SizedBox(
      width: 13,
      height: 8,
      child: CustomPaint(
        painter: _ChevronPainter(
          color: LexinemaColors.sidebarText,
          flipped: !open,
        ),
      ),
    );
  }

  Widget _navItem({
    required IconData icon,
    required IconData iconSelected,
    required String label,
    required NavTarget target,
  }) {
    final selected = target == NavTarget.home
        ? _nav == NavTarget.home && _serverSourceId == null
        : _nav == target;
    final radius = LexinemaColors.controlRadius;
    final content = AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
      height: 36,
      // 原版收起态选中块实测 62×36（侧栏 82 - 左右各 10），图标居中。
      margin: EdgeInsets.symmetric(horizontal: _expanded ? 8 : 10, vertical: 2),
      padding: EdgeInsets.symmetric(horizontal: _expanded ? 12 : 0),
      alignment: _expanded ? null : Alignment.center,
      decoration: BoxDecoration(
        color: selected
            ? LexinemaColors.styledSidebarSelected
            : Colors.transparent,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Row(
        mainAxisAlignment:
            _expanded ? MainAxisAlignment.start : MainAxisAlignment.center,
        children: [
          Icon(
            selected ? iconSelected : icon, // 选中态切换粗细变体
            size: 21,
            color: selected
                ? LexinemaColors.selectedForeground
                : LexinemaColors.sidebarText,
          ),
          if (_expanded) ...[
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 15,
                  color: selected
                      ? LexinemaColors.selectedForeground
                      : LexinemaColors.sidebarText,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          ],
        ],
      ),
    );
    return InkWell(
      onTap: () => _selectNav(target),
      borderRadius: BorderRadius.circular(10),
      child: content,
    );
  }

  /// 底部「设置」按钮：打开独立设置窗口（不占内容区页签）。
  Widget _settingsButton(AppState app) {
    final content = Container(
      height: 36,
      margin: EdgeInsets.symmetric(horizontal: _expanded ? 8 : 10, vertical: 2),
      padding: EdgeInsets.symmetric(horizontal: _expanded ? 12 : 0),
      alignment: _expanded ? null : Alignment.center,
      child: Row(
        mainAxisAlignment:
            _expanded ? MainAxisAlignment.start : MainAxisAlignment.center,
        children: [
          Icon(IconsaxPlusLinear.setting_2,
              size: 21, color: LexinemaColors.sidebarText),
          if (_expanded) ...[
            const SizedBox(width: 12),
            Text(S.settings,
                style: TextStyle(
                    fontSize: 15, color: LexinemaColors.sidebarText)),
          ],
        ],
      ),
    );
    return InkWell(
      onTap: () => app.windowHost.openSettings(),
      borderRadius: BorderRadius.circular(10),
      child: content,
    );
  }

  Widget _groupItem({
    required IconData icon,
    required String label,
    required String groupKey,
    required List<Widget> children,
    VoidCallback? onOpen,
    void Function(Offset globalPosition)? onVisibilityMenu,
  }) {
    final open = _expandedGroups.contains(groupKey);
    return Column(
      children: [
        GestureDetector(
          // G9:分组头长按/右键 = 每源显隐菜单(原版逐键持久化的入口)。
          onLongPressStart: onVisibilityMenu == null
              ? null
              : (d) => onVisibilityMenu(d.globalPosition),
          onSecondaryTapUp: onVisibilityMenu == null
              ? null
              : (d) => onVisibilityMenu(d.globalPosition),
          child: InkWell(
            onTap: () {
              // 原版真机：收起态点分组图标**保持收起**、直接打开该页
              // （服务器 → 服务器页 / 文件 → 文件源页）；展开态同时折叠分组。
              onOpen?.call();
              if (!_expanded) return;
              setState(() {
                open
                    ? _expandedGroups.remove(groupKey)
                    : _expandedGroups.add(groupKey);
              });
              _persistGroupToggle(groupKey, !open);
            },
            borderRadius: BorderRadius.circular(10),
            child: Container(
              height: 36,
              margin:
                  EdgeInsets.symmetric(horizontal: _expanded ? 8 : 10, vertical: 2),
              padding: EdgeInsets.symmetric(horizontal: _expanded ? 12 : 0),
              child: Row(
                mainAxisAlignment:
                    _expanded ? MainAxisAlignment.start : MainAxisAlignment.center,
                children: [
                  Icon(icon,
                      size: 21,
                      color: LexinemaColors.sidebarText),
                  if (_expanded) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(label,
                          style: TextStyle(
                              fontSize: 15, color: LexinemaColors.sidebarText)),
                    ),
                    AnimatedRotation(
                      turns: open ? 0 : 0.5,
                      duration: const Duration(milliseconds: 150),
                      child: _chevron(open: open),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (open && _expanded) ...children,
      ],
    );
  }

  /// 分组展开态落盘（原版 sidebar-servers-toggle / sidebar-files-toggle）。
  void _persistGroupToggle(String groupKey, bool open) {
    context
        .read<AppState>()
        .settings
        .setValue(
          groupKey == 'servers' ? 'sidebar-servers-toggle' : 'sidebar-files-toggle',
          open,
        );
  }

  /// 1.3.1：Emby / Jellyfin / Plex 侧栏彩色品牌图标。
  Widget _serverBrandIcon(SourceKind kind) {
    switch (kind) {
      case SourceKind.emby:
        return Transform.rotate(
          angle: 0.785398, // 45°
          child: Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              color: const Color(0xFF52B54B),
              borderRadius: BorderRadius.circular(3),
            ),
            child: Transform.rotate(
              angle: -0.785398,
              child: const Icon(
                Icons.play_arrow_rounded,
                size: 11,
                color: Colors.white,
              ),
            ),
          ),
        );
      case SourceKind.jellyfin:
        return Container(
          width: 16,
          height: 16,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFFAA5CC3), Color(0xFF00A4DC)],
            ),
            borderRadius: BorderRadius.circular(4),
          ),
          child: const Icon(
            Icons.play_arrow_rounded,
            size: 12,
            color: Colors.white,
          ),
        );
      case SourceKind.plex:
        return Container(
          width: 16,
          height: 16,
          decoration: BoxDecoration(
            color: const Color(0xFFE5A00D),
            borderRadius: BorderRadius.circular(4),
          ),
          child: const Icon(
            Icons.chevron_right_rounded,
            size: 14,
            color: Colors.black,
          ),
        );
      default:
        return Icon(Icons.dns_rounded,
            size: 15, color: LexinemaColors.sidebarText);
    }
  }

  Widget _subItem(
    String label,
    VoidCallback onTap, {
    bool selected = false,
    Widget? leadingIcon,
    VoidCallback? onHide,
    VoidCallback? onManage,
    VoidCallback? onRefresh,
    Future<void> Function()? onDelete,
  }) {
    final radius = LexinemaColors.controlRadius;
    final item = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(radius),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        height: 36,
        margin: EdgeInsets.fromLTRB(leadingIcon != null ? 16 : 34, 2, 8, 2),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.centerLeft,
        decoration: BoxDecoration(
          color: selected
              ? LexinemaColors.styledSidebarSelected
              : Colors.transparent,
          borderRadius: BorderRadius.circular(radius),
        ),
        child: Row(
          children: [
            leadingIcon ??
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected
                        ? LexinemaColors.accent
                        : LexinemaColors.sidebarText.withValues(alpha: 0.35),
                  ),
                ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected
                      ? LexinemaColors.selectedForeground
                      : LexinemaColors.sidebarText,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (onHide == null && onManage == null && onDelete == null) return item;
    return GestureDetector(
      // 1.2.1：桌面端侧栏服务器与文件源右键/长按菜单（编辑/刷新/隐藏/删除）。
      onLongPressStart: (d) => _showSubItemMenu(
        label,
        d.globalPosition,
        onHide: onHide,
        onManage: onManage,
        onRefresh: onRefresh,
        onDelete: onDelete,
      ),
      onSecondaryTapUp: (d) => _showSubItemMenu(
        label,
        d.globalPosition,
        onHide: onHide,
        onManage: onManage,
        onRefresh: onRefresh,
        onDelete: onDelete,
      ),
      child: item,
    );
  }

  Future<void> _showSubItemMenu(
    String label,
    Offset position, {
    VoidCallback? onHide,
    VoidCallback? onManage,
    VoidCallback? onRefresh,
    Future<void> Function()? onDelete,
  }) async {
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox;
    final menuPosition = RelativeRect.fromLTRB(
      position.dx,
      position.dy,
      overlay.size.width - position.dx,
      overlay.size.height - position.dy,
    );
    final action = await showMenu<String>(
      context: context,
      position: menuPosition,
      items: [
        if (onManage != null)
          PopupMenuItem<String>(
            value: 'manage',
            child: Text(S.editAction,
                style:
                    TextStyle(fontSize: 13, color: LexinemaColors.textPrimary)),
          ),
        if (onRefresh != null)
          PopupMenuItem<String>(
            value: 'refresh',
            child: Text(S.refresh,
                style:
                    TextStyle(fontSize: 13, color: LexinemaColors.textPrimary)),
          ),
        if (onHide != null)
          PopupMenuItem<String>(
            value: 'hide',
            child: Text(S.hideFromSidebar,
                style:
                    TextStyle(fontSize: 13, color: LexinemaColors.textPrimary)),
          ),
        if (onDelete != null)
          PopupMenuItem<String>(
            value: 'delete',
            child: Text(S.delete,
                style: const TextStyle(fontSize: 13, color: Colors.redAccent)),
          ),
      ],
    );
    switch (action) {
      case 'manage':
        onManage?.call();
      case 'refresh':
        onRefresh?.call();
      case 'hide':
        onHide?.call();
      case 'delete':
        await onDelete?.call();
    }
  }
}

/// 页头(原版:无标题栏,页面自绘标题行)。
class PageHeader extends StatelessWidget {
  const PageHeader({
    super.key,
    required this.title,
    this.actions = const [],
    this.leading,
  });
  final String title;
  final List<Widget> actions;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 60,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(28, 16, 24, 4),
        child: Row(
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: 8)],
            Text(
              title,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
                color: LexinemaColors.textPrimary,
              ),
            ),
            const Spacer(),
            ...actions,
          ],
        ),
      ),
    );
  }
}

/// 通用媒体网格(海报卡)。
class MediaGrid extends StatelessWidget {
  const MediaGrid({super.key, required this.items});
  final List<QueueItem> items;

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(28, 8, 28, 24),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 170,
        childAspectRatio: 0.60,
        crossAxisSpacing: 14,
        mainAxisSpacing: 16,
      ),
      itemCount: items.length,
      itemBuilder: (context, i) => PosterCard(item: items[i]),
    );
  }
}

/// 海报卡（圆角海报 + 悬停微缩放与毛玻璃播放钮 + 标题/年份信息）。
class PosterCard extends StatefulWidget {
  const PosterCard({super.key, required this.item});
  final QueueItem item;

  @override
  State<PosterCard> createState() => _PosterCardState();
}

class _PosterCardState extends State<PosterCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final hasYear = item.year != null && item.year! > 0;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () async {
          final app = context.read<AppState>();
          // 剧集壳展开整剧集列表；历史卡片可能带着重启后失效的缓存 URL，
          // 重放前按历史重建目标。
          final queue = await app.playbackQueueFor(item);
          if (queue.isEmpty) return;
          app.playNow(queue);
          if (context.mounted) openPlayerScreen(context);
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(LexinemaColors.cardRadius),
                  border: Border.all(
                    color: _hovered
                        ? LexinemaColors.accent.withValues(alpha: 0.55)
                        : (LexinemaColors.isLiquidGlass
                            ? LexinemaColors.glassBorder
                            : LexinemaColors.divider),
                    width: _hovered ? 1.5 : 1,
                  ),
                  boxShadow: _hovered && !LexinemaColors.isClassic
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: LexinemaColors.isLight ? 0.16 : 0.42,
                            ),
                            blurRadius: 16,
                            offset: const Offset(0, 6),
                          ),
                        ]
                      : const [],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(11),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      AnimatedScale(
                        scale: _hovered ? 1.04 : 1.0,
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeOutCubic,
                        child: Container(
                          color: LexinemaColors.card,
                          child: item.posterUrl != null
                              ? CachedRemoteImage(
                                  url: item.posterUrl!,
                                  maxWidth: 480,
                                )
                              : Center(
                                  child: Icon(Icons.movie_outlined,
                                      size: 36,
                                      color: LexinemaColors.textSecondary)),
                        ),
                      ),
                      IgnorePointer(
                        child: AnimatedOpacity(
                          opacity: _hovered ? 1 : 0,
                          duration: const Duration(milliseconds: 160),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.black.withValues(alpha: 0.20),
                                  Colors.black.withValues(alpha: 0.42),
                                ],
                              ),
                            ),
                            child: Center(
                              child: ClipOval(
                                child: BackdropFilter(
                                  filter:
                                      ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                                  child: Container(
                                    width: 42,
                                    height: 42,
                                    decoration: BoxDecoration(
                                      color:
                                          Colors.black.withValues(alpha: 0.45),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Colors.white
                                            .withValues(alpha: 0.25),
                                      ),
                                    ),
                                    child: const Icon(
                                      Icons.play_arrow_rounded,
                                      color: Colors.white,
                                      size: 24,
                                    ),
                                  ),
                                ),
                              ),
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
              item.title,
              maxLines: hasYear ? 1 : 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                height: 1.25,
                color: LexinemaColors.textPrimary,
              ),
            ),
            if (hasYear) ...[
              const SizedBox(height: 2),
              Text(
                '${item.year}',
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
    );
  }
}

/// 空态提示（轻量化图标容器 + 提示文案 + 可选引导按钮）。
class EmptyHint extends StatelessWidget {
  const EmptyHint({
    super.key,
    required this.text,
    this.icon = Icons.inbox_outlined,
    this.action,
  });

  final String text;
  final IconData icon;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: LexinemaColors.card,
                shape: BoxShape.circle,
                border: Border.all(color: LexinemaColors.divider),
              ),
              child: Icon(icon, size: 24, color: LexinemaColors.textSecondary),
            ),
            const SizedBox(height: 12),
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14.5,
                color: LexinemaColors.textSecondary,
              ),
            ),
            if (action != null) ...[
              const SizedBox(height: 14),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// 侧栏收起态的汉堡按钮（原版实测：3 条横线，宽 16.5pt——P11 像素对拍
/// 修正过 17→16.5 的 0.5pt 差）。
class _SidebarHamburgerIcon extends StatelessWidget {
  const _SidebarHamburgerIcon();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 16.5,
      height: 10,
      child: CustomPaint(
        painter: _HamburgerPainter(color: LexinemaColors.sidebarText),
      ),
    );
  }
}

class _HamburgerPainter extends CustomPainter {
  const _HamburgerPainter({required this.color});
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 3; i++) {
      final y = size.height * (0.12 + 0.38 * i);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _HamburgerPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// 侧栏折叠按钮:圆角方框 + 左侧竖分隔线 +「<」箭头(对齐原版放大截图)。
class _SidebarTogglePainter extends CustomPainter {
  const _SidebarTogglePainter({required this.color});
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    final r = RRect.fromRectAndRadius(
        Offset.zero & size, const Radius.circular(5.5));
    canvas.drawRRect(r, stroke);
    // 左侧分隔线
    canvas.drawLine(Offset(size.width * 0.36, 2.5),
        Offset(size.width * 0.36, size.height - 2.5), stroke);
    // 右半区居中的「<」
    final chev = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final cx = size.width * 0.66;
    final cy = size.height / 2;
    final path = Path()
      ..moveTo(cx + 2.6, cy - 3.4)
      ..lineTo(cx - 2.6, cy)
      ..lineTo(cx + 2.6, cy + 3.4);
    canvas.drawPath(path, chev);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// 分组折叠箭头:纯 V 形 chevron(无杆无外框,对齐原版)。
class _ChevronPainter extends CustomPainter {
  const _ChevronPainter({required this.color, required this.flipped});
  final Color color;
  final bool flipped;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path()
      ..moveTo(1.5, size.height * 0.28)
      ..lineTo(size.width / 2, size.height * 0.78)
      ..lineTo(size.width - 1.5, size.height * 0.28);
    if (flipped) {
      canvas.translate(size.width / 2, size.height / 2);
      canvas.rotate(3.14159);
      canvas.translate(-size.width / 2, -size.height / 2);
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _ChevronPainter oldDelegate) =>
      oldDelegate.flipped != flipped;
}
