import 'dart:io';

import 'package:path/path.dart' as p;

/// 按天分文件的日志 sink —— 对应原版 `services/logging/log_file_sink.dart`。
///
/// 落盘契约（原版实测）：
/// * 目录: `<Application Support>/logs/`
/// * 命名: `lexinema-YYYY-MM-DD.log`
/// * 轮转: `lexinema-YYYY-MM-DD.<n>.log`（正则 `^lexinema-(\d{4})-(\d{2})-(\d{2})(?:\.(\d+))?\.log$`）
///
/// 写入用同步 append，保证「写完即落盘」，便于快照/Diff 立即读到。
class LogFileSink {
  LogFileSink({
    required this.directory,
    this.maxFileBytes = 8 * 1024 * 1024,
    this.maxFiles = 14,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Directory directory;

  /// 单文件上限，超过则轮转为 `.1.log`、`.2.log`…
  final int maxFileBytes;

  /// 保留的日志文件总数（跨天 + 轮转一起算），超出的按时间删最旧。
  final int maxFiles;

  final DateTime Function() _clock;

  RandomAccessFile? _handle;
  String? _handlePath;

  /// 原版日志文件名正则（契约）。
  static final RegExp fileNamePattern =
      RegExp(r'^lexinema-(\d{4})-(\d{2})-(\d{2})(?:\.(\d+))?\.log$');

  /// 从文件名解析「日期 + 轮转序号」；不合法返回 null。
  static ({DateTime day, int index})? parseLogName(String name) {
    final match = fileNamePattern.firstMatch(name);
    if (match == null) return null;
    return (
      day: DateTime.utc(int.parse(match[1]!),
          int.parse(match[2]!), int.parse(match[3]!)),
      index: int.tryParse(match[4] ?? '') ?? 0,
    );
  }

  /// 当天基础文件名，如 `lexinema-2026-10-16.log`。
  String baseFileName([DateTime? now]) {
    final t = now ?? _clock();
    return 'lexinema-${t.year.toString().padLeft(4, '0')}'
        '-${t.month.toString().padLeft(2, '0')}'
        '-${t.day.toString().padLeft(2, '0')}.log';
  }

  /// 当前应写入的文件（会做跨天切换）。
  File currentFile() {
    _directory();
    final name = baseFileName();
    final file = File(p.join(directory.path, name));
    if (file.existsSync() && file.lengthSync() >= maxFileBytes) {
      _rotate(name);
    }
    return file;
  }

  /// 追加一行（自己带换行）。
  void write(String line) {
    final file = currentFile();
    final handle = _handleFor(file);
    handle.writeStringSync(line);
    handle.flushSync();
  }

  /// 列出目录下所有合法日志文件，按「日期 → 轮转序号」升序（最旧在前）。
  ///
  /// 不用 mtime：同一秒内轮转出来的文件 mtime 可能相同，排序会不稳定，
  /// 清理时就会误删。日期 + 序号是确定性的。
  List<File> listLogs() {
    if (!directory.existsSync()) return const [];
    final files = directory
        .listSync()
        .whereType<File>()
        .where((f) => fileNamePattern.hasMatch(p.basename(f.path)))
        .toList()
      ..sort(_compareLogs);
    return files;
  }

  /// 排序：先按日期，再按轮转序号；**当天的基文件（无序号）是最新的**，
  /// 因此排在同一天所有 `.n.log` 之后（`.1` 先建、`base` 最后重建）。
  static int _compareLogs(File a, File b) {
    final left = parseLogName(p.basename(a.path))!;
    final right = parseLogName(p.basename(b.path))!;
    final byDay = left.day.compareTo(right.day);
    if (byDay != 0) return byDay;
    const baseRank = 1 << 30;
    final leftRank = left.index == 0 ? baseRank : left.index;
    final rightRank = right.index == 0 ? baseRank : right.index;
    return leftRank.compareTo(rightRank);
  }

  /// 删除超出 [maxFiles] 的最旧日志（含当前正在写的文件）。
  List<File> prune() => _pruneTo(maxFiles);

  List<File> _pruneTo(int keep) {
    final files = listLogs();
    final removed = <File>[];
    for (var i = 0; i < files.length - keep; i++) {
      try {
        files[i].deleteSync();
        removed.add(files[i]);
      } on FileSystemException {
        // 忽略：清理失败不应影响主流程
      }
    }
    return removed;
  }

  /// 在 Finder 中打开日志目录。
  ///
  /// 失败时返回 false，调用方负责给出原版那句
  /// `Could not open the log folder: <错误>`。
  Future<bool> openInFileManager() async {
    if (!directory.existsSync()) return false;
    try {
      final result = await Process.run('open', [directory.path]);
      return result.exitCode == 0;
    } on ProcessException {
      return false;
    }
  }

  Future<void> flush() async {
    _handle?.flushSync();
  }

  Future<void> dispose() async {
    _handle?.closeSync();
    _handle = null;
    _handlePath = null;
  }

  // ---------- 内部 ----------

  void _directory() {
    if (!directory.existsSync()) directory.createSync(recursive: true);
  }

  RandomAccessFile _handleFor(File file) {
    if (_handle != null && _handlePath == file.path) return _handle!;
    _handle?.closeSync();
    _handle = file.openSync(mode: FileMode.append);
    _handlePath = file.path;
    return _handle!;
  }

  /// 把当前文件挪成 `.<n>.log`，n 取现有最大 +1；随后按 [maxFiles] 清理，
  /// 并把「紧接其后要新建的当天文件」计入总数（因此只留 maxFiles-1 个轮转文件）。
  void _rotate(String name) {
    _handle?.closeSync();
    _handle = null;
    _handlePath = null;
    final base = p.basenameWithoutExtension(name); // lexinema-2026-10-16
    final next = _nextRotationIndex(base);
    File(p.join(directory.path, name))
        .renameSync(p.join(directory.path, '$base.$next.log'));
    _pruneTo(maxFiles - 1 < 0 ? 0 : maxFiles - 1);
  }

  /// 下一个轮转序号：同一天里现有 `.<n>.log` 的最大 n + 1。
  int _nextRotationIndex(String base) {
    var max = 0;
    for (final file in listLogs()) {
      final name = p.basename(file.path);
      if (!name.startsWith('$base.')) continue;
      final index = parseLogName(name)!.index;
      if (index > max) max = index;
    }
    return max + 1;
  }
}
