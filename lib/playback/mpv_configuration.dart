/// mpv 选项表 —— 对应原版 `playback/mpv_configuration.dart`。
///
/// ## 证据与归属
///
/// `contract/mpv_options.txt` 里的 34 个选项是从原版 AOT 串池静态提取的，
/// 但**原版把 `package:media_kit` 一起编译进了 AOT**，所以这堆串里有相当一部分
/// 其实是 media_kit 自己的选项名。归属用「在同一版本 media_kit 源码里是否出现」判定：
///
/// - **[M]** media_kit 自己会写的选项（原版只需给 `PlayerConfiguration` 参数）；
/// - **[V]** media_kit 源码里**没有**该串 → 只能是 原版 自己写的：
///   `audio-selector` / `cache-dir` / `cache-secs` / `loop` / `profile` /
///   `sub-auto` / `sub-delay` / `user-agent`；
/// - **[R]** 只读属性（由 media_kit `observeProperty` 观察，不能写）：
///   `audio-bitrate` / `demuxer-cache-time` / `sub-text`。
///
/// 另有一条**动态证据**把 `osc` 钉死为「原版 自己 setProperty」：
///
/// ```
/// WARN  [lexinema.playback.mpv] [media_kit] error: error: property not found _setProperty(osc, 1)
/// ```
///
/// media_kit 自己处理 `osc` 是走 init 期的选项（`osc: 'no'`），不会失败；
/// 报错说明原版在**运行时**又用 `setProperty('osc','1')` 设了一次，被 libmpv 拒绝。
/// 本克隆照抄这条路径（[runtimeProperties] 里保留 `osc`），让行为与之一致。
///
/// ## 取值（D5 证据缺口）
///
/// 除 `osc=1`、`cache-on-disk`、`demuxer-max-*`（跟随 media_kit 的 buffer 语义）与
/// `sub-ass/sub-visibility`（跟随 libass 开关）以外，原版**精确取值无法从 AOT 恢复**。
/// 表里逐项标注 `valueSource`，取值给的是"与证据不冲突的最小实现"，
/// 待真机观测（mpv 日志/IPC）补齐后替换。
library;

import 'package:media_kit/media_kit.dart';

/// 选项归属（决定"写在哪一层"）。
enum MpvOptionSource {
  /// media_kit 自己会写（原版只需给 `PlayerConfiguration`）。
  mediaKit,

  /// media_kit 源码里没有该串 → 原版 自己写的。
  lexinema,

  /// 只读属性（观察用，不可写）。
  readOnly,

  /// 由运行期上下文生成（缓存目录、缓冲字节数、当前速度…）。
  runtime,
}

/// 选项取值的证据强度。
enum MpvValueConfidence {
  /// 有动态日志或落盘证据直接支持。
  observed,

  /// 由 media_kit 的装配逻辑推导（同一版本源码可查）。
  derived,

  /// 证据缺口：给最小自洽取值，待真机观测替换（D5）。
  placeholder,
}

/// 一项 mpv 选项的说明。
class MpvOptionSpec {
  const MpvOptionSpec({
    required this.name,
    required this.source,
    required this.confidence,
    this.value,
    this.note = '',
  });

  /// 选项名（与 `contract/mpv_options.txt` 逐字一致）。
  final String name;

  final MpvOptionSource source;
  final MpvValueConfidence confidence;

  /// 静态取值；null 表示运行期生成或只读。
  final String? value;

  /// 取值依据（写进文档/测试断言）。
  final String note;

  bool get writableAtRuntime =>
      source != MpvOptionSource.readOnly && name != _httpHeaderFields;

  /// 是否在媒体打开前通过 `setProperty` 写一次。
  ///
  /// 只写"运行期需要且原版有证据"的那几条；init 期选项交给
  /// [MpvConfiguration.toPlayerConfiguration]（重复写只会多出噪声错误行）。
  bool get appliedAtRuntime => const {
        'osc', // 证据：原版运行时 setProperty(osc,1) 报错
        'user-agent', // [V] 只能在这里写（media_kit 无该参数）
        'cache-dir', // [V]
        'cache-secs', // [V]
        'demuxer-max-bytes',
        'demuxer-max-back-bytes',
        'volume',
        'speed',
      }.contains(name);

  static const String _httpHeaderFields = 'http-header-fields';
}

