import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/learning/vocab_store.dart';
import 'package:lexinema/ui/vocab_screen.dart';

void main() {
  final sample = [
    VocabEntry(
      word: 'ephemeral',
      translation: '短暂的；转瞬即逝的',
      context: 'Beauty, like youth, is ephemeral.',
      mediaTitle: 'Blade Runner 2049',
      addedAt: DateTime.utc(2026, 10, 18, 12, 0),
    ),
    VocabEntry(
      word: 'ubiquitous',
      translation: '无处不在的',
      context: 'Smartphones have become "ubiquitous" in daily life.',
      mediaTitle: 'Her',
      addedAt: DateTime.utc(2026, 10, 19, 8, 30),
    ),
  ];

  test('filterEntries 支持按单词/释义/例句/影片与来源筛选', () {
    expect(VocabScreen.filterEntries(sample).length, 2);
    expect(
      VocabScreen.filterEntries(sample, query: 'BLADE').single.word,
      'ephemeral',
    );
    expect(
      VocabScreen.filterEntries(sample, query: '无处不在').single.word,
      'ubiquitous',
    );
    expect(
      VocabScreen.filterEntries(sample, mediaTitle: 'Her').single.word,
      'ubiquitous',
    );
    expect(
      VocabScreen.filterEntries(sample, query: 'ephemeral', mediaTitle: 'Her'),
      isEmpty,
    );
  });

  test('toCsv 输出带 UTF-8 BOM 并正确转义逗号与双引号', () {
    final csv = VocabScreen.toCsv(sample);
    expect(csv.startsWith('\uFEFFword,translation,context,media_title,added_at\n'), isTrue);
    expect(csv, contains('"Beauty, like youth, is ephemeral."'));
    expect(
      csv,
      contains('"Smartphones have become ""ubiquitous"" in daily life."'),
    );
  });

  test('toAnkiTsv 输出四列制表符格式且移除内部换行/制表符', () {
    final tsv = VocabScreen.toAnkiTsv([
      VocabEntry(
        word: 'serendipity',
        translation: '意外发现\n机缘巧合',
        context: 'It was pure\tserendipity.',
        mediaTitle: 'Amélie',
        addedAt: DateTime.utc(2026, 10, 20),
      ),
    ]);
    expect(
      tsv.trim(),
      'serendipity\t意外发现 机缘巧合\tIt was pure serendipity.\tAmélie',
    );
  });
}
