import 'dart:math';

import 'settings_store.dart';

/// 遥测 —— 对应原版 `services/usage_ping.dart`（`/v1/telemetry/ping`）。
///
/// 可静态恢复的契约只有**落盘形态**（原版 `defaults` 实测）：
///
/// ```
/// telemetry.installId   = "zR9lKK16-TO3s0K-Nsz2wQ"   // 8-6-6 三段 base62，首启生成
/// telemetry.lastPingDay = "2026-10-16"                // ISO 日期，每日一次 ping 后落
/// settings.telemetry.enabled                            // 关于页「发送匿名使用数据」
/// ```
///
/// 总案 §7.2 处置 1（同构占位）：键的生成时机、形态与每日一次的预算语义照搬，
/// **不真的发网络请求**（`/v1/telemetry/ping` 的主机与字段是 D5）。开关默认值
/// 取 true 的依据：原版机器没动过这个开关（defaults 里没有
/// `settings.telemetry.enabled`），却已落了 `installId` + `lastPingDay`，
/// 说明原版默认开启。
class TelemetryService {
  TelemetryService({required this.settings, Random? random})
      : _random = random ?? Random.secure();

  static const String subsystem = 'lexinema.telemetry';

  final SettingsStore settings;
  final Random _random;

  /// `installId` 形态：`8-6-6` 三段（实测样例逐字测量）。
  static const List<int> groupLengths = [8, 6, 6];

  static const String alphabet =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';

  /// 启动初始化：首启生成 `telemetry.installId`；开关开启时每日落一次
  /// `telemetry.lastPingDay`。
  Future<void> initialize({DateTime Function()? now}) async {
    if (settings.telemetryInstallId == null) {
      await settings.setTelemetryInstallId(generateInstallId(_random));
    }
    if (!settings.telemetryEnabled) return;
    final clock = now ?? DateTime.now;
    final today = formatDay(clock());
    if (settings.telemetryLastPingDay != today) {
      // 占位 ping：不发包（D5），只落「今天已 ping」的预算记账。
      await settings.setTelemetryLastPingDay(today);
    }
  }

  /// `zR9lKK16-TO3s0K-Nsz2wQ` 同形态：三段 base62，以 `-` 连接。
  static String generateInstallId(Random random) {
    final groups = <String>[];
    for (final length in groupLengths) {
      final buffer = StringBuffer();
      for (var i = 0; i < length; i++) {
        buffer.write(alphabet[random.nextInt(alphabet.length)]);
      }
      groups.add(buffer.toString());
    }
    return groups.join('-');
  }

  /// `2026-10-16`（本地日历日）。
  static String formatDay(DateTime time) {
    final local = time.isUtc ? time.toLocal() : time;
    final month = local.month.toString().padLeft(2, '0');
    final day = local.day.toString().padLeft(2, '0');
    return '${local.year}-$month-$day';
  }
}