/// 播放配置：34 项契约选项 → `PlayerConfiguration` + 运行期 `setProperty` 列表。
class MpvConfiguration {
  const MpvConfiguration({
    this.bufferBytes = defaultBufferBytes,
    this.cacheDirectory,
    this.userAgent = defaultUserAgent,
    this.volume = 100,
    this.speed = 1.0,
  });

  /// `demuxer-max-bytes` / `demuxer-max-back-bytes`。
  ///
  /// 原版取值属 D5（AOT 恢复不出数字）。这里取 128 MiB：上游是云盘 CDN，
  /// 单连接实测只有 ~0.13 MB/s，32 MiB 的缓冲在 1080p 高码率（≈12 Mbps）
  /// 下只够 20 秒前后，读缓冲一空 mpv 就卡在 buffering；128 MiB 给到 ~85 秒
  /// 余量，跨得过大盘偶发的降速段。回看缓冲同值（seek 回来不用重下）。
  static const int defaultBufferBytes = 128 * 1024 * 1024;

  /// 原版 UA 未取证（AOT 里只留下选项名 `user-agent`），按「产品名/版本」占位。
  static const String defaultUserAgent = 'Lexinema/1.0.0';

  /// `demuxer-max-bytes` / `demuxer-max-back-bytes`。
  final int bufferBytes;

  /// `cache-dir`（一般是 `<support>/playbackCache`）。
  final String? cacheDirectory;

  final String userAgent;

  /// 0–100 整数（与 `settings.player.volume` 落盘形态一致）。
  final int volume;

  /// 播放速度（`settings` 未持久化速度，取 AppState 的默认倍速）。
  final double speed;

  /// 契约里 34 个选项的**顺序与名字**（`contract/mpv_options.txt` 原样）。
  static const List<String> contractOptions = <String>[
    'aid',
    'ao',
    'audio-bitrate',
    'audio-channels',
    'audio-device',
    'audio-display',
    'audio-selector',
    'cache-dir',
    'cache-on-disk',
    'cache-secs',
    'demuxer-cache-time',
    'demuxer-lavf-o',
    'demuxer-max-back-bytes',
    'demuxer-max-bytes',
    'http-header-fields',
    'idle',
    'keep-open',
    'loop',
    'network-timeout',
    'osc',
    'osd-level',
    'pause',
    'profile',
    'sid',
    'speed',
    'start',
    'sub-ass',
    'sub-auto',
    'sub-delay',
    'sub-text',
    'sub-visibility',
    'user-agent',
    'vo',
    'volume',
  ];

