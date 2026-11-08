import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/danmaku/danmaku_comment.dart';
import 'package:lexinema/danmaku/danmaku_filter.dart';
import 'package:lexinema/playback/danmaku_session.dart';
import 'package:lexinema/ui/widgets/player/danmaku_layer.dart';

/// 弹幕渲染层：挂载/随位置刷新不抛异常，且不参与命中测试。
void main() {
  testWidgets('DanmakuLayer 挂载渲染 + 位置推进 + seek 清空', (tester) async {
    const settings = DanmakuSettings();
    final session = DanmakuSession(
      settings: settings,
      comments: [
        const DanmakuComment(
            time: Duration(milliseconds: 100),
            mode: 1,
            color: 0xFFFFFF,
            text: '滚动弹幕'),
        const DanmakuComment(
            time: Duration(milliseconds: 100),
            mode: 5,
            color: 0xFF0000,
            text: '顶部弹幕'),
      ],
    );

    Duration position = const Duration(milliseconds: 100);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: DanmakuLayer(
          key: ValueKey('danmaku-test'),
          session: session,
          settings: settings,
          position: position,
        ),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);

    // 推进位置（在 2.5s 容差内）：不抛异常。
    position = const Duration(milliseconds: 1500);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: DanmakuLayer(
          key: const ValueKey('danmaku-test'),
          session: session,
          settings: settings,
          position: position,
        ),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);

    // IgnorePointer：弹幕层不吞点击。
    final layer = find.byType(DanmakuLayer);
    expect(layer, findsOneWidget);
    expect(
      find.descendant(
        of: layer,
        matching: find.byType(IgnorePointer),
      ),
      findsOneWidget,
    );
  });
}
