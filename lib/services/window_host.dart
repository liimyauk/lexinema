import 'package:flutter/widgets.dart';
import 'package:multiview_desktop/multiview_desktop.dart' as mvd;
import '../l10n/app_strings.dart';
import 'logging/app_log.dart';

/// 多窗口宿主 —— 多窗口体系的统一入口。
///
/// 原版形态（证据）：
/// * 原版 AOT 内嵌第三方包 `multiview_desktop`（原生类 `MultiviewDesktopPlugin`
///   等，单 Flutter 引擎多 OS 窗口）；克隆引入同一包（2.0.2，FFI 版）。
/// * 设置是 **900×820 独立窗口**（AX 实测：`analysis/evidence/settings_window.md`，
///   菜单 `原版 → Settings…` ⌘, 打开）。
/// * 播放器是独立窗口（`services/player_window_service.dart` +
///   `Player window sized to video: WxH` 作用于**播放器窗口**）。
/// * 更新有独立窗口（`widgets/updates/update_window.dart`）。
///
/// UI 层一律经 [WindowHost] 开窗，测试注入 [RecordingWindowHost] 断言行为，
/// 不依赖原生插件。
abstract class WindowHost {
  /// 打开设置窗口（已开则聚焦）。
  Future<void> openSettings();

  /// 打开播放器窗口（已开则聚焦；新队列经 `playToken` 驱动既有窗口换片）。
  Future<void> openPlayer();

  /// 关闭播放器窗口（播放器右上角关闭按钮）。
  Future<void> closePlayer();

  /// 按视频尺寸调整播放器窗口。返回是否真的调整了。
  Future<bool> resizePlayer(double width, double height);

  /// 播放器进入「小窗模式」（原版 PiP）：窗口缩到右下角一小块并置顶。
  ///
  /// [aspectRatio] = 视频宽/高，用于算小窗宽度（原版高度恒 250pt）。
  /// 返回是否真的进入了。
  Future<bool> enterPictureInPicture(double aspectRatio);

  /// 退出小窗模式，回到进入前的窗口几何。返回是否真的退出了。
  Future<bool> exitPictureInPicture();

  /// 播放器窗口进入/退出原生全屏（macOS `toggleFullScreen`）。
  ///
  /// 返回**请求后的目标状态是否达成**：原生切换是异步动画，这里只保证
  /// 「调用已下发且当前状态与请求一致或正在切换」，界面以
  /// [playerFullscreen] 为准刷新图标。
  Future<bool> setPlayerFullscreen(bool fullscreen);

  /// 播放器窗口当前是否原生全屏（经 multiview `isFullScreen`/本地状态）。
  bool get playerFullscreen;

  /// 注册全屏终态回调（系统侧绿钮/⌃⌘F 进出全屏时也要刷新按钮图标）。
  void setPlayerFullscreenListener(void Function(bool fullscreen)? listener);

  /// 打开更新窗口（已开则聚焦）。
  Future<void> openUpdateWindow();

  /// 播放器当前是否处于「小窗模式」（P19：进入/退出与窗口关闭都要维护，
  /// 否则关窗再开会拿到脏 restore，第一次点小窗被误判成还原）。
  bool get inPictureInPicture => false;

  /// 1.3.0：播放器窗口置顶（Pin / Always on Top）。
  bool get playerAlwaysOnTop => false;
  Future<bool> setPlayerAlwaysOnTop(bool alwaysOnTop) async => false;

  /// 1.3.0：按住视频画面拖动移动播放窗口（macOS/Windows）。
  void startPlayerWindowDragging() {}

  /// 语言切换后同步已打开窗口的标题（设置/更新窗口标题随语言）。
  void syncTitles();
}

/// 生产实现：multiview_desktop（单引擎多视图）。
///
/// 以 [mvd.WindowObserver] 身份登记进 `runMultiApp` 的 observers，
/// 窗口关闭时清引用，重复「打开」退化为聚焦。
class MultiviewWindowHost extends mvd.WindowObserver implements WindowHost {
  MultiviewWindowHost({
    required Widget Function() settingsRoot,
    required Widget Function() playerRoot,
    required Widget Function() updateRoot,
  })  : _settingsRoot = settingsRoot,
        _playerRoot = playerRoot,
        _updateRoot = updateRoot;

  /// 设置窗口尺寸：AX 实测 900×820。
  static const double settingsWidth = 900;
  static const double settingsHeight = 820;

  final Widget Function() _settingsRoot;
  final Widget Function() _playerRoot;
  final Widget Function() _updateRoot;

  int? _settingsView;
  int? _playerView;
  int? _updateView;

  bool get playerOpen => _playerView != null;