  /// 逐项说明表（测试会断言它覆盖 [contractOptions] 全集）。
  static const List<MpvOptionSpec> specs = <MpvOptionSpec>[
    MpvOptionSpec(
      name: 'aid',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: 'auto',
      note: '音轨选择；媒体条目可覆盖（记忆表 track_selections）',
    ),
    MpvOptionSpec(
      name: 'ao',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: 'auto',
      note: '音频输出；macOS 实际落到 coreaudio，不写死驱动名',
    ),
    MpvOptionSpec(
      name: 'audio-bitrate',
      source: MpvOptionSource.readOnly,
      confidence: MpvValueConfidence.derived,
      note: '只读属性，media_kit 以 observeProperty 观察',
    ),
    MpvOptionSpec(
      name: 'audio-channels',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: 'auto',
      note: '声道布局交给 mpv 自动协商',
    ),
    MpvOptionSpec(
      name: 'audio-device',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: 'auto',
      note: '跟随系统默认输出设备',
    ),
    MpvOptionSpec(
      name: 'audio-display',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: 'no',
      note: '纯音频文件的封面不抢画面（media_kit 默认写 no）',
    ),
    MpvOptionSpec(
      name: 'audio-selector',
      source: MpvOptionSource.lexinema,
      confidence: MpvValueConfidence.placeholder,
      note: 'media_kit 无此串；当前 libmpv 无同名选项 → 不写入，仅保留契约记录',
    ),
    MpvOptionSpec(
      name: 'cache-dir',
      source: MpvOptionSource.runtime,
      confidence: MpvValueConfidence.placeholder,
      note: '播放缓存目录（`<support>/playbackCache`，原版精确目录名未取证）',
    ),
    MpvOptionSpec(
      name: 'cache-on-disk',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: 'yes',
      note: 'media_kit init 即写 yes；原版日志 `[lavf] error: Failed to create file cache.` '
          '说明磁盘缓存确实开着（目录不可写时才报这行）',
    ),
    MpvOptionSpec(
      name: 'cache-secs',
      source: MpvOptionSource.lexinema,
      confidence: MpvValueConfidence.placeholder,
      note: '磁盘缓存时间窗；与 cache-on-disk 配套，取值待真机观测',
    ),
    MpvOptionSpec(
      name: 'demuxer-cache-time',
      source: MpvOptionSource.readOnly,
      confidence: MpvValueConfidence.derived,
      note: '只读属性（缓冲进度），media_kit 以 observeProperty 观察',
    ),
    MpvOptionSpec(
      name: 'demuxer-lavf-o',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      note: 'media_kit 由 protocolWhitelist 拼装（seg_max_retry/strict/allowed_extensions）',
    ),
    MpvOptionSpec(
      name: 'demuxer-max-back-bytes',
      source: MpvOptionSource.runtime,
      confidence: MpvValueConfidence.derived,
      note: '回看缓存，跟随 bufferBytes（media_kit 同一字段）',
    ),
    MpvOptionSpec(
      name: 'demuxer-max-bytes',
      source: MpvOptionSource.runtime,
      confidence: MpvValueConfidence.derived,
      note: '前向缓存，跟随 bufferBytes（media_kit 同一字段）',
    ),
    MpvOptionSpec(
      name: 'http-header-fields',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      note: '每条媒体打开时由 media_kit 按 Media.httpHeaders 注入，非全局配置',
    ),
    MpvOptionSpec(
      name: 'idle',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: 'yes',
      note: '播放结束/换片期间不退出播放核心',
    ),
    MpvOptionSpec(
      name: 'keep-open',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: 'yes',
      note: '播完停在末帧（原版 completed 流依赖此行为）',
    ),
    MpvOptionSpec(
      name: 'loop',
      source: MpvOptionSource.lexinema,
      confidence: MpvValueConfidence.placeholder,
      value: 'no',
      note: '循环由播放模式（playbackMode）在应用层控制，mpv 侧关闭',
    ),
    MpvOptionSpec(
      name: 'network-timeout',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: '5',
      note: 'media_kit 默认 5 秒',
    ),
    MpvOptionSpec(
      name: 'osc',
      source: MpvOptionSource.lexinema,
      confidence: MpvValueConfidence.observed,
      value: '1',
      note: '动态证据：`property not found _setProperty(osc, 1)`；克隆照抄这条运行时写入',
    ),
    MpvOptionSpec(
      name: 'osd-level',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: '1',
      note: '开启 osc 时 media_kit 不写 osd-level，mpv 默认 1',
    ),
    MpvOptionSpec(
      name: 'pause',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: 'yes',
      note: '打开后先暂停等首帧（media_kit init 写 yes）',
    ),
    MpvOptionSpec(
      name: 'profile',
      source: MpvOptionSource.lexinema,
      confidence: MpvValueConfidence.placeholder,
      note: 'mpv profile 机制；未取到 profile 名 → 不写入，仅保留契约记录',
    ),
    MpvOptionSpec(
      name: 'sid',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: 'auto',
      note: '字幕轨由应用层通过 setSubtitleTrack 指定，默认 auto',
    ),
    MpvOptionSpec(
      name: 'speed',
      source: MpvOptionSource.runtime,
      confidence: MpvValueConfidence.derived,
      note: '播放倍速，取 AppState.defaultSpeed',
    ),
    MpvOptionSpec(
      name: 'start',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: '0',
      note: '续播偏移由应用层 seek（断点来自 user_data 表）',
    ),
    MpvOptionSpec(
      name: 'sub-ass',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: 'no',
      note: 'libass 关闭：字幕由 Flutter 侧自绘（学习模式要取词/取句）',
    ),
    MpvOptionSpec(
      name: 'sub-auto',
      source: MpvOptionSource.lexinema,
      confidence: MpvValueConfidence.placeholder,
      value: 'fuzzy',
      note: '同名/近似名外挂字幕自动加载（mpv 默认 fuzzy）',
    ),
    MpvOptionSpec(
      name: 'sub-delay',
      source: MpvOptionSource.lexinema,
      confidence: MpvValueConfidence.placeholder,
      value: '0',
      note: '字幕延迟由播放器面板调整，初始 0',
    ),
    MpvOptionSpec(
      name: 'sub-text',
      source: MpvOptionSource.readOnly,
      confidence: MpvValueConfidence.derived,
      note: '只读属性（当前字幕文本），media_kit 以 observeProperty 观察',
    ),
    MpvOptionSpec(
      name: 'sub-visibility',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: 'no',
      note: '同 sub-ass：不自绘到画面，避免与 Flutter 字幕层重影',
    ),
    MpvOptionSpec(
      name: 'user-agent',
      source: MpvOptionSource.lexinema,
      confidence: MpvValueConfidence.placeholder,
      note: '远端流 UA；media_kit 无此参数，只能应用自己 setProperty',
    ),
    MpvOptionSpec(
      name: 'vo',
      source: MpvOptionSource.mediaKit,
      confidence: MpvValueConfidence.derived,
      value: 'libmpv',
      note: 'video output 交给 VideoController（纹理渲染）',
    ),
    MpvOptionSpec(
      name: 'volume',
      source: MpvOptionSource.runtime,
      confidence: MpvValueConfidence.observed,
      note: '取 settings.player.volume（原版落盘 0–100 整数，默认 100）',
    ),
  ];

