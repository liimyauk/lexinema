// 生成内封英文字幕的取证样例 MKV（无 ffmpeg 环境）。
// 用法：cd Lexinema && dart run tool/gen_embedded_mkv.dart [输出路径]
// 结构与 C 探针（进度文档 P3-3 节）同构：`vz_subtitle_extract` 实测可解析。
import 'dart:io';

import '../test/support/matroska_builder.dart' as m;

Future<void> main(List<String> args) async {
  final home = Platform.environment['HOME']!;
  final path = args.isNotEmpty
      ? args.first
      : '$home/Movies/lexinema_embedded.mkv';
  final f = await m.writeMatroska(path, [
    m.MkvTrackSpec(
      number: 1,
      codecId: 'S_TEXT/UTF8',
      language: 'eng',
      name: 'English',
      cues: const [
        (0, 'The quick brown fox jumps over the lazy dog.'),
        (2500, 'Knowledge is power, but enthusiasm pulls the switch.'),
        (5000, 'Practice makes perfect every single day.'),
      ],
    ),
  ]);
  // ignore: avoid_print
  print('wrote ${f.path} ${f.lengthSync()} bytes');
}
