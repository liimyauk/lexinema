import 'package:flutter/material.dart';

import '../../../l10n/app_strings.dart';
import '../../../models/player_subtitle_style.dart';
import '../../../theme/lexinema_colors.dart';
import 'player_popover.dart';

/// 播放器字幕样式面板 —— 对应原版 1.2.0
/// `widgets/player/playback_subtitle_style_panel.dart`。
///
/// 证据面（全部只在 1.2.0 **桌面**串池出现，1.1.1 无）：
/// `player_subtitle_style_panel` / `_close` / `_reset`、
/// `player_subtitle_font`、`player_subtitle_background`、
/// `player_subtitle_size_position`、`player_subtitle_scale_slider`、
/// `player_subtitle_position_slider`、`player_subtitle_opacity_slider`、
/// `player_subtitle_ass_override`。
///
/// 文案取自 1.2.0 字符串池：`字幕样式` / `字体颜色` / `背景颜色` / `字号` /
/// `字幕位置` / `不透明度` / `恢复默认` / `原始字幕样式`。
///
/// 行序属 D5（静态不可恢复），按「文字 → 背景 → 位置 → 覆盖开关」的样式编辑器
/// 惯例排布；每行都带 `player_subtitle_*` 键，便于真机截图后逐行对拍。
class PlaybackSubtitleStylePanel extends StatelessWidget {
  const PlaybackSubtitleStylePanel({
    super.key,
    required this.style,
    required this.scale,
    required this.assOverride,
    required this.onStyleChanged,
    required this.onScaleChanged,
    required this.onAssOverrideChanged,
    required this.onReset,
    required this.onClose,
  });

  /// 面板宽度（原版未取证；取与齿轮面板同级的 300pt，够放三档滑杆）。
  static const double panelWidth = 300;

  final PlayerSubtitleStyle style;

  /// 字号缩放（`settings.player.subtitleScale`，0.5–2.0）。
  final double scale;

  /// 是否使用字幕文件自带的 ASS 样式（覆盖上面的设置）。
  final bool assOverride;