  @override
  void onWindowClosed(int viewId) {
    if (_settingsView == viewId) _settingsView = null;
    if (_playerView == viewId) {
      _playerView = null;
      // 播放器窗口随红绿灯关闭：小窗/全屏态一并清掉。留着的话，重开的
      // 播放器第一次点「小窗」会拿到脏 restore 被误判成还原（P19 实测）。
      _pipRestore = null;
      _pipActive = false;
      _playerFullscreen = false;
      _playerAlwaysOnTop = false;
    }
    if (_updateView == viewId) _updateView = null;
  }

  @override
  Future<void> openSettings() async {
    if (_settingsView != null) {
      mvd.MultiViewDesktop.fromId(_settingsView!).focus();
      return;
    }
    _settingsView = await mvd.openWindow(
      (_, __) => _settingsRoot(),
      options: mvd.WindowOptions(
        size: const Size(settingsWidth, settingsHeight),
        title: S.settings,
      ),
    );
  }

  @override
  Future<void> openPlayer() async {
    if (_playerView != null) {
      mvd.MultiViewDesktop.fromId(_playerView!).focus();
      return;
    }
    _playerView = await mvd.openWindow(
      (_, __) => _playerRoot(),
      options: mvd.WindowOptions(
        // 初始占位尺寸；出帧后 `PlayerWindowService` 按视频尺寸收口。
        size: const Size(1100, 620),
        title: 'Lexinema',
        // 与主窗口同款：透明标题栏 + 红黄绿灯悬浮在画面上
        //（包内 hidden 即 titleVisibility=hidden + fullSizeContentView）。
        // 注意：设了 titleBarStyle 必须同时给 windowButtonVisibility，
        // 否则 ViewOptionsApplier 会对 null 断言崩溃（包 2.0.2 实测）。
        titleBarStyle: mvd.TitleBarStyle.hidden,
        windowButtonVisibility: true,
        backgroundColor: const Color(0xFF000000),
      ),
    );
  }

  @override
  Future<void> closePlayer() async {
    final id = _playerView;
    if (id == null) return;
    _playerView = null;
    _pipRestore = null;
    _pipActive = false;
    _playerFullscreen = false;
    _playerAlwaysOnTop = false;
    await mvd.MultiViewDesktop.fromId(id).closeWindow();
  }

  /// 进入小窗前的窗口几何（退出时还原）。
  ({Rect bounds, bool alwaysOnTop})? _pipRestore;

  /// 是否处于小窗模式（[inPictureInPicture] 的真源；进入成功置位，
  /// 退出/关窗清零——不能只靠 `_pipRestore` 非空判断，关窗后会留脏值）。
  bool _pipActive = false;

  @override
  bool get inPictureInPicture => _pipActive;

  /// 小窗高度（原版实测 `to 375x250`，高度恒 250pt）。
  static const double pipHeight = 250;

  /// 小窗与屏幕可用区域边缘的间距（原版实测：右缘 1484 → 屏幕 1500 差 16；
  /// 底缘 909 → 可用底 925 差 16）。
  static const double pipMargin = 16;

  /// 原版日志形态（`lexinema.window`）：
  /// `Entering picture in picture: from 200,108 1100x734 to 375x250 at 1109,659
  ///  area=0,25 1500x900 ratio=1.499`。
  static String pipEnterLog({
    required Rect from,
    required Size to,
    required Offset at,
    required Rect area,
  }) =>
      'Entering picture in picture: from ${_fmtRect(from)} to '
      '${to.width.round()}x${to.height.round()} at '
      '${at.dx.round()},${at.dy.round()} area=${_fmtRect(area)} '
      'ratio=${(from.width / from.height).toStringAsFixed(3)}';

  /// `Leaving picture in picture: restore=200,108 1100x734 via=logical`。
  static String pipExitLog(Rect restore) =>
      'Leaving picture in picture: restore=${_fmtRect(restore)} via=logical';

  static String _fmtRect(Rect r) =>
      '${r.left.round()},${r.top.round()} '
      '${r.width.round()}x${r.height.round()}';

  @override
  Future<bool> enterPictureInPicture(double aspectRatio) async {
    final id = _playerView;
    if (id == null) return false;
    final win = mvd.MultiViewDesktop.fromId(id);
    try {
      final from = win.getBounds();
      final display = win.display();
      final area = (display.visiblePosition != null && display.visibleSize != null)
          ? display.visiblePosition! & display.visibleSize!
          : Rect.fromLTWH(0, 0, display.size.width, display.size.height);
      final ratio = aspectRatio > 0 && aspectRatio.isFinite ? aspectRatio : 16 / 9;
      final size = Size((pipHeight * ratio).roundToDouble(), pipHeight);
      final at = Offset(
        area.right - size.width - pipMargin,
        area.bottom - size.height - pipMargin,
      );
      _pipRestore = (bounds: from, alwaysOnTop: _playerAlwaysOnTop);
      await win.setSize(size);
      await win.setPosition(at);
      win.setAlwaysOnTop(true);
      _pipActive = true;
      AppLog.i(
        'lexinema.window',
        pipEnterLog(from: from, to: size, at: at, area: area),
      );
      return true;
    } on Object {
      return false;
    }
  }

