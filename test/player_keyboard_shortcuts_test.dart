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
}
