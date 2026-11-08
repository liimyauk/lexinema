import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/services/image_cache_service.dart';

/// P5 封面落盘（取图路径）：「未命中 → 真实 HTTP 拉取 → 落盘 → 二次命中不再
/// 请求」，与 `AppStateCoverImageLoader.load` 同构。放在独立文件且**不初始化
/// TestWidgetsFlutterBinding**——binding 会把所有 HttpClient 劫持成 400。
void main() {
  late Directory dir;
  late ImageCacheService cache;

  final pngBytes = Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0, 1, 2, 3, 4,
  ]);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lexinema_cover_test');
    cache = ImageCacheService(supportDir: dir);
    await cache.open();
  });

  tearDown(() async {
    cache.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('未命中 → 拉取 → 落盘（uuid v1 实体 + cacheObject 行）→ 二次命中不再请求',
      () async {
    var hits = 0;
    final server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) async {
      hits++;
      request.response.add(pngBytes);
      await request.response.close();
    });
    final url = 'http://127.0.0.1:${server.port}/poster.jpg';

    Future<Uint8List?> loadThroughCache() async {
      final cached = await cache.get(url);
      if (cached != null) return cached.readAsBytes();
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 5);
      final request = await client.getUrl(Uri.parse(url));
      final response = await request.close();
      if (response.statusCode != 200) return null;
      final builder =
          await response.fold<BytesBuilder>(BytesBuilder(), (b, d) => b..add(d));
      final data = builder.toBytes();
      await cache.put(data, key: url, url: url);
      return data;
    }

    final first = await loadThroughCache();
    expect(first, pngBytes);
    expect(hits, 1);
    expect(cache.count, 1);
    // cacheObject 行：url 即键（原版形态），实体是 uuid v1 + .png。
    final row = cache.database.find(url);
    expect(row, isNotNull);
    expect(row!.url, url);
    expect(row.length, pngBytes.length);
    expect(row.relativePath.startsWith('lexinemaImageCache/'), isTrue);
    expect(row.relativePath.endsWith('.png'), isTrue);

    final second = await loadThroughCache();
    expect(second, pngBytes);
    expect(hits, 1); // 未再请求

    server.close(force: true);
  });
}
