import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/state/app_state.dart';
import 'package:lexinema/ui/widgets/cached_remote_image.dart';

/// P5 封面组件渲染路径：loader 出字节 → `Image.memory`；失败 → 兜底图标。
/// 取图/落盘路径（`lexinemaImageCache/<uuid v1>.<ext>` + `cacheObject` 行）
/// 在 `cover_cache_service_test.dart`（真 HTTP、无 binding）。
///
/// 注意：加载中不能 pumpAndSettle（占位是无限动画），用固定 pump。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 真实可解码的 1×1 PNG（Image.memory 需要过真编解码器）。
  final pngBytes =
      base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==');

  Widget host(String url, CoverImageLoader loader) => MaterialApp(
        home: Scaffold(body: CachedRemoteImage(url: url, loader: loader)),
      );

  testWidgets('loader 出字节：渲染 Image.memory，不再显示加载占位', (tester) async {
    const url = 'http://127.0.0.1:9/Items/7420/Images/Primary?tag=t1';
    await tester.pumpWidget(host(url, MemoryCoverImageLoader(pngBytes)));
    await tester.pump();
    await tester.pump();

    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('loader 失败：组件停在兜底图标；父重建时自动重试成功', (tester) async {
    final flaky = FlakyCoverImageLoader(pngBytes);
    await tester.pumpWidget(host('http://127.0.0.1:9/flaky.jpg', flaky));
    await tester.pump();
    await tester.pump();

    expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
    expect(find.byType(Image), findsNothing);

    // 模拟刷新重建：同一个 URL 此前失败，重建后应自动重试并渲染图片。
    await tester.pumpWidget(host('http://127.0.0.1:9/flaky.jpg', flaky));
    await tester.pump();
    await tester.pump();

    expect(find.byType(Image), findsOneWidget);
  });

  test('stripMaxWidth 仅去掉 maxWidth 并保留其他参数', () {
    expect(
      AppStateCoverImageLoader.stripMaxWidth(
          'http://10.0.0.6:8095/Items/1/Images/Primary?tag=abc&maxWidth=480'),
      'http://10.0.0.6:8095/Items/1/Images/Primary?tag=abc',
    );
    expect(
      AppStateCoverImageLoader.stripMaxWidth(
          'http://10.0.0.6:8095/Items/1/Images/Primary?tag=abc'),
      isNull,
    );
  });

  test('AppStateCoverImageLoader.load 并发取图不会在 whenComplete 自等待死锁', () async {
    AppStateCoverImageLoader.clearMemoryCache();
    final dir = await Directory.systemTemp.createTemp('lexinema_img_test_');
    try {
      final file = File('${dir.path}/poster.png');
      await file.writeAsBytes(pngBytes, flush: true);
      final loader = AppStateCoverImageLoader(AppState());
      final results = await Future.wait([
        loader.load(file.path),
        loader.load(file.path),
      ]).timeout(const Duration(seconds: 2));
      expect(results[0], equals(pngBytes));
      expect(results[1], equals(pngBytes));
    } finally {
      AppStateCoverImageLoader.clearMemoryCache();
      await dir.delete(recursive: true);
    }
  });

  testWidgets('主图加载失败时自动回退到 fallbackUrl', (tester) async {
    final loader = _MapCoverImageLoader({
      'http://host/fallback.png': pngBytes,
    });
    await tester.pumpWidget(MaterialApp(
      home: SizedBox(
        width: 120,
        height: 80,
        child: CachedRemoteImage(
          url: 'http://host/missing.png',
          fallbackUrl: 'http://host/fallback.png',
          loader: loader,
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(loader.requested, [
      'http://host/missing.png',
      'http://host/fallback.png',
    ]);
    expect(find.byType(Image), findsOneWidget);
  });
}

class _MapCoverImageLoader implements CoverImageLoader {
  _MapCoverImageLoader(this.responses);
  final Map<String, Uint8List> responses;
  final List<String> requested = [];

  @override
  Future<Uint8List?> load(String url) async {
    requested.add(url);
    return responses[url];
  }
}

class FlakyCoverImageLoader implements CoverImageLoader {
  FlakyCoverImageLoader(this.bytes);
  final Uint8List bytes;
  int attempts = 0;

  @override
  Future<Uint8List?> load(String url) async {
    attempts++;
    if (attempts == 1) return null;
    return bytes;
  }
}

/// 纯内存取图器（渲染契约验证；文件/sqlite 层由 cover_cache_service_test 覆盖）。
class MemoryCoverImageLoader implements CoverImageLoader {
  MemoryCoverImageLoader(this.bytes);
  final Uint8List bytes;

  @override
  Future<Uint8List?> load(String url) async => bytes;
}

class FailingCoverImageLoader implements CoverImageLoader {
  const FailingCoverImageLoader();

  @override
  Future<Uint8List?> load(String url) async {
    throw const SocketFail();
  }
}

class SocketFail implements Exception {
  const SocketFail();
}