  /// 名字 → 说明。
  static MpvOptionSpec specOf(String name) =>
      specs.firstWhere((s) => s.name == name);

  /// 静态取值（含运行期生成的项）；只读/不写入的项返回 null。
  String? valueOf(String name) {
    switch (name) {
      case 'cache-dir':
        return cacheDirectory;
      case 'cache-secs':
        // 与磁盘缓存配套的时间窗：跟着缓冲字节数走（128 MiB / 12 Mbps ≈ 85s），
        // 给 600s 让磁盘缓存覆盖整段连续观看，seek 回来直接命中。
        return '600';
      case 'demuxer-max-bytes':
      case 'demuxer-max-back-bytes':
        return bufferBytes.toString();
      case 'speed':
        return speed.toString();
      case 'user-agent':
        return userAgent;
      case 'volume':
        return volume.toString();
      default:
        return specOf(name).value;
    }
  }

  /// 逐项取值表（只含"这一层会写"的项；只读属性/媒体级选项不在内）。
  Map<String, String> get optionValues {
    final out = <String, String>{};
    for (final spec in specs) {
      final value = valueOf(spec.name);
      if (value == null) continue;
      if (spec.source == MpvOptionSource.readOnly) continue;
      if (spec.name == 'http-header-fields') continue;
      out[spec.name] = value;
    }
    return out;
  }

  /// 媒体打开前要 `setProperty` 的那几条（顺序与契约表一致）。
  Map<String, String> get runtimeProperties {
    final all = optionValues;
    final out = <String, String>{};
    for (final name in contractOptions) {
      final spec = specOf(name);
      if (!spec.appliedAtRuntime) continue;
      final value = all[name];
      if (value == null) continue;
      out[name] = value;
    }
    return out;
  }

  /// 交给 media_kit 的 init 期配置。
  ///
  /// `osc: true`：让 media_kit 不要写 `osc=no`/`osd-level=0`，与原版
  /// 「运行时自己设 osc=1」的意图一致。
  PlayerConfiguration toPlayerConfiguration({void Function()? ready}) =>
      PlayerConfiguration(
        vo: 'libmpv',
        osc: true,
        title: 'Lexinema',
        ready: ready,
        libass: false,
        logLevel: MPVLogLevel.warn,
        bufferSize: bufferBytes,
      );

  /// 1.2.2 杜比视界与 HDR 色彩管理属性（解决画面发紫与发灰问题）。
  ///
  /// 独立于 [contractOptions]（保持 1.0–1.2.0 契约选项表与既有测试不变），
  /// 在 [applyTo] 时随运行期属性一并写入 libmpv；不支持的属性会被安全忽略。
  static const Map<String, String> hdrProperties = <String, String>{
    'tone-mapping': 'auto',
    'hdr-compute-peak': 'auto',
    'target-colorspace-hint': 'yes',
    'gamut-mapping-mode': 'perceptual',
  };

  /// 把 [runtimeProperties] 与 [hdrProperties] 逐条写进 libmpv。
  ///
  /// 失败不抛（原版同类失败只留一行 mpv 日志），异常交给 [onError] 兜底，
  /// 真正的观测面仍是 `lexinema.playback.mpv` 里 forwarded 的 mpv 日志行。
  Future<void> applyTo(Player player) async {
    final platform = player.platform;
    if (platform is! NativePlayer) return;
    for (final entry in {...runtimeProperties, ...hdrProperties}.entries) {
      try {
        await platform.setProperty(entry.key, entry.value);
      } on Object {
        // 失败行由 mpv 日志桥负责记录（与 media_kit 的错误流同形）。
      }
    }
  }
}
