import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/ui/widgets/player/player_keyboard_shortcuts.dart';

/// 播放器键盘快捷键（P19 轮落地，P19.4 抽成可测组件）回归测试。
///
/// 用 `tester.sendKeyEvent` 走真实的按键派发链（HardwareKeyboard →
/// Focus → CallbackShortcuts），验证「按键 → 回调」映射：
/// 空格=播放/暂停、←/→=±5s、↑/↓=音量±5、M=静音、F=全屏；
/// Esc 仅在全屏（theaterMode）时绑定。
void main() {
  final calls = <String>[];

  Widget host({required bool theaterMode}) => MaterialApp(
        home: PlayerKeyboardShortcuts(
          theaterMode: theaterMode,
          onPlayPause: () => calls.add('playPause'),
          onSeek: (s) => calls.add('seek:$s'),
          onVolume: (v) => calls.add('volume:$v'),
          onToggleMute: () => calls.add('mute'),
          onToggleFullscreen: () => calls.add('fullscreen'),
          onExitFullscreen: () => calls.add('exitFullscreen'),
          child: const SizedBox.expand(),
        ),
      );

  setUp(() => calls.clear());

  testWidgets('空格 = 播放/暂停；←/→ = ±5s；↑/↓ = 音量±5；M = 静音；F = 全屏',
      (tester) async {
    await tester.pumpWidget(host(theaterMode: false));
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.pump();

    expect(calls, [
      'playPause',
      'seek:-5',
      'seek:5',
      'volume:5.0',
      'volume:-5.0',
      'mute',
      'fullscreen',
    ]);
  });

  testWidgets('非全屏时 Esc 不绑定（不会误触退出）', (tester) async {
    await tester.pumpWidget(host(theaterMode: false));
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    expect(calls, isEmpty);
  });

  testWidgets('全屏时 Esc 触发退出全屏', (tester) async {
    await tester.pumpWidget(host(theaterMode: true));
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    expect(calls, ['exitFullscreen']);
  });

  testWidgets('Esc 走统一出口时始终绑定（抽屉/小窗状态也要能按）', (tester) async {
    // 传 onEscape 后，Esc 不再依赖 theaterMode —— 播放器要在 Esc 上收
    // 抽屉/小窗/取词浮层，那些状态都不是「全屏」（P24）。
    var escapes = 0;
    await tester.pumpWidget(MaterialApp(
      home: PlayerKeyboardShortcuts(
        theaterMode: false,
        onEscape: () => escapes++,
        onPlayPause: () {},
        onSeek: (_) {},
        onVolume: (_) {},
        onToggleMute: () {},
        onToggleFullscreen: () {},
        onExitFullscreen: () {},
        child: const SizedBox.expand(),
      ),
    ));
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(escapes, 1);
  });

  testWidgets('未传 onEscape 时保持旧绑定：Esc 只在全屏时触发退出全屏', (tester) async {
    await tester.pumpWidget(host(theaterMode: false));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(calls, isEmpty);

    await tester.pumpWidget(host(theaterMode: true));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(calls, <String>['exitFullscreen']);
  });

  test('onEscape 优先于 theaterMode 分支（不会同时绑两个处理）', () {
    PlayerKeyboardShortcuts build(VoidCallback? escape) => PlayerKeyboardShortcuts(
          theaterMode: true,
          onEscape: escape,
          onPlayPause: () {},
          onSeek: (_) {},
          onVolume: (_) {},
          onToggleMute: () {},
          onToggleFullscreen: () {},
          onExitFullscreen: () {},
          child: const SizedBox(),
        );
    final withEscape = build(() {}).bindings();
    final escKey = const SingleActivator(LogicalKeyboardKey.escape);
    expect(withEscape[escKey], isNotNull);
    // 只绑一条 Esc（有 onEscape 时不会再绑 onExitFullscreen）。
    expect(withEscape.keys.where((k) => k == escKey), hasLength(1));
  });

  testWidgets('学习与倍速快捷键：A/D 上下句、R 复读、T 译文遮罩、[/]/\\ 倍速',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: PlayerKeyboardShortcuts(
        onPlayPause: () {},
        onSeek: (_) {},
        onVolume: (_) {},
        onToggleMute: () {},
        onToggleFullscreen: () {},
        onExitFullscreen: () {},
        onPreviousSentence: () => calls.add('prev'),
        onNextSentence: () => calls.add('next'),
        onRepeatSentence: () => calls.add('repeat'),
        onToggleTranslation: () => calls.add('mask'),
        onSpeedDown: () => calls.add('slow'),
        onSpeedUp: () => calls.add('fast'),
        onSpeedReset: () => calls.add('reset'),
        child: const SizedBox.expand(),
      ),
    ));
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.bracketRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.backslash);
    await tester.pump();

    expect(calls, ['prev', 'next', 'repeat', 'mask', 'slow', 'fast', 'reset']);
  });
}
