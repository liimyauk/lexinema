import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:lexinema/services/window_host.dart';
import 'package:lexinema/state/app_state.dart';
import 'package:lexinema/ui/app_shell.dart';

/// P5 多窗口体系：窗口宿主（设置/播放器/更新独立窗口的统一入口）。
/// UI 层一律经 WindowHost 开窗；测试注入 RecordingWindowHost 断言行为。
void main() {
  late Directory dir;
  late RecordingWindowHost host;
  AppState? app;

  Future<AppState> boot() async {
    final app = AppState(
      supportDirOverride: dir,
      windowHost: host,
    );
    await app.bootstrap();
    return app;
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_host_test');
    host = RecordingWindowHost();
  });

  tearDown(() {
    app?.dispose();
    app = null;
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<void> pumpShell(WidgetTester tester) async {
    // 与 settings_binding_test 相同口径：真 IO 的 bootstrap 走 runAsync
    // （fake-async 环境里真实定时器不会走，直接 await 会挂死）。
    app = await tester.runAsync(boot);
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: app!,
      child: const MaterialApp(home: AppShell()),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('侧栏底部「设置」打开独立设置窗口（不再切内容区页签）',
      (tester) async {
    await pumpShell(tester);
    expect(find.text('设置'), findsOneWidget);
    await tester.tap(find.text('设置'));
    await tester.pump();
    expect(host.calls, contains('openSettings'));
  });

  testWidgets('打开文件事件（uiEvent play）→ 打开播放器窗口', (tester) async {
    await pumpShell(tester);
    app!.uiEvent.value = AppUiEvent('play');
    await tester.pump();
    expect(host.calls, contains('openPlayer'));
  });

  testWidgets('内容区推入子页后，点击左侧功能页可弹栈并跳转', (tester) async {
    await pumpShell(tester);
    // 模拟在内容区 Navigator 内推入子页（如媒体库详情/影片详情）。
    final contentNav = tester.state<NavigatorState>(find.byType(Navigator).last);
    contentNav.push(MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Center(child: Text('子页内容'))),
    ));
    await tester.pumpAndSettle();
    expect(find.text('子页内容'), findsOneWidget);

    // 点击左侧「搜索」功能页应自动弹掉子页并切到搜索页。
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    expect(find.text('子页内容'), findsNothing);
  });

  test('App 菜单 Settings… → 打开设置窗口', () async {
    app = await boot();
    app!.menuChannel.onAction?.call('settings');
    expect(host.calls, contains('openSettings'));
  });

  test('App 菜单 Check for Updates… → 打开更新窗口', () async {
    app = await boot();
    app!.menuChannel.onAction?.call('checkUpdates');
    // openUpdateWindow 先于网络检查落记录。
    await Future<void>.delayed(Duration.zero);
    expect(host.calls, contains('openUpdateWindow'));
  });

  test('NoopWindowHost 全部动作可用且不抛（默认宿主）', () async {
    final noop = NoopWindowHost();
    await noop.openSettings();
    await noop.openPlayer();
    await noop.closePlayer();
    expect(await noop.resizePlayer(1100, 733), isFalse);
    await noop.openUpdateWindow();
  });
}
