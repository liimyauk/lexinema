/// 在 Finder 中显示 —— 对应原版 1.1.1 `services/reveal_in_file_manager.dart`
/// （token `revealInFileManager` / `revealFileCommand`）。
///
/// 实现 = `/usr/bin/open -R <path>`（macOS Finder 的「显示」语义：选中父目录
/// 里的该条目）。失败落契约日志行：
/// ```
/// WARN [lexinema.reveal] Failed to reveal file exitCode=<n>
/// WARN [lexinema.reveal] Failed to reveal file
/// ```
/// （两行都在 1.1.1 池里；exitCode 形态用于 Process.run 失败、无码形态用于
/// 启动异常。）
library;

import 'dart:io';

import '../services/logging/app_log.dart';

class RevealInFileManager {
  RevealInFileManager({this.log});

  static const String subsystem = 'lexinema.reveal';

  final AppLog? log;

  Future<void> reveal(String path) async {
    try {
      final result = await Process.run('/usr/bin/open', <String>['-R', path]);
      if (result.exitCode != 0) {
        log?.warn(subsystem,
            'Failed to reveal file exitCode=${result.exitCode}');
      }
    } catch (_) {
      log?.warn(subsystem, 'Failed to reveal file');
    }
  }
}