  final ValueChanged<PlayerSubtitleStyle> onStyleChanged;
  final ValueChanged<double> onScaleChanged;
  final ValueChanged<bool> onAssOverrideChanged;
  final VoidCallback onReset;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final disabled = assOverride;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _title(disabled: disabled),
        _colorRow(
          key: const ValueKey('player_subtitle_font'),
          label: S.playerSubtitleFontColor,
          value: style.fontColor,
          options: PlayerSubtitleStyle.fontColorOptions,
          enabled: !disabled,
          onChanged: (argb) => onStyleChanged(style.copyWith(fontColor: argb)),
        ),
        _colorRow(
          key: const ValueKey('player_subtitle_background'),
          label: S.playerSubtitleBackground,
          value: style.backgroundColor,
          options: PlayerSubtitleStyle.backgroundOptions,
          enabled: !disabled,
          onChanged: (argb) =>
              onStyleChanged(style.copyWith(backgroundColor: argb)),
        ),
        _sliderRow(
          key: const ValueKey('player_subtitle_opacity_slider'),
          label: S.opacity,
          value: style.backgroundOpacity,
          min: 0,
          max: 1,
          divisions: 20,
          display: '${(style.backgroundOpacity * 100).round()}%',
          enabled: !disabled,
          onChanged: (v) =>
              onStyleChanged(style.copyWith(backgroundOpacity: v)),
          context: context,
        ),
        // 字号与位置在原版是同一块（`player_subtitle_size_position`）：
        // 两条滑杆依次排在同一分组标题下。
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
          child: Text(S.playerSubtitleScale,
              style: const TextStyle(
                  fontSize: 12.5, color: LexinemaColors.overlayTextSecondary)),
        ),
        _sliderRow(
          key: const ValueKey('player_subtitle_scale_slider'),
          label: '',
          value: scale,
          min: PlayerSubtitleStyle.minScale,
          max: PlayerSubtitleStyle.maxScale,
          divisions: ((PlayerSubtitleStyle.maxScale -
                      PlayerSubtitleStyle.minScale) /
                  PlayerSubtitleStyle.scaleStep)
              .round(),
          display: '${scale.toStringAsFixed(2)}x',
          enabled: !disabled,
          onChanged: onScaleChanged,
          context: context,
          indent: true,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Text(S.playerSubtitlePosition,
              style: const TextStyle(
                  fontSize: 12.5, color: LexinemaColors.overlayTextSecondary)),
        ),
        _sliderRow(
          key: const ValueKey('player_subtitle_position_slider'),
          label: '',
          value: style.positionPercent,
          min: PlayerSubtitleStyle.minPositionPercent,
          max: PlayerSubtitleStyle.maxPositionPercent,
          divisions: 20,
          display: '${style.positionPercent.round()}%',
          enabled: !disabled,
          onChanged: (v) =>
              onStyleChanged(style.copyWith(positionPercent: v)),
          context: context,
          indent: true,
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: PlayerPopoverDivider(),
        ),
        // 「原始字幕样式」= 使用字幕文件自带 ASS 样式（1.2.0 串池
        // `原始字幕样式` 与键 `player_subtitle_ass_override` 同位证据）。
        _assOverrideRow(disabled: disabled),
        PlayerPopoverRow(
          key: const ValueKey('player_subtitle_style_reset'),
          title: S.resetDefaults,
          reserveIconGutter: true,
          fontSize: 12.5,
          height: 32,
          onTap: onReset,
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _title({required bool disabled}) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 8, 2),
        child: Row(
          children: [
            Expanded(
              child: Text(
                S.playerSubtitleStyle,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: disabled
                      ? LexinemaColors.overlayTextSecondary
                      : LexinemaColors.overlayTextPrimary,
                ),
              ),
            ),
            IconButton(
              key: const ValueKey('player_subtitle_style_close'),
              tooltip: S.close,
              onPressed: onClose,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 24, height: 24),
              icon: const Icon(Icons.close,
                  size: 14, color: LexinemaColors.overlayTextSecondary),
            ),
          ],
        ),
      );

  Widget _colorRow({
    required Key key,
    required String label,
    required int value,
    required List<int> options,
    required bool enabled,
    required ValueChanged<int> onChanged,
  }) {
    return SizedBox(
      key: key,
      height: 34,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  color: enabled
                      ? LexinemaColors.overlayTextPrimary
                      : LexinemaColors.overlayTextSecondary,
                ),
              ),
            ),
            for (final argb in options)
              _ColorDot(
                argb: argb,
                selected: argb == value,
                enabled: enabled,
                onTap: () => onChanged(argb),
              ),
          ],
        ),
      ),
    );
  }

  Widget _sliderRow({
    required Key key,
    required String label,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required String display,
    required bool enabled,
    required ValueChanged<double> onChanged,
    required BuildContext context,
    bool indent = false,
  }) {
    return SizedBox(
      key: key,
      height: 30,
      child: Padding(
        padding: EdgeInsets.fromLTRB(indent ? 20 : 16, 0, 16, 0),
        child: Row(
          children: [
            if (label.isNotEmpty)
              SizedBox(
                width: 64,
                child: Text(label,
                    style: const TextStyle(
                        fontSize: 12.5,
                        color: LexinemaColors.overlayTextSecondary)),
              ),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  thumbShape:
                      const RoundSliderThumbShape(enabledThumbRadius: 6),
                  overlayShape:
                      const RoundSliderOverlayShape(overlayRadius: 11),
                ),
                child: Slider(
                  min: min,
                  max: max,
                  divisions: divisions,
                  value: value.clamp(min, max),
                  onChanged: enabled ? onChanged : null,
                ),
              ),
            ),
            SizedBox(
              width: 42,
              child: Text(
                display,
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 12,
                  color: enabled
                      ? LexinemaColors.overlayTextPrimary
                      : LexinemaColors.overlayTextSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _assOverrideRow({required bool disabled}) {
    return Padding(
      key: const ValueKey('player_subtitle_ass_override'),
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  S.playerSubtitleAssOverride,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: disabled
                        ? LexinemaColors.overlayTextPrimary
                        : LexinemaColors.overlayTextPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  S.playerSubtitleAssOverrideHint,
                  style: const TextStyle(
                      fontSize: 11,
                      color: LexinemaColors.overlayTextSecondary,
                      height: 1.25),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Switch(
            value: assOverride,
            onChanged: onAssOverrideChanged,
          ),
        ],
      ),
    );
  }

  /// 面板当前是否处于「忽略上面的设置」状态（供播放器决定字幕层用哪份样式）。
  bool get usesOriginalStyle => assOverride;
}

/// 颜色点（选中时带白色描边，禁用时整体降透明）。
class _ColorDot extends StatelessWidget {
  const _ColorDot({
    required this.argb,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final int argb;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      key: ValueKey<String>('player_subtitle_style_color_$argb'),
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(12),
      child: Opacity(
        opacity: enabled ? 1 : 0.45,
        child: Container(
          width: 18,
          height: 18,
          margin: const EdgeInsets.only(left: 6),
          decoration: BoxDecoration(
            color: Color(argb),
            shape: BoxShape.circle,
            border: Border.all(
              color: selected
                  ? LexinemaColors.overlayAccent
                  : LexinemaColors.overlayTrackOff,
              width: selected ? 2 : 1,
            ),
          ),
        ),
      ),
    );
  }
}
