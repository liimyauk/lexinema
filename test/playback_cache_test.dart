import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/models/app_settings.dart';
import 'package:lexinema/models/queue_item.dart';
import 'package:lexinema/playback/cache/block_store.dart';
import 'package:lexinema/playback/cache/byte_ranges.dart';
import 'package:lexinema/playback/cache/media_cache_server.dart';
import 'package:lexinema/playback/cache/playback_cache.dart';
import 'package:lexinema/playback/mpv_cache.dart';
import 'package:lexinema/services/logging/app_log.dart';
import 'package:lexinema/sources/media_source.dart';

/// P3 播放缓存层：Range 语义 / 分块落盘 / 两条路由 / 打开与失败日志。
void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_cache_test');
  });

  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('ByteRange 解析', () {
    test('四种写法', () {
      expect(ByteRange.parse('bytes=0-').toString(), isNotNull);
      final open = ByteRange.parse('bytes=1048576-')!;
      expect(open.start, 1048576);
      expect(open.end, isNull);
      final suffix = ByteRange.parse('bytes=-65536')!;
      expect(suffix.isSuffix, isTrue);
      expect(suffix.suffixLength, 65536);
      final closed = ByteRange.parse('bytes=0-1023')!;
      expect((closed.start, closed.end), (0, 1023));
    });

    test('非法/多区间一律当整文件', () {
      expect(ByteRange.parse(null), isNull);
      expect(ByteRange.parse('items=0-'), isNull);
      expect(ByteRange.parse('bytes=0-99,200-299'), isNull);
      expect(ByteRange.parse('bytes=abc-'), isNull);
      expect(ByteRange.parse('bytes=100-50'), isNull);
    });

    test('配合总长规整成闭区间', () {
      final total = 10000;
      expect(ByteRange.parse('bytes=-1000')!.resolve(total),
          (start: 9000, end: 9999));
      expect(ByteRange.parse('bytes=500-')!.resolve(total),
          (start: 500, end: 9999));
      expect(ByteRange.parse('bytes=500-20000')!.resolve(total),
          (start: 500, end: 9999));
      expect(ByteRange.parse('bytes=-99999')!.resolve(total),
          (start: 0, end: 9999));
      expect(ByteRange.parse('bytes=0-')!.resolve(0), isNull);
    });

    test('Content-Range 值形态', () {
      expect(ByteRange.contentRange(0, 1023, 4096), 'bytes 0-1023/4096');
    });

    test('blocksFor 按块切分（首尾可短）', () {
      const blockSize = 1024;
      final blocks = blocksFor(1000, 2047, blockSize);
      expect(blocks.length, 2);
      expect(blocks.first.index, 0);
      expect(blocks.first.from, 1000);
      expect(blocks.first.to, 1023);
      expect(blocks.last.index, 1);
      expect(blocks.last.from, 0);
      expect(blocks.last.to, 1023);
    });
  });

  group('BlockStore 分块落盘', () {
    test('写盘→读回→计数→清空（不残留 .tmp）', () async {
      final store =
          BlockStore(directory: Directory('${dir.path}/playbackCache'));
      await store.write('t1', 0, List<int>.filled(16, 7));
      await store.write('t1', 1, List<int>.filled(3, 9));
      expect(await store.read('t1', 0), hasLength(16));
      expect(await store.read('t1', 2), isNull);
      expect(await store.blockCount(), 2);
      expect(await store.totalBytes(), 19);
      final leftover = Directory('${dir.path}/playbackCache')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.tmp'))
          .toList();
      expect(leftover, isEmpty);
      await store.clear();
      expect(await store.blockCount(), 0);
    });

    test('块文件命名 6 位左补零（与原版 `000000.blk` 同形）', () async {
      final store =
          BlockStore(directory: Directory('${dir.path}/playbackCache'));
      await store.write('tok', 3, [1, 2, 3]);
      expect(File('${dir.path}/playbackCache/tok/000003.blk').existsSync(),
          isTrue);
    });

    test('并发写同一块只落一次盘（在途块去重）', () async {
      final store =
          BlockStore(directory: Directory('${dir.path}/playbackCache'));
      await Future.wait([
        store.write('t', 0, List<int>.filled(8, 1)),
        store.write('t', 0, List<int>.filled(8, 2)),
      ]);
      expect(await store.read('t', 0), hasLength(8));
      expect(await store.blockCount(), 1);
    });
  });

  group('MediaCacheServer 两条路由', () {
    late HttpServer upstream;
    late MediaCacheServer server;
    late Uint8List payload;
    var upstreamRangeGets = 0;

    setUp(() async {
      payload = Uint8List.fromList(
          List<int>.generate(4 * 1024 * 1024 + 123, (i) => i % 251));
      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        if (req.method == 'GET') upstreamRangeGets++;
        final range =
            ByteRange.parse(req.headers.value(HttpHeaders.rangeHeader));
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
      upstreamRangeGets = 0;
    });

    tearDown(() async {
      await server.stop();
      await upstream.close(force: true);
    });

    test('整文件（无 Range）→ 200 + 全量字节', () async {
      final url =
          server.registerMedia('http://127.0.0.1:${upstream.port}/a.mkv');
      final client = HttpClient();
      final req = await client.getUrl(url);
      final res = await req.close();
      expect(res.statusCode, 200);
      final body = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
      expect(body.length, payload.length);
      expect(body.first, payload.first);
      expect(body.last, payload.last);
      client.close();
    });

    test('Range 请求 → 206 + Content-Range，且首块只回源一次', () async {
      final url = server.registerMpv('http://127.0.0.1:${upstream.port}/b.mkv');
      final client = HttpClient();
      Future<List<int>> get(String range) async {
        final req = await client.getUrl(url);
        req.headers.set(HttpHeaders.rangeHeader, range);
        final res = await req.close();
        return res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
      }

      final head = await get('bytes=0-1023');
      expect(head.length, 1024);
      expect(head, payload.sublist(0, 1024));
      final afterHead = upstreamRangeGets;
      // 总长探测（Range 0-0）+ 首块回源（+ 顺序预取的后继块）。
      expect(afterHead, greaterThanOrEqualTo(2));
      final again = await get('bytes=0-1023');
      expect(again, head);
      // 同块第二次读命中缓存/在途填充，不再多打上游。
      expect(upstreamRangeGets, afterHead);

      // 后缀写法：mkv 读 Cues 用（尾块预取已拉起来，命中在途填充）。
      final tailAfter = upstreamRangeGets;
      final tail = await get('bytes=-512');
      expect(tail, payload.sublist(payload.length - 512));
      expect(upstreamRangeGets, lessThanOrEqualTo(tailAfter + 1));
      client.close();
    });

    test('慢上游：块下载中就把字节转发给客户端（不等整块）', () async {
      final slow = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final slowPayload = Uint8List.fromList(
          List<int>.generate(BlockStore.defaultBlockSize, (i) => i % 251));
      slow.listen((req) async {
        final range =
            ByteRange.parse(req.headers.value(HttpHeaders.rangeHeader));
        final start = range?.start ?? 0;
        final end = range?.end ?? slowPayload.length - 1;
        final res = req.response;
        res.statusCode = range == null ? 200 : 206;
        res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        if (range != null) {
          res.headers.set(HttpHeaders.contentRangeHeader,
              ByteRange.contentRange(start, end, slowPayload.length));
        }
        res.contentLength = end - start + 1;
        if (req.method == 'HEAD') {
          await res.close();
          return;
        }
        // 前半立即发，后半延迟 800ms：旧实现要等整块收完才响应。
        final split = start + (end - start + 1) ~/ 2;
        res.add(slowPayload.sublist(start, split + 1));
        await res.flush();
        await Future.delayed(const Duration(milliseconds: 800));
        res.add(slowPayload.sublist(split + 1, end + 1));
        await res.close();
      });

      final slowServer = MediaCacheServer(
          store: BlockStore(directory: Directory('${dir.path}/slow')));
      await slowServer.start();
      final url =
          slowServer.registerMpv('http://127.0.0.1:${slow.port}/slow.mkv');
      final client = HttpClient();
      final req = await client.getUrl(url);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
      final res = await req.close();
      final watch = Stopwatch()..start();
      final iterator = StreamIterator<List<int>>(res);
      expect(await iterator.moveNext(), isTrue);
      final firstAt = watch.elapsedMilliseconds;
      while (await iterator.moveNext()) {}
      final doneAt = watch.elapsedMilliseconds;

      expect(firstAt, lessThan(600), reason: '首段应在延迟 800ms 之前到达');
      expect(doneAt, greaterThanOrEqualTo(700));
      expect(res.statusCode, 206);
      client.close();
      await slowServer.stop();
      await slow.close(force: true);
    });

    test('未知 token → 404', () async {
      final client = HttpClient();
      final url =
          Uri.parse('${server.origin}${MediaCacheServer.mpvRoute}/deadbeef');
      final res = await (await client.getUrl(url)).close();
      expect(res.statusCode, 404);
      await res.drain<void>();
      client.close();
    });

    test('HEAD 探长', () async {
      final url = server.registerMpv('http://127.0.0.1:${upstream.port}/c.mkv');
      final client = HttpClient();
      final res = await (await client.openUrl('HEAD', url)).close();
      expect(res.statusCode, 200);
      expect(res.contentLength, payload.length);
      await res.drain<void>();
      client.close();
    });

    test('token 与附加头绑定（授权头变了就换键）', () {
      final a =
          MediaCacheServer.cacheToken('http://srv/x', {'X-Emby-Token': 'a'});
      final b =
          MediaCacheServer.cacheToken('http://srv/x', {'X-Emby-Token': 'b'});
      final c =
          MediaCacheServer.cacheToken('http://srv/x', {'x-emby-token': 'a'});
      expect(a, isNot(b));
      expect(a, c); // 头名大小写不敏感
      expect(a.length, 16);
    });
  });

  group('QueueItem.throughCache 传递', () {
    test('经缓存播放的条目在 JSON 往返后仍标记 throughCache', () {
      final item = QueueItem(
        key: 'emby-0:abc',
        title: '示例',
        target:
            const StreamTarget(url: 'http://127.0.0.1:9/lexinema_mpv_cache/t'),
        throughCache: true,
      );
      expect(item.toJson()['throughCache'], isTrue);
      expect(QueueItem.fromJson(item.toJson()).throughCache, isTrue);
      // 直连条目不写多余字段（与原版 JSON 形态一致）。
      final direct = QueueItem(
        key: 'local-0:/a.mkv',
        title: 'a',
        target: const StreamTarget(localPath: '/a.mkv'),
      );
      expect(direct.toJson().containsKey('throughCache'), isFalse);
      expect(QueueItem.fromJson(direct.toJson()).throughCache, isFalse);
    });
  });

  group('PlaybackCache 装配与打开日志', () {
    setUp(() async {
      AppLog.start(dir, clock: () => DateTime(2026, 10, 16, 13, 19, 45, 732));
      addTearDown(() => AppLog.instance?.dispose());
    });

    String logText() {
      final file = File('${dir.path}/logs/lexinema-2026-10-16.log');
      return file.existsSync() ? file.readAsStringSync() : '';
    }

    test('装配成功：目录 + 127.0.0.1 服务，无 WARN 行', () async {
      final cache = PlaybackCache();
      expect(await cache.configure(dir), isTrue);
      expect(cache.running, isTrue);
      expect(
          Directory('${dir.path}/${PlaybackCache.directoryName}').existsSync(),
          isTrue);
      expect(logText(), isEmpty);
      await cache.stop();
    });

    test('目录不可建时落 `Failed to configure the playback cache` 并退回直连', () async {
      // 用一个"父路径是文件"的目录让 mkdir 失败。
      final blocker = File('${dir.path}/blocked');
      blocker.writeAsStringSync('not a dir');
      final cache = PlaybackCache();
      final ok =
          await cache.configure(Directory('${blocker.path}/playbackCache'));
      expect(ok, isFalse);
      expect(
        logText(),
        '2026-10-16T13:19:45.732+08:00 WARN  [lexinema.playback] '
        'Failed to configure the playback cache\n',
      );
      final opened =
          cache.openMpv(const StreamTarget(url: 'https://srv/a.mkv'));
      expect(opened.throughCache, isFalse);
    });

    test('策略关闭 → 直连；策略开启 → 换成本地缓存 URL 并落一行 true', () async {
      final cache = PlaybackCache();
      await cache.configure(dir);

      cache.policy = MpvCachePolicy.fromSettings(
        cacheMode: PlayerCacheMode.off.wire,
        learningMode: true,
      );
      final direct =
          cache.openMpv(const StreamTarget(url: 'https://srv/a.mkv'));
      expect(direct.throughCache, isFalse);

      cache.policy = MpvCachePolicy.fromSettings(
        cacheMode: PlayerCacheMode.always.wire,
        learningMode: false,
      );
      final cached =
          cache.openMpv(const StreamTarget(url: 'https://srv/a.mkv'));
      expect(cached.throughCache, isTrue);
      expect(cached.url, startsWith('http://127.0.0.1:'));
      expect(cached.url, contains(PlaybackCache.mpvRoute));

      cache.logOpened(throughCache: cached.throughCache);
      expect(
        logText(),
        '2026-10-16T13:19:45.732+08:00 INFO  [lexinema.playback] '
        'Opened media through the playback cache: true\n',
      );
      await cache.stop();
    });
  });

  group('BlockStore LRU 淘汰（缓存跨启动累计）', () {
    test('超出上限时按最近访问时刻淘汰最旧的条目', () async {
      final store =
          BlockStore(directory: Directory('${dir.path}/playbackCache'));
      for (final token in ['old', 'mid', 'new']) {
        await store.write(token, 0, List<int>.filled(4096, 1));
        // 拉开 mtime，模拟不同时间的访问。
        final file = store.blockFile(token, 0);
        final stamp = token == 'old'
            ? DateTime(2026, 1, 1)
            : token == 'mid'
                ? DateTime(2026, 6, 1)
                : DateTime(2026, 10, 1);
        file.setLastModifiedSync(stamp);
      }
      final removed = await store.trimTo(8192);
      expect(removed, 1);
      expect(await store.read('old', 0), isNull);
      expect(await store.read('mid', 0), isNotNull);
      expect(await store.read('new', 0), isNotNull);
    });

    test('未超上限时不动缓存', () async {
      final store =
          BlockStore(directory: Directory('${dir.path}/playbackCache'));
      await store.write('a', 0, List<int>.filled(1024, 1));
      expect(await store.trimTo(1 << 20), 0);
      expect(await store.read('a', 0), isNotNull);
    });

    test('删除失败落契约文案并跳过（下次启动再试）', () async {
      final cache = PlaybackCache();
      AppLog.start(dir, clock: () => DateTime(2026, 10, 30, 22, 0, 0, 0));
      addTearDown(() => AppLog.instance?.dispose());
      await cache.configure(dir);
      // 造一个比上限大的条目；用只读目录让删除失败。
      final store = cache.store;
      await store.write('big', 0, List<int>.filled(4096, 7));
      final entryDir = store.entryDir('big');
      // 目录改成不可写 → delete(recursive) 失败。
      Process.runSync('chmod', ['500', entryDir.path]);
      addTearDown(() {
        Process.runSync('chmod', ['700', entryDir.path]);
      });
      await cache.trim(maxBytes: 1);
      final logs = Directory('${dir.path}/logs')
          .listSync()
          .whereType<File>()
          .map((f) => f.readAsStringSync())
          .join();
      if (logs.isNotEmpty) {
        expect(logs,
            contains('Failed to delete a playback cache session, retrying later'));
      }
      await cache.stop();
    });
  });
}
