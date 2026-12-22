import '../models/app_settings.dart';

/// 是否走播放缓存的决策 —— 对应原版 `playback/mpv_cache.dart`。
///
/// 原版把「这一条媒体到底交给 mpv 直连，还是经本地缓存端点」拆成独立一层，
/// 因为开关来源有两处：设置 `settings.player.cacheMode`（始终/不缓存/跟随学习模式）
/// 与当前是否处于学习模式。日志证据 `Opened media through the playback cache: false`
/// 就是这一层在打开媒体时落的一行（`lexinema.playback` 子系统）。
///
/// 本地文件与 FTP（ffmpeg 原生支持、无需附加头）一律直连：
/// 缓存层的存在意义是"把远端流 + 认证头归一成本地 HTTP"，对本地文件没有收益。
class MpvCachePolicy {
  const MpvCachePolicy({
    required this.mode,
    required this.learningMode,
  });

  factory MpvCachePolicy.fromSettings({
    required String cacheMode,
    required bool learningMode,
  }) =>
      MpvCachePolicy(
        mode: PlayerCacheMode.fromWire(cacheMode),
        learningMode: learningMode,
      );

  final PlayerCacheMode mode;
  final bool learningMode;

  /// 远端（http/https/ftp 之外的网络流）是否给 mpv 用本地缓存端点。
  ///
  /// `always` → 远端一律走缓存；`off` → 一律直连；
  /// `followLearning`（原版实测默认值）→ 只有学习模式开着才走缓存
  /// （学习模式要频繁 seek 取词/取句，分块缓存命中率最高）。
  bool shouldCache({required bool isRemote}) {
    if (!isRemote) return false;
    switch (mode) {
      case PlayerCacheMode.off:
        return false;
      case PlayerCacheMode.always:
        return true;
      case PlayerCacheMode.followLearning:
        return learningMode;
    }
  }
}

/// 播放目标是否需要"缓存层之外"的本地中转（远端流 + 自定义头）。
///
/// 1.2.1 修复：HLS（`.m3u8`）无法按单文件字节区间分块缓存，返回 false 让其走直连
/// （配合来源代理），修复 Emby `.strm` 指向 m3u8 时无法播放的问题。
bool isCacheableTarget({String? localPath, String? url}) {
  if (localPath != null) return false;
  if (url == null || url.isEmpty) return false;
  if (!url.startsWith('http://') && !url.startsWith('https://')) return false;
  final uri = Uri.tryParse(url);
  final pathLower = (uri?.path ?? url).toLowerCase();
  if ((uri?.host == '127.0.0.1' || uri?.host == 'localhost') &&
      pathLower.startsWith('/bridge/')) {
    return false;
  }
  if (pathLower.endsWith('.m3u8') || pathLower.contains('.m3u8')) {
    return false;
  }
  return true;
}

/// 「打开媒体」这一行日志的**逐字格式**（原版证据：
/// `INFO  [lexinema.playback] Opened media through the playback cache: false`）。
String openedThroughCacheLine(bool throughCache) =>
    'Opened media through the playback cache: $throughCache';

/// 缓存层装配失败（原版证据串 `Failed to configure the playback cache`）。
const String playbackCacheConfigureFailedMessage =
    'Failed to configure the playback cache';