  @override
  Future<bool> exitPictureInPicture() async {
    final id = _playerView;
    final restore = _pipRestore;
    // 没进过小窗就返回 false（交给调用方去进），不允许拿脏 restore 还原。
    if (id == null || restore == null || !_pipActive) return false;
    _pipRestore = null;
    _pipActive = false;
    final win = mvd.MultiViewDesktop.fromId(id);
    try {
      win.setAlwaysOnTop(restore.alwaysOnTop);
      await win.setSize(restore.bounds.size);
      await win.setPosition(restore.bounds.topLeft);
      AppLog.i('lexinema.window', pipExitLog(restore.bounds));
      return true;
    } on Object {
      return false;
    }
  }

  bool _playerAlwaysOnTop = false;

  @override
  bool get playerAlwaysOnTop => _playerAlwaysOnTop;

  @override
  Future<bool> setPlayerAlwaysOnTop(bool alwaysOnTop) async {
    final id = _playerView;
    if (id == null) return false;
    try {
      mvd.MultiViewDesktop.fromId(id).setAlwaysOnTop(alwaysOnTop);
      _playerAlwaysOnTop = alwaysOnTop;
      return true;
    } on Object {
      return false;
    }
  }

  @override
  void startPlayerWindowDragging() {
    final id = _playerView;
    if (id == null) return;
    try {
      mvd.MultiViewDesktop.fromId(id).startDragging();
    } on Object {
      // 窗口已关闭或不支持拖拽时静默忽略
    }
  }

  /// 播放器窗口原生全屏状态（进/出都经 [setPlayerFullscreen] 维护）。
  ///
  /// 为什么本地记一份：macOS 的 `toggleFullScreen:` 是**异步动画**，
  /// 切换瞬间 `styleMask` 还没变，`isFullScreen()` 会读到旧值导致图标不翻；
  /// 而用户用绿钮/⌃⌘F 从系统侧进出全屏时我们也能在
  /// `windowDidEnterFullScreen`/`Leave` 回调里同步（见 [onPlayerFullscreenChanged]）。
  bool _playerFullscreen = false;

  @override
  bool get playerFullscreen => _playerFullscreen;

  @override
  Future<bool> setPlayerFullscreen(bool fullscreen) async {
    final id = _playerView;
    if (id == null) return false;
    final win = mvd.MultiViewDesktop.fromId(id);
    try {
      if (win.isFullScreen() == fullscreen) {
        _playerFullscreen = fullscreen;
        return true;
      }
      win.setFullScreen(fullscreen);
      _playerFullscreen = fullscreen;
      return true;
    } on Object {
      return false;
    }
  }

  /// 系统侧全屏变化（绿钮 / ⌃⌘F / 全屏动画结束）时同步本地状态。
  ///
  /// `multiview_desktop` 的 `WindowObserver.onWindowEvent` 会转发原生命名事件，
  /// 全屏对应 `enter-full-screen` / `leave-full-screen`（见包内文档）。
  /// 原生 `toggleFullScreen:` 是动画异步的，所以**只有这里**能拿到真实终态。
  @override
  void onWindowEvent(int viewId, String eventName) {
    if (_playerView != viewId) return;
    if (eventName == 'enter-full-screen') {
      _playerFullscreen = true;
      _onPlayerFullscreenChanged?.call(true);
    } else if (eventName == 'leave-full-screen') {
      _playerFullscreen = false;
      _onPlayerFullscreenChanged?.call(false);
    }
  }

  /// 全屏终态回调（UI 据此刷新按钮图标：系统侧进出全屏也要跟上）。
  void Function(bool fullscreen)? _onPlayerFullscreenChanged;

  /// 注册全屏终态回调（播放器窗口挂载时调用，dispose 时传 null 撤销）。
  @override
  void setPlayerFullscreenListener(void Function(bool fullscreen)? listener) {
    _onPlayerFullscreenChanged = listener;
  }

