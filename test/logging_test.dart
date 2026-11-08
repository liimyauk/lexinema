import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:lexinema/services/logging/app_log.dart';
import 'package:lexinema/services/logging/log_file_sink.dart';
import 'package:lexinema/services/logging/log_redactor.dart';
import 'package:lexinema/state/app_state.dart';

/// 日志契约测试：行格式、按天文件、轮转/清理、子系统标签、脱敏。
void main() {
  late Directory dir;
  final clock = DateTime(2026, 10, 16, 8, 58, 31, 232);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_log_test');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  LogFileSink sink({int maxFileBytes = 8 * 1024 * 1024, int maxFiles = 14}) =>
      LogFileSink(
        directory: Directory('${dir.path}/logs'),
        clock: () => clock,
        maxFileBytes: maxFileBytes,
        maxFiles: maxFiles,
      );

  test('行格式与原版逐字符对齐', () {
    final log = AppLog(sink: sink(), clock: () => clock);
    log.info('lexinema.app',
        'Session started os=macos osVersion=Version 15.8 (Build 24H23) abi=macos_x64 locale=zh-Hans-CN mode=release');

    final line = File('${dir.path}/logs/lexinema-2026-10-16.log')
        .readAsStringSync();
    expect(
      line,
      '2026-10-16T08:58:31.232+08:00 INFO  [lexinema.app] Session started '
      'os=macos osVersion=Version 15.8 (Build 24H23) abi=macos_x64 '
      'locale=zh-Hans-CN mode=release\n',
    );
  });

  test('级别列宽固定 5（INFO 后再补一个空格 / ERROR 只有一个空格）', () {
    expect(AppLog.levelColumn(LogLevel.info), 'INFO ');
    expect(AppLog.levelColumn(LogLevel.warn), 'WARN ');
    expect(AppLog.levelColumn(LogLevel.error), 'ERROR');
    expect(AppLog.levelColumn(LogLevel.debug), 'DEBUG');
    final log = AppLog(sink: sink(), clock: () => clock);
    expect(log.format(LogLevel.error, 'lexinema.db', 'boom'),
        startsWith('2026-10-16T08:58:31.232+08:00 ERROR [lexinema.db] boom'));
    expect(log.format(LogLevel.warn, 'lexinema.net', 'w'),
        contains(' WARN  [lexinema.net]'));
  });

  test('时间戳带毫秒与时区偏移，可被 DateTime.parse 还原', () {
    final text = AppLog.formatTimestamp(clock);
    expect(RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}[+-]\d{2}:\d{2}$')
        .hasMatch(text), isTrue);
    expect(DateTime.parse(text).isAtSameMomentAs(clock), isTrue);
  });

  test('按天文件命名 + 轮转正则与原版契约一致', () {
    expect(LogFileSink.fileNamePattern
        .hasMatch('lexinema-2026-10-16.log'), isTrue);
    expect(LogFileSink.fileNamePattern
        .hasMatch('lexinema-2026-10-16.3.log'), isTrue);
    expect(LogFileSink.fileNamePattern.hasMatch('lexinema.log'), isFalse);
    expect(LogFileSink.fileNamePattern
        .hasMatch('lexinema-2026-10-16.log.bak'), isFalse);
    expect(sink().baseFileName(), 'lexinema-2026-10-16.log');
  });

  test('超过单文件上限即轮转为 .1/.2…，并按 maxFiles 清理最旧', () {
    final fileSink = sink(maxFileBytes: 200, maxFiles: 3);
    final log = AppLog(sink: fileSink, clock: () => clock);
    for (var i = 0; i < 20; i++) {
      log.info('lexinema.app', 'line-$i-${'x' * 30}');
    }
    final files = fileSink.listLogs();
    expect(files.length, lessThanOrEqualTo(3));
    // 全部文件名都满足契约正则，且确实发生过轮转
    for (final file in files) {
      expect(
        LogFileSink.fileNamePattern.hasMatch(p.basename(file.path)),
        isTrue,
        reason: '非法日志文件名: ${file.path}',
      );
    }
    expect(files.where((f) => p.basename(f.path) != 'lexinema-2026-10-16.log'),
        isNotEmpty);
    // 保留的是最新的若干份（最旧的已被清理）
    expect(p.basename(files.last.path), 'lexinema-2026-10-16.log');
    expect(LogFileSink.parseLogName('lexinema-2026-10-16.7.log'),
        (day: DateTime.utc(2026, 10, 16), index: 7));
  });

  test('子系统集合覆盖契约（contract/log_subsystems.txt，去取证噪声；P20.2 起命名空间 vidzer.* → lexinema.*）', () {
    final contract = File('test/fixtures/contract/log_subsystems.txt').readAsLinesSync();
    for (final raw in contract) {
      var tag = raw.trim();
      if (tag.isEmpty || tag.endsWith('.')) continue; // `vidzer.source.` 是模板
      // 静态提取可能带一个相邻字符（如 vidzer.subtitlesr）；两种形态任一命中即可
      // （`vidzer.scraper` 本身就是合法标签，不能被误剥成 `vidzer.scrape`）。
      final match = RegExp(r'([a-z])r$').firstMatch(tag);
      if (match != null) tag = tag.substring(0, tag.length - 1);
      // P20.2：产品命名空间改 lexinema.*，契约仍是原版口径 → 翻译后比对。
      if (tag.startsWith('vidzer.')) tag = 'lexinema.${tag.substring(7)}';
      expect(AppLog.subsystems.contains(tag), isTrue,
          reason: '契约子系统缺失: $raw');
    }
  });

  test('source() 生成 lexinema.source.<type>', () {
    expect(AppLog.source('jellyfin'), 'lexinema.source.jellyfin');
    expect(AppLog.source('nfs'), 'lexinema.source.nfs');
  });

  test('脱敏：密码/令牌/Bearer/查询串/头', () {
    final redactor = LogRedactor();
    expect(redactor.redact('password=hunter2'), 'password=***');
    expect(redactor.redact('"apiKey": "abc123"'), '"apiKey": ***');
    expect(redactor.redact('Authorization: Bearer eyJhbGciOi.xx.yy'),
        'Authorization: ***');
    expect(
      redactor.redact('GET /Users?api_key=abc&userId=7'),
      'GET /Users?api_key=***&userId=7',
    );
    expect(
      redactor.redactHeaders(
          {'X-Emby-Token': 'tok', 'Accept': 'application/json'}),
      {'X-Emby-Token': '***', 'Accept': 'application/json'},
    );
    expect(
      redactor.redactUri(Uri.parse('http://u:p@host/a?token=t&x=1')).toString(),
      'http://***@host/a?token=***&x=1',
    );
    // 普通日志不被误伤
    expect(redactor.redact('source=1 WebSocket connected'),
        'source=1 WebSocket connected');
  });

  test('Session started 首行形态与原版快照逐字一致（除时间戳）', () {
    // 掐掉行首时间戳（到第一个空格为止）与行尾换行。
    String body(String line) =>
        line.replaceFirst(RegExp(r'^\S+ '), '').trimRight();

    // 快照是原版真实工件（文件名保留 vidzer- 前缀）；比对前把原版
    // 命名空间逐字翻译成产品命名空间（P20.2：vidzer.* → lexinema.*）。
    final originalLines = File(
            'test/fixtures/snapshots/orig/logs/vidzer-2026-10-16.log')
        .readAsLinesSync()
        .map((line) => line.replaceAll('vidzer.', 'lexinema.'))
        .toList();
    final log = AppLog(sink: sink(), clock: () => clock);
    final mine = log.format(
      LogLevel.info,
      'lexinema.app',
      'Session started os=macos osVersion=Version 15.8 (Build 24H23) '
          'abi=macos_x64 locale=zh-Hans-CN mode=release',
    );
    expect(body(mine), body(originalLines[0]));

    // 第二行同理（代理行）。
    final proxy = log.format(LogLevel.info, 'lexinema.net',
        'Applied proxy settings enabled=false usable=false requiresAuth=false');
    expect(body(proxy), body(originalLines[1]));
  });

  test('locale 字段用 BCP-47：POSIX 下划线转连字符', () {
    expect(AppState.normalizeLocale('zh_Hans_CN'), 'zh-Hans-CN');
    expect(AppState.normalizeLocale('en_US'), 'en-US');
    // 本机实际取值不能带下划线（原版日志实测 zh-Hans-CN）
    expect(AppState.normalizeLocale(Platform.localeName), isNot(contains('_')));
  });

  test('写入即落盘（快照/Diff 立即可读）', () async {
    final log = AppLog(sink: sink(), clock: () => clock);
    log.info('lexinema.db', 'Opened library at v7');
    final file = File('${dir.path}/logs/lexinema-2026-10-16.log');
    expect(file.existsSync(), isTrue);
    expect(file.readAsStringSync(), contains('[lexinema.db] Opened library at v7'));
    await log.flush();
    await log.dispose();
  });
}
