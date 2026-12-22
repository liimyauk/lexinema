import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:provider/provider.dart';

import '../../models/app_settings.dart';
import '../../services/logging/app_log.dart';
import '../../state/app_state.dart';
import '../../theme/lexinema_colors.dart';

/// 取图器抽象——组件默认走 [AppStateCoverImageLoader]
/// （内存 LRU → 磁盘缓存 → 经代理 + 陈旧重试链拉取并落盘），测试可注入假实现。
abstract class CoverImageLoader {
  Future<Uint8List?> load(String url);
}

/// 默认实现：内存 LRU + 在途请求去重 + 并发限流 + 复用长连接池 +
/// [ImageCacheService] 磁盘缓存 + 代理网络链 + 失败重试/回退原图。
///
/// 性能优化与稳定性：
/// * 并发去重：同一 URL 同时出现在 Hero/继续观看/最近添加时只发起一次请求；
/// * 内存 LRU（上限 120 张）：滚动回看零磁盘 I/O、零淡入闪烁；
/// * 复用连接池 + 并发上限 6：避免进 Emby 媒体库时瞬间并发 20-30 个独立 `HttpClient`
///   打爆服务端实时缩图或触发连接重置，导致首屏图片加载失败；
/// * 瞬时 5xx/网络错误自动重试一次，且 `maxWidth` 缩图失败时自动回退原图 URL。
class AppStateCoverImageLoader implements CoverImageLoader {
  AppStateCoverImageLoader(this._app);

  static const int _maxMemEntries = 120;
  static const int _maxConnectionsPerHost = 6;
  static final LinkedHashMap<String, Uint8List> _memCache =
      LinkedHashMap<String, Uint8List>();
  static final Map<String, Future<Uint8List?>> _inFlight =
      <String, Future<Uint8List?>>{};
  static final Map<String, ({HttpClient io, IOClient client})> _pooledClients =
      <String, ({HttpClient io, IOClient client})>{};

  /// 同步命中内存缓存（供组件首帧直出，跳过加载占位与淡入动画）。
  static Uint8List? peekMemory(String url) {
    final hit = _memCache.remove(url);
    if (hit != null) _memCache[url] = hit; // 刷新 LRU 顺序
    return hit;
  }

  static void _putMemory(String url, Uint8List bytes) {
    _memCache.remove(url);
    _memCache[url] = bytes;
    while (_memCache.length > _maxMemEntries) {
      _memCache.remove(_memCache.keys.first);
    }
  }

  /// 1.2.0 流量优化：对 Emby/Jellyfin 的 `/Images/Primary` 与 `/Images/Backdrop`
  /// 按显示宽度分档追加 `maxWidth`（480 / 960 / 1440），既节省公网流量又保持高缓存命中率。
  static String sizedImageUrl(String url, {int? displayPx}) {
    if (displayPx == null || displayPx <= 0) return url;
    if (!url.startsWith('http://') && !url.startsWith('https://')) return url;
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    final path = uri.path;
    final isMediaServerImage = path.contains('/Images/Primary') ||
        path.contains('/Images/Backdrop') ||
        path.contains('/Images/Thumb');
    if (!isMediaServerImage) return url;
    if (uri.queryParameters.containsKey('maxWidth')) return url;
    final bucket = displayPx <= 480
        ? 480
        : (displayPx <= 960 ? 960 : 1440);
    return uri.replace(queryParameters: {
      ...uri.queryParameters,
      'maxWidth': '$bucket',
    }).toString();
  }