  @override
  Future<bool> resizePlayer(double width, double height) async {
    final id = _playerView;
    if (id == null) return false;
    try {
      return await mvd.MultiViewDesktop.fromId(id).setSize(Size(width, height));
    } on Object {
      // 窗口已不可控（关闭竞态）：保留日志语义，调整失败不影响播放。
      return false;
    }
  }

  @override
  void syncTitles() {
    // 标题只在开窗时写一次；语言切换后把已开的窗口改过来。
    // 窗口可能刚好被关闭（竞态），失败不影响 UI。
    try {
      if (_settingsView != null) {
        mvd.MultiViewDesktop.fromId(_settingsView!).setTitle(S.settings);
      }
      if (_updateView != null) {
        mvd.MultiViewDesktop.fromId(_updateView!).setTitle(S.softwareUpdate);
      }
    } on Object {
      // 忽略：窗口已销毁。
    }
  }

  @override
  Future<void> openUpdateWindow() async {
    if (_updateView != null) {
      mvd.MultiViewDesktop.fromId(_updateView!).focus();
      return;
    }
    _updateView = await mvd.openWindow(
      (_, __) => _updateRoot(),
      options: mvd.WindowOptions(
        size: const Size(460, 340),
        title: S.softwareUpdate,
      ),
    );
  }
}

/// 测试/无原生环境用的空实现（所有动作 no-op）。
class NoopWindowHost implements WindowHost {
  @override
  Future<void> openSettings() async {}
  @override
  Future<void> openPlayer() async {}
  @override
  Future<void> closePlayer() async {}
  @override
  Future<bool> resizePlayer(double width, double height) async => false;
  @override
  Future<bool> enterPictureInPicture(double aspectRatio) async => false;
  @override
  Future<bool> exitPictureInPicture() async => false;
  @override
  bool get inPictureInPicture => false;
  @override
  bool get playerAlwaysOnTop => false;
  @override
  Future<bool> setPlayerAlwaysOnTop(bool alwaysOnTop) async => false;
  @override
  void startPlayerWindowDragging() {}
  @override
  Future<bool> setPlayerFullscreen(bool fullscreen) async => false;
  @override
  bool get playerFullscreen => false;
  @override
  void setPlayerFullscreenListener(void Function(bool fullscreen)? listener) {}
  @override
  Future<void> openUpdateWindow() async {}
  @override
  void syncTitles() {}
}

/// 测试用记录宿主：记录调用序列供断言。
class RecordingWindowHost implements WindowHost {
  final calls = <String>[];

  @override
  bool get inPictureInPicture => false;

  bool _alwaysOnTop = false;

  @override
  bool get playerAlwaysOnTop => _alwaysOnTop;

  @override
  Future<bool> setPlayerAlwaysOnTop(bool alwaysOnTop) async {
    _alwaysOnTop = alwaysOnTop;
    calls.add('setPlayerAlwaysOnTop:$alwaysOnTop');
    return true;
  }

  @override
  void startPlayerWindowDragging() {
    calls.add('startPlayerWindowDragging');
  }

  @override
  Future<void> openSettings() async => calls.add('openSettings');
  @override
  Future<void> openPlayer() async => calls.add('openPlayer');
  @override
  Future<void> closePlayer() async => calls.add('closePlayer');
  @override
  Future<bool> resizePlayer(double width, double height) async {
    calls.add('resizePlayer:${width}x$height');
    return true;
  }

  @override
  Future<bool> enterPictureInPicture(double aspectRatio) async {
    calls.add('enterPictureInPicture:$aspectRatio');
    return true;
  }

  @override
  Future<bool> exitPictureInPicture() async {
    calls.add('exitPictureInPicture');
    return true;
  }

  /// 记录宿主：全屏请求进 [calls]，状态供播放器按钮断言。
  bool _fullscreen = false;

  @override
  bool get playerFullscreen => _fullscreen;

  @override
  Future<bool> setPlayerFullscreen(bool fullscreen) async {
    calls.add('setPlayerFullscreen:$fullscreen');
    _fullscreen = fullscreen;
    return true;
  }

  /// 记录宿主：测试可直接调它模拟「用户用绿钮进出全屏」。
  void Function(bool fullscreen)? fullscreenListener;

  @override
  void setPlayerFullscreenListener(void Function(bool fullscreen)? listener) {
    fullscreenListener = listener;
  }

  /// 模拟系统侧全屏终态事件（绿钮 / ⌃⌘F）。
  void emitSystemFullscreen(bool fullscreen) {
    _fullscreen = fullscreen;
    calls.add('systemFullscreen:$fullscreen');
    fullscreenListener?.call(fullscreen);
  }

  @override
  Future<void> openUpdateWindow() async => calls.add('openUpdateWindow');
  @override
  void syncTitles() => calls.add('syncTitles');
}
