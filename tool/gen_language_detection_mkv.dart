// 生成「无语言标签」的双轨 MKV（P10 语言检测取证样例）。
// 用法：cd Lexinema && dart run tool/gen_language_detection_mkv.dart [输出路径]
//
// 轨 1 = 中文、轨 2 = 英文，两条都**不带 Language/LanguageIETF/Name**，
// 用来验证 `lexinema/language_detector` 的采样检测、`subtitle_track_languages`
// 落库与「按偏好语言选轨」。
import 'dart:io';

import '../test/support/matroska_builder.dart' as m;

Future<void> main(List<String> args) async {
  final home = Platform.environment['HOME']!;
  final path =
      args.isNotEmpty ? args.first : '$home/Movies/lexinema_langdetect.mkv';
  final f = await m.writeMatroska(path, [
    m.MkvTrackSpec(number: 1, codecId: 'S_TEXT/UTF8', cues: const [
      (0, '这是一个中文字幕。'),
      (2500, '知识就是力量，但热情才能推动开关。'),
      (5000, '熟能生巧。'),
    ]),
    m.MkvTrackSpec(number: 2, codecId: 'S_TEXT/UTF8', cues: const [
      (0, 'The quick brown fox jumps over the lazy dog.'),
      (2500, 'Knowledge is power, but enthusiasm pulls the switch.'),
      (5000, 'Practice makes perfect every single day.'),
    ]),
  ]);
  // ignore: avoid_print
  print('wrote ${f.path} ${f.lengthSync()} bytes');
}
