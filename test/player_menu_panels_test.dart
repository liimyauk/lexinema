import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/models/app_settings.dart';
import 'package:lexinema/playback/video_fit.dart';
import 'package:lexinema/ui/widgets/player/player_menu_panels.dart';
import 'package:lexinema/ui/widgets/player/player_popover.dart';

/// 播放器弹出面板的**结构契约**。
///
/// 参照物是原版 1.1.1 真机取证（2026-10-25，`screencapture -l <window>` 2x
/// 逐像素测量 + 四次点击读 `defaults`）：
///
/// * 齿轮面板四行顺序：小窗模式 / 音量增强（右侧 `+N%` 与滑块）/ 章节（`›`）/
///   播放模式（四个方块：顺序播放、单个播放、单个循环、列表循环）；
/// * 速度菜单六档且当前档打勾（原版没有 3×/4×）；
/// * 字幕菜单：关闭 + 轨道行 + 分隔线 + 搜索字幕 + 更多设置（展开后
///   添加本地字幕 / 字幕偏移）；
/// * 面板底色 `#2C2C2F`、行高 36pt（原版 2x 截图 72px）。
///
/// 这一组断言的意义：任何人把这些面板换回 Material 底部 sheet、或把行序/档位
/// 改回旧实现（`ChoiceChip` 速度、`视频完全铺满窗口` 开关），都会红。
void main() {
  Widget host(Widget child) => MaterialApp(
        home: Scaffold(body: Center(child: child)),
      );

  group('齿轮面板（原版 playback_settings_menu）', () {
    Widget panel({PlaybackMode mode = PlaybackMode.sequential}) =>
        host(SizedBox(
          width: PlaybackSettingsPanel.panelWidth,
          child: PlaybackSettingsPanel(
            mode: mode,
            volumeBoostPercent: 0,
            onTogglePictureInPicture: () {},
            onVolumeBoostChanged: (_) {},
            onOpenChapters: () {},
            onSelectMode: (_) {},
          ),
        ));

    testWidgets('四行文案与顺序逐字对齐原版', (tester) async {
      await tester.pumpWidget(panel());
      await tester.pumpAndSettle();

      final texts = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .whereType<String>()
          .toList();
      // 行标题按顺序出现；四个模式方块文字紧随「播放模式」之后。
      expect(texts, containsAllInOrder(<String>[
        '小窗模式',
        '音量增强',
        '章节',
        '播放模式',
        '顺序播放',
        '单个播放',
        '单个循环',
        '列表循环',
      ]));
    });

    testWidgets('音量增强右侧是 +N% 文本 + 滑块（原版不是开关）', (tester) async {
      await tester.pumpWidget(panel());
      await tester.pumpAndSettle();
      expect(find.text('+0%'), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
      // 旧实现的两个 LexinemaSwitch（视频填充/音量增强开关）在原版面板里不存在。
      expect(find.byType(Switch), findsNothing);
      expect(find.text('视频完全铺满窗口'), findsNothing);
      // 旧实现把播放速度做成 ChoiceChip，原版速度是独立菜单。
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.text('播放速度'), findsNothing);
    });

    testWidgets('四个模式方块等宽排在面板内，可点选回到原版顺序', (tester) async {
      final selected = <PlaybackMode>[];
      await tester.pumpWidget(host(SizedBox(
        width: PlaybackSettingsPanel.panelWidth,
        child: PlaybackSettingsPanel(
          mode: PlaybackMode.listLoop,
          volumeBoostPercent: 0,
          onTogglePictureInPicture: () {},
          onVolumeBoostChanged: (_) {},
          onOpenChapters: () {},
          onSelectMode: selected.add,
        ),
      )));
      await tester.pumpAndSettle();

      for (final mode in PlaybackSettingsPanel.modeOrder) {
        await tester.tap(find.text(mode.label));
        await tester.pump();
      }
      expect(selected, PlaybackSettingsPanel.modeOrder);
      expect(
        PlaybackSettingsPanel.modeOrder,
        [
          PlaybackMode.sequential,
          PlaybackMode.singleOnce,
          PlaybackMode.singleLoop,
          PlaybackMode.listLoop,
        ],
      );
    });

    test('音量增强百分比 → 音量值（0% = 基准音量，100% = 两倍）', () {
      expect(PlaybackSettingsPanel.volumeForBoost(0, 80), 80);
      expect(PlaybackSettingsPanel.volumeForBoost(100, 80), 160);
      expect(PlaybackSettingsPanel.volumeForBoost(50, 100), 150);
      // 百分比越界夹到 0..100。
      expect(PlaybackSettingsPanel.volumeForBoost(-10, 80), 80);
      expect(PlaybackSettingsPanel.volumeForBoost(500, 100), 200);
      // 基准 0 **就是 0**：此前把「0 音量」当静音、按 100 计再乘倍数，
      // 结果是拖动声音到 0 之后一碰增强就突然有声（P24 修）。
      expect(PlaybackSettingsPanel.volumeForBoost(0, 0), 0);
      expect(PlaybackSettingsPanel.volumeForBoost(100, 0), 0);
    });
  });

  group('1.2.0 面板补充（画面比例三片 / 锁定控制）', () {
    Widget panel({
      VideoFit fit = VideoFit.contain,
      ValueChanged<VideoFit>? onFit,
      bool locked = false,
      VoidCallback? onToggleLock,
    }) =>
        host(SizedBox(
          width: PlaybackSettingsPanel.panelWidth,
          child: PlaybackSettingsPanel(
            mode: PlaybackMode.sequential,
            volumeBoostPercent: 0,
            onTogglePictureInPicture: () {},
            onVolumeBoostChanged: (_) {},
            onOpenChapters: () {},
            onSelectMode: (_) {},
            videoFit: fit,
            onSelectVideoFit: onFit,
            controlsLocked: locked,
            onToggleControlsLocked: onToggleLock,
          ),
        ));

    testWidgets('画面比例行与三片按 适应/填满/拉伸 顺序对齐原版串', (tester) async {
      await tester.pumpWidget(panel(onFit: (_) {}));
      await tester.pumpAndSettle();

      final texts = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .whereType<String>()
          .toList();
      expect(texts, containsAllInOrder(<String>[
        '画面比例',
        '适应',
        '填满',
        '拉伸',
      ]));
      // 顺序与枚举一致。
      expect(PlaybackSettingsPanel.fitOrder, <VideoFit>[
        VideoFit.contain,
        VideoFit.cover,
        VideoFit.stretch,
      ]);
    });

    testWidgets('三片可点选，按原版 wire 值回调', (tester) async {
      final picked = <VideoFit>[];
      await tester.pumpWidget(panel(fit: VideoFit.cover, onFit: picked.add));
      await tester.pumpAndSettle();

      for (final fit in PlaybackSettingsPanel.fitOrder) {
        await tester.tap(
            find.byKey(ValueKey<String>('player_settings_fit_${fit.wire}')));
        await tester.pump();
      }
      expect(picked, PlaybackSettingsPanel.fitOrder);
      // 键后缀就是枚举名（原版 `player_settings_fit_<wire>`）。
      expect(PlaybackSettingsPanel.fitOrder.map((f) => f.wire),
          <String>['contain', 'cover', 'stretch']);
    });

    testWidgets('未接回调时不渲染画面比例行（老四行面板不回归）', (tester) async {
      await tester.pumpWidget(panel());
      await tester.pumpAndSettle();
      expect(find.text('画面比例'), findsNothing);
      expect(find.text('锁定控制'), findsNothing);
    });

    testWidgets('锁定行随状态换文案（锁定控制 / 解除锁定）', (tester) async {
      await tester.pumpWidget(
          panel(locked: false, onToggleLock: () {}));
      await tester.pumpAndSettle();
      expect(find.text('锁定控制'), findsOneWidget);
      expect(find.text('解除锁定'), findsNothing);

      await tester.pumpWidget(panel(locked: true, onToggleLock: () {}));
      await tester.pumpAndSettle();
      expect(find.text('解除锁定'), findsOneWidget);
      expect(find.text('锁定控制'), findsNothing);
    });

    test('VideoFit 到 BoxFit 的映射（适应/填满/拉伸）', () {
      expect(VideoFit.contain.boxFit, BoxFit.contain);
      expect(VideoFit.cover.boxFit, BoxFit.cover);
      // 拉伸 = 非等比铺满，对应 Flutter 的 BoxFit.fill。
      expect(VideoFit.stretch.boxFit, BoxFit.fill);
    });
  });

  group('速度菜单（原版 _RateMenu）', () {
    testWidgets('六档逐项对齐原版截图，当前档打勾', (tester) async {
      await tester.pumpWidget(host(SizedBox(
        width: 110,
        child: RateMenuPanel(rate: 1.5, onSelect: (_) {}),
      )));
      await tester.pumpAndSettle();

      expect(RateMenuPanel.presets, [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]);
      for (final label in ['0.5x', '0.75x', '1.0x', '1.25x', '1.5x', '2.0x']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      // 原版没有 3x / 4x。
      expect(find.text('3.0x'), findsNothing);
      expect(find.text('4.0x'), findsNothing);
      // 只有当前档带勾。
      expect(find.byIcon(Icons.check), findsOneWidget);
    });

    testWidgets('点档位回传该档速度', (tester) async {
      final picked = <double>[];
      await tester.pumpWidget(host(SizedBox(
        width: 110,
        child: RateMenuPanel(rate: 1.0, onSelect: picked.add),
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.text('0.75x'));
      await tester.pump();
      expect(picked, [0.75]);
    });

    test('标签形态：整档保留一位小数（原版 `1.0x` 而非 `1x`）', () {
      expect(RateMenuPanel.labelFor(1), '1.0x');
      expect(RateMenuPanel.labelFor(1.25), '1.25x');
      expect(RateMenuPanel.labelFor(0.5), '0.5x');
    });
  });

  group('字幕菜单（原版 playback_subtitle_menu）', () {
    Widget menu({
      required List<String> tracks,
      bool expandMore = false,
      VoidCallback? onAddLocal,
      VoidCallback? onOffset,
      VoidCallback? onStyle,
    }) =>
        host(SizedBox(
          width: PlaybackSubtitleMenu.panelWidth,
          child: PlaybackSubtitleMenu(
            tracks: tracks,
            expandMore: expandMore,
            onDisable: () {},
            onSelectTrack: (_) {},
            onSearch: () {},
            onToggleMore: () {},
            onAddLocal: onAddLocal ?? () {},
            onSubtitleOffset: onOffset ?? () {},
            onSubtitleStyle: onStyle,
          ),
        ));

    testWidgets('有字幕轨时依次是 关闭 / 轨道 / 搜索字幕 / 更多设置', (tester) async {
      await tester.pumpWidget(menu(tracks: ['lexinema_sample.srt']));
      await tester.pumpAndSettle();

      final texts = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .whereType<String>()
          .toList();
      expect(texts, containsAllInOrder(<String>[
        '关闭字幕',
        'lexinema_sample.srt',
        '搜索字幕',
        '更多设置',
      ]));
      // 「更多设置」未展开时子项不出现。
      expect(find.text('添加本地字幕…'), findsNothing);
      expect(find.text('字幕偏移'), findsNothing);
    });

    testWidgets('展开「更多设置」后出现 添加本地字幕… 与 字幕偏移', (tester) async {
      var added = 0;
      var offset = 0;
      await tester.pumpWidget(menu(
        tracks: ['a.srt'],
        expandMore: true,
        onAddLocal: () => added++,
        onOffset: () => offset++,
      ));
      await tester.pumpAndSettle();

      expect(find.text('添加本地字幕…'), findsOneWidget);
      expect(find.text('字幕偏移'), findsOneWidget);
      await tester.tap(find.text('添加本地字幕…'));
      await tester.tap(find.text('字幕偏移'));
      await tester.pump();
      expect(added, 1);
      expect(offset, 1);
    });

    testWidgets('传了 onSubtitleStyle 时展开区多一行「字幕样式」（1.2.0 桌面新增）',
        (tester) async {
      var styles = 0;
      await tester.pumpWidget(menu(
        tracks: ['a.srt'],
        expandMore: true,
        onStyle: () => styles++,
      ));
      await tester.pumpAndSettle();

      expect(find.text('字幕样式'), findsOneWidget);
      // 排在「字幕偏移」之后（同属「更多设置」子项）。
      final texts = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .whereType<String>()
          .toList();
      expect(texts, containsAllInOrder(<String>['字幕偏移', '字幕样式']));
      await tester.tap(find.byKey(
          const ValueKey<String>('player_subtitle_style_entry')));
      await tester.pumpAndSettle();
      expect(styles, 1);
    });

    testWidgets('不传 onSubtitleStyle 时不渲染该行（老形态不回归）', (tester) async {
      await tester.pumpWidget(menu(tracks: ['a.srt'], expandMore: true));
      await tester.pumpAndSettle();
      expect(find.text('字幕样式'), findsNothing);
    });

    testWidgets('没有字幕轨时不渲染「关闭字幕」行（原版首项即 搜索字幕）',
        (tester) async {
      await tester.pumpWidget(menu(tracks: const []));
      await tester.pumpAndSettle();
      expect(find.text('关闭字幕'), findsNothing);
      expect(find.text('搜索字幕'), findsOneWidget);
    });
  });

  group('浮层背板（原版 #2C2C2F / 行高 36 / 圆角 10）', () {
    test('字幕菜单宽度是取证值 167pt（原版 2x 截图 166.5）', () {
      expect(PlaybackSubtitleMenu.panelWidth, 167);
    });

    testWidgets('底色与行高是取证值', (tester) async {
      await tester.pumpWidget(host(
        const SizedBox(
          width: 200,
          child: PlayerPopoverRow(icon: Icons.settings, title: 'x'),
        ),
      ));
      await tester.pumpAndSettle();
      expect(PlayerPopover.background, const Color(0xFF2C2C2F));
      expect(PlayerPopover.rowHeight, 36);
      expect(PlayerPopover.radius, 10);
      final row = tester.getSize(find.byType(PlayerPopoverRow));
      expect(row.height, 36);
    });

    testWidgets('点击面板外关闭（与 Flutter Drawer 同语义）', (tester) async {
      var popped = false;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  await showPlayerPopover(
                    context: context,
                    anchor: const Rect.fromLTWH(200, 400, 24, 24),
                    width: 200,
                    builder: (_) => const SizedBox(
                      height: 80,
                      child: PlayerPopoverRow(icon: Icons.tune, title: 'panel'),
                    ),
                  );
                  popped = true;
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('panel'), findsOneWidget);

      // 点屏幕左上角（面板外）→ 浮层关闭。
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(find.text('panel'), findsNothing);
      expect(popped, isTrue);
    });
  });
}
