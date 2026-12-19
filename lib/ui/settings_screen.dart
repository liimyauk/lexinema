import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../models/app_settings.dart';
import '../models/segment_skip_mode.dart';
import '../services/updates/update_service.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'widgets/cached_remote_image.dart';
import 'widgets/glass_surface.dart';
import 'widgets/lexinema_switch.dart';

/// 设置页 —— 对齐原版独立「设置」窗口（900×820，AX 名称「设置」）的分区布局：
/// `通用 / 播放 / 扩展 / 关于`，左窄导航 + 右内容卡片。
///
/// **产品口径（2026-10-17）**：去掉原版的「授权」分区与所有 `PRO` 标识，
/// 跳过片头/句子导航/字幕列表等按基础免费功能提供（克隆本就没有授权系统）。
///
/// 证据：`analysis/evidence/settings_window.md`；逐页截图 `analysis/ui_orig_settings_*.png`。
/// 所有开关/下拉都直接读写原版偏好键（`settings.*`），写入走
/// [AppState.saveSetting]（落盘 + `notifyListeners`），没有只存在内存里的假开关。
class SettingsScreen extends StatefulWidget {
  /// [windowed]：是否运行在独立设置窗口（900×820）里。原版导航宽 180
  /// （`analysis/evidence/settings_window.md`）；此前主窗口内嵌时代按
  /// 720 宽主窗口收窄到 120，多窗口体系起恢复原版取值。
  const SettingsScreen({super.key, this.windowed = true});

  final bool windowed;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

/// 设置窗口的左侧四个分区（产品口径：不提供「授权」分区）。
enum _SettingsSection {
  general,
  play,
  danmaku,
  extensions,
  about;

