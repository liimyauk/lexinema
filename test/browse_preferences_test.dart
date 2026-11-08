import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/sources_repository.dart';
import 'package:lexinema/sources/media_source.dart';
import 'package:lexinema/state/app_state.dart';
import 'package:lexinema/ui/browse_screen.dart';

/// `file_browser_preferences` 接线（P6 收尾）：布局/排序/平铺三开关
/// 逐源落表、重启（重新挂屏）恢复；平铺 = 递归列出全部可播放文件。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late AppState app;
  late int sourceRowId;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lexinema_browse_pref_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    // 媒体目录：根下两个文件 + 一个子目录（里面一个文件）+ 一个非媒体文件。
    final media = Directory('${dir.path}/media')..createSync();
    File('${media.path}/b movie.mkv')
        .writeAsBytesSync(List.filled(20, 1)); // 20 B
    File('${media.path}/a clip.mp4')
        .writeAsBytesSync(List.filled(10, 1)); // 10 B
    final sub = Directory('${media.path}/Season 01')..createSync();
    File('${sub.path}/e1.mkv').writeAsBytesSync(List.filled(5, 1));
    File('${media.path}/note.txt').writeAsStringSync('x');

    app = AppState(supportDirOverride: dir);
    await app.bootstrap();
    await app.addSource(SourceConfig(
      id: 'local-0',
      kind: SourceKind.local,
      name: '媒体',
      address: media.path,
    ));
    sourceRowId = app.sourceRowId('local-0')!;
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<void> pumpScreen(WidgetTester tester) async {
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: app,
      child: const MaterialApp(home: BrowseScreen()),
    ));
    await tester.pumpAndSettle();
  }

  FileBrowserPreferences prefsInDb() =>
      SourcesRepository(LexinemaDatabase.open('${dir.path}/lexinema.sqlite'))
          .preferences(sourceRowId);

  testWidgets('默认：网格布局（DDL 默认 grid）；切列表落表并恢复', (tester) async {
    await pumpScreen(tester);
    expect(find.byType(GridView), findsOneWidget,
        reason: 'DDL 默认 layout=grid');
    expect(find.text('a clip.mp4'), findsOneWidget);

    // 打开视图菜单 → 切换布局。
    await tester.tap(find.byTooltip('视图'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('切换 网格/列表'));
    await tester.pumpAndSettle();

    expect(find.byType(GridView), findsNothing);
    expect(find.byType(ListView), findsOneWidget);
    final saved = prefsInDb();
    expect(saved.layout, 'list');
    expect(saved.sort, 'name', reason: '只动布局不动排序');

    // 重新挂屏（等价重启进同一目录）：偏好从表里恢复。
    await pumpScreen(tester);
    expect(find.byType(ListView), findsOneWidget,
        reason: 'layout=list 已持久化');
  });

  testWidgets('排序：按大小落表 sort=size + 降序开关', (tester) async {
    await pumpScreen(tester);
    await tester.tap(find.byTooltip('视图'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('按大小'));
    await tester.pumpAndSettle();
    expect(prefsInDb().sort, 'size');

    await tester.tap(find.byTooltip('视图'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('升序 ↓'));
    await tester.pumpAndSettle();
    expect(prefsInDb().sortDescending, isTrue);
    expect(prefsInDb().sort, 'size');
  });

  testWidgets('平铺：递归列出子目录文件 + folder_view 落表', (tester) async {
    await pumpScreen(tester);
    // 目录导航模式：子目录以文件夹条目出现，看不到里面的文件。
    expect(find.text('Season 01'), findsOneWidget);
    expect(find.text('e1.mkv'), findsNothing);

    await tester.tap(find.byTooltip('视图'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('平铺（递归全部文件）'));
    await tester.pumpAndSettle();

    expect(find.text('e1.mkv'), findsOneWidget, reason: '递归进子目录');
    expect(find.text('note.txt'), findsNothing, reason: '只列可播放文件');
    expect(find.text('Season 01'), findsNothing, reason: '平铺不显示文件夹');
    expect(prefsInDb().folderView, isTrue);
  });
}
