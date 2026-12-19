import 'package:flutter/material.dart';

import '../../../l10n/app_strings.dart';
import '../../../models/app_settings.dart';
import '../../../playback/video_fit.dart';
import '../../../playback/volume_model.dart'
    show effectiveVolume, volumeModelMaxBoostPercent;
import '../../../theme/lexinema_colors.dart';
import 'player_popover.dart';

/// 播放器控制栏三个弹出面板的内容（原版 1.1.1 `widgets/player/` 形态）。
///
/// 这些组件**只画内容、不含路由**：定位与关闭手势在 [PlayerPopover] 里，
/// 播放器（`player_screen.dart`）负责给锚点与回调。这样拆开是为了让
/// 「面板内的行序 / 文案 / 选中态」成为可单测的确定结构——原版面板的每一行都
/// 有真机取证（见 `analysis/evidence/player_menus.md`），不该埋在 2500 行的
/// 播放器文件里无从断言。

/// 齿轮面板（原版 `playback_settings_menu.dart`）。
///
/// 原版真机截图自上而下四行（每行 36pt、左图标 18pt、标题 14pt）：
///
/// ```
/// [小窗] 小窗模式
/// [波形] 音量增强                      +0%
///        ────●────────────────  （滑块，占满整行宽）
/// [书签] 章节                        ›
/// [播放] 播放模式
///        [顺序播放] [单个播放] [单个循环] [列表循环]   （四方块图标 + 文字）
/// ```
///
/// 1.2.0 新增（AOT 键证据 `player_settings_video_fit` + 逐项
/// `player_settings_fit_<wire>`，两者都**只在桌面串池**出现；文案取自 1.2.0
/// 串池「画面比例 / 适应 / 填满 / 拉伸」）：
///
/// ```
/// [比例] 画面比例      [适应] [填满] [拉伸]
/// ```
/// 画面比例插在「音量增强」之后、「章节」之前（插入位置属 D5：按「显示类在上、
/// 控制类在下」的分组推断；三片自身文案与顺序有串池证据）。
///
/// **锁定控制不在桌面面板里**：`player_lock` 在 1.2.0 串池里只以
/// `mobile_player_lock` 形式出现（`player_lock` 独立串 0 次 / `mobile_` 前缀 1 次，
/// 同一份池校准过去重口径），`player_osd` / `player_orientation` 同理 → 那是
/// 移动端手势锁。桌面这行仍以可选参数保留，但**默认不传**（下面 `_lockRow` 的
/// 说明），避免把移动端控件硬塞进桌面面板。
class PlaybackSettingsPanel extends StatelessWidget {
  const PlaybackSettingsPanel({
    super.key,
    required this.mode,
    required this.volumeBoostPercent,
    required this.onTogglePictureInPicture,
    required this.onVolumeBoostChanged,
    required this.onOpenChapters,
    required this.onSelectMode,
    this.videoFit = VideoFit.contain,
    this.onSelectVideoFit,
    this.controlsLocked = false,
    this.onToggleControlsLocked,
    this.onOpenVideoVersions,
  });

  /// 当前播放模式（决定四个方块哪个高亮）。
  final PlaybackMode mode;

  /// 音量增强百分比（0 = 未增强；原版右侧文本 `+N%`）。
  final int volumeBoostPercent;

  final VoidCallback onTogglePictureInPicture;
  final ValueChanged<int> onVolumeBoostChanged;
  final VoidCallback onOpenChapters;
  final ValueChanged<PlaybackMode> onSelectMode;

  /// 当前画面比例（1.2.0 `VideoFit`；不落偏好键，随播放器会话）。
  final VideoFit videoFit;

  /// 选画面比例；null = 该行不显示（老调用点/测试构造仍按四行面板）。
  final ValueChanged<VideoFit>? onSelectVideoFit;

  /// 控制层是否锁定（1.2.0 `player_lock`：锁定后鼠标移动不再唤出控件）。
  final bool controlsLocked;

  /// 切换锁定；null = 该行不显示。
  final VoidCallback? onToggleControlsLocked;

  /// 1.3.0：切换视频版本（Shift+V）；null = 该行不显示（保留老测试契约）。
  final VoidCallback? onOpenVideoVersions;

  /// 画面比例三片的显示顺序与文案（原版「适应 / 填满 / 拉伸」）。
  static const List<VideoFit> fitOrder = <VideoFit>[
    VideoFit.contain,
    VideoFit.cover,
    VideoFit.stretch,
  ];

  static String fitLabel(VideoFit fit) => switch (fit) {
        VideoFit.contain => S.videoFitContain,
        VideoFit.cover => S.videoFitCover,
        VideoFit.stretch => S.videoFitStretch,
      };

