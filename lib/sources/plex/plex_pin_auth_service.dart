import 'dart:async';

import 'plex_api_client.dart';

/// PIN OAuth 流程编排 —— 对应原版 `sources/plex/plex_pin_auth_service.dart`。
///
/// 流程（Plex 官方 PIN 授权）：
/// 1. `POST /pins` 拿 `id` + `code`；
/// 2. 让用户在浏览器打开 `https://app.plex.tv/auth#?clientID=…&code=…`；
/// 3. 轮询 `GET /pins/{id}`，`authToken` 出现即授权成功。
///
/// 轮询节奏与原版一致：前 ~1 分钟 1s 一次，之后 2s 一次，总时长可配。
class PlexPinAuthService {
  PlexPinAuthService({
    required this.client,
    this.pollInterval = const Duration(seconds: 1),
    this.slowPollInterval = const Duration(seconds: 2),
    this.slowAfter = const Duration(seconds: 60),
    this.timeout = const Duration(minutes: 5),
  });

  final PlexApiClient client;
  final Duration pollInterval;
  final Duration slowPollInterval;
  final Duration slowAfter;
  final Duration timeout;

  PlexPin? _pin;
  PlexPin? get pin => _pin;

  /// 发起授权：返回 (pin, 授权页 URL)。调用方负责打开浏览器。
  Future<PlexAuthChallenge> begin() async {
    final pin = await client.createPin();
    _pin = pin;
    return PlexAuthChallenge(
      pin: pin,
      authorizationUrl: client.authorizationUrl(pin.code),
    );
  }

  /// 轮询到拿到 token（或超时抛 [TimeoutException]）。
  ///
  /// [onPoll] 每次轮询后回调，便于测试/进度显示。
  Future<PlexPin> waitForToken({void Function(PlexPin pin)? onPoll}) async {
    final pin = _pin;
    if (pin == null) throw StateError('call begin() first');
    if (pin.authorized) return pin;

    final started = DateTime.now();
    while (true) {
      final elapsed = DateTime.now().difference(started);
      if (elapsed > timeout) {
        throw TimeoutException('Plex PIN authorization timed out', timeout);
      }
      final interval =
          elapsed > slowAfter ? slowPollInterval : pollInterval;
      await Future<void>.delayed(interval);
      final checked = await client.checkPin(pin.id);
      _pin = checked;
      onPoll?.call(checked);
      if (checked.authorized) return checked;
    }
  }
}

/// `begin()` 的结果。
class PlexAuthChallenge {
  const PlexAuthChallenge({required this.pin, required this.authorizationUrl});

  final PlexPin pin;
  final String authorizationUrl;
}
