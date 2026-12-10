import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/l10n/app_strings.dart';
import 'package:lexinema/subtitles/subtitle_parsers.dart';
import 'package:lexinema/theme/lexinema_colors.dart';
import 'package:lexinema/ui/widgets/player/learning_subtitle_list.dart';

/// 右侧字幕列表（原 PRO「字幕列表」，现为基础免费功能）。
void main() {
  final cues = [
    const SubtitleCue(
        start: Duration(seconds: 1), end: Duration(seconds: 3), text: '第一句'),
    const SubtitleCue(
        start: Duration(seconds: 4), end: Duration(seconds: 6), text: '第二句'),
    const SubtitleCue(
        start: Duration(seconds: 7), end: Duration(seconds: 9), text: '第三句'),
  ];

  Future<void> pumpPanel(
    WidgetTester tester, {
    required ValueChanged<Duration> onSeek,
    required VoidCallback onClose,
    int currentIndex = 1,
    List<SubtitleCue>? list,
  }) {
    return tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 340,
            height: 480,
            child: LearningSubtitleListPanel(
              cues: list ?? cues,
              currentIndex: currentIndex,
              onSeek: onSeek,
              onClose: onClose,
            ),
          ),
        ),
      ),
    ));
  }

  testWidgets('逐句显示时间与原文，点击句 -> seek 到句首', (tester) async {
    Duration? sought;
    await pumpPanel(tester, onSeek: (t) => sought = t, onClose: () {});

    expect(find.text(S.subtitleList), findsOneWidget);
    expect(find.text('第一句'), findsOneWidget);
    expect(find.text('第二句'), findsOneWidget);
    expect(find.text('第三句'), findsOneWidget);
    expect(find.text('00:04'), findsOneWidget);

    await tester.tap(find.text('第三句'));
    expect(sought, const Duration(seconds: 7));
  });

  testWidgets('关闭按钮回调 onClose', (tester) async {
    var closed = false;
    await pumpPanel(tester, onSeek: (_) {}, onClose: () => closed = true);

    await tester.tap(find.byTooltip(S.hideSubtitleList));
    expect(closed, isTrue);
  });

  testWidgets('没有字幕时显示空态', (tester) async {
    await pumpPanel(tester, onSeek: (_) {}, onClose: () {}, list: const []);
    expect(find.text(S.noSubtitles), findsOneWidget);
  });

  testWidgets('亮色主题下选中行仍使用暗色浮层高亮（避免浅灰底配白字）', (tester) async {
    LexinemaColors.configure(
      brightness: Brightness.light,
      accent: LexinemaColors.accentFallback,
    );
    addTearDown(() => LexinemaColors.configure(
          brightness: Brightness.dark,
          accent: LexinemaColors.accentFallback,
        ));

    await pumpPanel(tester, onSeek: (_) {}, onClose: () {}, currentIndex: 1);

    final containers = tester
        .widgetList<Container>(find.byType(Container))
        .where((c) => c.decoration is BoxDecoration)
        .toList();
    final highlighted = containers.where((c) =>
        (c.decoration! as BoxDecoration).color ==
        LexinemaColors.overlaySelected);
    expect(highlighted, isNotEmpty);
  });

  testWidgets('支持台词实时搜索过滤与单句循环回调', (tester) async {
    SubtitleCue? looped;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 340,
            height: 480,
            child: LearningSubtitleListPanel(
              cues: cues,
              currentIndex: 0,
              onSeek: (_) {},
              onClose: () {},
              onLoopCue: (c) => looped = c,
            ),
          ),
        ),
      ),
    ));

    await tester.enterText(find.byType(TextField), '第三');
    await tester.pump();
    expect(find.text('第三句'), findsOneWidget);
    expect(find.text('第一句'), findsNothing);

    await tester.tap(find.byIcon(Icons.repeat_one));
    expect(looped?.text, '第三句');
  });
}
