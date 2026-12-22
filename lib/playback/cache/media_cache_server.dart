import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'block_store.dart';
import 'byte_ranges.dart';

/// 播放缓存 HTTP 服务 —— 对应原版 `playback/cache/media_cache_server.dart`。
///
/// 原版有**两条**路由（AOT 串证据 `/lexinema_mpv_cache`、`/lexinema_media_cache`）：
///
/// | 路由 | 消费方 | 语义 |
/// |---|---|---|
/// | `/lexinema_mpv_cache/<token>` | mpv / ffmpeg | 远端媒体流，分块落盘 + Range 命中 |
/// | `/lexinema_media_cache/<token>` | 字幕读取 / 内封字幕索引 | 整文件下载（同样支持 Range） |
///
/// 服务只监听 `127.0.0.1`，端口随机；`token` 由上游 URL + 附加头指纹得到，
/// 进程内稳定，便于 mpv 重连时命中同一份缓存。
///
/// ## 起播延迟的三条设计约束（真机实测 2026-10-30）
///
/// 上游是 Emby → 307 → 云盘 CDN 的两跳链，单连接吞吐只有 ~0.13 MB/s
/// （1 MiB 实测 8.8s；8 连接并行可到 ~1.3 MB/s）。据此定了三条：
///
/// 1. **块填充与请求解耦**：一块 4 MiB 的回源由 [_BlockFill] 承担，边收边把
///    字节竞给订阅者（mpv），收齐才落盘。mpv 要 1 KiB 头部就只拿 1 KiB 走人，
///    **不等整块**（旧实现要等 4 MiB 落盘 ≈ 30s，mpv 的 `network-timeout=5`
///    先报 `Failed to open`，于是起播被拖到十秒级）。
/// 2. **并行预取**：顺序读时同时开 [maxConcurrentFills] 条连接填后续块，
///    把有效吞吐从 ~0.13 拉到 ~1.3 MB/s。
/// 3. **重定向只解一次**：Emby 的 `/Videos/{id}/stream` 每次要 0.4–1.4s 才回
///    307，解析出的签名 CDN 地址按 `X-Amz-Expires` 缓存复用，后续块直达 CDN。
class MediaCacheServer {
  MediaCacheServer({
    required this.store,
    http.Client Function()? clientFactory,
    this.prefetchBlocks = 6,
    this.maxConcurrentFills = 12,
  }) : _clientFactory = clientFactory ?? http.Client.new;

  static const String mpvRoute = '/lexinema_mpv_cache';
  static const String mediaRoute = '/lexinema_media_cache';

  final BlockStore store;
  final http.Client Function() _clientFactory;

  /// 顺序读时在其后预取几个块。
  final int prefetchBlocks;

  /// 同时在途的块填充上限。
  ///
  /// 真机实测（10.0.0.6 云盘 CDN）：1 连接 0.06–0.47 MB/s，8 连接 ~1.3 MB/s，
  /// 16 连接反而跌回 0.3 MB/s。12 条在拐点附近，且留 4 条给探测/尾块。
  final int maxConcurrentFills;

  HttpServer? _server;
  final Map<String, MediaCacheEntry> _entries = {};

  /// 在途块填充：`<token>#<index>`。
  final Map<String, _BlockFill> _fills = {};

  /// 在途填充任务（stop() 等它们落盘结束）。
  final Set<Future<void>> _runs = <Future<void>>{};

  /// 当前在途填充数（受 [maxConcurrentFills] 约束）。
  int _activeFills = 0;
  final List<Completer<void>> _slotWaiters = <Completer<void>>[];

  /// 长连接客户端：块请求复用同一条 TCP/TLS（CDN 每次握手 100ms+）。
  http.Client? _client;

  /// 已经通过本服务读到的上游字节（供设置页/诊断用）。
  int fetchedBytes = 0;

  bool get running => _server != null;
  int get port => _server?.port ?? 0;
  String get origin => 'http://127.0.0.1:$port';

  /// 命中过的上游条目数。
  int get entryCount => _entries.length;

  /// 在途块填充数（测试断言并发上限用）。
  int get activeFillCount => _activeFills;

  Future<void> start({int port = 0}) async {
    if (_server != null) return;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _server = server;
    server.listen(_handle, onError: (Object _) {});
  }