  /// 四个模式方块（原版顺序：顺序播放 / 单个播放 / 单个循环 / 列表循环）。
  static const List<PlaybackMode> modeOrder = <PlaybackMode>[
    PlaybackMode.sequential,
    PlaybackMode.singleOnce,
    PlaybackMode.singleLoop,
    PlaybackMode.listLoop,
  ];

  /// 面板宽度（原版 2x 截图 300pt）。
  static const double panelWidth = 300;

  /// 音量增强上限（原版 UI 只取证到 `+0%`；上限按播放器常规增益取 100%，
  /// 即音量滑块的 1.0→2.0 倍）。真源在 `playback/volume_model.dart`。
  static const int maxVolumeBoostPercent = volumeModelMaxBoostPercent;

  /// 增强百分比 → 交给播放器的音量值（0% = 基准音量，100% = 2 倍）。
  ///
  /// 只是 [effectiveVolume] 的便捷封装（不带静音）；播放器内一律用
  /// `effectiveVolume(base:, boostPercent:, muted:)`，避免增强与静音互相覆盖。
  static double volumeForBoost(int percent, double normalVolume) =>
      effectiveVolume(base: normalVolume, boostPercent: percent, muted: false);

  @override
  Widget build(BuildContext context) {
    // 竖直节奏是原版 2x 截图的逐行实测值（面板高 280pt）：
    // 行1 6..42 / 间隔 12 / 行2 54..90 / 滑块 95..119 / 章节 122..158 /
    // 间隔 9 / 播放模式 167..203 / 方块 210..267 / 底部留白 12。
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 6),
        PlayerPopoverRow(
          icon: Icons.picture_in_picture_alt_outlined,
          title: S.smallWindow,
          onTap: onTogglePictureInPicture,
        ),
        const SizedBox(height: 12),
        PlayerPopoverRow(
          icon: Icons.graphic_eq,
          title: S.volumeBoost,
          trailing: Text(
            '+$volumeBoostPercent%',
            style: const TextStyle(fontSize: 13, color: Colors.white),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: SizedBox(
            height: 20,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                activeTrackColor: LexinemaColors.overlayAccent,
                inactiveTrackColor: LexinemaColors.overlayTrackOff,
                thumbColor: LexinemaColors.overlayAccent,
              ),
              child: Slider(
                min: 0,
                max: maxVolumeBoostPercent.toDouble(),
                divisions: maxVolumeBoostPercent,
                value: volumeBoostPercent
                    .clamp(0, maxVolumeBoostPercent)
                    .toDouble(),
                onChanged: (v) => onVolumeBoostChanged(v.round()),
              ),
            ),
          ),
        ),
        if (onSelectVideoFit != null) ...[
          PlayerPopoverRow(
            icon: Icons.aspect_ratio,
            title: S.videoFit,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
            child: Row(
              children: [
                for (final fit in fitOrder)
                  Expanded(
                    child: _FitChip(
                      fit: fit,
                      selected: fit == videoFit,
                      onTap: () => onSelectVideoFit!(fit),
                    ),
                  ),
              ],
            ),
          ),
        ],
        PlayerPopoverRow(
          icon: Icons.bookmark_border,
          title: S.chapters,
          trailing: const Icon(Icons.chevron_right,
              size: 18, color: LexinemaColors.overlayTextSecondary),
          onTap: onOpenChapters,
        ),
        if (onOpenVideoVersions != null)
          PlayerPopoverRow(
            icon: Icons.video_settings_rounded,
            title: S.locale.languageCode == 'zh' ? '视频版本' : 'Video versions',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: const [
                Text(
                  '⇧V',
                  style: TextStyle(
                      fontSize: 11, color: LexinemaColors.overlayTextSecondary),
                ),
                SizedBox(width: 2),
                Icon(Icons.chevron_right,
                    size: 18, color: LexinemaColors.overlayTextSecondary),
              ],
            ),
            onTap: onOpenVideoVersions,
          ),
        const SizedBox(height: 9),
        PlayerPopoverRow(
          icon: Icons.play_circle_outline,
          title: S.playbackMode,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 7, 12, 12),
          child: Row(
            children: [
              for (final m in modeOrder)
                Expanded(
                  child: _ModeChip(
                    mode: m,
                    selected: m == mode,
                    onTap: () => onSelectMode(m),
                  ),
                ),
            ],
          ),
        ),
        if (onToggleControlsLocked != null) ...[
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 10),
            child: PlayerPopoverDivider(),
          ),
          PlayerPopoverRow(
            icon: controlsLocked ? Icons.lock : Icons.lock_open,
            title: controlsLocked ? S.unlockControls : S.lockControls,
            selected: controlsLocked,
            onTap: onToggleControlsLocked,
          ),
          const SizedBox(height: 6),
        ],
      ],
    );
  }
}

