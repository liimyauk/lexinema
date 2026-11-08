import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'package:path/path.dart' as p;

import '../../models/app_settings.dart';
import '../../services/logging/app_log.dart';
import '../../sources/media_source.dart';
import '../mpv_cache.dart';
import 'block_store.dart';
import 'media_cache_server.dart';

/// 播放缓存门面 —— 对应原版 `playback/cache/playback_cache.dart`。
///
/// 职责：
/// 1. 装配 `BlockStore`（`<support>/playbackCache`）+ `MediaCacheServer`（127.0.0.1 随机端口）；
/// 2. 把 `StreamTarget` 换成 mpv 能直接消费的本地 URL（远端流 + 认证头 → `/lexinema_mpv_cache/<token>`）；
/// 3. 落观测面：`Opened media through the playback cache: <bool>`（INFO）与
///    `Failed to configure the playback cache`（WARN）。
///
/// 缓存目录名与路由名取自原版 AOT 串证据（`/lexinema_mpv_cache`、`/lexinema_media_cache`），
/// 目录本身按"应用数据目录下的播放缓存"处理（原版精确目录名未取证，见进度记录 D5 条目）。
class PlaybackCache {
  PlaybackCache({BlockStore? store, MediaCacheServer? server})
      : _store = store,
        _server = server;

  /// 原版证据里的两条路由前缀。
  static const String mpvRoute = MediaCacheServer.mpvRoute;
  static const String mediaRoute = MediaCacheServer.mediaRoute;

  /// 缓存目录名（`<support>/playbackCache`）。
  static const String directoryName = 'playbackCache';

  /// 磁盘上限。原版未取证具体数字（D5）；按"能装下 2 部 4K 或 6 部 1080p
  /// 的起播窗口 + 完整回看"取 32 GiB，超了按 LRU 淘汰最久未访问的条目。
  ///
  /// 这条路径的存在有直接证据：契约串
  /// `Failed to delete a playback cache session, retrying later: OS error`
  /// ——原版会删缓存会话，且删失败要留日志重试。
  static const int defaultMaxBytes = 32 * 1024 * 1024 * 1024;

  static const String subsystem = 'lexinema.playback';

  BlockStore? _store;
  MediaCacheServer? _server;

  BlockStore get store => _store!;
  MediaCacheServer get server => _server!;

  bool get running => _server?.running ?? false;
  String get origin => _server?.origin ?? '';

  MpvCachePolicy policy = const MpvCachePolicy(
      mode: PlayerCacheMode.followLearning, learningMode: false);

  /// 装配缓存层；目录建不出来时落 `Failed to configure the playback cache`
  /// 并保持 `running == false`（播放退回直连，不影响播放本身）。
  Future<bool> configure(Directory supportDir) async {
    if (running) return true;
    try {
      final dir = Directory(p.join(supportDir.path, directoryName));
      await dir.create(recursive: true);
      final store = _store ?? BlockStore(directory: dir);
      _store = store;
      final server = _server ?? MediaCacheServer(store: store);
      _server = server;
      await server.start();
      // 启动即做一次 LRU 淘汰：缓存跨启动累计，不裁会一路涨到磁盘满。
      unawaited(trim());
      return true;
    } on Object {
      AppLog.w(subsystem, playbackCacheConfigureFailedMessage);
      return false;
    }
  }

  Future<void> stop() async {
    await _server?.stop();
  }

  /// 打开一条媒体：返回 mpv 实际消费的 URL 与"是否经由缓存"。
  ///
  /// 不落日志，日志由调用方（播放器）在打开媒体后统一落一次，
  /// 保证与原版"一次播放一行"的观测语义一致。
  ({String url, bool throughCache}) openMpv(StreamTarget target) {
    final url = target.url ?? target.localPath ?? '';
    final cacheable = isCacheableTarget(
      localPath: target.localPath,
      url: target.url,
    );
    if (!cacheable || !running) return (url: url, throughCache: false);
    if (!policy.shouldCache(isRemote: true)) {
      return (url: url, throughCache: false);
    }
    final local = server.registerMpv(url, headers: target.headers);
    // 起播预热：mpv 连上来之前先把总长探测/首块/尾块/起播窗口并行拉起来。
    // 返回的 Future 让调用方（`makeQueueItem`）能等它就绪 —— 那是用户点了
    // 播放到播放器窗口出现的这段时间，正好拿来探长（Emby 的 307 要 0.4–1.4s）。
    _warmup = server.warm(url, headers: target.headers);
    return (url: local.toString(), throughCache: true);
  }

  /// 起播预热的握手 Future（`openMpv` 里发起）。
  ///
  /// 只等到**总长就绪**（内部在 `_warm` 里先做探长，再拉数据块），
  /// 数据块是 fire-and-forget。调用方 `await` 它即可让 mpv 一上来就有总长，
  /// 省掉 0.4–1.4s 的 307 往返。
  Future<void>? _warmup;

  /// 等起播预热的总长探测就绪（无预热时立即返回）。
  Future<void> get warmupReady => _warmup ?? Future<void>.value();

  /// 起播预热（见 [MediaCacheServer.warm]）：远端流在打开播放器之前先并行做掉
  /// 总长探测 + 首块 + 尾块，mpv 连上来时三件事都已经在途或已完成。
  void warm(StreamTarget target) {
    if (!running) return;
    final url = target.url;
    if (url == null || url.isEmpty) return;
    if (!isCacheableTarget(localPath: target.localPath, url: url)) return;
    if (!policy.shouldCache(isRemote: true)) return;
    server.warm(url, headers: target.headers);
  }

  /// 字幕/整文件读取走 `/lexinema_media_cache`（远端外挂字幕、内封字幕索引）。
  Uri mediaUrl(String url, {Map<String, String> headers = const {}}) =>
      server.registerMedia(url, headers: headers);

  /// 落「打开媒体」这一行。
  void logOpened({required bool throughCache}) =>
      AppLog.i(subsystem, openedThroughCacheLine(throughCache));

  /// 远端外挂字幕的字节读取（1.1.1 `downloadRemoteSubtitle` 面）：
  /// 注册整文件路由（`registerMedia`），经块存储取回全部字节。
  /// 返回 null = 缓存层不可用（调用方退直连）。
  Future<List<int>?> fetchThroughCache(String url,
      {Map<String, String> headers = const {}}) async {
    if (!running) return null;
    final local = server.registerMedia(url, headers: headers);
    try {
      final client = http.Client();
      try {
        final res = await client.get(local).timeout(const Duration(seconds: 30));
        if (res.statusCode != 200) return null;
        return res.bodyBytes;
      } finally {
        client.close();
      }
    } catch (_) {
      return null;
    }
  }

  /// 按 [maxBytes] 做 LRU 淘汰；删失败的条目落契约文案并留待下次。
  Future<int> trim({int? maxBytes}) async {
    final store = _store;
    if (store == null) return 0;
    try {
      return await store.trimTo(maxBytes ?? PlaybackCache.defaultMaxBytes,
          onDeleteFailed: (token, error) {
        AppLog.w(subsystem,
            'Failed to delete a playback cache session, retrying later: '
            'OS error $error');
      });
    } on Object {
      return 0;
    }
  }

  Future<int> totalBytes() async => await _store?.totalBytes() ?? 0;

  Future<int> blockCount() async => await _store?.blockCount() ?? 0;

  Future<void> clear() async => await _store?.clear();
}
