import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/services/settings_store.dart';
import 'package:lexinema/services/telemetry_service.dart';

/// P5 遥测：`telemetry.installId`（8-6-6 base62）与 `telemetry.lastPingDay`
/// （ISO 日期、每日一次、开关门禁）。形态证据
/// `tools/vzcontract/snapshots/orig/defaults.txt`。
void main() {
  Future<SettingsStore> store({bool? enabled}) async {
    final settings = SettingsStore(MemoryPrefs());
    await settings.load();
    if (enabled != null) await settings.setTelemetryEnabled(enabled);
    return settings;
  }

  test('installId：首启生成，形态 8-6-6 base62，与原版样例同构', () async {
    final settings = await store();
    final service = TelemetryService(settings: settings, random: Random(42));
    await service.initialize();

    final id = settings.telemetryInstallId!;
    expect(RegExp(r'^[A-Za-z0-9]{8}-[A-Za-z0-9]{6}-[A-Za-z0-9]{6}$').hasMatch(id),
        isTrue,
        reason: '实测原版样例 zR9lKK16-TO3s0K-Nsz2wQ');

    // 二次初始化不改写。
    await service.initialize();
    expect(settings.telemetryInstallId, id);
  });

  test('generateInstallId：可复现（种子随机），字符集 base62', () {
    final a = TelemetryService.generateInstallId(Random(7));
    final b = TelemetryService.generateInstallId(Random(7));
    expect(a, b);
    expect(a.replaceAll('-', ''), matches(RegExp(r'^[A-Za-z0-9]{20}$')));
  });

  test('开关开（默认）：每日落一次 lastPingDay；同日重复初始化不翻值', () async {
    final settings = await store();
    final service = TelemetryService(settings: settings, random: Random(1));
    await service.initialize(now: () => DateTime(2026, 10, 16, 9, 30));
    expect(settings.telemetryLastPingDay, '2026-10-16');

    await service.initialize(now: () => DateTime(2026, 10, 16, 23, 0));
    expect(settings.telemetryLastPingDay, '2026-10-16');

    // 次日再初始化 → 记到新的一天。
    await service.initialize(now: () => DateTime(2026, 10, 17, 0, 5));
    expect(settings.telemetryLastPingDay, '2026-10-17');
  });

  test('开关关：不落 lastPingDay（installId 仍生成）', () async {
    final settings = await store(enabled: false);
    final service = TelemetryService(settings: settings, random: Random(1));
    await service.initialize(now: () => DateTime(2026, 10, 16, 9, 30));
    expect(settings.telemetryInstallId, isNotNull);
    expect(settings.telemetryLastPingDay, isNull);
  });

  test('formatDay：本地日历日补零', () {
    expect(TelemetryService.formatDay(DateTime(2026, 10, 16)), '2026-10-16');
    expect(TelemetryService.formatDay(DateTime(2026, 1, 2)), '2026-01-02');
  });
}
