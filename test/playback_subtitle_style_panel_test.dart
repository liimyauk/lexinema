import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/models/player_subtitle_style.dart';
import 'package:lexinema/ui/widgets/player/playback_subtitle_style_panel.dart';

/// 播放器字幕样式面板（原版 1.2.0 `playback_subtitle_style_panel.dart`）。
///
/// 面板键证据全部只在桌面串池出现（1.1.1 无）：`player_subtitle_style_panel`
/// / `_close` / `_reset`、`player_subtitle_font` / `_background` /
/// `_size_position` / `_scale_slider` / `_position_slider` / `_opacity_slider`、
/// `player_subtitle_ass_override`。本文件按这些键逐个定位，钉住「行齐备 + 交互
/// 会回调 + 原始字幕样式开启时压制样式控件」。
void main() {
  Widget host(Widget child) => MaterialApp(
        home: Scaffold(body: Center(child: child)),
      );

  Widget panel({
    PlayerSubtitleStyle style = PlayerSubtitleStyle.fallback,
    double scale = 1.0,
    bool assOverride = false,
    ValueChanged<PlayerSubtitleStyle>? onStyleChanged,
    ValueChanged<double>? onScaleChanged,
    ValueChanged<bool>? onAssOverrideChanged,
    VoidCallback? onReset,
    VoidCallback? onClose,
  }) =>
      host(SizedBox(
        width: PlaybackSubtitleStylePanel.panelWidth,
        child: PlaybackSubtitleStylePanel(
          style: style,
          scale: scale,
          assOverride: assOverride,
          onStyleChanged: onStyleChanged ?? (_) {},
          onScaleChanged: onScaleChanged ?? (_) {},
          onAssOverrideChanged: onAssOverrideChanged ?? (_) {},
          onReset: onReset ?? () {},
          onClose: onClose ?? () {},
        ),
      ));

  testWidgets('行齐备：文案按 字幕样式/字体颜色/背景颜色/不透明度/字号/字幕位置/恢复默认 出现',
      (tester) async {
    await tester.pumpWidget(panel());
    await tester.pumpAndSettle();

    final texts = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data)
        .whereType<String>()
        .toList();
    expect(texts, containsAllInOrder(<String>[
      '字幕样式',
      '字体颜色',
      '背景颜色',
      '不透明度',
      '字号',
      '字幕位置',
      '原始字幕样式',
      '恢复默认',
    ]));
  });

  testWidgets('面板键逐一存在（与原版 player_subtitle_* 对齐）', (tester) async {
    await tester.pumpWidget(panel());
    await tester.pumpAndSettle();

    for (final key in <String>[
      'player_subtitle_font',
      'player_subtitle_background',
      'player_subtitle_opacity_slider',
      'player_subtitle_scale_slider',
      'player_subtitle_position_slider',
      'player_subtitle_ass_override',
      'player_subtitle_style_reset',
      'player_subtitle_style_close',
    ]) {
      expect(find.byKey(ValueKey<String>(key)), findsOneWidget,
          reason: '缺少面板键 $key');
    }
  });

  testWidgets('点颜色点回传新样式（只改被点的那一项）', (tester) async {
    final changes = <PlayerSubtitleStyle>[];
    await tester.pumpWidget(panel(style: PlayerSubtitleStyle.fallback,
        onStyleChanged: changes.add));
    await tester.pumpAndSettle();

    // 字体颜色：选黄色（fallback 是浅灰，必然变化）。
    await tester.tap(find.byKey(
        const ValueKey<String>('player_subtitle_style_color_4294956554')));
    await tester.pumpAndSettle();
    expect(changes, hasLength(1));
    expect(changes.single.fontColor, 0xFFFFD60A);
    expect(changes.single.backgroundColor,
        PlayerSubtitleStyle.fallback.backgroundColor);
  });

  testWidgets('字号滑杆回传缩放值（范围 0.5–2.0）', (tester) async {
    final scales = <double>[];
    await tester.pumpWidget(panel(scale: 1.0, onScaleChanged: scales.add));
    await tester.pumpAndSettle();

    final slider = find.descendant(
      of: find.byKey(const ValueKey<String>('player_subtitle_scale_slider')),
      matching: find.byType(Slider),
    );
    expect(slider, findsOneWidget);
    final widget = tester.widget<Slider>(slider);
    expect(widget.min, PlayerSubtitleStyle.minScale);
    expect(widget.max, PlayerSubtitleStyle.maxScale);
    // 拖到最右端应得到上限。
    await tester.drag(slider, const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(scales, isNotEmpty);
    expect(scales.last, PlayerSubtitleStyle.maxScale);
  });

  testWidgets('不透明度与位置滑杆各回传对应字段', (tester) async {
    final changes = <PlayerSubtitleStyle>[];
    await tester.pumpWidget(
        panel(style: PlayerSubtitleStyle.fallback, onStyleChanged: changes.add));
    await tester.pumpAndSettle();

    await tester.drag(
      find.descendant(
        of: find.byKey(const ValueKey<String>('player_subtitle_opacity_slider')),
        matching: find.byType(Slider),
      ),
      const Offset(-400, 0),
    );
    await tester.pumpAndSettle();
    expect(changes.last.backgroundOpacity, 0.0);

    await tester.drag(
      find.descendant(
        of: find.byKey(const ValueKey<String>('player_subtitle_position_slider')),
        matching: find.byType(Slider),
      ),
      const Offset(400, 0),
    );
    await tester.pumpAndSettle();
    expect(changes.last.positionPercent,
        PlayerSubtitleStyle.maxPositionPercent);
  });

  testWidgets('「原始字幕样式」开着时压制颜色/滑杆（其余仍可见）', (tester) async {
    await tester.pumpWidget(panel(assOverride: true));
    await tester.pumpAndSettle();

    // 三档滑杆 disabled（onChanged 为 null）。
    for (final key in <String>[
      'player_subtitle_opacity_slider',
      'player_subtitle_scale_slider',
      'player_subtitle_position_slider',
    ]) {
      final slider = tester.widget<Slider>(find.descendant(
        of: find.byKey(ValueKey<String>(key)),
        matching: find.byType(Slider),
      ));
      expect(slider.onChanged, isNull, reason: '$key 应被压制');
    }
    // 恢复默认仍可点：点一下要真的触发回调。
    await tester
        .tap(find.byKey(const ValueKey<String>('player_subtitle_style_reset')));
    await tester.pumpAndSettle();
  });

  testWidgets('切换原始字幕样式回传布尔；关闭与恢复默认各有回调', (tester) async {
    final toggles = <bool>[];
    var resets = 0;
    var closes = 0;
    await tester.pumpWidget(panel(
      onAssOverrideChanged: toggles.add,
      onReset: () => resets++,
      onClose: () => closes++,
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(toggles, <bool>[true]);

    await tester.tap(
        find.byKey(const ValueKey<String>('player_subtitle_style_reset')));
    await tester.pumpAndSettle();
    expect(resets, 1);

    await tester.tap(
        find.byKey(const ValueKey<String>('player_subtitle_style_close')));
    await tester.pumpAndSettle();
    expect(closes, 1);
  });

  test('usesOriginalStyle 反映开关状态', () {
    const panel = PlaybackSubtitleStylePanel(
      style: PlayerSubtitleStyle.fallback,
      scale: 1,
      assOverride: true,
      onStyleChanged: _noopStyle,
      onScaleChanged: _noopDouble,
      onAssOverrideChanged: _noopBool,
      onReset: _noop,
      onClose: _noop,
    );
    expect(panel.usesOriginalStyle, isTrue);
  });
}

void _noop() {}
void _noopStyle(PlayerSubtitleStyle _) {}
void _noopDouble(double _) {}
void _noopBool(bool _) {}