  String get label => switch (this) {
        general => S.settingsGeneral,
        play => S.settingsPlay,
        // 1.2.0 起弹幕独立页签（用户口径：与 通用/播放/扩展 平级）。
        danmaku => S.danmaku,
        extensions => S.settingsExtensions,
        about => S.settingsAbout,
      };
}

/// 原版设置页显示的版本号（还原目标版本；克隆自身构建版本是 1.0.0）。
const String _displayVersion = UpdateService.displayVersion;

class _SettingsScreenState extends State<SettingsScreen> {
  _SettingsSection _section = _SettingsSection.general;
  bool _checkingUpdates = false;
  String _updateState = '';

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        backgroundColor: LexinemaColors.settingsCard,
      ));
  }

  /// 原版「通用 → 存储 → 图片缓存 → 清除缓存」。
  Future<void> _clearImageCache(AppState app) async {
    AppStateCoverImageLoader.clearMemoryCache();
    await app.clearImageCache();
    if (!mounted) return;
    setState(() {});
    _toast(S.imageCacheCleared);
  }

  /// 原版「通用 → 存储 → 日志 → 打开目录」。
  Future<void> _openLogFolder(AppState app) async {
    final ok = await app.openLogFolder();
    if (!ok && mounted) _toast(S.openLogDirFailed('logs'));
  }

  /// 原版「关于 → 软件更新 → 检查更新」：打开独立更新窗口（原版
  /// `widgets/updates/update_window.dart`）并实时呈现 checking → 结论；
  /// 本页只保留上次检查时间的展示。
  Future<void> _checkUpdates(AppState app) async {
    setState(() {
      _checkingUpdates = true;
      _updateState = S.checkingUpdates;
    });
    await app.checkForUpdatesInteractive();
    if (!mounted) return;
    setState(() {
      _checkingUpdates = false;
      _updateState = switch (app.updates.phase) {
        UpdatePhase.upToDate || UpdatePhase.unsupported => S.upToDate,
        UpdatePhase.available => S.updateAvailable,
        _ => S.updateCheckFailed,
      };
    });
  }

  void _openUrl(String url) {
    // 与原版一致：交给系统默认浏览器（这里用 macOS 的 `open`）。
    Process.run('open', [url]).then((result) {
      if (result.exitCode != 0 && mounted) _toast(S.cannotOpenBrowser);
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final isLiquid = LexinemaColors.isLiquidGlass;
    // 设置窗口是独立 MaterialApp 的 home：这里必须有 Material 祖先，否则
    // Flutter 会给所有 Text 画上「缺失 Material」的黄色双下划线
    //（2026-10-18 真机截图暴露；主窗口内嵌时由 AppShell 的 Scaffold 兜住）。
    return Material(
      color: LexinemaColors.settingsBackground,
      child: AmbientStyleBackdrop(
        baseColor: LexinemaColors.settingsBackground,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _rail(),
            if (!isLiquid)
              VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: LexinemaColors.settingsSeparator),
            Expanded(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 780),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(26, 20, 26, 36),
                    children: switch (_section) {
                      _SettingsSection.general => _generalSection(app),
                      _SettingsSection.play => _playSection(app),
                      _SettingsSection.danmaku => _danmakuSection(app),
                      _SettingsSection.extensions => _extensionsSection(app),
                      _SettingsSection.about => _aboutSection(app),
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ══════════════════════════ 左侧分区导航 ══════════════════════════

  Widget _rail() {
    final isLiquid = LexinemaColors.isLiquidGlass;
    final isClassic = LexinemaColors.isClassic;
    final navColumn = Padding(
      padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.windowed) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 14),
              child: Text(
                S.settings,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.3,
                  color: LexinemaColors.settingsNavSelectedText,
                ),
              ),
            ),
          ],
          for (final section in _SettingsSection.values)
            _railItem(section, _iconOf(section)),
        ],
      ),
    );

    final baseWidth = widget.windowed ? 192.0 : 124.0;
    if (isClassic) {
      return SizedBox(
        width: baseWidth,
        child: ColoredBox(
          color: LexinemaColors.settingsNav,
          child: navColumn,
        ),
      );
    }
    if (isLiquid) {
      return SizedBox(
        width: baseWidth + (widget.windowed ? 12 : 8),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            widget.windowed ? 12 : 8,
            widget.windowed ? 12 : 8,
            0,
            widget.windowed ? 12 : 8,
          ),
          child: GlassSurface(
            borderRadius: BorderRadius.circular(LexinemaColors.panelRadius),
            color: LexinemaColors.styledSidebarSurface,
            child: navColumn,
          ),
        ),
      );
    }
    return SizedBox(
      width: baseWidth,
      child: GlassSurface(
        borderRadius: BorderRadius.zero,
        color: LexinemaColors.styledSidebarSurface,
        showShadow: false,
        border: false,
        child: navColumn,
      ),
    );
  }

  IconData _iconOf(_SettingsSection section) => switch (section) {
        _SettingsSection.general => Icons.tune,
        _SettingsSection.play => Icons.play_circle_outline,
        // 弹幕页签图标（原版字形未取证 D5，取评论气泡近形）。
        _SettingsSection.danmaku => Icons.comment_outlined,
        _SettingsSection.extensions => Icons.extension_outlined,
        _SettingsSection.about => Icons.info_outline,
      };

  Color _iconColorOf(_SettingsSection section) => switch (section) {
        _SettingsSection.general => const Color(0xFF0A84FF),
        _SettingsSection.play => const Color(0xFFFF9F0A),
        _SettingsSection.danmaku => const Color(0xFF30D158),
        _SettingsSection.extensions => const Color(0xFFBF5AF2),
        _SettingsSection.about => const Color(0xFF64D2FF),
      };

  Widget _railItem(_SettingsSection section, IconData icon) {
    final selected = _section == section;
    final tint = _iconColorOf(section);
    final radius = LexinemaColors.controlRadius;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: InkWell(
          borderRadius: BorderRadius.circular(radius),
          onTap: () => setState(() => _section = section),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOutCubic,
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: selected
                  ? LexinemaColors.styledSidebarSelected
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(radius),
              border: selected && LexinemaColors.isClassic
                  ? Border.all(color: LexinemaColors.settingsSeparator)
                  : null,
            ),
            child: Row(
              children: [
                Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: selected ? tint : tint.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Icon(
                    icon,
                    size: 14.5,
                    color: selected ? Colors.white : tint,
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    section.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: selected
                          ? LexinemaColors.settingsNavSelectedText
                          : LexinemaColors.settingsNavText,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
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

  // ══════════════════════════ 通用 ══════════════════════════

  List<Widget> _generalSection(AppState app) {
    final store = app.settings;
    return [
      _SectionTitle(S.appearance),
      _Card(children: [
        _Row(
          title: S.theme,
          trailing: _Segment<AppThemeMode>(
            options: AppThemeMode.values,
            value: store.uiThemeMode,
            labelOf: (mode) => mode.label,
            onChanged: (mode) =>
                app.saveSetting((s) => s.setUiThemeMode(mode)),
          ),
        ),
        _Row(
          title: S.accentColor,
          trailing: _AccentDots(
            value: store.uiAccentColor,
            onChanged: (color) =>
                app.saveSetting((s) => s.setUiAccentColor(color)),
          ),
        ),
        _Row(
          title: S.locale.languageCode == 'zh' ? '界面风格' : 'Interface Style',
          subtitle: S.locale.languageCode == 'zh'
              ? '切换液态玻璃、毛玻璃与经典简约界面风格'
              : 'Choose between Liquid Glass, Frosted Glass, and Classic',
          trailing: _Segment<InterfaceStyle>(
            options: InterfaceStyle.values,
            value: store.interfaceStyle,
            labelOf: (style) => style.label,
            onChanged: (style) =>
                app.saveSetting((s) => s.setInterfaceStyle(style)),
          ),
        ),
        _SwitchRow(
          title: S.locale.languageCode == 'zh'
              ? '服务器首页轮播图'
              : 'Server home carousel',
          subtitle: S.locale.languageCode == 'zh'
              ? '在媒体服务器首页顶部轮流展示最新电影与最近更新剧集'
              : 'Show featured movies and recently updated shows carousel on server home',
          value: store.showServerCarousel,
          onChanged: (v) =>
              app.saveSetting((s) => s.setShowServerCarousel(v)),
        ),
        _Row(
          title: S.language,
          trailing: _Segment<AppLanguage>(
            options: AppLanguage.values,
            value: store.uiLanguage,
            labelOf: (language) => language.label,
            onChanged: (language) =>
                app.saveSetting((s) => s.setUiLanguage(language)),
          ),
        ),
      ]),
      _SectionTitle(S.locale.languageCode == 'zh' ? '网络代理' : 'Network Proxy'),
      _Card(children: [
        _Row(
          title: S.locale.languageCode == 'zh' ? '代理模式' : 'Proxy Mode',
          subtitle: S.locale.languageCode == 'zh'
              ? '控制媒体服务器与网络请求的代理策略，也可为单个来源单独覆盖'
              : 'Control proxy routing for media servers and requests; can be overridden per source',
          trailing: _Segment<ProxyMode>(
            options: ProxyMode.values,
            value: store.proxyMode,
            labelOf: (mode) => mode.label,
            onChanged: (mode) =>
                app.saveSetting((s) => s.setProxyMode(mode)),
          ),
        ),
        if (store.proxyMode == ProxyMode.custom)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
            child: _CustomProxyEditor(app: app),
          ),
      ]),
      _SectionTitle(S.storage),
      _Card(children: [
        _Row(
          title: S.imageCache,
          subtitle: S.usedSpace(formatBytes(app.imageCacheBytes)),
          trailing: _Link(
            S.clearCache,
            onTap: () => _clearImageCache(app),
          ),
        ),
        _Row(
          title: S.logs,
          subtitle: S.usedSpace(formatBytes(app.logBytes)),
          trailing: _Link(
            S.openDirectory,
            onTap: () => _openLogFolder(app),
          ),
        ),
      ]),
    ];
  }

  // ══════════════════════════ 播放 ══════════════════════════

  List<Widget> _playSection(AppState app) {
    final store = app.settings;
    // 1.1.1 片段跳过模式（两个下拉，默认「关闭」；1.0.0 的 bool 键不再展示）。
    const skipModes = SegmentSkipMode.values;
    return [
      _SectionTitle(S.playerSection),
      _Card(children: [
        _Row(
          title: S.introSkipMode,
          trailing: _Dropdown<SegmentSkipMode>(
            value: store.introSkipMode,
            options: skipModes,
            labelOf: (mode) => mode.label,
            onChanged: (mode) => app.saveSetting((s) => s.setIntroSkipMode(mode)),
          ),
        ),
        _Row(
          title: S.creditsSkipMode,
          trailing: _Dropdown<SegmentSkipMode>(
            value: store.creditsSkipMode,
            options: skipModes,
            labelOf: (mode) => mode.label,
            onChanged: (mode) =>
                app.saveSetting((s) => s.setCreditsSkipMode(mode)),
          ),
        ),
        _SwitchRow(
          title: S.progressPreview,
          subtitle: S.progressPreviewHint,
          value: store.progressPreview,
          onChanged: (v) => app.saveSetting((s) => s.setProgressPreview(v)),
        ),
        _SwitchRow(
          title: S.showNetworkSpeed,
          subtitle: S.showNetworkSpeedHint,
          value: store.showNetworkSpeed,
          onChanged: (v) => app.saveSetting((s) => s.setShowNetworkSpeed(v)),
        ),
        _SwitchRow(
          title: S.edgeControls,
          subtitle: S.edgeControlsHint,
          value: store.autoHideControls,
          onChanged: (v) => app.saveSetting((s) => s.setAutoHideControls(v)),
        ),
        _SwitchRow(
          title: S.playerFitWindow,
          subtitle: S.playerFitWindowHint,
          value: store.adaptAspectRatio,
          onChanged: (v) => app.saveSetting((s) => s.setAdaptAspectRatio(v)),
        ),
        _SwitchRow(
          title: S.locale.languageCode == 'zh'
              ? '开始播放时自动全屏'
              : 'Enter full screen on playback start',
          subtitle: S.locale.languageCode == 'zh'
              ? '打开视频开始播放时自动进入全屏模式'
              : 'Automatically switch the player window to full screen when playback begins',
          value: store.autoFullscreen,
          onChanged: (v) => app.saveSetting((s) => s.setAutoFullscreen(v)),
        ),
      ]),
      _SectionTitle(S.subtitles),
      _Card(children: [
        _Row(
          title: S.preferredSubtitleLanguage,
          subtitle: S.preferredSubtitleHint,
          trailing: _Dropdown<SubtitleLanguage>(
            value: store.preferredSubtitleLanguageValue,
            options: SubtitleLanguage.values,
            labelOf: (language) => language.label,
            onChanged: (language) => app.saveSetting(
                (s) => s.setPreferredSubtitleLanguageValue(language)),
          ),
        ),
      ]),
      _SectionTitle(S.locale.languageCode == 'zh' ? '倍速与窗口' : 'Speed & Window'),
      _Card(children: [
        _SwitchRow(
          title: S.locale.languageCode == 'zh'
              ? '记住播放速度'
              : 'Remember playback speed',
          subtitle: S.locale.languageCode == 'zh'
              ? '下次播放时沿用上次使用的倍速'
              : 'Reuse your last playback speed for the next video',
          value: store.rememberSpeed,
          onChanged: (v) => app.saveSetting((s) => s.setRememberSpeed(v)),
        ),
        _SwitchRow(
          title: S.locale.languageCode == 'zh'
              ? '按住画面拖动播放窗口'
              : 'Drag video to move player window',
          subtitle: S.locale.languageCode == 'zh'
              ? '在播放画面空白区域按住拖拽即可移动播放窗口'
              : 'Drag on the video area to reposition the player window',
          value: store.dragToMoveWindow,
          onChanged: (v) => app.saveSetting((s) => s.setDragToMoveWindow(v)),
        ),
      ]),

    ];
  }

  /// 弹幕页签（原版 1.2.0 `screens/settings/danmaku_settings_section.dart`；
  /// 键族 `settings.danmaku.*` 13 键逐字，取值形态 D5）。
  List<Widget> _danmakuSection(AppState app) {
    final store = app.settings;
    return [
      _SectionTitle(S.danmakuSettings),
      _Card(children: [
        KeyedSubtree(
          key: const ValueKey('danmaku-enabled-row'),
          child: _SwitchRow(
            title: S.enableDanmaku,
            subtitle: S.danmakuEnableHint,
            value: store.danmakuEnabled,
            onChanged: (v) => app.saveSetting((s) => s.setDanmakuEnabled(v)),
          ),
        ),
        _Row(
          title: S.danmakuType,
          trailing: Wrap(
            spacing: 6,
            children: [
              _danmakuChip(S.danmakuScroll, store.danmakuShowScroll,
                  (v) => app.saveSetting((s) => s.setDanmakuShowScroll(v))),
              _danmakuChip(S.danmakuTop, store.danmakuShowTop,
                  (v) => app.saveSetting((s) => s.setDanmakuShowTop(v))),
              _danmakuChip(S.danmakuBottom, store.danmakuShowBottom,
                  (v) => app.saveSetting((s) => s.setDanmakuShowBottom(v))),
              _danmakuChip(S.danmakuFixed, store.danmakuShowFixed,
                  (v) => app.saveSetting((s) => s.setDanmakuShowFixed(v))),
              _danmakuChip(S.danmakuColored, store.danmakuShowColored,
                  (v) => app.saveSetting((s) => s.setDanmakuShowColored(v)),
                  key: const ValueKey('danmaku-chip-colored')),
            ],
          ),
        ),
        _danmakuSlider(
          S.danmakuSpeed,
          store.danmakuSpeed,
          min: 0.5,
          max: 2.0,
          step: 0.1,
          label: (v) => '${v.toStringAsFixed(1)}x',
          onChanged: (v) => app.saveSetting((s) => s.setDanmakuSpeed(v)),
        ),
        _danmakuSlider(
          S.danmakuArea,
          store.danmakuArea.toDouble(),
          min: 25,
          max: 100,
          step: 5,
          label: (v) => '${v.round()}%',
          onChanged: (v) => app.saveSetting((s) => s.setDanmakuArea(v.round())),
        ),
        _danmakuSlider(
          S.danmakuFontSize,
          store.danmakuFontSize.toDouble(),
          min: 12,
          max: 72,
          step: 1,
          label: (v) => '${v.round()}',
          onChanged: (v) =>
              app.saveSetting((s) => s.setDanmakuFontSize(v.round())),
        ),
        _danmakuSlider(
          S.opacity,
          store.danmakuOpacity.toDouble(),
          min: 0,
          max: 100,
          step: 5,
          label: (v) => '${v.round()}%',
          onChanged: (v) =>
              app.saveSetting((s) => s.setDanmakuOpacity(v.round())),
        ),
        _SwitchRow(
          title: S.danmakuConversion,
          value: store.danmakuConversion,
          onChanged: (v) => app.saveSetting((s) => s.setDanmakuConversion(v)),
        ),
      ]),
      _Card(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(S.danmakuBlockRulesTitle,
                    style: _titleStyle.copyWith(
                        color: LexinemaColors.settingsRowTitle)),
                const SizedBox(height: 2),
                Text(S.danmakuBlockRulesHint, style: _hintStyle),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: TextFormField(
              initialValue: store.danmakuBlockRules,
              minLines: 2,
              maxLines: 4,
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (text) =>
                  app.saveSetting((s) => s.setDanmakuBlockRules(text)),
            ),
          ),
        ],
      ),
    ];
  }

  /// 弹幕类型片选（原版「弹幕类型」行的成员；选中即显示该类型）。
  Widget _danmakuChip(String label, bool selected, ValueChanged<bool> onChanged,
      {Key? key}) {
    return FilterChip(
      key: key,
      label: Text(label,
          style: TextStyle(
              fontSize: 12,
              color: selected
                  ? LexinemaColors.settingsRowTitle
                  : LexinemaColors.settingsRowHint)),
      selected: selected,
      showCheckmark: false,
      visualDensity: VisualDensity.compact,
      onSelected: onChanged,
    );
  }

  /// 弹幕设置滑杆行（标题 + 滑杆 + 右侧数值；形态对齐字幕样式的滑杆行）。
  Widget _danmakuSlider(
    String title,
    double value, {
    required double min,
    required double max,
    required double step,
    required String Function(double) label,
    required ValueChanged<double> onChanged,
  }) {
    return _Row(
      title: title,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 150,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                thumbShape:
                    const RoundSliderThumbShape(enabledThumbRadius: 6),
                overlayShape:
                    const RoundSliderOverlayShape(overlayRadius: 12),
              ),
              child: Slider(
                min: min,
                max: max,
                divisions: ((max - min) / step).round(),
                value: value.clamp(min, max),
                onChanged: onChanged,
              ),
            ),
          ),
          SizedBox(
            width: 52,
            child: Text(
              label(value),
              style: _hintStyle,
              textAlign: TextAlign.right,
            ),
          ),
        ],
      ),
    );
  }

  // ══════════════════════════ 扩展 ══════════════════════════

  List<Widget> _extensionsSection(AppState app) {
    final store = app.settings;
    final learning = store.learningEnabled;
    final style = store.subtitleStyleValue;
    Future<void> saveStyle(SubtitleStyle next) =>
        app.saveSetting((s) => s.setSubtitleStyleValue(next));

    return [
      _SectionTitle(S.learningSection),
      _Card(children: [
        _SwitchRow(
          title: S.enable,
          subtitle: S.learningEnglishOnly,
          value: learning,
          onChanged: (v) => app.saveSetting((s) => s.setLearningEnabled(v)),
        ),
        _Row(
          title: S.translationLanguage,
          enabled: learning,
          trailing: _Dropdown<String>(
            value: store.translationLanguage,
            options: const ['zh-CN', 'zh-TW', 'en', 'ja', 'ko'],
            labelOf: _translationLanguageLabel,
            onChanged: (wire) =>
                app.saveSetting((s) => s.setTranslationLanguage(wire)),
          ),
        ),
        _SwitchRow(
          title: S.hoverLookup,
          subtitle: S.hoverLookupHint,
          value: store.hoverLookup,
          enabled: learning,
          onChanged: (v) => app.saveSetting((s) => s.setHoverLookup(v)),
        ),
        _SwitchRow(
          title: S.sentenceNavigation,
          subtitle: S.sentenceNavigationHint,
          value: store.sentenceNavigation,
          enabled: learning,
          onChanged: (v) => app.saveSetting((s) => s.setSentenceNavigation(v)),
        ),
        _SwitchRow(
          title: S.subtitleList,
          subtitle: S.subtitleListHint,
          value: store.subtitleList,
          enabled: learning,
          onChanged: (v) => app.saveSetting((s) => s.setSubtitleList(v)),
        ),
        _SwitchRow(
          title: S.locale.languageCode == 'zh' ? '显示译文' : 'Show translation',
          subtitle: S.locale.languageCode == 'zh'
              ? '关闭后学习模式字幕仅显示原文'
              : 'Turn off to show only the original subtitles in learning mode',
          value: store.showTranslation,
          enabled: learning,
          onChanged: (v) => app.saveSetting((s) => s.setShowTranslation(v)),
        ),
      ]),
      _sectionTitleWithAction(
        S.subtitleStyle,
        _Link(S.resetDefaults, onTap: () => app.settings.resetSubtitleStyle()),
      ),
      _Card(children: [
        _subtitlePreview(style),
        _StyleRow(
          title: S.subtitleOriginal,
          controls: _StyleControls(
            color: style.originalColor,
            colorOptions: SubtitleStyle.colorOptions,
            size: style.originalSize,
            weight: style.originalWeight,
            onColor: (argb) => saveStyle(style.copyWith(originalColor: argb)),
            onSize: (size) => saveStyle(style.copyWith(originalSize: size)),
            onWeight: (weight) =>
                saveStyle(style.copyWith(originalWeight: weight)),
          ),
        ),
        _StyleRow(
          title: S.subtitleTranslation,
          controls: _StyleControls(
            color: style.translationColor,
            colorOptions: SubtitleStyle.colorOptions,
            size: style.translationSize,
            weight: style.translationWeight,
            onColor: (argb) =>
                saveStyle(style.copyWith(translationColor: argb)),
            onSize: (size) => saveStyle(style.copyWith(translationSize: size)),
            onWeight: (weight) =>
                saveStyle(style.copyWith(translationWeight: weight)),
          ),
        ),
        _StyleRow(
          title: S.background,
          hint: S.backgroundHint,
          controls: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _AccentDots(
                compact: true,
                valueArgb: style.backgroundColor,
                options: SubtitleStyle.backgroundOptions,
                onChangedArgb: (argb) =>
                    saveStyle(style.copyWith(backgroundColor: argb)),
              ),
              const SizedBox(width: 6),
              Text(S.opacity, style: _hintStyle),
              SizedBox(
                width: 72,
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 6),
                    overlayShape:
                        const RoundSliderOverlayShape(overlayRadius: 12),
                  ),
                  child: Slider(
                    value: style.backgroundOpacity.clamp(0, 1).toDouble(),
                    onChanged: (v) => saveStyle(
                        style.copyWith(backgroundOpacity: v)),
                  ),
                ),
              ),
              SizedBox(
                width: 34,
                child: Text(
                  '${(style.backgroundOpacity * 100).round()}%',
                  style: _hintStyle,
                  textAlign: TextAlign.right,
                ),
              ),
            ],
          ),
        ),
      ]),
    ];
  }

  /// 原版字幕样式预览块：原文一行 + 译文一行，实时反映字号/颜色/字重/背景。
  Widget _subtitlePreview(SubtitleStyle style) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      height: 96,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: const Color(0xFF141416),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _previewLine(S.subtitlePreviewOriginal, style, isTranslation: false),
          const SizedBox(height: 2),
          _previewLine(S.subtitlePreview, style, isTranslation: true),
        ],
      ),
    );
  }

  /// 预览行：颜色/字号/字重按当前样式渲染，背景色与不透明度取自 [SubtitleStyle]。
  Widget _previewLine(String text, SubtitleStyle style,
      {required bool isTranslation}) {
    final argb = isTranslation ? style.translationColor : style.originalColor;
    final size = isTranslation ? style.translationSize : style.originalSize;
    final weight = isTranslation ? style.translationWeight : style.originalWeight;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: style.backgroundColorValue
            .withValues(alpha: style.backgroundOpacity.clamp(0, 1).toDouble()),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: size * 0.62, // 预览块按比例缩小，避免撑破设置窗口
          color: Color(argb),
          fontWeight: FontWeight.values[(weight ~/ 100 - 1).clamp(0, 8)],
        ),
      ),
    );
  }

  // ══════════════════════════ 关于 ══════════════════════════

  List<Widget> _aboutSection(AppState app) {
    final store = app.settings;
    final lastCheck = store.updatesLastCheck;
    return [
      _SectionTitle(S.softwareUpdate),
      _Card(children: [
        _Row(
          title: S.versionLabel(_displayVersion),
          subtitle: lastCheck == null
              ? S.neverChecked
              : S.lastCheckLabel(_formatDateTime(lastCheck.toLocal())),
          trailing: _checkingUpdates
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : _Link(S.checkUpdates, onTap: () => _checkUpdates(app)),
        ),
        if (_updateState.isNotEmpty)
          _Row(
            title: _updateState,
            enabled: false,
          ),
        _SwitchRow(
          title: S.autoCheckUpdates,
          value: store.updatesAutoCheck,
          onChanged: (v) => app.updates.setAutoCheck(v),
        ),
        _SwitchRow(
          title: S.autoDownloadUpdates,
          value: store.updatesAutoDownload,
          onChanged: (v) => app.saveSetting((s) => s.setUpdatesAutoDownload(v)),
        ),
      ]),
      _SectionTitle(S.support),
      _Card(children: [
        _IconRow(
          icon: Icons.send_outlined,
          title: S.telegram,
          onTap: () => _openUrl(S.supportTelegramUrl),
        ),
        _IconRow(
          icon: Icons.code,
          title: S.github,
          onTap: () => _openUrl(S.supportGithubUrl),
        ),
        _IconRow(
          icon: Icons.chat_bubble_outline,
          title: S.feedback,
          onTap: () => _openUrl(S.supportIssuesUrl),
        ),
        _IconRow(
          icon: Icons.language,
          title: S.website,
          onTap: () => _openUrl(S.supportWebsiteUrl),
        ),
      ]),
      _SectionTitle(S.privacySection),
      _Card(children: [
        _SwitchRow(
          title: S.sendAnonymousUsage,
          subtitle: S.privacyExplain,
          value: store.telemetryEnabled,
          onChanged: (v) => app.saveSetting((s) => s.setTelemetryEnabled(v)),
        ),
      ]),
      _SectionTitle(S.openSourceLicenses),
      _Card(children: [
        _Row(
          title: S.thirdPartyComponents,
          trailing: _Link(S.view, onTap: () => showLicensePage(context: context)),
        ),
      ]),
    ];
  }

  /// 原版「扩展 → 翻译语言」下拉的措辞（`简体中文`；与「字幕偏好语言」的
  /// `中文（简体）` 不同，故单独映射）。
  static String _translationLanguageLabel(String wire) => switch (wire) {
        'zh-CN' => S.languageChinese,
        'zh-TW' => S.subtitleChineseTraditional,
        'en' => S.languageEnglish,
        'ja' => S.subtitleJapanese,
        'ko' => S.subtitleKorean,
        _ => wire,
      };

  /// `2026-10-15 09:12:08`（原版「上次检查」的本地时间形态）。
  static String _formatDateTime(DateTime time) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  Widget _sectionTitleWithAction(String title, Widget action) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 18, 0, 8),
      child: Row(
        children: [
          Expanded(child: _SectionTitle(title)),
          action,
        ],
      ),
    );
  }
}