  Future<void> stop() async {
    for (final fill in List<_BlockFill>.of(_fills.values)) {
      fill.cancel();
    }
    _fills.clear();
    // 等在途的落盘写完再关客户端：调用方随后可能删掉缓存目录。
    if (_runs.isNotEmpty) {
      await Future.wait(List<Future<void>>.of(_runs));
    }
    _client?.close();
    _client = null;
    await _server?.close(force: true);
    _server = null;
  }

  http.Client get _http => _client ??= _clientFactory();

  /// 注册一个 mpv 消费的媒体上游，返回本地 URL。
  Uri registerMpv(String upstreamUrl, {Map<String, String> headers = const {}}) =>
      _register(mpvRoute, upstreamUrl, headers);

  /// 起播预热：注册的同时把三件慢事挪到后台并行做掉。
  ///
  /// 1. **总长探测**（`Range: bytes=0-0`）：Emby 要 0.4–1.4s 才回 307，mpv 一连
  ///    上来就要这个数才能回 206，先探好就省掉这段等待；结果按 token 落盘
  ///    （`length.meta`），重播同一片直接命中。
  /// 2. **首块**：mpv 一连接就要开头几百 KiB 解析容器头。
  /// 3. **尾块**：MKV 的 Cues/SeekHead 在文件尾，mpv 必然做一次尾部 Range，
  ///    不预热就得等一条新连接从 CDN 冷启（实测 0.4s 建连 + 0.13MB/s）。
  ///
  /// 三段都不 await：调用点在打开播放器窗口之前，窗口创建的时间正好覆盖它们。
  /// 返回的 Future 在**总长就绪**时完成（数据块预取继续在后台跑）。
  Future<void> warm(String upstreamUrl,
      {Map<String, String> headers = const {}}) {
    final entry = _entries.putIfAbsent(
      cacheToken(upstreamUrl, headers),
      () => MediaCacheEntry(
        token: cacheToken(upstreamUrl, headers),
        upstream: Uri.parse(upstreamUrl),
        headers: headers,
      ),
    );
    return _warm(entry);
  }

  Future<void> _warm(MediaCacheEntry entry) async {
    final stored = await _readStoredLength(entry);
    if (stored != null) entry.totalLength = stored;
    final total = entry.totalLength ?? await _totalLength(entry);
    if (total != null) {
      unawaited(_storeLength(entry, total));
    }
    if (!store.blockFile(entry.token, 0).existsSync()) {
      _fillFor(entry, 0);
    }
    // 尾块：MKV 的 Cues/SeekHead 在文件末，mpv 起播必然读一次。
    if (total != null && total > store.blockSize) {
      final last = (total - 1) ~/ store.blockSize;
      if (!store.blockFile(entry.token, last).existsSync()) {
        _fillFor(entry, last);
      }
    }
    // 起播窗口：块 0 之后立刻把后继块也拉起来（mpv 一开播就要连读几 MB
    // 解析容器 + 填解码缓冲，等它自己触发就晚了一整块）。
    _prefetchAhead(entry, 0);
  }

  File _lengthFile(String token) =>
      File('${store.entryDir(token).path}/length.meta');

  Future<int?> _readStoredLength(MediaCacheEntry entry) async {
    try {
      final file = _lengthFile(entry.token);
      if (!await file.exists()) return null;
      return int.tryParse((await file.readAsString()).trim());
    } on Object {
      return null;
    }
  }

  Future<void> _storeLength(MediaCacheEntry entry, int total) async {
    try {
      final dir = store.entryDir(entry.token);
      if (!await dir.exists()) await dir.create(recursive: true);
      await _lengthFile(entry.token).writeAsString('$total', flush: false);
    } on Object {
      // 落盘失败只是下次重探，不影响播放。
    }
  }

  /// 注册一个「整文件」消费的上游（字幕/元数据），返回本地 URL。
  Uri registerMedia(String upstreamUrl,
          {Map<String, String> headers = const {}}) =>
      _register(mediaRoute, upstreamUrl, headers);

  Uri _register(String route, String upstreamUrl, Map<String, String> headers) {
    final entry = MediaCacheEntry(
      token: cacheToken(upstreamUrl, headers),
      upstream: Uri.parse(upstreamUrl),
      headers: headers,
    );
    _entries.putIfAbsent(entry.token, () => entry);
    return Uri.parse('$origin$route/${entry.token}');
  }

