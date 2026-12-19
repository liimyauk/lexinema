import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/models/app_settings.dart';
import 'package:lexinema/models/segment_skip_mode.dart';
import 'package:lexinema/services/settings_store.dart';
import 'package:lexinema/services/window_host.dart';
import 'package:lexinema/sources/jellyfin/jellyfin_api_gateway.dart';
import 'package:lexinema/sources/media_source.dart';
import 'package:lexinema/theme/lexinema_colors.dart';
import 'package:lexinema/ui/media_detail_screen.dart';
import 'package:lexinema/ui/widgets/glass_surface.dart';
import 'package:lexinema/ui/widgets/player/player_keyboard_shortcuts.dart';
import 'package:lexinema/ui/widgets/player/player_menu_panels.dart';

void main() {
  group('Vidzer 1.3.0 / 1.3.1 特性与修复回归', () {
    test('SettingsStore：界面风格、轮播开关、侧栏宽度、倍速记忆与 20 条搜索历史', () async {
      final store = SettingsStore(MemoryPrefs());
      await store.load();

      // 默认值
      expect(store.interfaceStyle, InterfaceStyle.liquidGlass);
      expect(store.showServerCarousel, isTrue);
      expect(store.sidebarWidth, 220.0);
      expect(store.rememberSpeed, isTrue);
      expect(store.playbackSpeed, 1.0);
      expect(store.dragToMoveWindow, isTrue);
      expect(store.playerAlwaysOnTop, isFalse);

      // 界面风格往返 & 颜色配置
      await store.setInterfaceStyle(InterfaceStyle.frostedGlass);
      expect(store.interfaceStyle, InterfaceStyle.frostedGlass);
      LexinemaColors.configure(
        brightness: Brightness.dark,
        accent: Colors.blue,
        interfaceStyle: store.interfaceStyle,
      );
      expect(LexinemaColors.glassBlurSigma, 14.0);
      LexinemaColors.configure(
        brightness: Brightness.dark,
        accent: Colors.blue,
        interfaceStyle: InterfaceStyle.classic,
      );
      expect(LexinemaColors.glassBlurSigma, 0.0);
      LexinemaColors.configure(
        brightness: Brightness.dark,
        accent: Colors.blue,
        interfaceStyle: InterfaceStyle.liquidGlass,
      );
      expect(LexinemaColors.glassBlurSigma, 24.0);

      // 侧栏宽度夹取与恢复
      await store.setSidebarWidth(999);
      expect(store.sidebarWidth, 340.0);
      await store.setSidebarWidth(50);
      expect(store.sidebarWidth, 170.0);

      // 倍速记忆夹取
      await store.setPlaybackSpeed(3.75);
      expect(store.playbackSpeed, 3.75);
      await store.setPlaybackSpeed(9.0);
      expect(store.playbackSpeed, 4.0);

      // 搜索历史去重、最新在前、最多 20 条、单删与清空
      for (var i = 1; i <= 25; i++) {
        await store.addSearchHistory('term-$i');
      }
      expect(store.searchHistory.length, 20);
      expect(store.searchHistory.first, 'term-25');
      await store.addSearchHistory('term-10');
      expect(store.searchHistory.first, 'term-10');
      await store.removeSearchHistory('term-10');
      expect(store.searchHistory, isNot(contains('term-10')));
      await store.clearSearchHistory();
      expect(store.searchHistory, isEmpty);
    });

    test('SegmentSkipMode 新增倒计时模式（countdown）', () {
      expect(segmentSkipModeFromName('countdown'), SegmentSkipMode.countdown);
      expect(segmentModeWantsExternalLookup(SegmentSkipMode.countdown), isTrue);
      expect(segmentModeShowsButton(SegmentSkipMode.countdown), isTrue);
    });

    test('Jellyfin DTO 解析 Logo / Backdrop / CommunityRating', () {
      final d = JellyfinApiGateway.itemFromJson({
        'Id': 'm1',
        'Name': '欢迎来到龙餐馆',
        'Type': 'Movie',
        'CommunityRating': 8.9,
        'OfficialRating': 'NR',
        'Genres': ['剧情', '战争'],
        'ImageTags': {'Primary': 'p1', 'Logo': 'logo1'},
        'BackdropImageTags': ['bd1'],
      });
      expect(d.logoItemId, 'm1');
      expect(d.logoTag, 'logo1');
      expect(d.backdropItemId, 'm1');
      expect(d.backdropTag, 'bd1');
      expect(d.communityRating, 8.9);
    });

    test('RecordingWindowHost 支持置顶与画面拖动窗口', () async {
      final host = RecordingWindowHost();
      expect(host.playerAlwaysOnTop, isFalse);
      await host.setPlayerAlwaysOnTop(true);
      expect(host.playerAlwaysOnTop, isTrue);
      host.startPlayerWindowDragging();
      expect(host.calls, containsAll(['setPlayerAlwaysOnTop:true', 'startPlayerWindowDragging']));
    });

    testWidgets('RateMenuPanel 扩展模式展示 3.0x / 4.0x 与自定义入口', (tester) async {
      var customTapped = false;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 140,
            child: RateMenuPanel(
              rate: 1.35,
              extended: true,
              onSelect: (_) {},
              onCustom: () => customTapped = true,
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('3.0x'), findsOneWidget);
      expect(find.text('4.0x'), findsOneWidget);
      expect(find.text('1.35x'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey<String>('rate-option-custom')));
      expect(customTapped, isTrue);
    });

    testWidgets('PlayerKeyboardShortcuts 支持 Shift+V 切换视频版本与 T 窗口置顶',
        (tester) async {
      final calls = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: PlayerKeyboardShortcuts(
          onPlayPause: () {},
          onSeek: (_) {},
          onVolume: (_) {},
          onToggleMute: () {},
          onToggleFullscreen: () {},
          onExitFullscreen: () {},
          onToggleAlwaysOnTop: () => calls.add('pin'),
          onVideoVersions: () => calls.add('versions'),
          child: const SizedBox.expand(),
        ),
      ));
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      expect(calls, ['pin', 'versions']);
    });

    testWidgets('剧集详情页可展开整季选集面板，且提供跳到第 1 集 / 最后一集按钮',
        (tester) async {
      CatalogItem? played;
      const series = CatalogItem(
        id: 's1',
        title: '测试剧集',
        streamRef: '',
        type: 'Series',
      );
      final eps = [
        for (var i = 1; i <= 4; i++)
          CatalogItem(
            id: 'e$i',
            title: '测试剧集 · S01E0$i 第 $i 集',
            streamRef: 'http://srv/e$i',
            type: 'Episode',
            seasonNumber: 1,
            episodeNumber: i,
            runTimeTicks: 27000000000,
          ),
      ];
      await tester.pumpWidget(MaterialApp(
        home: MediaDetailScreen(
          sourceId: 'src',
          item: series,
          episodesLoader: (_) async => eps,
          detailLoader: (_) async => null,
          similarLoader: (_) async => const [],
          onPlayEpisode: (ep, _) async => played = ep,
          coverBuilder: (_, __) => const ColoredBox(color: Colors.black),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('全部 4 集'), findsOneWidget);
      expect(find.text('跳到第 1 集'), findsOneWidget);
      expect(find.text('跳到最后一集'), findsOneWidget);

      await tester.tap(find.text('全部 4 集'));
      await tester.pumpAndSettle();
      expect(find.text('收起整季选集'), findsOneWidget);
      expect(find.text('S01E04'), findsOneWidget);

      await tester.tap(find.text('跳到最后一集'));
      await tester.pumpAndSettle();
      expect(played?.id, 'e4');
    });

    testWidgets('GlassSurface 与 AmbientStyleBackdrop 按三种界面风格切换材质',
        (tester) async {
      // 液态玻璃：开启 BackdropFilter + 顶部折射高光渐变 + 18pt 大圆角
      LexinemaColors.configure(
        brightness: Brightness.dark,
        accent: const Color(0xFF0A84FF),
        interfaceStyle: InterfaceStyle.liquidGlass,
      );
      expect(LexinemaColors.panelRadius, 18.0);
      expect(LexinemaColors.liquidSpecularGradient, isNotNull);
      await tester.pumpWidget(const MaterialApp(
        home: AmbientStyleBackdrop(
          baseColor: Color(0xFF1B1B1D),
          child: Center(child: GlassSurface(child: Text('Liquid'))),
        ),
      ));
      expect(find.byType(BackdropFilter), findsOneWidget);

      // 毛玻璃：开启 BackdropFilter + 无液态高光渐变 + 13pt 中圆角
      LexinemaColors.configure(
        brightness: Brightness.dark,
        accent: const Color(0xFF0A84FF),
        interfaceStyle: InterfaceStyle.frostedGlass,
      );
      expect(LexinemaColors.panelRadius, 13.0);
      expect(LexinemaColors.liquidSpecularGradient, isNull);
      await tester.pumpWidget(const MaterialApp(
        home: AmbientStyleBackdrop(
          baseColor: Color(0xFF1B1B1D),
          child: Center(child: GlassSurface(child: Text('Frosted'))),
        ),
      ));
      expect(find.byType(BackdropFilter), findsOneWidget);

      // 经典简约：跳过 BackdropFilter + 无投影 + 8pt 小圆角
      LexinemaColors.configure(
        brightness: Brightness.dark,
        accent: const Color(0xFF0A84FF),
        interfaceStyle: InterfaceStyle.classic,
      );
      expect(LexinemaColors.panelRadius, 8.0);
      expect(LexinemaColors.glassShadows, isEmpty);
      await tester.pumpWidget(const MaterialApp(
        home: AmbientStyleBackdrop(
          baseColor: Color(0xFF1B1B1D),
          child: Center(child: GlassSurface(child: Text('Classic'))),
        ),
      ));
      expect(find.byType(BackdropFilter), findsNothing);

      // 恢复默认
      LexinemaColors.configure(
        brightness: Brightness.dark,
        accent: LexinemaColors.accentFallback,
        interfaceStyle: InterfaceStyle.liquidGlass,
      );
    });
  });
}
