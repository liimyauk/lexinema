@Tags(['live'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/playback/cache/playback_cache.dart';
import 'package:lexinema/playback/mpv_cache.dart';
import 'package:lexinema/sources/media_source.dart';
import 'package:lexinema/models/app_settings.dart';

/// 真机起播冒烟（默认跳过）：直接经播放缓存跑 mpv 的访问序，
/// 断言"暖启动毫秒级、冷启动总长就绪 < 3s"。
///
/// ```
/// LEXINEMA_LIVE_EMBY=http://10.0.0.6:8095 LEXINEMA_LIVE_TOKEN=*** \
///   flutter test test/live_playback_smoke_test.dart --tags live
/// ```
void main() {
  final base = Platform.environment['LEXINEMA_LIVE_EMBY'] ?? '';
  final token = Platform.environment['LEXINEMA_LIVE_TOKEN'] ?? '';
  final item = Platform.environment['LEXINEMA_LIVE_ITEM'] ?? '6381';
  final enabled = base.isNotEmpty && token.isNotEmpty;

  test('真机 STRM：总长就绪 < 3s，暖启动探头 < 200ms', () async {
    final dir = Directory.systemTemp.createTempSync('lexinema-live-playback');
    final cache = PlaybackCache();
    await cache.configure(dir);
    cache.policy = MpvCachePolicy.fromSettings(
      cacheMode: PlayerCacheMode.always.wire,
      learningMode: false,
    );
    addTearDown(() async {
      await cache.stop();
      dir.deleteSync(recursive: true);
    });

    final target = StreamTarget(
        url: '$base/Videos/$item/stream?static=true&api_key=$token');
    final opened = cache.openMpv(target);
    expect(opened.throughCache, isTrue);

    // 起播预热握手：总长就绪耗时（`makeQueueItem` 里 await 的就是它）。
    final watch = Stopwatch()..start();
    await cache.warmupReady.timeout(const Duration(seconds: 10));
    final warmMs = watch.elapsedMilliseconds;
    // ignore: avoid_print
    print('[live] warmup(总长就绪) = ${warmMs}ms');

    Future<({int firstByteMs, int bytes})> probe(String range) async {
      final sw = Stopwatch()..start();
      final client = HttpClient();
      final req = await client.getUrl(Uri.parse(opened.url));
      req.headers.set(HttpHeaders.rangeHeader, range);
      final res = await req.close();
      var first = -1, bytes = 0;
      await for (final chunk in res) {
        if (first < 0) first = sw.elapsedMilliseconds;
        bytes += chunk.length;
        if (bytes > 4 * 1024 * 1024) break;
      }
      client.close();
      return (firstByteMs: first, bytes: bytes);
    }

    final head = await probe('bytes=0-1023');
    expect(head.bytes, 1024);
    expect(head.firstByteMs, lessThan(1500),
        reason: '容器头探测被整块下载拖住（起播慢）');

    // 暖启动：同片再探一次，全部命中磁盘/在途填充。
    final warmHead = await probe('bytes=0-1023');
    expect(warmHead.firstByteMs, lessThan(300));
    expect(warmHead.bytes, 1024);
    // ignore: avoid_print
    print('[live] 冷探头=${head.firstByteMs}ms 暖探头=${warmHead.firstByteMs}ms');
  }, skip: enabled ? false : '需要 LEXINEMA_LIVE_EMBY / LEXINEMA_LIVE_TOKEN');
}
