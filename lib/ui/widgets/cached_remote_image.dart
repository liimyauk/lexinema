import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../state/app_state.dart';
import '../../theme/lexinema_colors.dart';

/// 取图器抽象——组件默认走 [AppStateCoverImageLoader]
/// （缓存命中读文件 → 未命中经代理 + 陈旧重试链拉取并落盘），测试可注入假实现。
abstract class CoverImageLoader {
  Future<Uint8List?> load(String url);
}

/// 默认实现:经 [ImageCacheService] + 媒体服务器客户端链取图并落盘。
class AppStateCoverImageLoader implements CoverImageLoader {
  AppStateCoverImageLoader(this._app);

  final AppState _app;

  @override
  Future<Uint8List?> load(String url) async {
    if (url.startsWith('/')) {
      final file = File(url);
      return file.existsSync() ? await file.readAsBytes() : null;
    }
    final cached = await _app.imageCache.get(url);
    if (cached != null) return cached.readAsBytes();
    final client =
        _app.mediaServerClients.create(subsystem: 'lexinema.media', logged: false);
    final response = await client.get(Uri.parse(url));
    if (response.statusCode != 200) return null;
    await _app.imageCache.put(response.bodyBytes, key: url, url: url);
    return response.bodyBytes;
  }
}

/// 走 `ImageCacheService` 的远程图片（带柔和淡入过渡，减少网格加载闪烁）。
class CachedRemoteImage extends StatefulWidget {
  const CachedRemoteImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.loader,
  });

  final String url;
  final BoxFit fit;

  /// 测试注入;缺省用 [AppStateCoverImageLoader]（需要 Provider 里有 AppState）。
  final CoverImageLoader? loader;

  @override
  State<CachedRemoteImage> createState() => _CachedRemoteImageState();
}

class _CachedRemoteImageState extends State<CachedRemoteImage> {
  Uint8List? _bytes;
  bool _failed = false;

  CoverImageLoader get _loader =>
      widget.loader ?? AppStateCoverImageLoader(context.read<AppState>());

  @override
  void didUpdateWidget(CachedRemoteImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _bytes = null;
      _failed = false;
      _load();
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final bytes = await _loader.load(widget.url);
      if (!mounted) return;
      setState(() {
        if (bytes == null) {
          _failed = true;
        } else {
          _bytes = bytes;
        }
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final Widget child;
    if (_bytes != null) {
      child = Image.memory(
        _bytes!,
        key: ValueKey(widget.url),
        fit: widget.fit,
        width: double.infinity,
        height: double.infinity,
        gaplessPlayback: true,
      );
    } else if (_failed) {
      child = ColoredBox(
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
    } else {
      child = ColoredBox(
        key: const ValueKey('loading'),
        color: LexinemaColors.card,
      );
    }

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      switchInCurve: Curves.easeOut,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        fit: StackFit.expand,
        children: [
          ...previousChildren,
          if (currentChild != null) currentChild,
        ],
      ),
      child: child,
    );
  }
}
