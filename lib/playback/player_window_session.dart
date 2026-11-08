import 'dart:math' as math;

/// 播放器窗口尺寸会话 —— 对应原版 `playback/player_window_session.dart`。
///
/// 原版播放器是**独立窗口**，打开视频后按视频像素尺寸把窗口调成"能装下视频的最小尺寸"
/// （不放大、超出屏幕可用区域时等比缩小），并落一行观测：
///
/// ```
/// INFO  [lexinema.window] Player window sized to video: 1100x733
/// ```
///
/// 该行的两个数字就是本类算出来的目标窗口宽高（逻辑点，非像素）。
/// 克隆的播放器目前是主窗口内页面，因此这里算出的尺寸用于**主窗口**——
/// 语义（"窗口贴合视频"）与原版一致，落点不同（见进度记录 P3 残留）。
class PlayerWindowSession {
  const PlayerWindowSession({
    required this.videoWidth,
    required this.videoHeight,
  });

  /// 视频像素宽。
  final int videoWidth;

  /// 视频像素高。
  final int videoHeight;

  /// 原版窗口宽度上限（由证据 `Player window sized to video: 1100x733` 反推：
  /// 1280×854 的视频按宽度 1100 等比缩放得 1100×733.9 → 733）。
  static const int defaultMaxWidth = 1100;

  /// 合法视频尺寸（解码前 `0x0` 之类要忽略）。
  bool get isValid => videoWidth > 0 && videoHeight > 0;

  /// 目标窗口尺寸（逻辑点，向下取整）。
  ///
  /// - [available] 屏幕可用区域（不含菜单栏/Dock）；
  /// - [fillWindow] 对应设置 `settings.player.adaptAspectRatio`（播放器大小自适应）：
  ///   开启时按可用区域铺满（允许放大），关闭时只缩不放；
  /// - [chromeHeight] 窗口内除视频外的固定高度（标题栏等），默认 0（自绘标题栏）。
  ///
  /// 返回 null 表示"不改窗口"（视频尺寸非法或可用区域太小）。
  ({int width, int height})? targetSize({
    required ({double width, double height}) available,
    bool fillWindow = false,
    double chromeHeight = 0,
    int maxWidth = defaultMaxWidth,
  }) {
    if (!isValid) return null;
    final availWidth = fillWindow
        ? available.width
        : math.min(available.width, maxWidth.toDouble());
    final availHeight = available.height - chromeHeight;
    if (availWidth <= 0 || availHeight <= 0) return null;

    final videoAspect = videoWidth / videoHeight;
    var scale = math.min(
      availWidth / videoWidth,
      availHeight / videoHeight,
    );
    if (!fillWindow) scale = math.min(scale, 1.0);
    if (scale <= 0) return null;

    var width = (videoWidth * scale).floor();
    var height = (videoHeight * scale).floor();
    // 极端长条视频会算出 0 高/0 宽：至少留 1 点，避免窗口塌陷。
    width = math.max(width, 1);
    height = math.max(height, 1);
    // 保证宽高比不因取整而反向（1024x1 这类），高度按宽度重算一次。
    if (fillWindow && width >= availWidth && height < 1) {
      height = math.max((width / videoAspect).floor(), 1);
    }
    return (width: width, height: height);
  }

  /// 观测行（原版逐字形态）。
  static String logLine(int width, int height) =>
      'Player window sized to video: ${width}x$height';

  /// `lexinema.window` 子系统名。
  static const String subsystem = 'lexinema.window';
}