// ══════════════════════════ 共用组件 ══════════════════════════

TextStyle get _titleStyle =>
    TextStyle(fontSize: 14, color: LexinemaColors.settingsRowTitle);
TextStyle get _hintStyle =>
    TextStyle(fontSize: 12, color: LexinemaColors.settingsRowHint);

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 0, 8),
        child: Text(
          title,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.2,
            color: LexinemaColors.settingsRowHint,
          ),
        ),
      );
}

class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final separated = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        separated.add(Divider(
          height: 1,
          thickness: 1,
          indent: 16,
          endIndent: 16,
          color: LexinemaColors.settingsSeparator,
        ));
      }
      separated.add(children[i]);
    }
    if (LexinemaColors.isClassic) {
      return Container(
        decoration: BoxDecoration(
          color: LexinemaColors.settingsCard,
          borderRadius: BorderRadius.circular(LexinemaColors.panelRadius),
          border: Border.all(color: LexinemaColors.settingsSeparator),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(children: separated),
      );
    }
    return GlassSurface(
      borderRadius: BorderRadius.circular(LexinemaColors.panelRadius),
      color: LexinemaColors.styledSettingsCard,
      borderColor: LexinemaColors.glassBorder,
      child: Column(children: separated),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.title,
    this.subtitle,
    this.trailing,
    this.enabled = true,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final titleColor =
        enabled ? LexinemaColors.settingsRowTitle : LexinemaColors.settingsRowHint;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: _titleStyle.copyWith(color: titleColor)),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(subtitle!, style: _hintStyle),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 10),
            trailing!,
          ],
        ],
      ),
    );
  }
}

