import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/services/logging/app_log.dart';
import 'package:lexinema/services/settings_store.dart';
import 'package:lexinema/services/updates/update_service.dart';

/// P13 更新器完整链路：phase 序列与日志形态以本机 1.0.0 → 1.1.1 热更新
/// 实测日志为准（`analysis/实施进度.md` §0 E 段）：
/// ```
/// idle -> checking -> available build=3 delta=false
/// available -> downloading build=3 delta=false bytes=0/28373577
/// downloading -> verifying build=3 delta=false bytes=x/y
/// verifying -> readyToInstall -> preparingToRestart -> installing -> reconstructing
/// （重启后）idle -> idle lastInstallation=installed
/// ```
void main() {
  late Directory dir;

  DateTime now() => DateTime.utc(2026, 10, 24, 12, 0, 0);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_update_chain_test');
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
      File('${dir.path}/logs/lexinema-2026-10-24.log').readAsStringSync();

  /// feed：v1.1.1（build 3）+ 一个 16 字节的 macOS DMG 资产。
  http.Client feed() => MockClient((request) async {
        if (request.url == UpdateService.defaultFeed) {
          return http.Response(
              jsonEncode({
                'tag_name': 'v1.1.1+3',
                'body': 'notes',
                'assets': [
                  {
                    'name': 'Lexinema-1.1.1-macos.dmg',
                    'size': 16,
                    'browser_download_url':
                        'https://dl.example/Lexinema-1.1.1-macos.dmg',
                  },
                ],
              }),
              200);
        }
        // 资产下载：16 字节。
        return http.Response.bytes(Uint8List.fromList(List.filled(16, 7)), 200);
      });

  test('下载 → 校验 → readyToInstall：phase 与 bytes 日志逐字', () async {
    final settings = await store();
    final service = UpdateService(
      settings: settings,
      log: logFor(),
      client: feed(),
      bundlePath: '/Applications/lexinema.app/Contents/MacOS/lexinema_clone',
      stagingDirOverride: '${dir.path}/updates/staging',
      now: now,
    );
    final outcome = await service.checkForUpdates();
    expect(outcome, UpdateCheckOutcome.available);
    expect(service.latestVersion, 'v1.1.1+3');

    final downloaded = await service.downloadUpdate();
    expect(downloaded, isTrue);
    expect(service.downloadedBytes, 16);
    expect(service.totalBytes, 16);

    final text = logText();
    expect(text, contains(
        'Update phase idle -> checking'));
    expect(text, contains('Update phase checking -> available build=3 delta=false'));
    expect(text,
        contains('Update phase available -> downloading build=3 delta=false bytes=0/16'));
    expect(text,
        contains('Update phase downloading -> verifying build=3 delta=false bytes=16/16'));
    expect(text, contains('Update phase verifying -> readyToInstall build=3 delta=false'));
    // 暂存文件真实落盘。
    final staged = File('${dir.path}/updates/staging/lexinema-3.dmg');
    expect(staged.existsSync(), isTrue);
    expect(staged.lengthSync(), 16);
  });

  test('installUpdate：readyToInstall → … → reconstructing + pendingBuild + 重启钩子',
      () async {
    final settings = await store();
    var relaunched = false;
    final service = UpdateService(
      settings: settings,
      log: logFor(),
      client: feed(),
      bundlePath: '/Applications/lexinema.app/Contents/MacOS/lexinema_clone',
      stagingDirOverride: '${dir.path}/updates/staging',
      relaunch: () => relaunched = true,
      now: now,
    );
    await service.checkForUpdates();
    await service.downloadUpdate();
    await service.installUpdate();

    expect(relaunched, isTrue);
    expect(settings.updatesPendingBuild, '3');
    final text = logText();
    expect(text,
        contains('Update phase readyToInstall -> preparingToRestart build=3 delta=false'));
    expect(text,
        contains('Update phase preparingToRestart -> installing build=3 delta=false'));
    expect(text,
        contains('Update phase installing -> reconstructing build=3 delta=false'));
  });

  test('重启后首启：idle -> idle lastInstallation=installed，清理 pendingBuild 与暂存',
      () async {
    final settings = await store();
    // 上一会话留下的状态。
    await settings.setUpdatesPendingBuild('3');
    final staging = Directory('${dir.path}/updates/staging')..createSync(recursive: true);
    File('${staging.path}/lexinema-3.dmg').writeAsBytesSync(List.filled(4, 1));

    final service = UpdateService(
      settings: settings,
      log: logFor(),
      client: feed(),
      bundlePath: '/Applications/lexinema.app/Contents/MacOS/lexinema_clone',
      stagingDirOverride: staging.path,
      now: now,
    );
    await service.initialize();

    expect(logText(),
        contains('Update phase idle -> idle lastInstallation=installed'));
    expect(settings.updatesPendingBuild, isNull);
    expect(staging.existsSync(), isFalse);
  });

  test('size 校验失败：verifying 阶段落 error=network，暂存被清理', () async {
    final settings = await store();
    final service = UpdateService(
      settings: settings,
      log: logFor(),
      // 资产声明 16 字节但只给 8 字节。
      client: MockClient((request) async {
        if (request.url == UpdateService.defaultFeed) {
          return http.Response(
              jsonEncode({
                'tag_name': 'v1.1.1+3',
                'assets': [
                  {
                    'name': 'Lexinema-1.1.1-macos.dmg',
                    'size': 16,
                    'browser_download_url': 'https://dl.example/x.dmg',
                  },
                ],
              }),
              200);
        }
        return http.Response.bytes(
            Uint8List.fromList(List.filled(8, 1)), 200);
      }),
      bundlePath: '/Applications/lexinema.app/Contents/MacOS/lexinema_clone',
      stagingDirOverride: '${dir.path}/updates/staging',
      now: now,
    );
    await service.checkForUpdates();
    final downloaded = await service.downloadUpdate();
    expect(downloaded, isFalse);
    expect(service.phase, UpdatePhase.error);
    expect(service.downloadError, contains('size mismatch'));
    expect(logText(), contains('Update phase verifying -> error error=network'));
  });
}