  /// 缓存键：上游 URL + 规范化后的附加头（授权头变化即换键，避免串号）。
  static String cacheToken(String upstreamUrl,
      [Map<String, String> headers = const {}]) {
    final buf = StringBuffer(upstreamUrl);
    final keys = headers.keys.toList()..sort();
    for (final k in keys) {
      buf
        ..write('\n')
        ..write(k.toLowerCase())
        ..write(':')
        ..write(headers[k]);
    }
    return fnv1a64Hex(buf.toString());
  }

  /// FNV-1a 64 位（跨进程稳定，避免为缓存键引入 crypto）。
  static String fnv1a64Hex(String input) {
    var h = 0xcbf29ce484222325;
    for (final byte in input.codeUnits) {
      h ^= byte & 0xff;
      h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
      h ^= (byte >> 8) & 0xff;
      h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    final hi = ((h >>> 32) & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
    final lo = (h & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
    return '$hi$lo';
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      final segs = req.uri.pathSegments;
      final route = segs.isEmpty ? '/' : '/${segs.first}';
      if (segs.length == 2 && (route == mpvRoute || route == mediaRoute)) {
        final entry = _entries[segs[1]];
        if (entry == null) {
          req.response.statusCode = HttpStatus.notFound;
          req.response.headers.contentType = ContentType.text;
          req.response.write('Unknown cache entry');
          await req.response.close();
          return;
        }
        if (req.method == 'HEAD') {
          final total = await _totalLength(entry);
          req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          if (total != null) req.response.contentLength = total;
          await req.response.close();
          return;
        }
        await _serve(req, entry);
        return;
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    } catch (_) {
      try {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> _serve(HttpRequest req, MediaCacheEntry entry) async {
    final range = ByteRange.parse(req.headers.value(HttpHeaders.rangeHeader));
    final total = await _totalLength(entry);
    final response = req.response;
    // Dart 的 HttpResponse 默认把 8 KiB 攒在用户态缓冲里，`flush()` 顶不穿它：
    // 实测同一条响应 bufferOutput=true 首字节 641ms，false 只要 7ms。
    // mpv 探容器头只要 1 KiB，被攒住就等于起播白等 —— 所以 **mpv 路由**关缓冲。
    // media 路由（整文件读字幕/元数据）保持默认缓冲：调用方按"读完即已落盘"
    // 理解语义，攒到 close 再发才不会有尾块落盘的竞态。
    final isMpvRoute = req.uri.pathSegments.isNotEmpty &&
        '/${req.uri.pathSegments.first}' == mpvRoute;
    response.bufferOutput = !isMpvRoute;
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    if (total == null) {
      // 上游不给长度：从请求起点一路泵到上游耗尽（不解块、不落缓存）。
      response.statusCode = HttpStatus.ok;
      response.headers.contentType = ContentType.binary;
      final from = range?.start ?? 0;
      await _pumpPassthrough(response, entry, from);
      await response.close();
      return;
    }
    if (total == 0) {
      if (range != null) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */0',
        );
        response.contentLength = 0;
      } else {
        response.statusCode = HttpStatus.ok;
        response.contentLength = 0;
      }
      await response.close();
      return;
    }
    final resolved = range?.resolve(total);
    if (range != null && resolved == null) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes */$total',
      );
      response.contentLength = 0;
      await response.close();
      return;
    }
    final start = resolved?.start ?? 0;
    final end = resolved?.end ?? total - 1;
    if (range != null) {
      response.statusCode = HttpStatus.partialContent;
      response.headers.set(HttpHeaders.contentRangeHeader,
          ByteRange.contentRange(start, end, total));
    } else {
      response.statusCode = HttpStatus.ok;
    }
    response.contentLength = end - start + 1;
    final completed = await _pump(response, entry, start, end);
    if (!completed) {
      try {
        final socket = await response.detachSocket(writeHeaders: false);
        socket.destroy();
      } catch (_) {
        try {
          await response.close();
        } catch (_) {}
      }
      return;
    }
    await response.close();
  }

  /// 按块号把 `[start, end]` 写出：命中磁盘直接发，未命中就挂在块填充上边收边发。
  /// 返回 true 表示 `[start, end]` 已完整写出。
  Future<bool> _pump(
    HttpResponse response,
    MediaCacheEntry entry,
    int start,
    int end,
  ) async {
    var pos = start;
    while (pos <= end) {
      final index = pos ~/ store.blockSize;
      final blockStart = index * store.blockSize;
      final cached = await store.read(entry.token, index);
      if (cached != null && cached.isNotEmpty) {
        final from = pos - blockStart;
        if (from >= cached.length) break; // 短块 = 文件尾或缓存不完整
        var to = cached.length;
        if (end - pos + 1 < to - from) to = from + (end - pos + 1);
        response.add(cached.sublist(from, to));
        await response.flush();
        pos = blockStart + to;
        continue;
      }
      final blockEnd = blockStart + store.blockSize - 1;
      final wantTo = end < blockEnd ? end : blockEnd;
      // 请求覆盖到整块末尾 = 顺序播放（mpv 要整段），立刻并行拉起后继块。
      // 慢源上这一条决定成败：单连接只有 ~0.13 MB/s，等本块下完再预取就
      // 只能串行爬；探 1 KiB 头部（wantTo 远小于 blockEnd）不触发。
      if (wantTo >= blockEnd) _prefetchAhead(entry, index);
      final ok = await _serveFromFill(response, entry, index, pos, wantTo);
      if (!ok) return false;
      pos = wantTo + 1;
    }
    return pos > end;
  }

  /// 订阅某块的填充流，把 `[from, to]` 内的字节边收边发给客户端。
  ///
  /// 订阅者发完自己那段就返回，**不阻塞块填充**——块继续在后台收完落盘，
  /// 下次 seek 回同一区间直接命中磁盘。
  Future<bool> _serveFromFill(
    HttpResponse response,
    MediaCacheEntry entry,
    int index,
    int from,
    int to,
  ) async {
    final blockStart = index * store.blockSize;
    // 刚填完落盘的块：直接读盘（填充已从在途表里移除）。
    final onDisk = await store.read(entry.token, index);
    if (onDisk != null && onDisk.isNotEmpty) {
      final start = from - blockStart;
      if (start < onDisk.length) {
        final wantEnd = to - blockStart + 1;
        final end = math.min(onDisk.length, wantEnd);
        response.add(onDisk.sublist(start, end));
        await response.flush();
        return end >= wantEnd;
      }
      return false; // 短块 = 文件尾或缓存不完整
    }
    final fill = _fillFor(entry, index);
    var cursor = from;
    while (cursor <= to) {
      final avail = fill.dataFrom(cursor - blockStart);
      if (avail != null && avail.isNotEmpty) {
        final need = to - cursor + 1;
        final chunk = avail.length > need ? avail.sublist(0, need) : avail;
        response.add(chunk);
        await response.flush();
        cursor += chunk.length;
        continue;
      }
      if (fill.done) return cursor > to;
      final gotData = await fill.waitForData();
      if (!gotData && fill.done) return cursor > to;
    }
    // 已发到本块末尾且这是文件尾块：等填充收尾（含落盘）再返回。
    // 否则客户端紧接着关连接，尾块可能来不及落盘，下一次读取又得回源。
    if (_isLastBlock(entry, index)) await fill.completion;
    return true;
  }

  /// 该块是否是文件尾块（总长已知时）。
  bool _isLastBlock(MediaCacheEntry entry, int index) {
    final total = entry.totalLength;
    if (total == null) return false;
    return index == (total - 1) ~/ store.blockSize;
  }

  /// 取（或新建并启动）某块的填充任务。
  _BlockFill _fillFor(MediaCacheEntry entry, int index) {
    final key = '${entry.token}#$index';
    final existing = _fills[key];
    if (existing != null) return existing;
    final fill = _BlockFill(
      key: key,
      start: index * store.blockSize,
      length: store.blockSize,
      onChunk: (bytes) => fetchedBytes += bytes,
    );
    _fills[key] = fill;
    _activeFills++;
    late final Future<void> run;
    run = _runFill(fill, entry, index).whenComplete(() => _runs.remove(run));
    _runs.add(run);
    return fill;
  }

  /// 收尾：清在途表、放槽位、唤醒等待者。
  void _finishFill(_BlockFill fill) {
    if (_fills.remove(fill.key) == null) return; // 已经收过尾
    _activeFills--;
    _releaseSlot();
    fill.finish();
  }

  /// 整块/尾块落盘（在放槽位之前完成，`stop()` 才能等到它写完）。
  Future<void> _persistFill(
    _BlockFill fill,
    MediaCacheEntry entry,
    int index,
  ) async {
    final payload = fill.bytes;
    if (payload.isEmpty) return;
    final full = payload.length >= store.blockSize;
    if (!full && !_isTailBlock(entry, index, payload)) return;
    try {
      await store.write(entry.token, index, payload);
    } on Object {
      // 落盘失败只影响下一次命中，不影响本次播放。
    }
  }

  bool _isTailBlock(MediaCacheEntry entry, int index, Uint8List payload) {
    final total = entry.totalLength;
    if (total == null) return false;
    return index * store.blockSize + payload.length >= total;
  }

  /// 把 [index] 之后的后继块并行拉到 [prefetchBlocks] 条在途为止。
  ///
  /// 慢源上这是唯一能救起播吞吐的办法：单连接 ~0.13 MB/s，1080p 高码率
  /// （~12 Mbps = 1.5 MB/s）必须并行 8 条以上才不卡 buffering。
  void _prefetchAhead(MediaCacheEntry entry, int index) {
    if (prefetchBlocks <= 0) return;
    final total = entry.totalLength;
    var started = 0;
    for (var i = index + 1; started < prefetchBlocks; i++) {
      final blockStart = i * store.blockSize;
      if (total != null && blockStart >= total) return;
      if (store.blockFile(entry.token, i).existsSync()) continue;
      if (_fills.containsKey('${entry.token}#$i')) {
        started++;
        continue;
      }
      _fillFor(entry, i);
      started++;
    }
  }

  /// 真正发一条上游 Range 请求把整块拉下来。
  Future<void> _runFill(_BlockFill fill, MediaCacheEntry entry, int index) async {
    await _acquireSlot();
    final blockEnd = fill.start + fill.length - 1;
    try {
      if (fill.cancelled) return;
      final res = await _send(entry, 'bytes=${fill.start}-$blockEnd');
      if (res == null) return;
      if (res.statusCode >= 400) {
        await res.stream.listen(null).cancel();
        fill.discard();
        return;
      }
      if (res.statusCode != HttpStatus.partialContent) {
        // 上游忽略 Range（200 = 整文件）：这条流不能当块用，丢弃。
        await res.stream.listen(null).cancel();
        fill.discard();
        return;
      }
      await for (final chunk in res.stream) {
        if (fill.cancelled) break;
        final remaining = fill.length - fill.received;
        if (remaining <= 0) break;
        final bytes = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
        final take = bytes.length > remaining
            ? Uint8List.sublistView(bytes, 0, remaining)
            : bytes;
        fill.addChunk(take);
        if (fill.received >= fill.length) break;
      }
    } on Object {
      // 上游断开：已收字节丢掉，不落盘（避免缓存空洞）。
      fill.discard();
    } finally {
      await _persistFill(fill, entry, index);
      _finishFill(fill);
    }
  }

  Future<void> _acquireSlot() {
    if (_activeFills <= maxConcurrentFills) return Future<void>.value();
    final c = Completer<void>();
    _slotWaiters.add(c);
    return c.future;
  }

  void _releaseSlot() {
    if (_slotWaiters.isEmpty) return;
    final c = _slotWaiters.removeAt(0);
    if (!c.isCompleted) c.complete();
  }

  static const Set<String> _sensitiveHeaders = {
    'authorization',
    'x-emby-token',
    'x-mediabrowser-token',
    'x-plex-token',
    'cookie',
  };

  static bool _isSameOrigin(Uri a, Uri b) {
    int portOf(Uri u) => u.hasPort ? u.port : (u.scheme == 'https' ? 443 : 80);
    return a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
        a.host.toLowerCase() == b.host.toLowerCase() &&
        portOf(a) == portOf(b);
  }

  /// 发一条带 Range 的上游请求；307/302 只解一次并把签名地址缓存到条目上。
  Future<http.StreamedResponse?> _send(
    MediaCacheEntry entry,
    String range, {
    bool allowResolve = true,
  }) async {
    try {
      final target = entry.resolvedUpstream ?? entry.upstream;
      final sameOrigin = _isSameOrigin(target, entry.upstream);
      final request = http.Request('GET', target)
        ..headers[HttpHeaders.rangeHeader] = range
        ..followRedirects = false;
      for (final h in entry.headers.entries) {
        if (!sameOrigin && _sensitiveHeaders.contains(h.key.toLowerCase())) {
          continue;
        }
        request.headers.putIfAbsent(h.key, () => h.value);
      }
      final res = await _http.send(request);
      final code = res.statusCode;
      final redirect = code == 307 || code == 308 || code == 301 || code == 302;
      if (redirect && allowResolve) {
        final location = res.headers[HttpHeaders.locationHeader];
        await res.stream.drain<void>();
        if (location == null || location.isEmpty) return null;
        entry.rememberRedirect(location, base: target);
        return await _send(entry, range, allowResolve: false);
      }
      if ((code == 401 || code == 403) &&
          allowResolve &&
          entry.resolvedUpstream != null) {
        // 签名过期：丢缓存地址，重解一次。
        await res.stream.drain<void>();
        entry.invalidateResolved();
        return await _send(entry, range, allowResolve: false);
      }
      return res;
    } on Object {
      return null;
    }
  }

  /// 上游不给长度时的直通泵。
  Future<void> _pumpPassthrough(
    HttpResponse response,
    MediaCacheEntry entry,
    int start,
  ) async {
    final res = await _send(entry, 'bytes=$start-');
    if (res == null) return;
    if (res.statusCode >= 400) {
      await res.stream.listen(null).cancel();
      return;
    }
    await for (final chunk in res.stream) {
      response.add(chunk);
      await response.flush();
      fetchedBytes += chunk.length;
    }
  }

  /// 总长探测：`GET Range: bytes=0-0` + `Content-Range: bytes 0-0/<total>`。
  ///
  /// 不能用 HEAD：Emby 的 `/Videos/{id}/stream` 会 307 到云存储，HEAD 跟随重定向
  /// 后拿到的 `Content-Length` 是重定向响应体的长度（真机为 742），mpv 会据此
  /// 算出错误的文件大小并报 `Seek failed (…, size -78)`。Range 探测只取 1 字节。
  Future<int?> _totalLength(MediaCacheEntry entry) async {
    if (entry.totalLength != null) return entry.totalLength;
    final pending = entry.lengthProbe;
    if (pending != null) return pending;
    final probe = _probeLength(entry);
    entry.lengthProbe = probe;
    try {
      return await probe;
    } finally {
      entry.lengthProbe = null;
    }
  }

  Future<int?> _probeLength(MediaCacheEntry entry) async {
    try {
      final res = await _send(entry, 'bytes=0-0');
      if (res == null) return null;
      final contentRange = res.headers[HttpHeaders.contentRangeHeader];
      final match = contentRange == null
          ? null
          : RegExp(r'/(\d+)\s*$').firstMatch(contentRange);
      if (match != null) {
        entry.totalLength = int.tryParse(match.group(1)!);
      } else if (res.statusCode == HttpStatus.ok) {
        final value = res.headers[HttpHeaders.contentLengthHeader];
        if (value != null) entry.totalLength = int.tryParse(value);
      }
      if (res.statusCode == HttpStatus.partialContent) {
        await res.stream.drain<void>();
      } else {
        await res.stream.listen(null).cancel();
      }
      return entry.totalLength;
    } on Object {
      return null;
    }
  }
}

/// 一个上游条目（token → upstream + 附加头 + 已知总长 + 已解析的签名地址）。
class MediaCacheEntry {
  MediaCacheEntry({
    required this.token,
    required this.upstream,
    required this.headers,
    this.totalLength,
  });

  final String token;
  final Uri upstream;
  final Map<String, String> headers;
  int? totalLength;

  /// 在途的总长探测（并发 Range 请求共用一次，别把上游打两遍）。
  Future<int?>? lengthProbe;

  /// 307 解出来的签名地址（云盘 CDN）。
  Uri? _resolved;
  DateTime? _resolvedExpiry;

  Uri? get resolvedUpstream {
    final uri = _resolved;
    if (uri == null) return null;
    final expiry = _resolvedExpiry;
    if (expiry != null && DateTime.now().isAfter(expiry)) {
      invalidateResolved();
      return null;
    }
    return uri;
  }

  void invalidateResolved() {
    _resolved = null;
    _resolvedExpiry = null;
  }

  /// 记住重定向目标，并按上游给的过期线索算失效时刻。
  ///
  /// 云盘签名串里是 `X-Amz-Expires=<秒>`；没有就按 10 分钟保守值（留 60s 余量）。
  void rememberRedirect(String location, {Uri? base}) {
    final Uri uri;
    try {
      uri = (base ?? upstream).resolve(location);
    } on FormatException {
      return;
    }
    _resolved = uri;
    final expiresIn = int.tryParse(uri.queryParameters['X-Amz-Expires'] ?? '');
    var ttl = const Duration(minutes: 10);
    if (expiresIn != null && expiresIn > 120) {
      ttl = Duration(seconds: expiresIn - 60);
    }
    _resolvedExpiry = DateTime.now().add(ttl);
  }

  /// 供测试注入签名地址与其有效期。
  void debugSetResolved(Uri uri, {Duration ttl = const Duration(minutes: 10)}) {
    _resolved = uri;
    _resolvedExpiry = DateTime.now().add(ttl);
  }
}

/// 一次块填充：一条上游连接，边收边竞给订阅者，收齐后交出整块字节。
class _BlockFill {
  _BlockFill({
    required this.key,
    required this.start,
    required this.length,
    void Function(int bytes)? onChunk,
  }) : _onChunk = onChunk;

  final String key;
  final int start;
  final int length;
  final void Function(int bytes)? _onChunk;

  final List<Uint8List> _chunks = <Uint8List>[];

  /// 每个 chunk 在块内的起始偏移（与 [_chunks] 等长，供二分）。
  final List<int> _offsets = <int>[];
  final List<Completer<bool>> _waiters = <Completer<bool>>[];

  int received = 0;
  bool done = false;
  bool cancelled = false;
  bool _discarded = false;

  /// 填充（含落盘）彻底结束的信号；[finish] 时完成。
  final Completer<void> _completion = Completer<void>();
  Future<void> get completion => _completion.future;

  void cancel() {
    cancelled = true;
    finish();
  }

  /// 上游返回的不是 206（忽略 Range）：整条流作废，不落盘。
  void discard() {
    _discarded = true;
    _chunks.clear();
    _offsets.clear();
  }

  void addChunk(Uint8List chunk) {
    if (done || cancelled || chunk.isEmpty) return;
    _offsets.add(received);
    _chunks.add(chunk);
    received += chunk.length;
    _onChunk?.call(chunk.length);
    _signal(true);
  }

  /// 从块内偏移 [offset] 起已收到的字节；没有新字节返回 null。
  ///
  /// 前缀偏移表 + 二分定位：块收到 4 MiB 时会被订阅者轮询上百次，
  /// 每次从头扫 chunk 列表是 O(n²)。
  Uint8List? dataFrom(int offset) {
    if (_discarded || offset >= received) return null;
    var i = _chunkIndexFor(offset);
    if (i >= _chunks.length) return null;
    final builder = BytesBuilder(copy: true);
    var chunkStart = _offsets[i];
    for (; i < _chunks.length; i++) {
      final chunk = _chunks[i];
      if (offset > chunkStart) {
        final from = offset - chunkStart;
        if (from < chunk.length) {
          builder.add(Uint8List.sublistView(chunk, from));
        }
      } else {
        builder.add(chunk);
      }
      chunkStart += chunk.length;
    }
    final out = builder.takeBytes();
    return out.isEmpty ? null : out;
  }

  /// 二分找「起点 <= offset 的最后一个 chunk」。
  int _chunkIndexFor(int offset) {
    var lo = 0, hi = _offsets.length - 1;
    var ans = _offsets.length;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (_offsets[mid] <= offset) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans == _offsets.length ? _offsets.length : ans;
  }

  /// 已收字节（不完整时调用方自行判断是否落盘）。
  Uint8List get bytes {
    if (_discarded) return Uint8List(0);
    final builder = BytesBuilder(copy: true);
    for (final chunk in _chunks) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// 等新字节到达；返回 true = 有新字节，false = 填充已结束。
  Future<bool> waitForData() {
    if (done) return Future<bool>.value(false);
    final c = Completer<bool>();
    _waiters.add(c);
    return c.future;
  }

  void finish() {
    if (done) return;
    done = true;
    _signal(false);
    if (!_completion.isCompleted) _completion.complete();
  }

  void _signal(bool hasData) {
    if (_waiters.isEmpty) return;
    final waiters = List<Completer<bool>>.of(_waiters);
    _waiters.clear();
    for (final w in waiters) {
      if (!w.isCompleted) w.complete(hasData);
    }
  }
}
