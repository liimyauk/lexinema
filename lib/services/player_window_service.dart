import 'logging/app_log.dart';
import '../playback/player_window_session.dart';

/// 播放器窗口服务 —— 对应原版 `services/player_window_service.dart`。
///
/// 原版职责：把**独立播放器窗口**按视频尺寸调整（含 PiP 与多窗口约束），
/// 落点：`INFO [lexinema.window] Player window sized to video: WxH`。
/// 多窗口体系落地后，尺寸经 [WindowApplier] 作用在播放器自己的窗口上
/// （multiview `setSize`），不再改主窗口——按视频尺寸调过的几何也不会
/// 再被 `window.main.placement` 记住（原版不存在 `window.player.placement`
/// 这类键，行为随之对齐）。
///
/// 只在**目标尺寸变化**时落行，避免每帧重算刷日志（原版同样是一次调整一行）。
typedef WindowApplier = Future<bool> Function(double width, double height);

class PlayerWindowService {
  PlayerWindowService({
    required WindowApplier applier,
    ({double width, double height}) Function()? screenSize,
    bool Function()? fillWindow,
    bool Function()? pipActive,
  })  : _applier = applier,
        _screenSize = screenSize ?? (() => (width: 1920, height: 1080)),
        _fillWindow = fillWindow ?? (() => true),
        _pipActive = pipActive ?? (() => false);

  final WindowApplier _applier;
  final ({double width, double height}) Function() _screenSize;
  final bool Function() _fillWindow;

  /// 播放器是否处于小窗模式（由 PlayerScreen 接 `windowHost.inPictureInPicture`）。
  ///
  /// 小窗期间**必须跳过**按视频尺寸调窗：videoParams 在小窗里换片/连播时
  /// 也会到，直接套用会把窗口拉回全尺寸、冲掉小窗几何（P19 用户实测）。
  final bool Function() _pipActive;

  ({int width, int height})? _last;

  /// 已应用的目标尺寸（无则 null）。
  ({int width, int height})? get lastSize => _last;

  /// 按视频尺寸调整窗口；返回是否真的调整了。
  ///
  /// 播放器窗口不可控（未开/关闭竞态/无原生实现）时返回 false，
  /// 但不吞掉日志以外的错误。
  Future<bool> sizeToVideo(
    int videoWidth,
    int videoHeight, {
    double chromeHeight = 0,
    int maxWidth = PlayerWindowSession.defaultMaxWidth,
  }) async {
    // 小窗模式：窗口几何归小窗管，按视频尺寸调窗必须跳过。
    if (_pipActive()) return false;
    final session = PlayerWindowSession(
      videoWidth: videoWidth,
      videoHeight: videoHeight,
    );
    final target = session.targetSize(
      available: _screenSize(),
      fillWindow: _fillWindow(),
      chromeHeight: chromeHeight,
      maxWidth: maxWidth,
    );
    if (target == null) return false;
    if (_last == target) return false;

    AppLog.i(
      PlayerWindowSession.subsystem,
      PlayerWindowSession.logLine(target.width, target.height),
    );

    try {
      final applied = await _applier(
        target.width.toDouble(),
        target.height.toDouble(),
      );
      if (applied) _last = target;
      return applied;
    } on Object {
      // 窗口不可控（无原生实现）时保留日志：目标是可观测的，调整失败不影响播放。
      return false;
    }
  }

  /// 退出播放时复位（下次进播放器重新按视频尺寸调）。
  void reset() => _last = null;
}
