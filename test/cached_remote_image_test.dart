import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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

  testWidgets('loader 失败：组件停在兜底图标', (tester) async {
    await tester.pumpWidget(
        host('http://127.0.0.1:9/nope.jpg', const FailingCoverImageLoader()));
    await tester.pump();
    await tester.pump();

    expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });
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
