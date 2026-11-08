import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/l10n/app_strings.dart';
import 'package:lexinema/services/settings_store.dart';
import 'package:lexinema/services/updates/update_service.dart';
import 'package:lexinema/ui/updates/update_window_screen.dart';

/// P5 多窗口体系：更新窗口（原版 `widgets/updates/update_window.dart`）。
/// 文案全部取自原版字符串池：`正在检查更新…` `有可用更新`
/// `此版本没有更新说明。` `当前已是最新版本`。
void main() {
  Future<UpdateService> service({
    http.Client? client,
  }) async {
    final settings = SettingsStore(MemoryPrefs());
    return UpdateService(
      settings: settings,
      client: client,
      bundlePath: '/Applications/Lexinema.app/Contents/MacOS/Lexinema',
    );
  }

  Widget wrap(UpdateService updates) => MaterialApp(
        home: UpdateWindowScreen(updates: updates),
      );

  testWidgets('available：有可用更新 + 最新版本 + 更新说明', (tester) async {
    final updates = await service(
      client: MockClient((request) async => http.Response.bytes(
            utf8.encode(jsonEncode({
              'tag_name': 'v1.2.0',
              'body': '修复若干问题。',
            })),
            200,
          )),
    );
    addTearDown(updates.dispose);
    await updates.checkForUpdates();

    await tester.pumpWidget(wrap(updates));
    expect(find.text(S.updateAvailable), findsOneWidget);
    expect(find.textContaining('v1.2.0'), findsOneWidget);
    expect(find.textContaining('修复若干问题。'), findsOneWidget);
  });

  testWidgets('available 且 release body 为空：此版本没有更新说明。',
      (tester) async {
    final updates = await service(
      client: MockClient((request) async => http.Response.bytes(
            utf8.encode(jsonEncode({'tag_name': 'v1.2.0', 'body': ''})),
            200,
          )),
    );
    addTearDown(updates.dispose);
    await updates.checkForUpdates();

    await tester.pumpWidget(wrap(updates));
    expect(find.text(S.noReleaseNotes), findsOneWidget);
  });

  testWidgets('upToDate：当前已是最新版本 + 当前版本', (tester) async {
    final updates = await service(
      client: MockClient((request) async => http.Response.bytes(
            utf8.encode(jsonEncode({'tag_name': 'v1.0.0', 'body': ''})),
            200,
          )),
    );
    addTearDown(updates.dispose);
    await updates.checkForUpdates();

    await tester.pumpWidget(wrap(updates));
    expect(find.text(S.upToDate), findsOneWidget);
    expect(find.textContaining(UpdateService.displayVersion), findsOneWidget);
  });

  testWidgets('checking：正在检查更新…（ChangeNotifier 实时驱动）',
      (tester) async {
    // fake-async 里不能用真实定时器：用 Completer 卡住网络应答。
    final response = Completer<http.Response>();
    final updates = await service(
      client: MockClient((request) => response.future),
    );
    addTearDown(updates.dispose);

    final checking = updates.checkForUpdates();
    await tester.pumpWidget(wrap(updates));
    expect(find.text(S.checkingUpdatesEllipsis), findsWidgets);
    response.complete(http.Response.bytes(
      utf8.encode(jsonEncode({'tag_name': 'v1.0.0', 'body': ''})),
      200,
    ));
    await checking;
    await tester.pumpAndSettle();
    expect(find.text(S.upToDate), findsOneWidget);
  });

  test('UpdateService 是 ChangeNotifier：phase 迁移触发监听', () async {
    final updates = await service(
      client: MockClient((request) async => http.Response.bytes(
            utf8.encode(jsonEncode({'tag_name': 'v9.9.9', 'body': 'notes'})),
            200,
          )),
    );
    addTearDown(updates.dispose);
    var notified = 0;
    updates.addListener(() => notified++);
    expect(updates.latestVersion, isNull);
    await updates.checkForUpdates();
    expect(notified, greaterThanOrEqualTo(2)); // -> checking, -> available
    expect(updates.latestVersion, 'v9.9.9');
    expect(updates.releaseNotes, 'notes');
  });
}
