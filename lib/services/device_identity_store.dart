import 'dart:math';

import 'settings_store.dart';

/// 设备标识 —— 对应原版 `services/device_identity_store.dart`。
///
/// 原版在 `NSUserDefaults` 里持久化 `device.identity`，形态是一个 24 字符的
/// URL-safe 随机串（实测样例 `oeKxUluVXXxL1ZOrTuxB1QmQ`：
/// 长度 24，字符集 `[A-Za-z0-9_-]`，无填充 —— 相当于 18 字节 base64url）。
/// 首次启动生成，之后读回。
class DeviceIdentityStore {
  DeviceIdentityStore(this.settings, {Random? random})
      : _random = random ?? Random.secure();

  final SettingsStore settings;
  final Random _random;

  /// 原版样例长度（24）。
  static const int length = 24;

  static const String alphabet =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-';

  /// 返回既有值；不存在则生成并落盘（`device.identity`）。
  Future<String> ensure() async {
    final existing = settings.deviceIdentity;
    if (existing != null && existing.isNotEmpty) return existing;
    final value = generate(_random);
    await settings.setDeviceIdentity(value);
    return value;
  }

  /// 生成一个与原版同形态的标识。
  static String generate(Random random) {
    final buffer = StringBuffer();
    for (var i = 0; i < length; i++) {
      buffer.write(alphabet[random.nextInt(alphabet.length)]);
    }
    return buffer.toString();
  }
}
