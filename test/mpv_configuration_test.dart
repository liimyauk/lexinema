import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:lexinema/models/app_settings.dart';
import 'package:lexinema/playback/mpv_cache.dart';
import 'package:lexinema/playback/mpv_configuration.dart';
import 'package:lexinema/playback/mpv_log_bridge.dart';
import 'package:lexinema/services/logging/app_log.dart';

/// P3 播放层：mpv 选项表（34 项契约）+ 缓存策略 + mpv 日志转发形态。
void main() {
  group('mpv 选项表覆盖契约全集', () {
    test('34 项名字与顺序与 contract/mpv_options.txt 逐字一致', () {
      final contract = File('test/fixtures/contract/mpv_options.txt').readAsLinesSync()
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      expect(contract.length, 34);
      expect(MpvConfiguration.contractOptions, contract);
    });

    test('每一项都有说明（归属 + 取值证据强度）', () {
      expect(MpvConfiguration.specs.length, 34);
      for (final name in MpvConfiguration.contractOptions) {
        final spec = MpvConfiguration.specOf(name);
        expect(spec.name, name);
        expect(spec.note, isNotEmpty, reason: '$name 缺取值依据说明');
      }
      final counts = <MpvOptionSource, int>{};
      for (final spec in MpvConfiguration.specs) {
        counts[spec.source] = (counts[spec.source] ?? 0) + 1;
      }
      // 归属分布固定：media_kit 写得最多，lexinema 自有 8 项，只读 3 项。
      expect(counts[MpvOptionSource.lexinema], 8);
      expect(counts[MpvOptionSource.readOnly], 3);
      expect(counts[MpvOptionSource.runtime], 5);
    });

    test('lexinema 自有项就是 media_kit 源码里没有的那 8 个', () {
      final lexinemaOwned = MpvConfiguration.specs
          .where((s) => s.source == MpvOptionSource.lexinema)
          .map((s) => s.name)
          .toSet();
      expect(
        lexinemaOwned,
        {
          'audio-selector',
          'cache-secs',
          'loop',
          'profile',
          'sub-auto',
          'sub-delay',
          'user-agent',
          'osc',
        },
      );
    });

    test('只读属性不可写', () {
      for (final name in ['audio-bitrate', 'demuxer-cache-time', 'sub-text']) {
        final spec = MpvConfiguration.specOf(name);
        expect(spec.source, MpvOptionSource.readOnly);
        expect(spec.writableAtRuntime, isFalse);
        expect(MpvConfiguration().valueOf(name), isNull);
      }
    });
  });

  group('取值与 PlayerConfiguration 装配', () {
    test('运行期写入列表：只含证据支持的那几条，且 osc 在列', () {
      final cfg = MpvConfiguration(cacheDirectory: '/tmp/playbackCache');
      expect(
        cfg.runtimeProperties.keys.toList(),
        [
          'cache-dir',
          'cache-secs',
          'demuxer-max-back-bytes',
          'demuxer-max-bytes',
          'osc',
          'speed',
          'user-agent',
          'volume',
        ],
      );
      expect(cfg.runtimeProperties['osc'], '1');
      expect(cfg.runtimeProperties['cache-dir'], '/tmp/playbackCache');
    });

    test('媒体级/只读项不进全局配置', () {
      final cfg = MpvConfiguration();
      expect(cfg.optionValues.containsKey('http-header-fields'), isFalse);
      expect(cfg.optionValues.containsKey('aid'), isTrue);
      expect(cfg.optionValues['helper'], isNull);
    });

    test('PlayerConfiguration：libmpv + osc 打开 + warn 级日志 + 32MiB 缓冲', () {
      final built = MpvConfiguration(
        bufferBytes: 64 * 1024 * 1024,
        volume: 80,
        speed: 1.25,
      ).toPlayerConfiguration();
      expect(built.vo, 'libmpv');
      expect(built.osc, isTrue);
      expect(built.libass, isFalse);
      expect(built.logLevel, MPVLogLevel.warn);
      expect(built.bufferSize, 64 * 1024 * 1024);
    });

    test('音量/速度按设置与当前倍速落值', () {
      final cfg = MpvConfiguration(volume: 65, speed: 1.5);
      expect(cfg.optionValues['volume'], '65');
      expect(cfg.optionValues['speed'], '1.5');
    });

    test('sub-ass / sub-visibility 关闭（字幕由 Flutter 层自绘）', () {
      final cfg = MpvConfiguration();
      expect(cfg.optionValues['sub-ass'], 'no');
      expect(cfg.optionValues['sub-visibility'], 'no');
      expect(cfg.optionValues['keep-open'], 'yes');
    });
  });

  group('mpv 日志转发', () {
    test('行格式与原版证据同形：`[prefix] level: text`', () {
      expect(
        MpvLogBridge.formatLine(const PlayerLog(
          prefix: 'media_kit',
          level: 'error',
          text: 'error: property not found _setProperty(osc, 1)',
        )),
        '[media_kit] error: error: property not found _setProperty(osc, 1)',
      );
      expect(
        MpvLogBridge.formatLine(const PlayerLog(
          prefix: 'lavf',
          level: 'error',
          text: 'Failed to create file cache.',
        )),
        '[lavf] error: Failed to create file cache.',
      );
    });

    test('mpv 的 error/warn 归 WARN，其余降级 DEBUG', () {
      expect(MpvLogBridge.levelFor('error'), LogLevel.warn);
      expect(MpvLogBridge.levelFor(' fatal '), LogLevel.warn);
      expect(MpvLogBridge.levelFor('warn'), LogLevel.warn);
      expect(MpvLogBridge.levelFor('info'), LogLevel.debug);
      expect(MpvLogBridge.levelFor('v'), LogLevel.debug);
    });

    test('转发落进 lexinema.playback.mpv 子系统（整行与原版证据逐字同形）', () async {
      final dir = Directory.systemTemp.createTempSync('lexinema_mpv_log');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final log = AppLog.start(dir, clock: () => DateTime(2026, 10, 16, 13, 19, 45, 496));
      final bridge = MpvLogBridge();
      bridge.forward(const PlayerLog(
        prefix: 'lavf',
        level: 'error',
        text: 'Failed to create file cache.',
      ));
      final text =
          File('${dir.path}/logs/lexinema-2026-10-16.log').readAsStringSync();
      expect(
        text,
        '2026-10-16T13:19:45.496+08:00 WARN  [lexinema.playback.mpv] '
        '[lavf] error: Failed to create file cache.\n',
      );
      await log.dispose();
    });
  });

  group('播放缓存策略（playback/mpv_cache.dart）', () {
    test('跟随学习模式：学到才缓存', () {
      final off = MpvCachePolicy.fromSettings(
        cacheMode: PlayerCacheMode.followLearning.wire,
        learningMode: false,
      );
      final on = MpvCachePolicy.fromSettings(
        cacheMode: PlayerCacheMode.followLearning.wire,
        learningMode: true,
      );
      expect(off.shouldCache(isRemote: true), isFalse);
      expect(on.shouldCache(isRemote: true), isTrue);
    });

    test('始终缓存 / 不缓存', () {
      expect(
        MpvCachePolicy.fromSettings(
                cacheMode: PlayerCacheMode.always.wire, learningMode: false)
            .shouldCache(isRemote: true),
        isTrue,
      );
      expect(
        MpvCachePolicy.fromSettings(
                cacheMode: PlayerCacheMode.off.wire, learningMode: true)
            .shouldCache(isRemote: true),
        isFalse,
      );
    });

    test('本地文件永不进缓存层', () {
      for (final mode in PlayerCacheMode.values) {
        expect(
          MpvCachePolicy.fromSettings(cacheMode: mode.wire, learningMode: true)
              .shouldCache(isRemote: false),
          isFalse,
        );
      }
    });

    test('可缓存目标：仅远端 http(s)', () {
      expect(isCacheableTarget(url: 'https://srv/Items/1/stream'), isTrue);
      expect(isCacheableTarget(url: 'http://127.0.0.1:1/x'), isTrue);
      expect(isCacheableTarget(url: 'ftp://srv/x.mkv'), isFalse);
      expect(isCacheableTarget(localPath: '/tmp/x.mkv', url: 'https://a/b'), isFalse);
      expect(isCacheableTarget(url: ''), isFalse);
    });

    test('打开媒体行的逐字形态', () {
      expect(openedThroughCacheLine(false),
          'Opened media through the playback cache: false');
      expect(openedThroughCacheLine(true),
          'Opened media through the playback cache: true');
      expect(playbackCacheConfigureFailedMessage,
          'Failed to configure the playback cache');
    });
  });
}
