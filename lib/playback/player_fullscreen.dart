import '../services/logging/app_log.dart';
import '../services/window_host.dart';

/// 播放器全屏状态机 —— 把「按钮/快捷键 → 宿主 → 原生窗口」这条链抽出来。
///
/// 缺陷背景（用户反馈「播放器全屏按钮点击无法全屏」）：按钮原来只切
/// `AppState.theaterMode`（那是**主窗口**隐藏侧栏的剧场模式），播放器窗口从未
/// 调用 multiview 的 `setFullScreen`；而原生能力本来就有
/// （`mvd_set_full_screen` → `NSWindow.toggleFullScreen`）。
///
/// 另有两个坑，一并收在这里：
/// 1. 原生 `toggleFullScreen:` 是**异步动画**，请求返回时窗口还没进全屏，
///    所以状态不能只靠返回值，必须由原生事件（`enter-full-screen` /
///    `leave-full-screen`）确认终态；
/// 2. 系统侧也能进全屏（View 菜单 `Enter Full Screen` ⌃⌘F、绿钮），
///    按钮图标要跟着变 —— 因此监听器是必需项而不是可选装饰。
///
/// 纯 Dart、可注入宿主，测试直接驱动。
class PlayerFullscreenController {
  PlayerFullscreenController({
    required WindowHost host,
    void Function()? onChanged,
  })  : _host = host,
        _onChanged = onChanged;

  final WindowHost _host;
  final void Function()? _onChanged;

  bool _active = false;

  /// 当前是否全屏（终态）。
  bool get isFullscreen => _active;

  /// 订阅宿主的全屏终态事件（进入播放器时调一次）。
  void attach() {
    _active = _host.playerFullscreen;
    _host.setPlayerFullscreenListener(_applyFromNative);
  }

  /// 撤销订阅（播放器 dispose 时调；宿主持有闭包会让已卸载的 State setState）。
  void detach() => _host.setPlayerFullscreenListener(null);

  /// 原生事件到达：这是唯一能拿到全屏**终态**的通道。
  void _applyFromNative(bool fullscreen) {
    if (_active == fullscreen) return;
    _active = fullscreen;
    _onChanged?.call();
  }

  /// 切换全屏。返回是否成功下发（未开窗 / 宿主不可控时 false）。
  Future<bool> toggle() => setFullscreen(!_active);

  /// 请求进入/退出全屏。
  ///
  /// 成功后先乐观置位（原生动画期间图标就该翻），随后由原生事件校正；
  /// 失败则不改状态，调用方可据此提示或重试。
  Future<bool> setFullscreen(bool fullscreen) async {
    if (_active == fullscreen) return true;
    AppLog.i('lexinema.window', 'Player fullscreen request: $fullscreen');
    final ok = await _host.setPlayerFullscreen(fullscreen);
    AppLog.i('lexinema.window',
        'Player fullscreen result: ok=$ok requested=$fullscreen');
    if (!ok) return false;
    if (_active != fullscreen) {
      _active = fullscreen;
      _onChanged?.call();
    }
    return true;
  }

  /// 退出全屏（Esc）；已退出时是 no-op（不重复下发请求）。
  Future<bool> exit() async {
    if (!_active) return true;
    return setFullscreen(false);
  }
}
