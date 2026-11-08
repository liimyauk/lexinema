// ignore_for_file: avoid_print

import 'dart:io';

import 'package:lexinema/playback/cache/block_store.dart';
import 'package:lexinema/playback/cache/media_cache_server.dart';

/// 真机起播延迟测量：把 10.0.0.6:8095 的 STRM 条目经缓存服务跑一遍，
/// 按 mpv 的访问序（探长 → 探头 1KiB → 尾块 → 顺序读）计量。
///
/// ```
/// EMBY_TOKEN=*** EMBY_ITEM=6381 dart run tool/live_startup.dart
/// ```
Future<void> main() async {
  final token = Platform.environment['EMBY_TOKEN'] ?? '';
  final item = Platform.environment['EMBY_ITEM'] ?? '6381';
  final base = Platform.environment['EMBY_BASE'] ?? 'http://10.0.0.6:8095';
  final upstream = '$base/Videos/$item/stream?static=true&api_key=$token';

  final dir = Directory.systemTemp.createTempSync('lexinema-live');
  final server = MediaCacheServer(
    store: BlockStore(directory: Directory('${dir.path}/playbackCache')),
  );
  await server.start();
  final url = server.registerMpv(upstream);
  print('cache url: $url');

  Future<int> get(String range) async {
    final sw = Stopwatch()..start();
    final client = HttpClient();
    final req = await client.getUrl(url);
    req.headers.set(HttpHeaders.rangeHeader, range);
    final res = await req.close();
    var bytes = 0;
    var firstAt = -1;
    await for (final chunk in res) {
      if (firstAt < 0) firstAt = sw.elapsedMilliseconds;
      bytes += chunk.length;
      if (bytes > 8 * 1024 * 1024) break;
    }
    client.close();
    print('  $range -> ${res.statusCode} first=${firstAt}ms '
        'total=${sw.elapsedMilliseconds}ms bytes=$bytes '
        'len=${res.headers.contentLength}');
    return firstAt;
  }

  final total = Stopwatch()..start();
  print('--- 冷启动：mpv 访问序 ---');
  await get('bytes=0-0');
  print('  (探长完成 ${total.elapsedMilliseconds}ms)');
  await get('bytes=0-1023');
  print('  (探头完成 ${total.elapsedMilliseconds}ms)');
  await get('bytes=0-');
  print('  (首块+顺序读完成 ${total.elapsedMilliseconds}ms)');
  print('--- 暖启动：同一片再点一次 ---');
  final warm = Stopwatch()..start();
  await get('bytes=0-0');
  await get('bytes=0-1023');
  print('  (暖启动探头 ${warm.elapsedMilliseconds}ms)');

  await server.stop();
  dir.deleteSync(recursive: true);
  exit(0);
}
