import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/playback/player_window_session.dart';
import 'package:lexinema/services/logging/app_log.dart';
import 'package:lexinema/services/player_window_service.dart';

/// P3 播放层：播放器窗口按视频尺寸调整 + `lexinema.window` 观测行。
/// 多窗口体系（P5）后尺寸经 applier 作用在**播放器窗口**（multiview
/// `setSize`），不再改主窗口 / 不写 `window.main.placement`。
void main() {
  group('PlayerWindowSession.targetSize', () {
    const available = (width: 1380.0, height: 860.0);

    test('1280×854 的视频收到 1100 宽上限 → 1100×733（原版证据）', () {
      final size = const PlayerWindowSession(videoWidth: 1280, videoHeight: 854)
          .targetSize(available: available);
      expect(size, (width: 1100, height: 733));
    });

    test('小视频不放大（只缩不放）', () {
      final size = const PlayerWindowSession(videoWidth: 640, videoHeight: 360)
          .targetSize(available: available);
      expect(size, (width: 640, height: 360));
    });

    test('播放器大小自适应开启时铺满可用区域（允许放大）', () {
      final size = const PlayerWindowSession(videoWidth: 640, videoHeight: 360)
          .targetSize(available: const (width: 1280, height: 720), fillWindow: true);
      expect(size, (width: 1280, height: 720));
    });

    test('超宽视频按可用高度收口', () {
      final size = const PlayerWindowSession(videoWidth: 3840, videoHeight: 1600)
          .targetSize(available: const (width: 1000, height: 400), fillWindow: true);
      expect(size, (width: 960, height: 400));
    });

    test('非法尺寸不改窗口', () {
      expect(const PlayerWindowSession(videoWidth: 0, videoHeight: 0)
          .targetSize(available: available), isNull);
      expect(const PlayerWindowSession(videoWidth: 1920, videoHeight: 1080)
          .targetSize(available: const (width: 0, height: 0)), isNull);
    });

    test('观测行与原版逐字同形', () {
      expect(PlayerWindowSession.logLine(1100, 733),
          'Player window sized to video: 1100x733');
      expect(PlayerWindowSession.subsystem, 'lexinema.window');
    });
  });

  group('PlayerWindowService', () {
    late Directory dir;
    final applied = <String>[];

    setUp(() {
      dir = Directory.systemTemp.createTempSync('lexinema_window_test');
      AppLog.start(dir, clock: () => DateTime(2026, 10, 16, 13, 19, 46, 97));
      applied.clear();
    });

    tearDown(() async {
      await AppLog.instance?.dispose();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    String logText() {
      final file = File('${dir.path}/logs/lexinema-2026-10-16.log');
      return file.existsSync() ? file.readAsStringSync() : '';
    }

    PlayerWindowService service({
      bool fail = false,
      bool Function()? pipActive,
    }) =>
        PlayerWindowService(
          applier: (w, h) async {
            if (fail) throw StateError('window gone');
            applied.add('${w}x$h');
            return true;
          },
          screenSize: () => (width: 1380, height: 860),
          fillWindow: () => false,
          pipActive: pipActive,
        );

    test('按视频尺寸落一行并把目标尺寸交给播放器窗口', () async {
      final s = service();
      expect(await s.sizeToVideo(1280, 854), isTrue);
      expect(applied, ['1100.0x733.0']);
      expect(
        logText(),
        '2026-10-16T13:19:46.097+08:00 INFO  [lexinema.window] '
        'Player window sized to video: 1100x733\n',
      );
    });

    test('同一尺寸不重复落行（一次调整一行）', () async {
      final s = service();
      expect(await s.sizeToVideo(1280, 854), isTrue);
      expect(await s.sizeToVideo(1280, 854), isFalse);
      expect('Player window sized to video'.allMatches(logText()).length, 1);
      // 换片复位后可再调一次。
      s.reset();
      expect(await s.sizeToVideo(1280, 854), isTrue);
      expect('Player window sized to video'.allMatches(logText()).length, 2);
    });

    test('播放器窗口已不可控（关闭竞态）时只落行不抛', () async {
      final s = service(fail: true);
      expect(await s.sizeToVideo(1920, 1080), isFalse);
      expect(logText(), contains('Player window sized to video: 1100x618'));
    });

    test('非法视频尺寸不落行', () async {
      final s = service();
      expect(await s.sizeToVideo(0, 0), isFalse);
      expect(logText(), isEmpty);
    });

    test('小窗模式下跳过按视频尺寸调窗（P19：连播不冲掉小窗几何）', () async {
      var pip = true;
      final s = service(pipActive: () => pip);
      expect(await s.sizeToVideo(1280, 854), isFalse);
      expect(applied, isEmpty);
      expect(logText(), isEmpty);
      // 退出小窗后恢复调窗能力。
      pip = false;
      expect(await s.sizeToVideo(1280, 854), isTrue);
      expect(applied, ['1100.0x733.0']);
    });
  });
}
