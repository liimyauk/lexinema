import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/sources/media_source.dart';
import 'package:lexinema/state/app_state.dart';
import 'package:lexinema/store/secure_store.dart';

/// 服务器源的持久化与删除链路(用户报告「服务器无法删除」的回归测试):
/// 添加 → 重启仍在 → 删除 → 重启后消失,且 keychain 密码一并清除。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lexinema_test');
    // AppState.bootstrap 走 path_provider 定位应用数据目录,mock 到同一临时目录
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('添加 → 删除 → 重启后不复现(含 keychain 清理)', () async {
    final app = AppState(supportDirOverride: dir);
    await app.bootstrap();
    await app.addSource(SourceConfig(
      id: 'srv1',
      kind: SourceKind.emby,
      name: '测试服',
      address: 'http://srv:8096',
      username: 'u',
      password: 'pw-secret',
    ));
    expect(app.sourceConfigs, hasLength(1));
    // P7：非表字段落 defaults `source.*` 键（AOT 串池前缀）。
    expect(app.settings.raw('source.credentials.srv1'), 'u');

    // 重启(新实例读同一目录):仍在,密码从 keychain 读回
    final app2 = AppState(supportDirOverride: dir);
    await app2.bootstrap();
    expect(app2.sourceConfigs, hasLength(1));
    expect(app2.sourceConfigs.first.password, 'pw-secret');
    expect(
        await SecureStore().read('source:srv1:password'), 'pw-secret');
    // 表行与 credential_ref（source:<id>）映射齐备。
    expect(app2.sourceRowIds.containsKey('srv1'), isTrue);

    // 删除 → 实例内消失、keychain 清空、defaults 键清除
    await app2.removeSource('srv1');
    expect(app2.sourceConfigs, isEmpty);
    expect(app2.settings.raw('source.credentials.srv1'), isNull);

    final app3 = AppState(supportDirOverride: dir);
    await app3.bootstrap();
    expect(app3.sourceConfigs, isEmpty);
    expect(await SecureStore().read('source:srv1:password'), isNull);
  });

  test('jellyfin 与 emby 是两种源，加载时各自保留（P7：迁完删 app.json）',
      () async {
    await File('${dir.path}/app.json').writeAsString(jsonEncode({
      'sources': [
        {
          'id': 'e0',
          'kind': 'emby',
          'name': 'Emby',
          'address': 'http://e:8096',
          'username': '',
          'password': '',
          'extra': {},
        },
        {
          'id': 'j1',
          'kind': 'jellyfin',
          'name': 'Jellyfin',
          'address': 'http://j:8096',
          'username': '',
          'password': '',
          'extra': {},
        }
      ]
    }));
    final app = AppState(supportDirOverride: dir);
    await app.bootstrap();
    // 原版动态日志中两个子系统并存（`lexinema.source.emby` 与
    // `lexinema.source.jellyfin`），故不把 jellyfin 并入 emby。
    expect(app.sourceConfigs.map((c) => c.kind).toList(),
        [SourceKind.emby, SourceKind.jellyfin]);
    // P7：迁移完成即删除 app.json；表里两行 credential_ref 反解出配置 id。
    expect(File('${dir.path}/app.json').existsSync(), isFalse);
    expect(app.sourceRowIds.keys.toSet(), {'e0', 'j1'});
  });
}
