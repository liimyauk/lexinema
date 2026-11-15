import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/playback/player_fullscreen.dart';
import 'package:lexinema/services/window_host.dart';

/// 播放器全屏状态机（`PlayerFullscreenController`）。
///
/// 钉的是「按钮/快捷键 → 宿主 → 原生窗口」这条链的正确性，以及两个容易回退的
/// 细节：异步动画导致的乐观置位 + 原生终态校正、系统侧进出全屏的图标同步。
void main() {
  late RecordingWindowHost host;
  late PlayerFullscreenController ctl;
  late int notifications;

  setUp(() {
    host = RecordingWindowHost();
    notifications = 0;
    ctl = PlayerFullscreenController(host: host, onChanged: () => notifications++);
  });

  tearDown(() => ctl.detach());

  test('初态非全屏；attach 会读一次宿主当前状态', () {
    expect(ctl.isFullscreen, isFalse);
    ctl.attach();
    expect(ctl.isFullscreen, isFalse);
    expect(host.calls, isEmpty, reason: 'attach 不该下发窗口操作');
  });

  test('toggle 进入全屏：下发请求、状态翻、回调一次', () async {
    ctl.attach();
    expect(await ctl.toggle(), isTrue);
    expect(ctl.isFullscreen, isTrue);
    expect(host.calls, <String>['setPlayerFullscreen:true']);
    expect(notifications, 1);
  });

  test('再 toggle 退出全屏', () async {
    ctl.attach();
    await ctl.toggle();
    expect(await ctl.toggle(), isTrue);
    expect(ctl.isFullscreen, isFalse);
    expect(host.calls,
        <String>['setPlayerFullscreen:true', 'setPlayerFullscreen:false']);
    expect(notifications, 2);
  });

  test('重复请求同一状态不下发第二次（幂等，不刷日志/不抖动）', () async {
    ctl.attach();
    expect(await ctl.setFullscreen(true), isTrue);
    expect(await ctl.setFullscreen(true), isTrue);
    expect(host.calls, <String>['setPlayerFullscreen:true']);
  });

  test('exit 在非全屏时是 no-op（Esc 连按不会反复下发）', () async {
    ctl.attach();
    expect(await ctl.exit(), isTrue);
    expect(host.calls, isEmpty);
    expect(ctl.isFullscreen, isFalse);
  });

  test('宿主不可控（未开窗/Noop）时返回 false 且不改状态', () async {
    final noop = NoopWindowHost();
    final c = PlayerFullscreenController(host: noop);
    c.attach();
    expect(await c.setFullscreen(true), isFalse);
    expect(c.isFullscreen, isFalse);
    expect(await c.toggle(), isFalse);
    c.detach();
  });

  test('系统侧进入全屏（View 菜单 ⌃⌘F / 绿钮）→ 状态与回调同步', () async {
    ctl.attach();
    host.emitSystemFullscreen(true);
    expect(ctl.isFullscreen, isTrue);
    expect(notifications, 1);

    host.emitSystemFullscreen(false);
    expect(ctl.isFullscreen, isFalse);
    expect(notifications, 2);
  });

  test('原生重复同一终态事件不会重复回调（事件风暴防护）', () {
    ctl.attach();
    host.emitSystemFullscreen(true);
    host.emitSystemFullscreen(true);
    host.emitSystemFullscreen(true);
    expect(notifications, 1);
  });

  test('detach 后宿主不再推事件（dispose 后不会 setState 已卸载的 State）', () {
    ctl.attach();
    ctl.detach();
    host.emitSystemFullscreen(true);
    expect(ctl.isFullscreen, isFalse);
    expect(notifications, 0);
  });

  test('乐观置位后，原生终态若相反会校正回来', () async {
    ctl.attach();
    await ctl.setFullscreen(true);
    expect(ctl.isFullscreen, isTrue);
    // 系统拒绝（例如另一个全屏窗口占着空间）→ 原生回报未进全屏。
    host.emitSystemFullscreen(false);
    expect(ctl.isFullscreen, isFalse);
    expect(notifications, 2);
  });

  test('attach 时宿主已处于全屏（窗口重开）→ 直接反映', () {
    host.setPlayerFullscreen(true);
    ctl.attach();
    expect(ctl.isFullscreen, isTrue);
    // 此时 exit 应真的下发。
    expect(notifications, 0, reason: 'attach 不触发回调（初始同步）');
  });

  test('全屏请求走宿主接口而不是 AppState 剧场模式（防回归）', () async {
    ctl.attach();
    await ctl.setFullscreen(true);
    // 关键：请求落在窗口宿主上。
    expect(
      host.calls.where((c) => c.startsWith('setPlayerFullscreen')),
      hasLength(1),
    );
  });
}
