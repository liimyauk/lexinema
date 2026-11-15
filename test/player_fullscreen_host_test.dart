import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/services/window_host.dart';

/// 播放器原生全屏（macOS `toggleFullScreen`）的宿主契约。
///
/// 缺陷背景（用户反馈「播放器全屏按钮点击无法全屏」）：全屏按钮只切
/// `AppState.theaterMode`（那是**主窗口**隐藏侧栏的剧场模式），播放器窗口从未
/// 调用 multiview 的 `setFullScreen` —— 原生能力有（`mvd_set_full_screen` →
/// `window.toggleFullScreen`），但没人调。
///
/// 这里钉的是宿主层的三件事：
/// 1. 请求能下发并记住目标状态；
/// 2. 系统侧进出全屏（绿钮/⌃⌘F）经原生事件回调同步给 UI；
/// 3. 重复请求幂等、无人监听时不炸。
void main() {
  test('RecordingWindowHost：请求全屏会记录并按状态回读', () async {
    final host = RecordingWindowHost();
    expect(host.playerFullscreen, isFalse, reason: '初态非全屏');

    expect(await host.setPlayerFullscreen(true), isTrue);
    expect(host.playerFullscreen, isTrue);
    expect(host.calls, <String>['setPlayerFullscreen:true']);

    expect(await host.setPlayerFullscreen(false), isTrue);
    expect(host.playerFullscreen, isFalse);
    expect(host.calls,
        <String>['setPlayerFullscreen:true', 'setPlayerFullscreen:false']);
  });

  test('系统侧全屏终态会推给监听者（绿钮 / ⌃⌘F）', () {
    final host = RecordingWindowHost();
    final seen = <bool>[];
    host.setPlayerFullscreenListener(seen.add);

    host.emitSystemFullscreen(true);
    host.emitSystemFullscreen(false);

    expect(seen, <bool>[true, false]);
    expect(host.playerFullscreen, isFalse);
  });

  test('撤销监听后不再回调；无人监听时也不炸', () {
    final host = RecordingWindowHost();
    final seen = <bool>[];
    host.setPlayerFullscreenListener(seen.add);
    host.emitSystemFullscreen(true);
    expect(seen, <bool>[true]);

    host.setPlayerFullscreenListener(null);
    host.emitSystemFullscreen(false);
    // 状态仍然跟着系统走，只是不再通知。
    expect(seen, <bool>[true]);
    expect(host.playerFullscreen, isFalse);
  });

  test('只保留最后一个监听者（窗口重挂载不会叠加回调）', () {
    final host = RecordingWindowHost();
    final first = <bool>[];
    final second = <bool>[];
    host.setPlayerFullscreenListener(first.add);
    host.setPlayerFullscreenListener(second.add);

    host.emitSystemFullscreen(true);
    expect(first, isEmpty);
    expect(second, <bool>[true]);
  });

  test('NoopWindowHost：全屏请求一律无效但不抛错', () async {
    final host = NoopWindowHost();
    expect(await host.setPlayerFullscreen(true), isFalse);
    expect(host.playerFullscreen, isFalse);
    // 注册/撤销都是空实现。
    host.setPlayerFullscreenListener((_) {});
    host.setPlayerFullscreenListener(null);
  });

  test('WindowHost 接口默认全屏状态是 false（未开窗时的安全值）', () {
    expect(NoopWindowHost().playerFullscreen, isFalse);
    expect(RecordingWindowHost().playerFullscreen, isFalse);
  });

  test('全屏与小窗是两套几何：进入全屏不影响小窗状态位', () async {
    final host = RecordingWindowHost();
    await host.enterPictureInPicture(16 / 9);
    expect(host.calls, contains('enterPictureInPicture:1.7777777777777777'));
    // 小窗仍在（RecordingHost 的 inPictureInPicture 恒 false，这里只钉调用序列）。
    await host.setPlayerFullscreen(true);
    expect(host.playerFullscreen, isTrue);
    expect(host.calls.last, 'setPlayerFullscreen:true');
  });
}
