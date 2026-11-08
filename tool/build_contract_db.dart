// 用真实代码路径生成「契约库」，供 `tools/vzcontract/verify_db_schema.sh` 做
// `sqlite3 .schema` 逐字节比对。
//
// 用法: dart run tool/build_contract_db.dart [输出目录]
import 'dart:io';

import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/image_cache_database.dart';

void main(List<String> args) {
  final dir = args.isNotEmpty
      ? args.first
      : Directory.systemTemp.createTempSync('lexinema_contract_').path;
  Directory(dir).createSync(recursive: true);

  final main = LexinemaDatabase.open('$dir/${LexinemaDatabase.dbFileName}',
      log: (s, m, event) => stderr.writeln('[$s] $m'));
  stdout.writeln('lexinema.sqlite user_version=${main.userVersion} '
      'journal_mode=${main.journalMode} foreign_keys=${main.foreignKeysEnabled} '
      'tables=${main.tableNames.length}');
  main.close();

  final cache = ImageCacheDatabase.open('$dir/${ImageCacheDatabase.dbFileName}',
      log: (s, m, event) => stderr.writeln('[$s] $m'));
  stdout.writeln('lexinemaImageCache.db user_version=${cache.userVersion}');
  cache.close();

  stdout.writeln(dir);
}
