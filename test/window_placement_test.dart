import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/services/main_window_placement.dart';
import 'package:lexinema/services/settings_store.dart';

/// `window.main.placement` 契约测试：形态逐字等于原版 plist 里的值。
void main() {
  /// 取自 `tools/vzcontract/snapshots/orig/defaults.txt`（原版真实值）。
  const originalPlistValue = '{"version":1,"x":56.0,"y":426.0,"width":720.0,'
      '"height":520.0,"scale":1.0,"state":"normal"}';

  test('序列化形态与原版 defaults 里的字符串逐字一致', () {
    const placement = WindowPlacement(
      x: 56,
      y: 426,
      width: 720,
      height: 520,
      scale: 1.0,
      state: WindowPlacement.normal,
    );
    expect(placement.toJsonString(), originalPlistValue);

    // 并与快照文件直接对拍（防快照更新后测试落后）。
    // 注意：快照里的值被逐层转义（文件字节是 `\\"` 形态），剥掉反斜杠后
    // 应与本地序列化形态一致；真正的落盘值由 Runner 侧写入并再读回验证。
    final defaults = File('test/fixtures/snapshots/orig/defaults.txt')
        .readAsStringSync();
    final line = defaults
        .split('\n')
        .firstWhere((l) => l.contains('window.main.placement'));
    final cleaned = line.split('= ').last.replaceAll(r'\', '');
    expect(cleaned, '"$originalPlistValue";');
  });

  test('解析：合法值往返，坏值/缺字段返回 null', () {
    final parsed = WindowPlacement.tryParse(originalPlistValue)!;
    expect(parsed.x, 56);
    expect(parsed.y, 426);
    expect(parsed.width, 720);
    expect(parsed.height, 520);
    expect(parsed.scale, 1.0);
    expect(parsed.state, 'normal');
    expect(parsed.toJsonString(), originalPlistValue);

    expect(WindowPlacement.tryParse(null), isNull);
    expect(WindowPlacement.tryParse(''), isNull);
    expect(WindowPlacement.tryParse('not json'), isNull);
    expect(WindowPlacement.tryParse('{"x":1}'), isNull); // 尺寸缺失
    expect(WindowPlacement.tryParse('{"width":0,"height":0}'), isNull);
    // 整数字段也能读
    final ints = WindowPlacement.tryParse(
        '{"version":1,"x":0,"y":0,"width":720,"height":520,"scale":2,"state":"maximized"}')!;
    expect(ints.width, 720);
    expect(ints.scale, 2.0);
    expect(ints.state, 'maximized');
  });

  test('save/read/restore 走偏好后端', () async {
    final prefs = MemoryPrefs();
    final store = SettingsStore(prefs);
    await store.load();
    final geometry = _FakeGeometry();
    final placement = MainWindowPlacement(settings: store, geometry: geometry);

    expect(await placement.read(), isNull);
    expect(await placement.restore(), isFalse);

    await placement.captureAndSave();
    expect(prefs.values[MainWindowPlacement.key], originalPlistValue);

    final restored = MainWindowPlacement(settings: store, geometry: geometry);
    expect(await restored.restore(), isTrue);
    expect(geometry.applied!.width, 720);
  });
}

class _FakeGeometry implements WindowGeometry {
  WindowPlacement? applied;

  @override
  Future<WindowPlacement?> capture() async => const WindowPlacement(
        x: 56,
        y: 426,
        width: 720,
        height: 520,
      );

  @override
  Future<void> apply(WindowPlacement placement) async => applied = placement;
}
