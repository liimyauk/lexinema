// 真网络词典探针：DictionaryClient 直打 www→cn 兜底链。
// 用法：dart run tool/dict_probe.dart switch quick
import 'package:lexinema/learning/dictionary_client.dart';

// ignore_for_file: avoid_print


void main(List<String> args) async {
  final client = DictionaryClient();
  for (final word in args.isEmpty ? ['switch'] : args) {
    try {
      final e = await client.lookup(word);
      print('== $word ==');
      print('phonetics: ${e.phonetics.map((p) => '${p.label} ${p.value}').join(' | ')}');
      for (final d in e.definitions) {
        print('  ${d.pos} ${d.meanings.join('；')}');
      }
      for (final ex in e.examples.take(2)) {
        print('  例: ${ex.text}');
        print('     ${ex.translation ?? ''}');
      }
    } catch (err) {
      print('== $word == FAILED: $err');
    }
  }
  client.close();
}