/// 画面比例三片（原版 `player_settings_fit_<wire>` 的三个可点片；形态同
/// 播放模式方块：选中片底色 `#3E4040` + 强调蓝文字）。
class _FitChip extends StatelessWidget {
  const _FitChip({
    required this.fit,
    required this.selected,
    required this.onTap,
  });

  final VideoFit fit;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected
        ? LexinemaColors.overlayAccent
        : LexinemaColors.overlayTextSecondary;
    return InkWell(
      key: ValueKey<String>('player_settings_fit_${fit.wire}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 2),
        padding: const EdgeInsets.symmetric(vertical: 7),
        decoration: BoxDecoration(
          color: selected ? LexinemaColors.overlayChip : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Center(
          child: Text(
            PlaybackSettingsPanel.fitLabel(fit),
            style: TextStyle(fontSize: 12, color: color),
          ),
        ),
      ),
    );
  }
}

/// 播放模式方块（原版 `_ModeChip`）：选中块底色 `#3E4040`、图标与文字转强调蓝。
class _ModeChip extends StatelessWidget {
  const _ModeChip({
    required this.mode,
    required this.selected,
    required this.onTap,
  });

  final PlaybackMode mode;
  final bool selected;
  final VoidCallback onTap;

  static IconData iconFor(PlaybackMode mode) => switch (mode) {
        PlaybackMode.sequential => Icons.playlist_play,
        PlaybackMode.singleOnce => Icons.looks_one,
        PlaybackMode.singleLoop => Icons.repeat_one,
        PlaybackMode.listLoop => Icons.repeat,
      };

  @override
  Widget build(BuildContext context) {
    final color = selected
        ? LexinemaColors.overlayAccent
        : LexinemaColors.overlayTextSecondary;
    return InkWell(
      key: ValueKey<String>('playback-mode-chip-${mode.wire}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: selected ? LexinemaColors.overlayChip : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(iconFor(mode), size: 20, color: color),
            const SizedBox(height: 4),
            Text(
              mode.label,
              style: TextStyle(fontSize: 11, color: color),
            ),
          ],
        ),
      ),
    );
  }
}

/// 播放速度菜单（原版 `_RateMenu`）：竖排倍速列表，当前速打勾。
///
/// 原版只列出 0.5×–2.0×（真机截图逐项：0.5× / 0.75× / 1.0× / 1.25× /
/// 1.5× / 2.0×，当前项前有 ✓），此前克隆用的 3×/4× 在原版菜单里没有。
class RateMenuPanel extends StatelessWidget {
  const RateMenuPanel({
    super.key,
    required this.rate,
    required this.onSelect,
    this.extended = false,
    this.onCustom,
  });