  /// 去掉 `maxWidth` 参数（用于缩图端点返回非 200 时回退原图）。
  static String? stripMaxWidth(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.queryParameters.containsKey('maxWidth')) {
      return null;
    }
    final next = Map<String, String>.of(uri.queryParameters)..remove('maxWidth');
    return uri.replace(queryParameters: next.isEmpty ? null : next).toString();
  }

  /// 清空内存图片缓存并温和释放空闲连接池（`force: false` 不打断在途下载）。
  static void clearMemoryCache() {
    _memCache.clear();
    for (final entry in _pooledClients.values) {
      try {
        entry.io.close(force: false);
      } catch (_) {}
    }
    _pooledClients.clear();
  }

  http.Client _clientForUrl(String url) {
    final uri = Uri.tryParse(url);
    SourceProxyMode sourceOverride = SourceProxyMode.follow;
    if (uri != null) {
      for (final cfg in _app.sourceConfigs) {
        final cfgUri = Uri.tryParse(cfg.address);
        if (cfgUri != null &&
            cfgUri.scheme == uri.scheme &&
            cfgUri.host == uri.host &&
            cfgUri.port == uri.port) {
          sourceOverride =
              SourceProxyMode.fromWire(cfg.extra['proxyMode']?.toString());
          break;
        }
      }
    }
    final proxy = _app.effectiveProxyFor(sourceOverride: sourceOverride);
    final poolKey = '${proxy.proxyUri?.toString() ?? 'direct'}'
        '|${proxy.requiresAuth}|${proxy.username}|${proxy.password}';
    return _pooledClients.putIfAbsent(poolKey, () {
      // 直接使用独立 HttpClient（maxConnectionsPerHost=6），不套
      // StaleConnectionRetryClient：后者单条陈旧连接触发 _reset() 时会 close()
      // 整个共享连接池，误杀同池并发中的其它图片请求。
      final io = HttpClient()
        ..connectionTimeout = const Duration(seconds: 15)
        ..idleTimeout = const Duration(seconds: 15)
        ..maxConnectionsPerHost = _maxConnectionsPerHost;
      final proxyUri = proxy.proxyUri;
      if (proxyUri != null) {
        io.findProxy = (_) => 'PROXY ${proxyUri.host}:${proxyUri.port}';
        if (proxy.requiresAuth) {
          io.addProxyCredentials(
            proxyUri.host,
            proxyUri.port,
            '',
            HttpClientBasicCredentials(proxy.username, proxy.password),
          );
        }
      }
      return (io: io, client: IOClient(io));
    }).client;
  }

  final AppState _app;

  @override
  Future<Uint8List?> load(String url) {
    final mem = peekMemory(url);
    if (mem != null) return Future<Uint8List?>.value(mem);
    final existing = _inFlight[url];
    if (existing != null) return existing;
    // 注意：必须用块体 `{ _inFlight.remove(url); }` 而非箭头函数 `=>`！
    // `_inFlight.remove(url)` 会返回 `future` 自身，若从 `whenComplete` 返回，
    // Dart 会 await 它自身导致永远死锁、首次取图永不返回。
    final future = _fetch(url).whenComplete(() {
      _inFlight.remove(url);
    });
    _inFlight[url] = future;
    return future;
  }

  Future<Uint8List?> _fetch(String url) async {
    if (url.startsWith('/')) {
      final file = File(url);
      if (!file.existsSync()) return null;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      _putMemory(url, bytes);
      return bytes;
    }
    final cached = await _app.imageCache.get(url);
    if (cached != null) {
      final bytes = await cached.readAsBytes();
      if (bytes.isNotEmpty) {
        _putMemory(url, bytes);
        return bytes;
      }
    }
    final bytes = await _downloadWithRetry(url);
    if (bytes != null && bytes.isNotEmpty) {
      await _app.imageCache.put(bytes, key: url, url: url);
      _putMemory(url, bytes);
      return bytes;
    }
    // 缩图参数失败时回退原图 URL（兼容部分 Emby/Jellyfin 条目不支持实时缩放）。
    final fallback = stripMaxWidth(url);
    if (fallback != null) {
      final fallbackBytes = await _downloadWithRetry(fallback);
      if (fallbackBytes != null && fallbackBytes.isNotEmpty) {
        await _app.imageCache.put(fallbackBytes, key: url, url: url);
        _putMemory(url, fallbackBytes);
        return fallbackBytes;
      }
    }
    return null;
  }

  Future<Uint8List?> _downloadWithRetry(String url) async {
    final uri = Uri.parse(url);
    for (var attempt = 1; attempt <= 2; attempt++) {
      try {
        final client = _clientForUrl(url);
        final response =
            await client.get(uri).timeout(const Duration(seconds: 20));
        if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
          return response.bodyBytes;
        }
        final retryableStatus =
            response.statusCode == 429 || response.statusCode >= 500;
        if (!retryableStatus || attempt == 2) {
          _app.log.warn(
            'lexinema.media',
            'Image fetch HTTP ${response.statusCode} ${uri.path}',
          );
          return null;
        }
      } catch (e) {
        if (attempt == 2) {
          _app.log.warn(
            'lexinema.media',
            'Image fetch error ${uri.path}: $e',
          );
          return null;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return null;
  }
}

/// 走 `ImageCacheService` 的远程图片（内存 LRU 瞬出 + 柔和淡入）。
class CachedRemoteImage extends StatefulWidget {
  const CachedRemoteImage({
    super.key,
    required this.url,
    this.fallbackUrl,
    this.fit = BoxFit.cover,
    this.maxWidth,
    this.loader,
  });

  final String url;

  /// 主图加载失败（例如部分 Emby 服务端单集缩图 404/500）时的回退图片地址。
  final String? fallbackUrl;
  final BoxFit fit;

  /// 可选显示像素上限（用于 Emby/Jellyfin 缩图参数与内存解码尺寸）。
  final int? maxWidth;

  /// 测试注入;缺省用 [AppStateCoverImageLoader]（需要 Provider 里有 AppState）。
  final CoverImageLoader? loader;

  @override
  State<CachedRemoteImage> createState() => _CachedRemoteImageState();
}

class _CachedRemoteImageState extends State<CachedRemoteImage> {
  MemoryImage? _image;
  bool _failed = false;
  bool _inProgress = false;
  bool _usingFallback = false;
  late String _requestUrl;

  CoverImageLoader get _loader =>
      widget.loader ?? AppStateCoverImageLoader(context.read<AppState>());

  String _computeRequestUrl(String rawUrl) => widget.loader == null
      ? AppStateCoverImageLoader.sizedImageUrl(
          rawUrl,
          displayPx: widget.maxWidth,
        )
      : rawUrl;

  String? get _effectiveFallbackUrl {
    final fb = widget.fallbackUrl;
    if (fb == null || fb.isEmpty || fb == widget.url) return null;
    return fb;
  }

  @override
  void initState() {
    super.initState();
    _usingFallback = false;
    _requestUrl = _computeRequestUrl(widget.url);
    _startLoad();
  }

  @override
  void didUpdateWidget(CachedRemoteImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final primaryChanged = oldWidget.url != widget.url ||
        oldWidget.maxWidth != widget.maxWidth ||
        oldWidget.fallbackUrl != widget.fallbackUrl;
    if (primaryChanged) {
      _usingFallback = false;
      _requestUrl = _computeRequestUrl(widget.url);
      _image = null;
      _failed = false;
      _inProgress = false;
      _startLoad();
    } else if (_image == null && !_inProgress) {
      // 父组件刷新重建时，自动重试此前未成功加载的图片。
      _failed = false;
      _startLoad();
    }
  }

  void _startLoad() {
    final target = _requestUrl;
    if (widget.loader == null) {
      final hit = AppStateCoverImageLoader.peekMemory(target);
      if (hit != null) {
        _image = MemoryImage(hit);
        _failed = false;
        _inProgress = false;
        return;
      }
    }
    _load(target);
  }

  bool _tryFallback() {
    if (_usingFallback) return false;
    final fb = _effectiveFallbackUrl;
    if (fb == null) return false;
    _usingFallback = true;
    _requestUrl = _computeRequestUrl(fb);
    _failed = false;
    _startLoad();
    return true;
  }

  Future<void> _load(String targetUrl) async {
    _inProgress = true;
    try {
      final bytes = await _loader.load(targetUrl);
      if (!mounted || _requestUrl != targetUrl) {
        return;
      }
      _inProgress = false;
      if (bytes == null || bytes.isEmpty) {
        if (_tryFallback()) {
          if (_image != null && mounted) setState(() {});
          return;
        }
        setState(() => _failed = true);
      } else {
        setState(() {
          _image = MemoryImage(bytes);
          _failed = false;
        });
      }
    } catch (e) {
      AppLog.w('lexinema.media', 'Image load exception ($targetUrl): $e');
      if (mounted && _requestUrl == targetUrl) {
        _inProgress = false;
        if (_tryFallback()) {
          if (_image != null && mounted) setState(() {});
          return;
        }
        setState(() => _failed = true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (image != null) {
      final provider = ResizeImage.resizeIfNeeded(widget.maxWidth, null, image);
      return Image(
        image: provider,
        key: ValueKey(_requestUrl),
        fit: widget.fit,
        width: double.infinity,
        height: double.infinity,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
          if (frame == null && !wasSynchronouslyLoaded) {
            return ColoredBox(color: LexinemaColors.card);
          }
          return child;
        },
        errorBuilder: (_, error, __) {
          AppLog.w('lexinema.media', 'Image decode error ($_requestUrl): $error');
          return ColoredBox(
            color: LexinemaColors.card,
            child: Center(
              child: Icon(
                Icons.movie_outlined,
                size: 36,
                color: LexinemaColors.textSecondary,
              ),
            ),
          );
        },
      );
    }
    if (_failed) {
      return ColoredBox(
        key: const ValueKey('failed'),
        color: LexinemaColors.card,
        child: Center(
          child: Icon(
            Icons.movie_outlined,
            size: 36,
            color: LexinemaColors.textSecondary,
          ),
        ),
      );
    }
    return ColoredBox(
      key: const ValueKey('loading'),
      color: LexinemaColors.card,
    );
  }
}