/// 字幕样式行：标题与控件同行，说明文字单独换行在下方（原版布局）。
///
/// 用 [_Row] 的 trailing 承载「颜色点 + 字号 + 字重」时，标题列会被压到
/// 只剩几十像素（真机在 499pt 内容区里触发横向溢出），故单独建模。
class _StyleRow extends StatelessWidget {
  const _StyleRow({
    required this.title,
    required this.controls,
    this.hint,
  });

  final String title;
  final Widget controls;
  final String? hint;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(title, style: _titleStyle),
                const Spacer(),
                controls,
              ],
            ),
            if (hint != null) ...[
              const SizedBox(height: 2),
              Text(hint!, style: _hintStyle),
            ],
          ],
        ),
      );
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final titleColor =
        enabled ? LexinemaColors.settingsRowTitle : LexinemaColors.settingsRowHint;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        style: _titleStyle.copyWith(color: titleColor),
                      ),
                    ),
                  ],
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(subtitle!, style: _hintStyle),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          Opacity(
            opacity: enabled ? 1 : 0.5,
            // 原版开关是 34×20 / 滑块 16 的小开关（截图像素取证），
            // Material `Switch` 轨道是 52×32、滑块 24，会明显偏大。
            child: LexinemaSwitch(
              value: value,
              onChanged: onChanged,
              enabled: enabled,
            ),
          ),
        ],
      ),
    );
  }
}