  /// 原版菜单的六档（真机截图逐项核对）。
  static const List<double> presets = <double>[0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

  /// 1.3.0 扩展档位：新增 3.0× / 4.0×。
  static const List<double> extendedPresets = <double>[
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    2.0,
    3.0,
    4.0,
  ];

  final double rate;
  final ValueChanged<double> onSelect;
  final bool extended;
  final VoidCallback? onCustom;

  /// 原版标签形态：`0.5x` / `0.75x` / `1.0x` / `1.25x` / `1.5x` / `2.0x`
  /// （真机截图逐项；整档**保留一位小数**，不写成 `1x`）。
  static String labelFor(double value) {
    final text = value == value.roundToDouble()
        ? value.toStringAsFixed(1)
        : value.toString();
    return '${text}x';
  }

  @override
  Widget build(BuildContext context) {
    final options = extended ? extendedPresets : presets;
    final matchedPreset = options.any((v) => (rate - v).abs() < 0.001);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final value in options)
            InkWell(
              key: ValueKey<String>('rate-option-$value'),
              onTap: () => onSelect(value),
              child: SizedBox(
                height: 36,
                child: Row(
                  children: [
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 22,
                      child: (rate - value).abs() < 0.001
                          ? const Icon(Icons.check, size: 14, color: Colors.white)
                          : null,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      labelFor(value),
                      style: const TextStyle(fontSize: 14, color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
          if (onCustom != null) ...[
            const PlayerPopoverDivider(),
            InkWell(
              key: const ValueKey<String>('rate-option-custom'),
              onTap: onCustom,
              child: SizedBox(
                height: 36,
                child: Row(
                  children: [
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 22,
                      child: !matchedPreset
                          ? const Icon(Icons.check, size: 14, color: Colors.white)
                          : null,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        S.locale.languageCode == 'zh' ? '自定义' : 'Custom',
                        style: const TextStyle(fontSize: 13.5, color: Colors.white),
                      ),
                    ),
                    if (!matchedPreset)
                      Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: Text(
                          '${rate.toStringAsFixed(2)}x',
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: LexinemaColors.overlayTextSecondary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 字幕菜单（原版 `playback_subtitle_menu.dart`）。
///
/// 原版真机截图（2026-10-25，2x 逐像素测量；面板 166×186pt、行高 32pt、
/// 文字左缘 39.5pt、分隔线正好落在轨道行之后）：
///
/// ```
/// 关闭字幕                   ← 已有字幕时才有（无图标、无勾选标记）
/// lexinema_sample.srt          ← 每条字幕轨 / 外挂字幕各一行
/// ──────────────────────     ← 分隔线（在轨道行与「搜索字幕」之间）
/// 搜索字幕…
/// 更多设置              ▸    ← 展开子菜单：添加本地字幕… / 字幕偏移
/// ```
///
/// 注意两处与旧实现的差异：原版行**没有图标也没有勾选**（选中态不显式标记），
/// 且文字左缘对齐齿轮面板的文字列（保留图标槽位）。
class PlaybackSubtitleMenu extends StatelessWidget {
  const PlaybackSubtitleMenu({
    super.key,
    required this.tracks,
    required this.expandMore,
    required this.onDisable,
    required this.onSelectTrack,
    required this.onSearch,
    required this.onToggleMore,
    required this.onAddLocal,
    required this.onSubtitleOffset,
    this.onSubtitleStyle,
  });

  /// 字幕轨标签（下标即轨序号）。
  final List<String> tracks;

  /// 「更多设置」是否展开（原版是点开才出现右侧子菜单）。
  final bool expandMore;

  final VoidCallback onDisable;
  final ValueChanged<int> onSelectTrack;
  final VoidCallback onSearch;
  final VoidCallback onToggleMore;
  final VoidCallback onAddLocal;
  final VoidCallback onSubtitleOffset;

  /// 打开「字幕样式」面板（原版 `player_subtitle_style_panel`，1.2.0 桌面新增；
  /// null 时不渲染这一行）。
  final VoidCallback? onSubtitleStyle;

  /// 面板宽度：原版 2x 截图实测 166.5pt（够放 `lexinema_sample.srt` 这类文件名）。
  static const double panelWidth = 167;

  @override
  Widget build(BuildContext context) {
    final hasTracks = tracks.isNotEmpty;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 10),
        if (hasTracks)
          PlayerPopoverRow(
            title: S.disableSubtitle,
            reserveIconGutter: true,
            fontSize: 12.5,
            height: 32,
            onTap: onDisable,
          ),
        for (var i = 0; i < tracks.length; i++)
          PlayerPopoverRow(
            title: tracks[i],
            reserveIconGutter: true,
            fontSize: 12.5,
            height: 32,
            onTap: () => onSelectTrack(i),
          ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 10),
          child: PlayerPopoverDivider(),
        ),
        PlayerPopoverRow(
          title: S.searchSubtitle,
          reserveIconGutter: true,
          fontSize: 12.5,
          height: 32,
          onTap: onSearch,
        ),
        PlayerPopoverRow(
          title: S.moreSettings,
          reserveIconGutter: true,
          fontSize: 12.5,
          height: 32,
          trailing: Icon(
            expandMore ? Icons.expand_more : Icons.chevron_right,
            size: 16,
            color: LexinemaColors.overlayTextSecondary,
          ),
          onTap: onToggleMore,
        ),
        if (expandMore) ...[
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 10),
            child: PlayerPopoverDivider(),
          ),
          PlayerPopoverRow(
            title: '${S.addLocalSubtitle}…',
            reserveIconGutter: true,
            fontSize: 12.5,
            height: 32,
            onTap: onAddLocal,
          ),
          PlayerPopoverRow(
            title: S.subtitleOffset,
            reserveIconGutter: true,
            fontSize: 12.5,
            height: 32,
            onTap: onSubtitleOffset,
          ),
          // 1.2.0 桌面新增：字幕样式（字体颜色/背景/字号/位置/ASS 覆盖）。
          if (onSubtitleStyle != null)
            PlayerPopoverRow(
              key: const ValueKey('player_subtitle_style_entry'),
              title: S.playerSubtitleStyle,
              reserveIconGutter: true,
              fontSize: 12.5,
              height: 32,
              onTap: onSubtitleStyle,
            ),
        ],
        const SizedBox(height: 10),
      ],
    );
  }
}
