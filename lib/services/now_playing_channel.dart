import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// macOS 媒体键与控制中心「正在播放」（1.3.0：`MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`）。
///
/// 通道名：`lexinema/now_playing`。在非 macOS 或测试环境下静默降级为空操作。
class NowPlayingChannel {
  NowPlayingChannel._();

  static const MethodChannel _channel = MethodChannel('lexinema/now_playing');
  static bool _handlerInstalled = false;

  static VoidCallback? _onPlay;
  static VoidCallback? _onPause;
  static VoidCallback? _onTogglePlayPause;
  static VoidCallback? _onNext;
  static VoidCallback? _onPrevious;
  static ValueChanged<Duration>? _onSeek;

  static void attach({
    required VoidCallback onPlay,
    required VoidCallback onPause,
    required VoidCallback onTogglePlayPause,
    required VoidCallback onNext,
    required VoidCallback onPrevious,
    required ValueChanged<Duration> onSeek,
  }) {
    _onPlay = onPlay;
    _onPause = onPause;
    _onTogglePlayPause = onTogglePlayPause;
    _onNext = onNext;
    _onPrevious = onPrevious;
    _onSeek = onSeek;
    if (!Platform.isMacOS || _handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'play':
          _onPlay?.call();
        case 'pause':
          _onPause?.call();
        case 'togglePlayPause':
          _onTogglePlayPause?.call();
        case 'next':
          _onNext?.call();
        case 'previous':
          _onPrevious?.call();
        case 'seek':
          final sec = (call.arguments as num?)?.toDouble();
          if (sec != null && sec.isFinite && sec >= 0) {
            _onSeek?.call(Duration(milliseconds: (sec * 1000).round()));
          }
      }
    });
  }

  static void detach() {
    _onPlay = null;
    _onPause = null;
    _onTogglePlayPause = null;
    _onNext = null;
    _onPrevious = null;
    _onSeek = null;
    unawaited(clear());
  }

  static Future<void> update({
    required String title,
    String subtitle = '',
    required Duration duration,
    required Duration position,
    required double rate,
    required bool playing,
  }) async {
    if (!Platform.isMacOS) return;
    try {
      await _channel.invokeMethod<void>('update', <String, Object>{
        'title': title,
        'subtitle': subtitle,
        'durationSec': duration.inMilliseconds / 1000.0,
        'positionSec': position.inMilliseconds / 1000.0,
        'rate': rate,
        'playing': playing,
      });
    } on MissingPluginException {
      // 测试环境无原生宿主
    } on PlatformException {
      // 忽略系统通道异常，不影响播放
    }
  }

  static Future<void> clear() async {
    if (!Platform.isMacOS) return;
    try {
      await _channel.invokeMethod<void>('clear');
    } on MissingPluginException {
      // 测试环境无原生宿主
    } on PlatformException {
      // 忽略系统通道异常，不影响播放
    }
  }
}