class _IconRow extends StatelessWidget {
  const _IconRow({required this.icon, required this.title, required this.onTap});

  final IconData icon;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: Row(
            children: [
              Icon(icon, size: 17, color: LexinemaColors.settingsRowTitle),
              const SizedBox(width: 12),
              Expanded(child: Text(title, style: _titleStyle)),
            ],
          ),
        ),
      );
}

class _Link extends StatelessWidget {
  const _Link(this.text, {required this.onTap});

  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final radius = LexinemaColors.controlRadius;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: Material(
        color: accent.withValues(
            alpha: LexinemaColors.isLiquidGlass ? 0.16 : 0.12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: LexinemaColors.isLiquidGlass
              ? BorderSide(color: accent.withValues(alpha: 0.35))
              : BorderSide.none,
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(radius),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: accent,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 原版分段按钮（`跟随系统 | 亮色 | 暗色`）。
class _Segment<T> extends StatelessWidget {
  const _Segment({
    required this.options,
    required this.value,
    required this.labelOf,
    required this.onChanged,
  });

  final List<T> options;
  final T value;
  final String Function(T option) labelOf;
  final ValueChanged<T> onChanged;

  double _boldWidth(BuildContext context, String label) {
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: DefaultTextStyle.of(context).style.copyWith(
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
      ),
      maxLines: 1,
      textDirection: Directionality.of(context),
    )..layout();
    return tp.width + 1;
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final isLiquid = LexinemaColors.isLiquidGlass;
    final isClassic = LexinemaColors.isClassic;
    final outerRadius = LexinemaColors.pillRadius;
    final innerRadius = isLiquid ? 18.0 : (isClassic ? 5.0 : 9.0);
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: LexinemaColors.styledSettingsSegment,
        borderRadius: BorderRadius.circular(outerRadius),
        border: Border.all(
          color: isClassic
              ? LexinemaColors.settingsSegmentBorder
              : LexinemaColors.glassBorder,
          width: isClassic ? 1.0 : 0.6,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0 && isClassic && LexinemaColors.isLight)
              Container(width: 1, height: 14, color: LexinemaColors.divider),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => onChanged(options[i]),
                behavior: HitTestBehavior.opaque,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  curve: Curves.easeOutCubic,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                  decoration: BoxDecoration(
                    color: options[i] == value
                        ? (isLiquid
                            ? Color.alphaBlend(
                                accent.withValues(alpha: 0.22),
                                LexinemaColors.glassSurface,
                              )
                            : Color.alphaBlend(
                                accent.withValues(alpha: 0.24),
                                LexinemaColors.settingsSegment,
                              ))
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(innerRadius),
                    boxShadow: options[i] == value && !isClassic
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(
                                alpha: LexinemaColors.isLight ? 0.06 : 0.22,
                              ),
                              blurRadius: isLiquid ? 10 : 6,
                              offset: const Offset(0, 2),
                            ),
                          ]
                        : null,
                  ),
                  // 1.2.1 修复：按加粗字重预留固定宽度，英文界面切换选中项时
                  // 不再因字重变化而变宽闪动，同时保持单 Text 节点（无重复语义节点）。
                  child: SizedBox(
                    width: _boldWidth(context, labelOf(options[i])),
                    child: Text(
                      labelOf(options[i]),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: options[i] == value
                            ? LexinemaColors.settingsRowTitle
                            : LexinemaColors.settingsRowHint,
                        fontWeight: options[i] == value
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 原版「强调色」六个色点。
class _AccentDots extends StatelessWidget {
  const _AccentDots({
    this.value,
    this.onChanged,
    this.compact = false,
    this.valueArgb,
    this.options,
    this.onChangedArgb,
  });

  final AccentColor? value;
  final ValueChanged<AccentColor>? onChanged;
  final bool compact;
  final int? valueArgb;
  final List<int>? options;
  final ValueChanged<int>? onChangedArgb;

  @override
  Widget build(BuildContext context) {
    final size = compact ? 15.0 : 18.0;
    final accent = Theme.of(context).colorScheme.primary;
    final argbOptions =
        options ?? AccentColor.values.map((c) => c.argb).toList();
    final selectedArgb =
        valueArgb ?? (value == null ? argbOptions.first : value!.argb);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final argb in argbOptions)
          Padding(
            padding: EdgeInsets.only(right: compact ? 3 : 8),
            child: GestureDetector(
              onTap: () {
                if (onChangedArgb != null) {
                  onChangedArgb!(argb);
                } else {
                  final match = AccentColor.values
                      .where((color) => color.argb == argb)
                      .firstOrNull;
                  if (match != null) onChanged?.call(match);
                }
              },
              child: Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  color: Color(argb),
                  shape: BoxShape.circle,
                  border: argb == selectedArgb
                      ? Border.all(color: accent, width: 2)
                      : null,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 原版字幕样式控件组：颜色点 + 字号 `- n +` + 字重下拉。
class _StyleControls extends StatelessWidget {
  const _StyleControls({
    required this.color,
    required this.colorOptions,
    required this.size,
    required this.weight,
    required this.onColor,
    required this.onSize,
    required this.onWeight,
  });

  final int color;
  final List<int> colorOptions;
  final int size;
  final int weight;
  final ValueChanged<int> onColor;
  final ValueChanged<int> onSize;
  final ValueChanged<int> onWeight;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _AccentDots(
          compact: true,
          valueArgb: color,
          options: colorOptions,
          onChangedArgb: onColor,
        ),
        const SizedBox(width: 4),
        Text(S.fontSize, style: _hintStyle),
        _step(Icons.remove, () {
          if (size > SubtitleStyle.minFontSize) onSize(size - 1);
        }),
        SizedBox(
          width: 20,
          child: Text('$size',
              style: _hintStyle.copyWith(color: LexinemaColors.settingsRowTitle),
              textAlign: TextAlign.center),
        ),
        _step(Icons.add, () {
          if (size < SubtitleStyle.maxFontSize) onSize(size + 1);
        }),
        const SizedBox(width: 4),
        Text(S.fontWeight, style: _hintStyle),
        _Dropdown<int>(
          value: weight,
          options: SubtitleStyle.fontWeightOptions,
          labelOf: (value) => '$value',
          onChanged: onWeight,
        ),
      ],
    );
  }

  Widget _step(IconData icon, VoidCallback onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(4),
        child: Padding(
          padding: const EdgeInsets.all(1),
          child: Icon(icon, size: 13, color: LexinemaColors.settingsRowTitle),
        ),
      );
}

/// 原版下拉（无边框，右侧小箭头）。
class _Dropdown<T> extends StatelessWidget {
  const _Dropdown({
    required this.value,
    required this.options,
    required this.labelOf,
    required this.onChanged,
  });

  final T value;
  final List<T> options;
  final String Function(T option) labelOf;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final radius = LexinemaColors.controlRadius;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: LexinemaColors.styledSettingsSegment,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: LexinemaColors.isClassic
              ? LexinemaColors.settingsSegmentBorder
              : LexinemaColors.glassBorder,
        ),
      ),
      child: DropdownButton<T>(
        value: options.contains(value) ? value : options.first,
        isDense: true,
        underline: const SizedBox.shrink(),
        borderRadius: BorderRadius.circular(LexinemaColors.controlRadius + 2),
        dropdownColor: LexinemaColors.settingsCard,
        style: TextStyle(fontSize: 12, color: LexinemaColors.settingsRowTitle),
        iconSize: 14,
        icon: Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Icon(Icons.unfold_more_rounded,
              size: 14, color: LexinemaColors.settingsRowHint),
        ),
        items: [
          for (final option in options)
            DropdownMenuItem<T>(
              value: option,
              child: Text(labelOf(option), style: _titleStyle),
            ),
        ],
        onChanged: (selected) {
          if (selected != null) onChanged(selected);
        },
      ),
    );
  }
}

