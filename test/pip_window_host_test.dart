import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/services/window_host.dart';

/// 播放器「小窗模式」（原版 PiP）的窗口宿主契约。
///
/// 原版真机取证（2026-10-25，`~/Library/Application Support/app.lexinema.lexinema/
/// logs/lexinema-2026-10-25.log`）：
///
/// ```
/// INFO [lexinema.window] Entering picture in picture: from 200,108 1100x734 to
///     375x250 at 1109,659 area=0,25 1500x900 ratio=1.499
/// INFO [lexinema.window] Leaving picture in picture: restore=200,108 1100x734 via=logical
/// ```
///
/// 由此钉死四条几何契约：小窗**高度恒 250pt**、宽按视频宽高比、贴屏幕可用区域
/// 右下角（边距 16pt）、`area=` 是显示器的可见区域（原版 0,25 1500x900）。
void main() {
  test('进入日志逐字对齐原版形态', () {
    final line = MultiviewWindowHost.pipEnterLog(
      from: const Rect.fromLTWH(200, 108, 1100, 734),
      to: const Size(375, 250),
      at: const Offset(1109, 659),
      area: const Rect.fromLTWH(0, 25, 1500, 900),
    );
    expect(
      line,
      'Entering picture in picture: from 200,108 1100x734 to 375x250 at '
      '1109,659 area=0,25 1500x900 ratio=1.499',
    );
  });

  test('退出日志逐字对齐原版形态', () {
    expect(
      MultiviewWindowHost.pipExitLog(const Rect.fromLTWH(200, 108, 1100, 734)),
      'Leaving picture in picture: restore=200,108 1100x734 via=logical',
    );
  });

  test('小窗尺寸常量：高度 250、边距 16（原版实测）', () {
    expect(MultiviewWindowHost.pipHeight, 250);
    expect(MultiviewWindowHost.pipMargin, 16);
  });

  test('RecordingWindowHost 记录小窗进出（供播放器面板断言）', () async {
    final host = RecordingWindowHost();
    expect(await host.enterPictureInPicture(1.78), isTrue);
    expect(await host.exitPictureInPicture(), isTrue);
    expect(host.calls, ['enterPictureInPicture:1.78', 'exitPictureInPicture']);
  });

  test('NoopWindowHost 小窗是空操作（无原生环境下不抛）', () async {
    expect(await NoopWindowHost().enterPictureInPicture(1.5), isFalse);
    expect(await NoopWindowHost().exitPictureInPicture(), isFalse);
  });
}
