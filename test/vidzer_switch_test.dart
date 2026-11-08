import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/ui/widgets/lexinema_switch.dart';

/// 设置页开关的**几何契约**。
///
/// 原版开关尺寸来自 2x 截图逐像素测量
/// （`analysis/ui_orig_settings_play.png`，见 `analysis/evidence/settings_window.md`）：
/// 轨道 68×40 px、滑块直径 32 px、左右留边 4 px，换算逻辑点 34×20 / 16 / 2。
/// 这一组断言的意义：任何人把开关换回 Material `Switch`（52×32 / 24）都会红。
void main() {
  Widget host(Widget child, {Brightness brightness = Brightness.dark}) =>
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: Scaffold(body: Center(child: child)),
      );

  testWidgets('轨道 34×20、滑块 16、留边 2（原版截图像素换算值）', (tester) async {
    await tester.pumpWidget(host(LexinemaSwitch(value: true, onChanged: (_) {})));
    await tester.pumpAndSettle();

    expect(tester.getSize(find.byType(LexinemaSwitch)), const Size(34, 20));
    final track = find.byKey(LexinemaSwitch.trackKey);
    expect(tester.getSize(track), const Size(34, 20));

    final thumb = find.byKey(LexinemaSwitch.thumbKey);
    expect(tester.getSize(thumb), const Size(16, 16));

    // 滑块贴边：选中贴右、未选中贴左，间距都是 2。
    final trackRect = tester.getRect(track);
    final thumbRect = tester.getRect(thumb);
    expect(thumbRect.right, closeTo(trackRect.right - LexinemaSwitch.inset, 0.01));
    expect(thumbRect.center.dy, closeTo(trackRect.center.dy, 0.01));
  });

  testWidgets('未选中滑块贴左边 2；暗色用原版采样色，亮色用浅灰轨道+白滑块',
      (tester) async {
    await tester.pumpWidget(host(LexinemaSwitch(value: false, onChanged: (_) {})));
    await tester.pumpAndSettle();

    final track = tester.widget<AnimatedContainer>(
      find.byKey(LexinemaSwitch.trackKey),
    );
    final decoration = track.decoration! as BoxDecoration;
    expect(decoration.color, LexinemaSwitch.trackOff);
    expect(decoration.borderRadius, BorderRadius.circular(10));

    final thumb = tester.widget<Container>(find.byKey(LexinemaSwitch.thumbKey));
    expect((thumb.decoration! as BoxDecoration).color, LexinemaSwitch.thumbOff);

    final trackRect = tester.getRect(find.byKey(LexinemaSwitch.trackKey));
    final thumbRect = tester.getRect(find.byKey(LexinemaSwitch.thumbKey));
    expect(thumbRect.left, closeTo(trackRect.left + LexinemaSwitch.inset, 0.01));

    // 亮色主题：未选中轨道 #E9E9EB + 白色滑块（macOS 系统开关形态）。
    await tester.pumpWidget(host(
      LexinemaSwitch(value: false, onChanged: (_) {}),
      brightness: Brightness.light,
    ));
    await tester.pumpAndSettle();
    final lightTrack = tester.widget<AnimatedContainer>(
      find.byKey(LexinemaSwitch.trackKey),
    );
    expect(
      (lightTrack.decoration! as BoxDecoration).color,
      LexinemaSwitch.lightTrackOff,
    );
    final lightThumb = tester.widget<Container>(
      find.byKey(LexinemaSwitch.thumbKey),
    );
    expect((lightThumb.decoration! as BoxDecoration).color, Colors.white);

    // 播放器浮层（overlay）在亮色主题下仍用暗色未选中配色。
    await tester.pumpWidget(host(
      LexinemaSwitch(value: false, onChanged: (_) {}, overlay: true),
      brightness: Brightness.light,
    ));
    await tester.pumpAndSettle();
    final overlayTrack = tester.widget<AnimatedContainer>(
      find.byKey(LexinemaSwitch.trackKey),
    );
    expect(
      (overlayTrack.decoration! as BoxDecoration).color,
      LexinemaSwitch.trackOff,
    );
  });

  testWidgets('点一下回调取反值；enabled=false 不触发', (tester) async {
    var hits = <bool>[];
    await tester.pumpWidget(host(LexinemaSwitch(value: false, onChanged: hits.add)));
    await tester.tap(find.byType(LexinemaSwitch));
    await tester.pumpAndSettle();
    expect(hits, [true]);

    await tester.pumpWidget(host(
      LexinemaSwitch(value: false, onChanged: hits.add, enabled: false),
    ));
    await tester.tap(find.byType(LexinemaSwitch));
    await tester.pumpAndSettle();
    expect(hits, [true]); // 没有新增
  });

  testWidgets('选中轨道用主题强调色（设置页由 accentColor 驱动）', (tester) async {
    const accent = Color(0xFFBF5AF2);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: accent)),
      home: Scaffold(
        body: Center(child: LexinemaSwitch(value: true, onChanged: (_) {})),
      ),
    ));
    await tester.pumpAndSettle();
    final track = tester.widget<AnimatedContainer>(
      find.byKey(LexinemaSwitch.trackKey),
    );
    expect(
      (track.decoration! as BoxDecoration).color,
      Theme.of(tester.element(find.byType(LexinemaSwitch))).colorScheme.primary,
    );
  });
}
