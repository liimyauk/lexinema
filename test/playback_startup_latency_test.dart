import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/playback/cache/block_store.dart';
import 'package:lexinema/playback/cache/byte_ranges.dart';
import 'package:lexinema/playback/cache/media_cache_server.dart';

/// 起播延迟回归（真机 2026-10-30 取证：Emby → 307 → 云盘 CDN 两跳，
/// 单连接 ~0.13 MB/s，点开一片十秒以上才出画面）。
///
/// 三条被钉住的机制：
/// 1. 小 Range 请求（mpv 探容器头 1 KiB）**不等整块**——上游慢到 4 MiB 要
///    30s 时，首个字节仍要在百毫秒级到达；
/// 2. 小请求**不触发**后继块预取（否则一条 1 KiB 的探测会拖起 4 MiB 下载）；
/// 3. 顺序读时并行预取后续块，把有效吞吐拉起来。
void main() {
  late Directory dir;
  late HttpServer upstream;
  late MediaCacheServer server;
  late Uint8List payload;
  final requests = <String>[];

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('lexinema_startup_test');
    payload = Uint8List.fromList(
        List<int>.generate(4 * 1024 * 1024 + 4096, (i) => i % 251));
    requests.clear();
    upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((req) async {
      final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
      requests.add(rangeHeader ?? 'none');
      final range = ByteRange.parse(rangeHeader);
      final resolved = range?.resolve(payload.length);
      final start = resolved?.start ?? 0;
      final end = resolved?.end ?? payload.length - 1;
      req.response.statusCode = range == null ? 200 : 206;
      req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (range != null) {
        req.response.headers.set(HttpHeaders.contentRangeHeader,
            ByteRange.contentRange(start, end, payload.length));
      }
      req.response.contentLength = end - start + 1;
      if (req.method != 'HEAD') {
        req.response.add(payload.sublist(start, end + 1));
      }
      await req.response.close();
    });
    server = MediaCacheServer(
      store: BlockStore(directory: Directory('${dir.path}/playbackCache')),
    );
    await server.start();
  });

  tearDown(() async {
    await server.stop();
    await upstream.close(force: true);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  /// 一条只发前若干字节就开始拖慢的上游（模拟 CDN 单连接慢速）。
  Future<HttpServer> slowUpstream({
    required int total,
    Duration stall = const Duration(milliseconds: 900),
  }) async {
    final slow = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final body = Uint8List.fromList(
        List<int>.generate(total, (i) => i % 251));
    slow.listen((req) async {
      final range =
          ByteRange.parse(req.headers.value(HttpHeaders.rangeHeader));
      final resolved = range?.resolve(body.length);
      final start = resolved?.start ?? 0;
      final end = resolved?.end ?? body.length - 1;
      req.response.statusCode = range == null ? 200 : 206;
      req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (range != null) {
        req.response.headers.set(HttpHeaders.contentRangeHeader,
            ByteRange.contentRange(start, end, body.length));
      }
      req.response.contentLength = end - start + 1;
      // 小 Range（探长/探头）上游秒回：真机的慢是**吞吐**慢，不是首字节慢
      // （实测 TTFB 0.13–0.37s，1 MiB 却要 8.8s）。
      if (end - start + 1 <= 4096) {
        req.response.add(body.sublist(start, end + 1));
        await req.response.close();
        return;
      }
      final split = start + (end - start + 1) ~/ 8;
      req.response.add(body.sublist(start, split + 1));
      await req.response.flush();
      await Future.delayed(stall);
      req.response.add(body.sublist(split + 1, end + 1));
      await req.response.close();
    });
    return slow;
  }

  test('探容器头的小 Range 不等整块：慢上游下首字节仍在百毫秒级', () async {
    final slow = await slowUpstream(total: 4 * 1024 * 1024);
    addTearDown(() => slow.close(force: true));
    final slowServer = MediaCacheServer(
        store: BlockStore(directory: Directory('${dir.path}/slow')));
    await slowServer.start();
    addTearDown(slowServer.stop);
    final url =
        slowServer.registerMpv('http://127.0.0.1:${slow.port}/slow.mkv');

    final watch = Stopwatch()..start();
    final client = HttpClient();
    final req = await client.getUrl(url);
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-1023');
    final res = await req.close();
    final first = await res.fold<int>(0, (a, b) => a + b.length);
    final elapsed = watch.elapsedMilliseconds;
    client.close();

    expect(first, 1024);
    // 上游整体要 900ms 才发完后 7/8；首字节必须在慢段之前就到达。
    expect(elapsed, lessThan(700),
        reason: '小 Range 被整块下载拖住（起播慢的根因）');
  });

  test('小 Range 不触发后继块预取（省上游流量）', () async {
    final url = server.registerMpv('http://127.0.0.1:${upstream.port}/h.mkv');
    final client = HttpClient();
    final req = await client.getUrl(url);
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-1023');
    final res = await req.close();
    final body = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
    client.close();
    expect(body.length, 1024);
    // 探长（bytes=0-0）+ 首块（bytes=0-4194303）＝ 2 条，没有 4194304- 的后继块。
    expect(requests.where((r) => r.startsWith('bytes=4194304-')), isEmpty);
  });

  test('顺序读整块时会并行预取后继块', () async {
    final url = server.registerMpv('http://127.0.0.1:${upstream.port}/s.mkv');
    final client = HttpClient();
    final req = await client.getUrl(url);
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
    final res = await req.close();
    var got = 0;
    await for (final chunk in res) {
      got += chunk.length;
      if (got >= payload.length) break;
    }
    client.close();
    expect(got, greaterThanOrEqualTo(payload.length - 4096));
    // 尾块必须提前拉起来（MKV 的 Cues 在文件尾）。
    expect(requests.where((r) => r.startsWith('bytes=4194304-')), isNotEmpty);
  });

  test('307 只解一次：签名地址缓存后重复请求直达 CDN', () async {
    var redirects = 0;
    var direct = 0;
    final cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    cdn.listen((req) async {
      direct++;
      final range =
          ByteRange.parse(req.headers.value(HttpHeaders.rangeHeader));
      final resolved = range?.resolve(payload.length);
      final start = resolved?.start ?? 0;
      final end = resolved?.end ?? payload.length - 1;
      req.response.statusCode = 206;
      req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      req.response.headers.set(HttpHeaders.contentRangeHeader,
          ByteRange.contentRange(start, end, payload.length));
      req.response.contentLength = end - start + 1;
      req.response.add(payload.sublist(start, end + 1));
      await req.response.close();
    });
    addTearDown(() => cdn.close(force: true));

    final emby = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    emby.listen((req) async {
      redirects++;
      req.response.statusCode = HttpStatus.temporaryRedirect;
      req.response.headers.set(HttpHeaders.locationHeader,
          'http://127.0.0.1:${cdn.port}/x.mkv?X-Amz-Expires=600');
      req.response.contentLength = 0;
      await req.response.close();
    });
    addTearDown(() => emby.close(force: true));

    final url = server.registerMpv('http://127.0.0.1:${emby.port}/Videos/1/stream');
    final client = HttpClient();
    Future<void> get(String range) async {
      final req = await client.getUrl(url);
      req.headers.set(HttpHeaders.rangeHeader, range);
      final res = await req.close();
      await res.drain<void>();
    }

    await get('bytes=0-1023');
    final afterFirst = redirects;
    expect(afterFirst, 1, reason: '首次必须解 307');
    expect(direct, greaterThanOrEqualTo(1));
    await get('bytes=1048576-1049599');
    // 第二次不再撞 Emby 的 307（真机每次 0.4–1.4s）。
    expect(redirects, afterFirst, reason: '签名地址未复用，每块都重解 307');
    client.close();
  });

  test('签名地址按 X-Amz-Expires 过期后重解', () async {
    final entry = MediaCacheEntry(
      token: 't',
      upstream: Uri.parse('http://emby/Videos/1/stream'),
      headers: const {},
    );
    entry.debugSetResolved(Uri.parse('http://cdn/x.mkv'), ttl: Duration.zero);
    expect(entry.resolvedUpstream, isNull, reason: '过期地址必须丢弃');
    entry.debugSetResolved(Uri.parse('http://cdn/y.mkv'));
    expect(entry.resolvedUpstream, Uri.parse('http://cdn/y.mkv'));
  });

  test('预取受 maxConcurrentFills 约束（不把上游打爆）', () async {
    final limited = MediaCacheServer(
      store: BlockStore(directory: Directory('${dir.path}/limited')),
      prefetchBlocks: 8,
      maxConcurrentFills: 3,
    );
    await limited.start();
    addTearDown(limited.stop);
    final url =
        limited.registerMpv('http://127.0.0.1:${upstream.port}/p.mkv');
    final client = HttpClient();
    final req = await client.getUrl(url);
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
    final res = await req.close();
    var maxSeen = 0;
    final probe = Timer.periodic(const Duration(milliseconds: 5), (_) {
      if (limited.activeFillCount > maxSeen) maxSeen = limited.activeFillCount;
    });
    await res.drain<void>();
    probe.cancel();
    client.close();
    expect(maxSeen, greaterThan(1), reason: '应当并行预取');
    expect(maxSeen, lessThanOrEqualTo(4),
        reason: '并发上限 3 应被遵守（+1 给新建任务）');
  });
}
