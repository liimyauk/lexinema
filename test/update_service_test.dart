import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/services/logging/app_log.dart';
import 'package:lexinema/services/settings_store.dart';
import 'package:lexinema/services/updates/update_service.dart';

/// P5 更新器：phase 状态机日志行、`updates.*` 与 Sparkle `SU*` 键的写入
/// 时机与形态。证据 `analysis/evidence/original_log_sample.log`（两行日志）
/// 与 `tools/vzcontract/snapshots/orig/defaults.txt`（键形态）。
void main() {
  late Directory dir;

  // 固定「现在」：UTC 2026-10-15T01:12:08.588896Z，与原版 lastCheck 实测同刻。
  DateTime now() => DateTime.utc(2026, 10, 15, 1, 12, 8, 588, 896);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_update_test');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<SettingsStore> store() async {
    final settings = SettingsStore(MemoryPrefs());
    await settings.load();
    return settings;
  }

  AppLog logFor() => AppLog.start(dir, clock: now);

  String logText() =>
      File('${dir.path}/logs/lexinema-2026-10-15.log').readAsStringSync();

  http.Client feed({String? tag, Object? error}) => MockClient((request) async {
        if (error != null) throw error;
        expect(request.url, UpdateService.defaultFeed);
        expect(request.headers['User-Agent'], 'Lexinema/1.0.0');
        return http.Response(jsonEncode({'tag_name': tag ?? 'v1.0.0'}), 200);
      });

  group('启动初始化', () {
    test('非 /Applications 位置：unsupported 两行逐字，SU* 首启键落盘', () async {
      final settings = await store();
      final service = UpdateService(
        settings: settings,
        log: logFor(),
        client: feed(),
        bundlePath: '/Users/x/Lexinema.app/Contents/MacOS/Lexinema',
        now: now,
      );
      await service.initialize();

      final lines = logText().trim().split('\n');
      expect(lines, hasLength(2));
      expect(lines[0], contains('[lexinema.update] '
          'Update phase idle -> unsupported error=location'));
      expect(lines[1], contains('[lexinema.update] Current version 1.0.0 build=1'));

      expect(settings.suHasLaunchedBefore, isTrue);
      expect(settings.suEnableAutomaticChecks, isFalse); // 镜像 autoCheck 默认
      expect(settings.suSendProfileInfo, isFalse);
      expect(settings.suUpdateGroupIdentifier, inInclusiveRange(0, (1 << 31) - 1));
      // 首启不写 lastCheck（原版两键由「检查」触发）。
      expect(settings.updatesLastCheck, isNull);
      expect(settings.suLastCheckTime, isNull);
    });

    test('/Applications 位置：只有 Current version 一行', () async {
      final settings = await store();
      final service = UpdateService(
        settings: settings,
        log: logFor(),
        client: feed(),
        bundlePath: '/Applications/Lexinema.app/Contents/MacOS/Lexinema',
        now: now,
      );
      await service.initialize();

      final lines = logText().trim().split('\n');
      expect(lines, hasLength(1));
      expect(lines[0], contains('[lexinema.update] Current version 1.0.0 build=1'));
      expect(service.phase, UpdatePhase.idle);
    });

    test('SU* 键只落一次（二次初始化不覆盖）', () async {
      final settings = await store();
      final service = UpdateService(
        settings: settings,
        log: logFor(),
        client: feed(),
        bundlePath: '/Applications/Lexinema.app/Contents/MacOS/Lexinema',
        now: now,
      );
      await service.initialize();
      final first = settings.suUpdateGroupIdentifier;
      await service.initialize();
      expect(settings.suUpdateGroupIdentifier, first);
      expect(logText().split('Current version').length - 1, 2); // 行照打
    });
  });

  group('检查更新', () {
    UpdateService service(SettingsStore settings, http.Client client) =>
        UpdateService(
          settings: settings,
          log: logFor(),
          client: client,
          bundlePath: '/Applications/Lexinema.app/Contents/MacOS/Lexinema',
          now: now,
        );

    test('已是最新：checking -> upToDate，两处 lastCheck 同刻落盘', () async {
      final settings = await store();
      final svc = service(settings, feed(tag: 'v1.0.0'));
      final outcome = await svc.checkForUpdates();

      expect(outcome, UpdateCheckOutcome.upToDate);
      expect(svc.phase, UpdatePhase.upToDate);
      // 原版形态：updates.lastCheck = 2026-10-15T01:12:08.588896Z（ISO UTC 微秒）
      expect(settings.updatesLastCheck, DateTime.utc(2026, 10, 15, 1, 12, 8, 588, 896));
      expect(settings.raw(SettingsStore.keyUpdatesLastCheck),
          '2026-10-15T01:12:08.588896Z');
      // SULastCheckTime：Sparkle 日期形态 2026-10-15 01:12:08 +0000
      expect(settings.raw(SettingsStore.keySuLastCheckTime),
          '2026-10-15 01:12:08 +0000');

      final lines = logText().trim().split('\n');
      expect(lines[0], contains('Update phase idle -> checking'));
      expect(lines[1], contains('Update phase checking -> upToDate'));
    });

    test('有新版本：checking -> available（v 前缀/逐段比较）', () async {
      final settings = await store();
      final svc = service(settings, feed(tag: 'v1.2.0'));
      expect(await svc.checkForUpdates(), UpdateCheckOutcome.available);
      expect(svc.phase, UpdatePhase.available);
    });

    test('网络失败：checking -> error error=network，lastCheck 仍落盘', () async {
      final settings = await store();
      final svc = service(
          settings,
          feed(error: http.ClientException('Connection refused')));
      final outcome = await svc.checkForUpdates();

      expect(outcome, UpdateCheckOutcome.failed);
      expect(svc.phase, UpdatePhase.error);
      expect(svc.phaseError, 'network');
      expect(settings.updatesLastCheck, isNotNull);
      expect(logText(), contains('Update phase checking -> error error=network'));
    });

    test('自动检查：开关开 + 到期才查；位置不受支持也照查（只挡安装）；新近查过不查', () async {
      final settings = await store();
      final hits = <Uri>[];
      http.Client recording() => MockClient((request) async {
            hits.add(request.url);
            return http.Response(jsonEncode({'tag_name': 'v1.0.0'}), 200);
          });

      // 开关关：不查。
      var svc = UpdateService(
          settings: settings,
          client: recording(),
          bundlePath: '/Applications/Lexinema.app/Contents/MacOS/Lexinema',
          now: now);
      await svc.initialize();
      expect(hits, isEmpty);

      // 开关开 + 位置不受支持 + 未查过：照查（unsupported 只挡安装）。
      await settings.setUpdatesAutoCheck(true);
      await settings.setSuEnableAutomaticChecks(true);
      svc = UpdateService(
          settings: settings,
          client: recording(),
          bundlePath: '/Users/x/Lexinema.app/Contents/MacOS/Lexinema',
          now: now);
      await svc.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(hits, hasLength(1));

      // 查过且未到 24h：不再查。
      svc = UpdateService(
          settings: settings,
          client: recording(),
          bundlePath: '/Applications/Lexinema.app/Contents/MacOS/Lexinema',
          now: now);
      await svc.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(hits, hasLength(1));
    });

    test('setAutoCheck 镜像 SUEnableAutomaticChecks', () async {
      final settings = await store();
      final svc = service(settings, feed());
      await svc.setAutoCheck(true);
      expect(settings.updatesAutoCheck, isTrue);
      expect(settings.suEnableAutomaticChecks, isTrue);
      await svc.setAutoCheck(false);
      expect(settings.updatesAutoCheck, isFalse);
      expect(settings.suEnableAutomaticChecks, isFalse);
    });

    test('cancelDownload 中断进行中的下载并允许重试', () async {
      final settings = await store();
      final stagingDir = Directory('${dir.path}/staging');
      final firstChunkSent = Completer<void>();
      final stalledController = StreamController<List<int>>();
      addTearDown(() async {
        if (!stalledController.isClosed) await stalledController.close();
      });
      var downloadAttempt = 0;

      final client = MockClient.streaming((request, bodyStream) async {
        if (request.url == UpdateService.defaultFeed) {
          final payload = jsonEncode({
            'tag_name': 'v1.1.0',
            'assets': [
              {
                'name': 'Lexinema-macos.dmg',
                'browser_download_url':
                    'https://example.com/Lexinema-macos.dmg',
                'size': 8,
              }
            ],
          });
          return http.StreamedResponse(
            Stream.value(utf8.encode(payload)),
            200,
          );
        }
        downloadAttempt++;
        if (downloadAttempt == 1) {
          Future<void>.microtask(() {
            stalledController.add(const [1, 2, 3]);
            if (!firstChunkSent.isCompleted) firstChunkSent.complete();
          });
          return http.StreamedResponse(
            stalledController.stream,
            200,
            contentLength: 8,
          );
        }
        return http.StreamedResponse(
          Stream.value(const [1, 2, 3, 4, 5, 6, 7, 8]),
          200,
          contentLength: 8,
        );
      });

      final svc = UpdateService(
        settings: settings,
        client: client,
        bundlePath: '/Applications/Lexinema.app/Contents/MacOS/Lexinema',
        stagingDirOverride: stagingDir.path,
        now: now,
      );
      expect(await svc.checkForUpdates(), UpdateCheckOutcome.available);

      final firstDownload = svc.downloadUpdate();
      await firstChunkSent.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(svc.phase, UpdatePhase.downloading);

      svc.cancelDownload();
      expect(await firstDownload.timeout(const Duration(seconds: 2)), isFalse);
      expect(svc.phase, UpdatePhase.available);
      if (stagingDir.existsSync()) {
        expect(stagingDir.listSync(), isEmpty);
      }

      expect(await svc.downloadUpdate().timeout(const Duration(seconds: 2)),
          isTrue);
      expect(svc.phase, UpdatePhase.readyToInstall);
      expect(downloadAttempt, 2);
    });
  });

  group('版本比较与工具', () {
    test('isNewer：v 前缀、逐段、长度、垃圾输入', () {
      expect(UpdateService.isNewer('v1.2.0', '1.0.0'), isTrue);
      expect(UpdateService.isNewer('1.0.0', '1.0.0'), isFalse);
      expect(UpdateService.isNewer('v0.9', '1.0.0'), isFalse);
      expect(UpdateService.isNewer('1.0', '1.0.0'), isFalse);
      expect(UpdateService.isNewer('1.0.0.1', '1.0.0'), isTrue);
      expect(UpdateService.isNewer('2.0', '1.9.9'), isTrue);
      expect(UpdateService.isNewer('beta', '1.0.0'), isTrue); // 非版本号≠当前即算新
      expect(UpdateService.isNewer('', '1.0.0'), isFalse);
    });

    test('sparkleDate：NSDate 在 defaults read 里的形态（UTC）', () {
      expect(SettingsStore.sparkleDate(
          DateTime.utc(2026, 10, 15, 1, 12, 8, 588, 896)),
          '2026-10-15 01:12:08 +0000');
    });
  });
}
