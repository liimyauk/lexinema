import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/l10n/app_strings.dart';
import 'package:lexinema/learning/dictionary_entry.dart';
import 'package:lexinema/models/app_settings.dart';
import 'package:lexinema/theme/lexinema_colors.dart';
import 'package:lexinema/ui/widgets/player/word_hover_card.dart';

/// 鼠标悬停查词浮卡（原 `_hoverWord` / `_showPendingHover`）。
void main() {
  tearDown(() {
    LexinemaColors.configure(
      brightness: Brightness.dark,
      accent: LexinemaColors.accentFallback,
      interfaceStyle: InterfaceStyle.liquidGlass,
    );
  });

  Future<void> pumpCard(WidgetTester tester, Widget child) {
    return tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Center(child: child)),
    ));
  }

  testWidgets('显示词头/音标/最多三条释义', (tester) async {
    const entry = DictionaryEntry(
      word: 'quick',
      pronunciation: 'kwɪk',
      definitions: [
        DictionaryDefinition(pos: 'adj.', meanings: ['快的', '敏捷的']),
        DictionaryDefinition(pos: 'n.', meanings: ['活肉']),
        DictionaryDefinition(pos: 'adv.', meanings: ['迅速地']),
        DictionaryDefinition(pos: 'v.', meanings: ['不应显示']),
      ],
    );
    await pumpCard(
      tester,
      const WordHoverCard(word: 'quick', entry: entry),
    );

    expect(find.text('quick'), findsOneWidget);
    expect(find.text('/kwɪk/'), findsOneWidget);
    expect(find.text('adj. 快的；敏捷的'), findsOneWidget);
    expect(find.text('v. 不应显示'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('查询中显示 loading 文案', (tester) async {
    await pumpCard(tester, const WordHoverCard(word: 'quick', loading: true));
    expect(find.text(S.lookingUp), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('词典失败/空释义给出对应文案', (tester) async {
    await pumpCard(tester, const WordHoverCard(word: 'quick'));
    expect(find.text(S.dictLookupFailed), findsOneWidget);

    await pumpCard(
      tester,
      const WordHoverCard(
        word: 'quick',
        entry: DictionaryEntry(word: 'quick'),
      ),
    );
    expect(find.text(S.noDictionaryResult), findsOneWidget);
  });

  testWidgets('交互模式下支持点击发音与一键收藏生词', (tester) async {
    var spoken = false;
    var toggled = false;
    await pumpCard(
      tester,
      WordHoverCard(
        word: 'quick',
        entry: const DictionaryEntry(word: 'quick'),
        saved: false,
        onSpeak: () => spoken = true,
        onToggleVocab: () => toggled = true,
      ),
    );

    await tester.tap(find.byTooltip(S.speak));
    await tester.tap(find.byTooltip(S.addToVocab));
    expect(spoken, isTrue);
    expect(toggled, isTrue);
  });

  testWidgets('contextSentence 展示引用例句并高亮目标词', (tester) async {
    await pumpCard(
      tester,
      const WordHoverCard(
        word: 'serendipity',
        contextSentence: 'It was pure serendipity to meet you.',
        entry: DictionaryEntry(word: 'serendipity'),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('“It was pure serendipity to meet you.”'),
      findsOneWidget,
    );
    final richText = tester.widget<RichText>(
      find.byWidgetPredicate(
        (w) =>
            w is RichText &&
            w.text.toPlainText() == '“It was pure serendipity to meet you.”',
      ),
    );
    TextSpan? highlighted;
    richText.text.visitChildren((span) {
      if (span is TextSpan && span.text == 'serendipity') {
        highlighted = span;
        return false;
      }
      return true;
    });
    expect(highlighted, isNotNull);
    expect(highlighted!.style?.color, LexinemaColors.marker);
  });

  testWidgets('contextSentence 按单词边界高亮，不误伤子串或连字符词', (tester) async {
    const sentence = 'A thing in the in-law box';
    await pumpCard(
      tester,
      const WordHoverCard(
        word: 'in',
        contextSentence: sentence,
        entry: DictionaryEntry(word: 'in'),
      ),
    );
    await tester.pumpAndSettle();

    final richText = tester.widget<RichText>(
      find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText() == '“$sentence”',
      ),
    );
    final highlightedTexts = <String>[];
    richText.text.visitChildren((span) {
      if (span is TextSpan && span.style?.color == LexinemaColors.marker) {
        highlightedTexts.add(span.text ?? '');
      }
      return true;
    });
    expect(highlightedTexts, ['in']);
  });

  testWidgets('contextSentence 高亮弯引号撇号词（don’t）并支持单引号包裹词',
      (tester) async {
    Future<List<String>> highlightedFor(String word, String sentence) async {
      await pumpCard(
        tester,
        WordHoverCard(
          word: word,
          contextSentence: sentence,
          entry: DictionaryEntry(word: word),
        ),
      );
      await tester.pumpAndSettle();
      final richText = tester.widget<RichText>(
        find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText() == '“$sentence”',
        ),
      );
      final texts = <String>[];
      richText.text.visitChildren((span) {
        if (span is TextSpan && span.style?.color == LexinemaColors.marker) {
          texts.add(span.text ?? '');
        }
        return true;
      });
      return texts;
    }

    // 弯引号 U+2019 与 ASCII 撇号都能命中同一目标词。
    expect(
      await highlightedFor('don’t', 'I really don’t know.'),
      ['don’t'],
    );
    expect(
      await highlightedFor('dont', 'I really don’t know.'),
      isEmpty,
    );
    expect(
      await highlightedFor('hello', "He said 'hello' to me."),
      ['hello'],
    );
    expect(
      await highlightedFor("O'Brien", "It's O'Brien here."),
      ["O'Brien"],
    );
    // 属格 O'Brien's 不整体算作 O'Brien（避免误高亮子串）。
    expect(
      await highlightedFor("O'Brien", "It's O'Brien's book."),
      isEmpty,
    );
    // ASCII 撇号的目标词也要能匹配句中弯引号形态，且多次出现都命中。
    expect(
      await highlightedFor("don't", 'I don’t know why don’t you.'),
      ['don’t', 'don’t'],
    );
  });

  testWidgets('Classic 模式跳过 BackdropFilter，LiquidGlass 挂载模糊',
      (tester) async {
    LexinemaColors.configure(
      brightness: Brightness.dark,
      accent: LexinemaColors.accentFallback,
      interfaceStyle: InterfaceStyle.classic,
    );
    await pumpCard(tester, const WordHoverCard(word: 'quick'));
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNothing);

    LexinemaColors.configure(
      brightness: Brightness.dark,
      accent: LexinemaColors.accentFallback,
      interfaceStyle: InterfaceStyle.liquidGlass,
    );
    await pumpCard(tester, const WordHoverCard(word: 'quick'));
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsOneWidget);
  });
}
