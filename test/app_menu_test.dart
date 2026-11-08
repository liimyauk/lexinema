import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/services/app_menu_channel.dart';

/// P5 App 菜单：定义 = 原版 AX 实测逐字（2026-10-17 菜单栏全量导出），
/// 通道 setMenu 序列化与 onAction 回传。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('原版菜单定义：App 菜单项逐字与顺序', () {
    final json = AppMenuDefinition.orig.toJson();
    expect(json['appTitle'], 'Lexinema');
    expect(json['editMenu'], true);
    expect(json['viewMenu'], true);
    expect(json['windowMenu'], true);
    expect(json['helpMenu'], true);

    final items = (json['items'] as List).cast<Map<String, Object?>>();
    // 菜单文字是英文（应用 locale 中文时也是），逐字照抄 AX 实测。
    expect(items[0], containsPair('title', 'About Lexinema'));
    expect(items[0]['role'], 'about');
    expect(items[1]['separator'], true);
    expect(items[2]['title'], 'Settings…');
    expect(items[2]['id'], 'settings');
    expect(items[2]['key'], ','); // ⌘,
    expect(items[2]['shortcut'], true);
    expect(items[3]['title'], 'Check for Updates…');
    expect(items[3]['id'], 'checkUpdates');
    expect(items[4]['separator'], true);
    // Services 不在定义里:AppKit 自动往 App 菜单注入(自定义会出现两项)。
    expect(items[5]['title'], 'Hide Lexinema');
    expect(items[5]['role'], 'hide');
    expect(items[5]['key'], 'h');
    expect(items[6]['title'], 'Hide Others');
    expect(items[7]['title'], 'Show All');
    expect(items[8]['separator'], true);
    expect(items[9]['title'], 'Quit Lexinema');
    expect(items[9]['role'], 'quit');
    expect(items[9]['key'], 'q'); // ⌘Q
    expect(items, hasLength(10));
  });

  test('setMenu 发送定义；onAction 回传自定义动作 id', () async {
    final channel = const MethodChannel('lexinema/app_menu');
    MethodCall? sent;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setMenu') sent = call;
      return null;
    });

    final received = <String>[];
    final menu = AppMenuChannel()..onAction = received.add;
    await menu.setMenu(AppMenuDefinition.orig);

    expect(sent?.method, 'setMenu');
    expect((sent?.arguments as Map)['items'], isA<List>());

    // 模拟原生回调。
    await TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .handlePlatformMessage(
      'lexinema/app_menu',
      const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onAction', 'checkUpdates')),
      (_) {},
    );
    expect(received, ['checkUpdates']);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
}