class _CustomProxyEditor extends StatefulWidget {
  const _CustomProxyEditor({required this.app});

  final AppState app;

  @override
  State<_CustomProxyEditor> createState() => _CustomProxyEditorState();
}

class _CustomProxyEditorState extends State<_CustomProxyEditor> {
  late final TextEditingController _host;
  late final TextEditingController _port;
  late final TextEditingController _username;

  @override
  void initState() {
    super.initState();
    final s = widget.app.settings;
    _host = TextEditingController(text: s.proxyHost);
    _port = TextEditingController(text: s.proxyPort > 0 ? '${s.proxyPort}' : '');
    _username = TextEditingController(text: s.proxyUsername);
  }

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _username.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final host = _host.text.trim();
    final port = int.tryParse(_port.text.trim()) ?? 0;
    final username = _username.text.trim();
    await widget.app.saveSetting((s) async {
      await s.setProxyHost(host);
      await s.setProxyPort(port);
      await s.setProxyUsername(username);
    });
  }

  @override
  Widget build(BuildContext context) {
    final zh = S.locale.languageCode == 'zh';
    final deco = InputDecoration(
      isDense: true,
      filled: true,
      fillColor: LexinemaColors.background,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide.none,
      ),
    );
    return Row(
      children: [
        Expanded(
          flex: 3,
          child: TextField(
            controller: _host,
            style: _titleStyle,
            decoration: deco.copyWith(hintText: zh ? '主机（如 127.0.0.1）' : 'Host (e.g. 127.0.0.1)'),
            onChanged: (_) => _save(),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 1,
          child: TextField(
            controller: _port,
            style: _titleStyle,
            keyboardType: TextInputType.number,
            decoration: deco.copyWith(hintText: zh ? '端口' : 'Port'),
            onChanged: (_) => _save(),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 2,
          child: TextField(
            controller: _username,
            style: _titleStyle,
            decoration: deco.copyWith(hintText: zh ? '用户名（可选）' : 'Username (optional)'),
            onChanged: (_) => _save(),
          ),
        ),
      ],
    );
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
