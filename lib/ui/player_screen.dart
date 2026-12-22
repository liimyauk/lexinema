import 'dart:ui';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../learning/dictionary_entry.dart';
import '../learning/embedded_subtitle_reader.dart';
import '../learning/subtitle_language.dart';
import '../learning/vocab_store.dart';
import '../learning/word_token.dart';
import '../db/external_subtitles_repository.dart';
import '../db/track_selections_repository.dart';
import '../models/app_settings.dart';
import '../models/queue_item.dart';
import '../models/segment_skip_mode.dart';
import '../danmaku/danmaku_comment.dart';
import '../danmaku/danmaku_file_parser.dart';
import '../danmaku/danmaku_filter.dart';
import '../danmaku/dandanplay_client.dart';
import '../db/danmaku_selections_repository.dart';
import '../playback/bif_file.dart';
import '../playback/danmaku_session.dart';
import '../playback/mpv_chapters.dart';
import '../playback/mpv_configuration.dart';
import '../playback/mpv_log_bridge.dart';
import '../playback/playback_details.dart';
import '../playback/playback_playlist.dart';
import '../models/player_subtitle_style.dart';
import '../services/settings_store.dart';
import '../playback/episode_neighbour.dart';
import '../playback/player_fullscreen.dart';
import '../playback/volume_model.dart';
import '../playback/video_fit.dart';
import '../playback/playback_preview.dart';
import '../playback/playback_reporter.dart';
import '../playback/seek_preview_source.dart';
import '../playback/sentence_navigation.dart';
import '../playback/ffmpeg_preview_frame_grabber.dart';
import '../playback/network_speed.dart';
import '../playback/segments/media_segment.dart';
import '../playback/segments/segment_query.dart';
import '../playback/subtitle_preference.dart';
import '../playback/trickplay_preview.dart';
import 'dart:convert';

import '../services/logging/app_log.dart';
import '../services/now_playing_channel.dart';
import '../sources/jellyfin/jellyfin_emby_source.dart';
import '../sources/media_source.dart';
import '../services/player_window_service.dart';
import 'widgets/glass_surface.dart';
import 'widgets/player/danmaku_layer.dart';
import 'widgets/player/learning_subtitle_list.dart';
import 'widgets/player/player_keyboard_shortcuts.dart';
import 'widgets/player/playback_subtitle_style_panel.dart';
import 'widgets/player/player_menu_panels.dart';
import 'widgets/player/player_popover.dart';
import 'widgets/player/word_hover_card.dart';
import '../services/text_encoding_channel.dart';
import '../state/app_state.dart';
import '../subtitles/opensubtitles.dart';
import '../subtitles/subtitle_parsers.dart';
import '../theme/lexinema_colors.dart';

/// 打开播放器窗口。
///
/// 原版播放器是**独立窗口**（`services/player_window_service.dart` + PiP）。
/// 多窗口体系（multiview_desktop）落地后这里开真正的播放器窗口：
/// 已开则聚焦（新队列经 `playToken` 驱动既有窗口换片），
/// 窗口按视频尺寸调整也不再污染主窗口的 `window.main.placement`。
Future<void> openPlayerScreen(BuildContext context) {
  return context.read<AppState>().windowHost.openPlayer();
}

/// 播放器(对齐原版):独立黑色画面、控制层自动隐藏(鼠标移动显示)、
/// 底部进度条贴边、原版 SVG 按钮组、字幕/设置菜单、跳过片头、取词学习。
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late final Player _player;
  late final VideoController _controller;
  late final MpvConfiguration _mpvConfiguration;
  late final MpvLogBridge _mpvLogs;
  late final PlayerWindowService _playerWindow;
  final _subs = <StreamSubscription>[];

  final ValueNotifier<Duration> _positionNotifier =
      ValueNotifier<Duration>(Duration.zero);
  Duration get _position => _positionNotifier.value;
  set _position(Duration value) => _positionNotifier.value = value;
  Duration _duration = Duration.zero;
  final ValueNotifier<Duration> _bufferNotifier =
      ValueNotifier<Duration>(Duration.zero);
  Duration _latestBuffer = Duration.zero;
  Duration? _lastPrevSentenceTarget;
  Duration? _lastNextSentenceTarget;
  int _lastChapterIndex = -1;
  String? _cachedTranslationKey;
  Future<String>? _cachedTranslationFuture;
  bool _playing = false;
  bool _completed = false;
  double _rate = 1.0;
  double _volume = 100.0;

  int _lastToken = -1;
  bool _showPlaylist = false;

  /// 章节抽屉（原版右侧全高，与播放列表/字幕列表互斥）。
  bool _showChapters = false;
  final bool _learningBar = true;
  SubtitleCue? _lastPrefetchCue;

  /// 控制栏（底部）与信息栏（顶部）**分开显隐**：原版「仅在鼠标移动到边缘时
  /// 显示播放器控件」的语义是底边出控制栏、顶边出信息栏（设置说明文案，
  /// `settings.player.autoHideControls`）。
  bool _controlsVisible = true;
  bool _infoVisible = true;
  Timer? _hideTimer;

  /// 边缘触发区高度（原版未取证 D5，按播放器惯例取 48pt）。
  static const double _edgeZone = 48;

  /// 播放器错误态（原版文案「播放器遇到意外错误，播放已停止。」）。
  bool _playerError = false;
  SubtitleCue? _loopingCue;
  bool _hideTranslation = false;
  bool _sliderHovered = false;
  String? _osdMessage;
  IconData? _osdIcon;
  Timer? _osdTimer;
  bool _muted = false;

  /// 静音前的音量（取消静音恢复到原值而不是硬编码 100）。
  double _volumeBeforeMute = 100.0;

  // Emby/Jellyfin 进度上报(目录源播放才激活)
  PlaybackReporter? _reporter;
  String _activeItemKey = '';

  // 片段跳过（1.1.1 / 1.3.0）：支持自动跳过、3 秒倒计时自动跳过，
  // 以及「从正片拖回片头不强制跳走，停在拖到的位置并显示跳过按钮」。
  SegmentQueryResult? _segments;
  final Set<String> _autoSkippedSegments = <String>{};
  final Set<String> _cancelledCountdownSegments = <String>{};
  int _prevPositionMs = 0;
  String? _countdownSegmentId;
  int _countdownSeconds = 0;
  Timer? _countdownTimer;
  bool _alwaysOnTop = false;
  final GlobalKey _pinButtonKey = GlobalKey();

  // 网速显示（1.1.1 `playback/network_speed.dart` + `settings.player.showNetworkSpeed`）：
  // 仅远端直连流有意义（经播放缓存的条目网络发生在缓存层，mpv 测到的是 localhost）。
  final NetworkSpeed _networkSpeed = NetworkSpeed();
  Timer? _speedTimer;
  String _speedText = '';
  bool _activeItemRemote = false;

  // ── 弹幕（1.2.0 `lexinema.danmaku`；设置键 settings.danmaku.*）──
  // 引擎面：当前媒体已加载的弹幕（未过滤全量；过滤在渲染时按设置快照做，
  // 设置窗口改动即时生效）。会话/渲染见 `danmaku_session.dart`/`danmaku_layer.dart`。
  List<DanmakuComment> _danmakuComments = const [];
  DanmakuSession? _danmakuSession;
  List<DanmakuComment>? _danmakuSessionComments;
  DanmakuSettings? _danmakuSessionSettings;
  String _danmakuKey = '';
  bool _danmakuLoading = false;
  bool _danmakuFailed = false;

  DanmakuSession _resolveDanmakuSession(DanmakuSettings settings) {
    if (_danmakuSession == null ||
        !identical(_danmakuSessionComments, _danmakuComments) ||
        _danmakuSessionSettings != settings) {
      _danmakuSessionComments = _danmakuComments;
      _danmakuSessionSettings = settings;
      _danmakuSession = DanmakuSession(
        settings: settings,
        comments: _danmakuComments,
      );
    }
    return _danmakuSession!;
  }

  /// 当前媒体的弹幕选集（`danmaku_selections`；null = 还没选过）。
  DanmakuSelection? _danmakuSelection;

  /// 弹幕时间偏移（毫秒；正数 = 整体延后）。取自选集 `offset_ms`，
  /// 面板改动即写回（原版「弹幕偏移」面板）。
  int _danmakuOffsetMs = 0;

  /// 本地库条目（键 `db:<versionId>`）的进度落库（`user_data` 续播）。
  /// dispose 里也要写，因此缓存 AppState 引用。
  AppState? _app;
  QueueItem? _localProgressItem;

  // 悬停预览（P3-3：BIF trickplay + 原生抓帧两级来源，见 playback_preview.dart）
  final PlaybackPreview _preview = PlaybackPreview();
  PreviewThumb? _hoverThumb;
  double? _hoverFraction;
  Duration _hoverTime = Duration.zero;
  bool _hoverLoading = false;
  int _hoverSeq = 0;
  int? _lastHoverReqTs;
  ui.Image? _lastPreviewImage;
  /// 1.2.2：禁止进度条 Slider 抢夺方向键焦点（否则小窗/桌面端按左右键会一次跳十几分钟、
  /// 上下键也会误触发快进快退）。
  final FocusNode _sliderFocusNode = FocusNode(canRequestFocus: false);

  // 内封字幕读取（原生提取主路径 + MKV 索引兜底，见 embedded_subtitle_reader.dart）
  late final EmbeddedSubtitleReader _embeddedSubtitles =
      EmbeddedSubtitleReader();

  /// P5:外挂字幕编码嗅探(uchardet,`lexinema/text_encoding` 通道)。
  late final TextEncodingChannel _textEncoding = TextEncodingChannel();

  // 字幕学习
  final List<SubtitleCue> _cues = [];
  String _subName = '';

  /// 当前挂载的外挂字幕文件路径（sidecar 自动发现 / 手动添加 / 在线下载）。
  ///
  /// 原版字幕菜单会把这条外挂字幕**当轨道行**列出来（真机取证：样例片带
  /// `lexinema_sample.srt` 时菜单是「关闭 / lexinema_sample.srt / 搜索字幕… /
  /// 更多设置」）；mpv 的 `sub-file` 轨在 media_kit 的 `tracks` 里不一定出现，
  /// 所以菜单单独记这条路径作为一行。
  String _externalSubtitlePath = '';

  // 鼠标悬停查词（settings.learning.hoverLookup）：350ms 后查词典并暂停，
  // 鼠标移出单词恢复播放。浮卡不参与命中测试，点击仍走完整取词弹窗。
  Timer? _hoverWordDelay;
  Timer? _hoverWordHide;
  OverlayEntry? _hoverWordOverlay;
  String _hoverWord = '';
  Offset _hoverWordAnchor = Offset.zero;
  DictionaryEntry? _hoverWordEntry;
  bool _hoverWordLoading = false;
  bool _hoverPausedForLookup = false;
  int _hoverWordSeq = 0;
  SubtitleCue? _hoverCue;

  // 句子导航 / 字幕列表（原 PRO 功能，现为基础免费功能）：
  // `settings.learning.sentenceNavigation` 控制上一句/下一句按钮，
  // `settings.learning.subtitleList` 控制右侧列表面板与开关按钮。
  final ScrollController _subtitleScroll = ScrollController();
  int _subtitleIndex = -1;
  bool _subtitleListOpen = true;

  /// 学习条命中区：鼠标停在学习条上时不弹控制层，避免词条随控制层显隐上下跳，
  /// 导致 hover 查词刚出现就因词条移位而退出。
  final GlobalKey _learningBarKey = GlobalKey();
  bool _pointerOverLearningBar = false;

  // ── P3-2：播放模式 / 音轨字幕轨记忆 / 章节 ──
  // mpv 播放列表里每项对应的**队列下标**（「单个播放」时列表只有 1 项，
  // 列表下标与队列下标不再相等，必须走这层映射）。
  List<int> _playlistQueueIndices = const <int>[];
  // 当前可用轨道（media_kit 的 `tracks` 流；前两项固定是 auto/no）。
  Tracks _tracks = const Tracks();
  // 当前生效的轨（media_kit 的 `track` 流），用于菜单打勾。
  Track _activeTrack = const Track();
  // 记忆用的键：源行 id 取自 AppState.sourceRowId(configId)，remote_key 优先 remoteItemId。
  String? _memorySourceId;
  String _memoryKey = '';
  // 每片只应用一次记忆/偏好，避免 tracks 流反复触发抢轨。
  bool _trackPreferenceApplied = false;
  // 音轨迟到（1.1.1 真机日志 `Audio tracks not reported in time`）：
  // 超时先放行字幕、音轨后到再补选；两个标志各片复位。
  Timer? _lateAudioTimer;
  bool _lateAudioWarned = false;
  bool _lateAudioDone = false;
  static const Duration _trackProbeTimeout = Duration(milliseconds: 1500);
  // 章节（mpv `chapter-list`）。
  List<MpvChapter> _chapters = const <MpvChapter>[];
  bool _chaptersTried = false;

  // 锚定浮层的锚点：三个按钮各自一个 key，点击时用 `localToGlobal` 取屏幕矩形
  // 交给 `showPlayerPopover`（原版面板贴在按钮上沿弹出，见 `player_popover.dart`）。
  final GlobalKey _subtitleButtonKey = GlobalKey();
  final GlobalKey _rateButtonKey = GlobalKey();
  final GlobalKey _settingsButtonKey = GlobalKey();
  final GlobalKey _infoButtonKey = GlobalKey();
  final GlobalKey _playlistButtonKey = GlobalKey();
  final GlobalKey _danmakuAnchorKey = GlobalKey();

  /// 信息栏里的小圆钮（原版 2x 截图直径 44px → 22pt，白图标 13pt）。
  Widget _headerIcon({
    required Key key,
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
    String? svg,
  }) {
    return IconButton(
      key: key,
      tooltip: tooltip,
      onPressed: onTap,
      hoverColor: Colors.white.withValues(alpha: 0.16),
      highlightColor: Colors.white.withValues(alpha: 0.22),
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 28, height: 28),
      icon: svg != null
          ? _svg(svg, 15)
          : Icon(icon, size: 15, color: Colors.white),
    );
  }

  /// 锚点矩形：按钮渲染盒在屏幕坐标里的位置（浮层用它决定左右与高度）。
  Rect _anchorOf(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return Rect.zero;
    final offset = box.localToGlobal(Offset.zero);
    return offset & box.size;
  }

  @override
  void initState() {
    super.initState();
    // 全屏：原生 toggleFullScreen 是异步动画，终态由原生事件确认；
    // 系统侧（View 菜单 ⌃⌘F / 绿钮）进出全屏也走同一条路刷新图标。
    _fullscreenCtl = PlayerFullscreenController(
      host: context.read<AppState>().windowHost,
      onChanged: () {
        if (mounted) setState(() => _fullscreen = _fullscreenCtl!.isFullscreen);
      },
    )..attach();
    _fullscreen = _fullscreenCtl!.isFullscreen;
    // mpv 选项表（34 项契约，见 `playback/mpv_configuration.dart`）：
    // init 期交给 media_kit，运行期需要的那几条在首帧前 setProperty。
    final app = context.read<AppState>();
    _app = app;
    _mpvConfiguration = MpvConfiguration(
      cacheDirectory: app.playbackCacheDir,
      volume: app.settings.volume.round(),
      speed: app.defaultSpeed,
    );
    _player = Player(configuration: _mpvConfiguration.toPlayerConfiguration());
    _controller = VideoController(_player);
    // libmpv 日志 → `lexinema.playback.mpv`（原版同形：`[prefix] level: text`）。
    _mpvLogs = MpvLogBridge(player: _player)..start();
    unawaited(_mpvConfiguration.applyTo(_player));
    _playerWindow = PlayerWindowService(
      applier: (w, h) => app.windowHost.resizePlayer(w, h),
      fillWindow: () => app.settings.adaptAspectRatio,
      screenSize: _screenAvailableSize,
      // 小窗模式下调窗权归小窗（P19：小窗里连播不再把窗口拉回全尺寸）。
      pipActive: () => app.windowHost.inPictureInPicture,
    );
    _volume = app.settings.volume.toDouble();
    _baseVolume = _volume.clamp(0.0, 100.0);
    _hideTranslation = !app.settings.showTranslation;
    // 1.3.0：记住播放速度（默认开启）与窗口置顶状态。
    if (app.settings.rememberSpeed) {
      _rate = app.settings.playbackSpeed;
      unawaited(_player.setRate(_rate));
    }
    _alwaysOnTop = app.settings.playerAlwaysOnTop;
    if (_alwaysOnTop) {
      unawaited(app.windowHost.setPlayerAlwaysOnTop(true));
    }
    // 1.3.0：接入 macOS 媒体键与控制中心「正在播放」。
    NowPlayingChannel.attach(
      onPlay: () => unawaited(_player.play()),
      onPause: () => unawaited(_player.pause()),
      onTogglePlayPause: () => unawaited(_player.playOrPause()),
      onNext: () {
        final idx = _nextEpisodeIndex;
        if (idx != null) _jumpEpisode(idx);
      },
      onPrevious: () {
        final idx = _previousEpisodeIndex;
        if (idx != null) _jumpEpisode(idx);
      },
      onSeek: (pos) => unawaited(_player.seek(pos)),
    );
    _subs.addAll([
      _player.stream.position.listen((p) {
        final sentenceIndex = sentenceIndexAt(_cues, p);
        final sentenceChanged = sentenceIndex != _subtitleIndex;
        if (sentenceChanged) _subtitleIndex = sentenceIndex;
        final prevMs = _position.inMilliseconds;
        final jumped = (p - _position).abs() > const Duration(seconds: 1);
        _prevPositionMs = prevMs;
        _position = p;
        // 仅在句切换、大跳、播完或上一句/下一句/当前章节变化时重建整页；
        // 进度条、时间标签与弹幕层通过 ValueNotifier 局部刷新。
        final app = _app;
        final sentenceNav = app != null &&
            app.learningMode &&
            app.settings.sentenceNavigation &&
            _cues.isNotEmpty;
        var navTargetChanged = false;
        if (sentenceNav) {
          final prevTarget = previousSentenceTarget(_cues, p);
          final nextTarget = nextSentenceTarget(_cues, p);
          if (prevTarget != _lastPrevSentenceTarget ||
              nextTarget != _lastNextSentenceTarget) {
            _lastPrevSentenceTarget = prevTarget;
            _lastNextSentenceTarget = nextTarget;
            navTargetChanged = true;
          }
        }
        var chapterChanged = false;
        if (_showChapters && _chapters.isNotEmpty) {
          final chapterIdx = _currentChapterIndex();
          if (chapterIdx != _lastChapterIndex) {
            _lastChapterIndex = chapterIdx;
            chapterChanged = true;
          }
        }
        final shouldRebuild = sentenceChanged ||
            jumped ||
            _completed ||
            navTargetChanged ||
            chapterChanged;
        if (shouldRebuild && mounted) {
          setState(() {});
        }
        if (sentenceChanged) _scrollSubtitleListTo(sentenceIndex);
        final loopCue = _loopingCue;
        if (loopCue != null && _playing && p >= loopCue.end) {
          unawaited(_player.seek(loopCue.start));
        }
        _reporter?.tick(position: p, duration: _duration, paused: !_playing);
        // 1.1.1 片段自动跳过（模式 = 自动跳过 且当前正在片头/片尾区间内）。
        _maybeAutoSkipSegment();
        // P4：进入新字幕句时预取后续翻译（学习模式打开时）。
        final cue = _currentCue;
        if (!identical(cue, _hoverCue)) {
          _hoverCue = cue;
          if (_hoverWordOverlay != null) _hideHoverWord();
        }
        if (cue != null && !identical(cue, _lastPrefetchCue)) {
          _lastPrefetchCue = cue;
          _prefetchAhead(_cues.indexOf(cue));
        }
      }),
      _player.stream.rate.listen((r) {
        if (!mounted) return;
        setState(() => _rate = r);
        _syncNowPlaying();
      }),
      // mpv 实际音量（含音量增强，可能 >100）。滑块和「基准音量」都按
      // 0–100 记：增强状态下来的是增强后的值，不能反向覆盖基准。
      _player.stream.volume.listen((v) {
        if (!mounted) return;
        setState(() {
          _volume = v;
          // 增强/静音状态下 mpv 回来的不是用户意图值，不能反向覆盖基准。
          final base = baseVolumeFromMpv(
            mpvVolume: v,
            boostPercent: _volumeBoostPercent,
            muted: _muted,
          );
          if (base != null) _baseVolume = base;
        });
      }),
      _player.stream.duration.listen((d) {
        if (!mounted) return;
        setState(() => _duration = d);
        // mpv 把章节表挂在内层 demuxer 上：时长就绪才读得到。
        if (d > Duration.zero && !_chaptersTried) unawaited(_loadChapters());
        _syncNowPlaying();
      }),
      _player.stream.buffer.listen((b) {
        if (!mounted) return;
        _latestBuffer = b;
        if (!_controlsVisible) return;
        if ((b - _bufferNotifier.value).abs() <
            const Duration(milliseconds: 500)) {
          return;
        }
        _bufferNotifier.value = b;
      }),
      _player.stream.playing.listen((v) {
        if (!mounted) return;
        setState(() => _playing = v);
        // 暂停/恢复切换要立即上报一次(position 流暂停时不再触发)
        _reporter?.tick(position: _position, duration: _duration, paused: !v);
        _syncNowPlaying();
      }),
      _player.stream.completed.listen((v) {
        if (!mounted) return;
        setState(() => _completed = v);
        if (v) {
          _reporter?.stop(
              position: _duration > _position ? _duration : _position);
          final local = _localProgressItem;
          if (local != null) {
            _recordProgress(
                local.key, _duration > Duration.zero ? _duration : _position,
                finished: true);
          }
        }
      }),
      // 播放列表自动前进(mpv 自然播完切下一集):同步索引并跟随切换
      // 字幕/上报会话/缩略图。手动换片走 playToken → _openQueue。
      // 视频尺寸 → 播放器窗口贴合视频（原版 `Player window sized to video: WxH`）。
      _player.stream.videoParams.listen((params) {
        final w = params.dw ?? 0;
        final h = params.dh ?? 0;
        if (w <= 0 || h <= 0) return;
        unawaited(_playerWindow.sizeToVideo(w, h));
      }),
      _player.stream.playlist.listen((pl) {
        if (!mounted) return;
        final app = context.read<AppState>();
        // 「单个播放」的列表只有一项，pl.index 是**列表下标**而不是队列下标。
        final queueIndex = queueIndexFor(
          queueIndices: _playlistQueueIndices,
          playlistIndex: pl.index,
          fallback: app.queueIndex,
        );
        if (queueIndex < 0 || queueIndex >= app.queue.length) return;
        if (queueIndex == app.queueIndex) return;
        app.syncQueueIndex(queueIndex);
        _onActiveItemChanged(app, app.queue[queueIndex]);
      }),
      // 轨道列表/当前轨 → 菜单 + 一次性记忆恢复（原版 `settings.player.showAutoTracks`）。
      _player.stream.tracks.listen((tracks) {
        if (!mounted) return;
        setState(() => _tracks = tracks);
        unawaited(_applyTrackPreferenceOnce());
      }),
      _player.stream.track.listen((track) {
        if (!mounted) return;
        setState(() => _activeTrack = track);
      }),
      // 播放器错误态：原版同形日志（`Playback stopped because of an
      // unexpected error.`）+ 契约文案「播放器遇到意外错误，播放已停止。」。
      _player.stream.error.listen((error) {
        AppLog.w('lexinema.playback',
            'Playback stopped because of an unexpected error.');
        if (!mounted) return;
        setState(() {
          _playerError = true;
          _playing = false;
        });
      }),
    ]);
    _armHideTimer();
    _armSpeedTimer();
  }

  /// 每秒采样一次 mpv `cache-speed`（仅远端 + 设置打开时；暂停/停止清零）。
  void _armSpeedTimer() {
    _speedTimer?.cancel();
    _speedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      unawaited(_sampleNetworkSpeed());
    });
  }

  Future<void> _sampleNetworkSpeed() async {
    final app = _app;
    if (app == null) return;
    final show = app.settings.showNetworkSpeed &&
        _activeItemRemote &&
        _playing &&
        !_completed;
    if (!show) {
      if (_speedText.isNotEmpty) {
        if (mounted) setState(() => _speedText = '');
      }
      _networkSpeed.clear();
      return;
    }
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      final raw = await platform.getProperty('cache-speed');
      final value = num.tryParse(raw.toString()) ?? 0;
      _networkSpeed.add(value);
      final text = _networkSpeed.format();
      if (text != _speedText && mounted) setState(() => _speedText = text);
    } catch (_) {
      // 属性读取失败（本地流/引擎未就绪）不影响播放。
    }
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _hideTimer?.cancel();
    _osdTimer?.cancel();
    _countdownTimer?.cancel();
    _speedTimer?.cancel();
    _lateAudioTimer?.cancel();
    _app?.onQuitFlush = null;
    // 撤销全屏终态回调：窗口关闭后宿主仍持有闭包会调 setState（已 dispose）。
    _fullscreenCtl?.detach();
    _reporter?.stop(position: _position); // fire-and-forget
    // 本地库条目的最终进度（同步 sqlite 写，dispose 里安全）。
    final local = _localProgressItem;
    if (local != null) {
      _recordProgress(local.key, _position, finished: false);
    }
    unawaited(_mpvLogs.dispose());
    NowPlayingChannel.detach();
    _preview.dispose();
    _sliderFocusNode.dispose();
    _disposeLastPreviewImage();
    _disposeHoverLookup();
    _subtitleScroll.dispose();
    _positionNotifier.dispose();
    _bufferNotifier.dispose();
    _playerWindow.reset();
    _player.dispose();
    super.dispose();
  }

  /// 1.3.0：同步当前播放标题、时长、进度与倍速到 macOS 控制中心 Now Playing。
  void _syncNowPlaying() {
    final app = _app;
    if (app == null || app.queueIndex < 0 || app.queueIndex >= app.queue.length) {
      return;
    }
    final it = app.queue[app.queueIndex];
    unawaited(NowPlayingChannel.update(
      title: it.title,
      subtitle: it.seriesName ?? '',
      duration: _duration,
      position: _position,
      rate: _rate,
      playing: _playing,
    ));
  }

  /// 屏幕逻辑尺寸（`PlayerWindowSession` 的可用区域来源）。
  ///
  /// 必须取 **display** 而不是 `view`/`MediaQuery`：后两者在 macOS 上是**窗口**尺寸，
  /// 用它算会形成"窗口越小→目标越小"的反馈环（真机实测第一次播放把窗口从
  /// 808×624 缩到 688×459，第二次还会继续缩）。display 才是屏幕可用区域，
  /// 与原版"按视频尺寸调独立播放器窗口"的语义一致。
  ({double width, double height}) _screenAvailableSize() {
    const fallback = (width: 1380.0, height: 860.0);
    // 多窗口体系：取**本窗口**所在屏幕（View.of）。
    // 此前用 `PlatformDispatcher.views.first`，多视图下 first 可能是
    // 已拆除的视图，`.display` 触发 window.dart 的视图注册断言（真机实测）。
    final FlutterView? view = mounted ? View.maybeOf(context) : null;
    final display = view?.display;
    if (display == null) return fallback;
    final ratio =
        display.devicePixelRatio == 0 ? 1.0 : display.devicePixelRatio;
    final size = display.size;
    if (size.width <= 0 || size.height <= 0) return fallback;
    // 预留菜单栏与 Dock（原版 1100×733 的证据在 1500×1000pt 屏幕上成立）。
    return (
      width: size.width / ratio - 120,
      height: size.height / ratio - 140,
    );
  }

  void _armHideTimer() {
    _hideTimer?.cancel();
    if (_pointerOverLearningBar) return;
    // 1.2.2 修复：无论「仅在鼠标移动到边缘时显示播放器控件」是否开启，
    // 无操作 3 秒后都应自动隐藏信息栏与控制栏（避免 macOS / 小窗下控件常驻遮挡画面）。
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) {
        setState(() {
          _controlsVisible = false;
          _infoVisible = false;
        });
      }
    });
  }

  /// 指针是否落在学习条上：是则不弹控制层，避免学习条上下移动打断 hover 查词。
  bool _isOverLearningBar(Offset globalPosition) {
    final box = _learningBarKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return false;
    return (Offset.zero & box.size).contains(box.globalToLocal(globalPosition));
  }

  /// 统一的 seek 入口：失败落契约文案（1.1.1 `Failed to seek playback`）。
  ///
  /// 原版把 seek 失败做成可观测行为而不是静默异常——真机上确实会失败
  /// （日志里 `_command(seek, …)` 报错就是这么来的）。
  Future<void> _seekTo(Duration target) async {
    try {
      await _player.seek(target);
    } catch (_) {
      AppLog.w('lexinema.playback', 'Failed to seek playback');
    }
  }

  /// 音量落盘：失败落契约文案（1.1.1 `Failed to persist player volume`）。
  Future<void> _persistVolume(double value) async {
    try {
      await context.read<AppState>().settings.setVolume(value);
    } catch (_) {
      AppLog.w('lexinema.playback', 'Failed to persist player volume');
    }
  }

  /// 进度落库：失败落契约文案（1.1.1 `Failed to persist playback progress`）。
  void _recordProgress(String key, Duration position,
      {required bool finished}) {
    try {
      _app?.recordLocalPosition(key, position, finished: finished);
    } catch (_) {
      AppLog.w('lexinema.playback', 'Failed to persist playback progress');
    }
  }

  void _pokeControls() {
    // 点按画面 = 显示全部控件（边缘触发只管鼠标移动；点按行为原版未取证 D5）。
    if (!_controlsVisible || !_infoVisible) {
      if (_bufferNotifier.value != _latestBuffer) {
        _bufferNotifier.value = _latestBuffer;
      }
      setState(() {
        _controlsVisible = true;
        _infoVisible = true;
      });
    }
    _armHideTimer();
  }

  /// 播放/暂停（播完态先回到 0 再播，与播放按钮同径；空格键也走这里）。
  void _togglePlayPause() {
    if (_completed) {
      _seekTo(Duration.zero);
      unawaited(_player.play());
    } else {
      unawaited(_player.playOrPause());
    }
  }

  /// 静音/取消静音（M 键与音量按钮同径）。
  void _toggleMute() {
    setState(() {
      final next = toggleMute(
        muted: _muted,
        currentBase: _baseVolume,
        previousBase: _volumeBeforeMute,
      );
      _muted = next.muted;
      _baseVolume = next.base;
      _volumeBeforeMute = next.base;
      _player.setVolume(effectiveVolume(
        base: _baseVolume,
        boostPercent: _volumeBoostPercent,
        muted: _muted,
      ));
    });
  }

  /// 键盘音量微调（↑/↓ ±5；拖滑杆松手才落盘，键盘逐次落盘无妨——
  /// SettingsStore 值未变化时不写）。
  void _nudgeVolume(double delta) {
    final next = (_baseVolume + delta).clamp(0.0, 100.0);
    _muted = false;
    _baseVolume = next;
    _volumeBeforeMute = next > 0 ? next : 100;
    // 增强开着时键盘调音量也要按增强倍数换算给 mpv。
    _player.setVolume(effectiveVolume(
      base: next,
      boostPercent: _volumeBoostPercent,
      muted: false,
    ));
    _persistVolume(next);
  }

  Future<void> _openQueue(List<QueueItem> queue, int index,
      {Duration? keepPosition}) async {
    if (queue.isEmpty) return;
    // 换片清除上一片的错误态（错误提示只在出错的那一片停留）。
    if (_playerError && mounted) setState(() => _playerError = false);
    final app = context.read<AppState>();
    final mode = app.playbackMode;
    final current = index.clamp(0, queue.length - 1);
    // 播放模式决定交给 mpv 的列表：`单个播放` 只放当前项（见 playback_playlist.dart）。
    final indices = playlistIndices(
      length: queue.length,
      index: current,
      mode: mode,
    );
    _playlistQueueIndices = indices;
    // 续播起点：显式保持的进度（换模式重建列表）优先，否则用条目自带的
    // 服务器 positionTicks。原版把它交给 mpv 的 `start=`（见 mpv_configuration
    // 契约项 start），**不是** open 之后再 seek —— 打开后立刻 seek 会撞上
    // `_command(seek, …)` 在 `No video or audio streams selected` 之前失败的竞态
    // （真机日志逐字有这两行），续播位置就这么丢了，观众看到的是从头播。
    final resume = keepPosition ??
        ((queue[current].startPosition ?? Duration.zero) > Duration.zero
            ? queue[current].startPosition
            : null);
    final targetRate = app.settings.rememberSpeed
        ? app.settings.playbackSpeed
        : 1.0;
    await _player.setRate(targetRate);
    await _player.open(
      Playlist(
        [
          for (final i in indices)
            Media(
              queue[i].target.localPath ?? queue[i].target.url ?? '',
              httpHeaders: queue[i].target.headers,
              // 1.3.1：卡片或播放列表切集时，每条都从自身展示的进度续播而非从头开始。
              start: i == current
                  ? resume
                  : ((queue[i].startPosition ?? Duration.zero) > Duration.zero
                      ? queue[i].startPosition
                      : null),
            ),
        ],
        index: playlistStartIndex(index: current, mode: mode),
      ),
    );
    await _player.setPlaylistMode(playlistModeFor(mode));
    // 原版语义：打开媒体后落一行"是否经播放缓存"，再按视频尺寸调窗口。
    app.playbackCache.logOpened(throughCache: queue[current].throughCache);
    _playerWindow.reset();
    // 1.2.1：「开始播放时自动全屏」（默认关闭；小窗模式下不抢全屏）。
    if (app.settings.autoFullscreen &&
        !app.windowHost.inPictureInPicture &&
        !_fullscreen) {
      unawaited(_fullscreenCtl?.setFullscreen(true));
    }
    // 手动换片(含同 key 重播)强制刷新字幕/上报/缩略图
    await _onActiveItemChanged(app, queue[current], force: true);
  }

  /// 当前激活条目变化时跟随切换字幕、上报会话与 trickplay。
  /// [force] 用于手动换片;播放列表自动前进由守卫去重
  /// (playlist 流与 playToken 可能先后触发同一 item)。
  Future<void> _onActiveItemChanged(AppState app, QueueItem it,
      {bool force = false}) async {
    if (!force && _activeItemKey == it.key) return;
    // 本地库条目：上一个的进度先落库（`user_data` 续播）。
    final prevLocal = _localProgressItem;
    if (prevLocal != null && prevLocal.key != it.key) {
      _recordProgress(prevLocal.key, _position, finished: false);
    }
    _localProgressItem = it.key.startsWith('db:') ? it : null;
    // 弹幕自动匹配（启用时随片自动；关闭则不匹配，契约说明）。
    unawaited(_autoMatchDanmaku(app, it));
    _activeItemKey = it.key;
    // 换片：轨记忆按 (源行, remote_key) 重新定位；章节表清零重读。
    _memorySourceId = it.sourceId;
    _memoryKey = it.remoteItemId ?? it.key;
    _trackPreferenceApplied = false;
    _lateAudioTimer?.cancel();
    _lateAudioTimer = null;
    _lateAudioWarned = false;
    _lateAudioDone = false;
    _chapters = const <MpvChapter>[];
    _chaptersTried = false;
    // 片段（片头/片尾）换片即重查：模式全关时 ensureSegments 不发请求。
    _segments = null;
    _autoSkippedSegments.clear();
    _cancelledCountdownSegments.clear();
    _cancelSkipCountdown();
    _prevPositionMs = 0;
    _autoSkippedSegments.clear();
    // 网速显示只跟远端直连流（经播放缓存的条目网络发生在缓存层）。
    _activeItemRemote = it.target.url != null && !it.throughCache;
    _networkSpeed.clear();
    _speedText = '';
    if (mounted) setState(() {});
    await _loadSidecar(it);
    await _switchReporter(app, it);
    _loadTrickplay(it);
    unawaited(_loadChapters());
    unawaited(_loadSegments(it));
    unawaited(_loadRemoteSubtitles(app, it));
  }

  /// 远端外挂字幕（1.1.1 `downloadRemoteSubtitle` 面）：服务器条目的
  /// IsExternal 字幕流 → 经播放缓存取回字节 → 解析 cues（学习条/列表）→
  /// 登记 `external_subtitle_files`（origin=remote）。
  /// 契约日志（`lexinema.playback`）：
  /// ```text
  /// INFO Reading subtitle cues from the playback cache
  /// WARN Failed to read subtitles from the playback cache
  /// ```
  Future<void> _loadRemoteSubtitles(AppState app, QueueItem it) async {
    final rowId = _sourceRowId(app);
    if (rowId == null || _memoryKey.isEmpty) return;
    if (it.sourceId == null || it.remoteItemId == null) return;
    final src = app.sourceInstance(it.sourceId!);
    if (src is! JellyfinEmbySource) return;
    try {
      final streams =
          await src.gateway.externalSubtitleStreams(it.remoteItemId!);
      for (final stream in streams) {
        final url = src.gateway.deliveryUrl(stream);
        try {
          final bytes = await app.playbackCache.fetchThroughCache(url);
          if (bytes == null) continue;
          final name = Uri.parse(url).pathSegments.last;
          final cues = parseSubtitleFile(name, _decodeSubtitleBytes(bytes));
          if (cues.isEmpty) continue;
          AppLog.i('lexinema.playback',
              'Reading subtitle cues from the playback cache');
          if (_cues.isEmpty && mounted) {
            final title = (stream['DisplayTitle'] ?? name).toString();
            setState(() {
              _cues.addAll(cues);
              _hoverCue = null;
              _lastPrefetchCue = null;
              _subName = title;
              _subtitleIndex = -1;
            });
            _scrollSubtitleListTo(0);
          }
          app.registerExternalSubtitle(
            sourceId: rowId,
            remoteKey: _memoryKey,
            path: url,
            origin: ExternalSubtitlesRepository.originRemote,
            language: (stream['Language'] ?? '').toString(),
            title: (stream['DisplayTitle'] ?? name).toString(),
          );
          break; // 学习层只挂第一份命中的轨
        } catch (_) {
          AppLog.w('lexinema.playback',
              'Failed to read subtitles from the playback cache');
        }
      }
    } catch (_) {
      AppLog.w('lexinema.playback',
          'Failed to read subtitles from the playback cache');
    }
  }

  /// 字幕文本解码：UTF-8 优先，非法序列退 latin1（TMDB 网关同款教训）。
  static String _decodeSubtitleBytes(List<int> bytes) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return latin1.decode(bytes, allowInvalid: true);
    }
  }

  /// 查询当前条目的跳过片段（服务器 + 外部库，见 media_segment_lookup.dart）。
  Future<void> _loadSegments(QueueItem it) async {
    final app = _app;
    if (app == null) return;
    final result = await app.ensureSegments(it);
    if (!mounted || _activeItemKey != it.key) return;
    setState(() => _segments = result);
  }

  void _cancelSkipCountdown({String? suppressSegmentId}) {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    if (suppressSegmentId != null) {
      _cancelledCountdownSegments.add(suppressSegmentId);
    }
    if (_countdownSegmentId != null || _countdownSeconds != 0) {
      _countdownSegmentId = null;
      _countdownSeconds = 0;
      if (mounted) setState(() {});
    }
  }

  /// 进度推进时检查「自动跳过 / 倒计时跳过」模式（1.3.0）。
  /// * 向前拖进片头时自动跳过或启动 3 秒倒计时；
  /// * 从正片（> segment.endMs）拖回片头时，不强制跳走，停在拖到的位置并显示跳过按钮。
  void _maybeAutoSkipSegment() {
    final app = _app;
    final segments = _segments;
    if (app == null || segments == null || !_playing) return;
    final positionMs = _position.inMilliseconds;
    final segment = segments.activeAt(positionMs);
    if (segment == null || !segment.isSkippable) {
      if (_countdownSegmentId != null) _cancelSkipCountdown();
      return;
    }
    final id = '${segment.startMs}-${segment.endMs}';
    // 1.3.0 修复：从正片往回拖进片头时，标记本片段不再自动跳过，仅保留手动按钮。
    if (_prevPositionMs > segment.endMs + 500) {
      _autoSkippedSegments.add(id);
      _cancelledCountdownSegments.add(id);
      _cancelSkipCountdown();
      return;
    }
    final mode = segment.isIntro ? app.introSkipMode : app.creditsSkipMode;
    if (mode == SegmentSkipMode.auto) {
      if (!_autoSkippedSegments.add(id)) return;
      unawaited(_player.seek(Duration(milliseconds: segment.endMs)));
      return;
    }
    if (mode == SegmentSkipMode.countdown) {
      if (_cancelledCountdownSegments.contains(id) ||
          _autoSkippedSegments.contains(id) ||
          _countdownSegmentId == id) {
        return;
      }
      _countdownSegmentId = id;
      _countdownSeconds = 3;
      if (mounted) setState(() {});
      _countdownTimer?.cancel();
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted || _countdownSegmentId != id) {
          t.cancel();
          return;
        }
        if (!_playing) return;
        if (_countdownSeconds <= 1) {
          t.cancel();
          _countdownTimer = null;
          _countdownSegmentId = null;
          _countdownSeconds = 0;
          _autoSkippedSegments.add(id);
          unawaited(_player.seek(Duration(milliseconds: segment.endMs)));
          setState(() {});
        } else {
          setState(() => _countdownSeconds--);
        }
      });
    }
  }

  /// 当前激活且按模式应当显示按钮的片段（null = 不显示按钮）。
  /// 若用户从正片拖回片头（即使处于 auto 模式），也展示手动跳过按钮。
  MediaSegment? _segmentButtonTarget() {
    final app = _app;
    final segments = _segments;
    if (app == null || segments == null) return null;
    final segment = segments.activeAt(_position.inMilliseconds);
    if (segment == null || !segment.isSkippable) return null;
    final mode = segment.isIntro ? app.introSkipMode : app.creditsSkipMode;
    final id = '${segment.startMs}-${segment.endMs}';
    if (segmentModeShowsButton(mode)) return segment;
    if (mode == SegmentSkipMode.auto &&
        _cancelledCountdownSegments.contains(id)) {
      return segment;
    }
    return null;
  }

  // ───────────────────────── P3-2：轨记忆 / 章节 / 播放模式 ─────────────────────────

  /// 记忆与语言缓存使用的外键：`sources` 表行 id（本地/远端源都在表里有行）。
  int? _sourceRowId(AppState app) {
    final configId = _memorySourceId;
    if (configId == null) return null;
    return app.sourceRowId(configId);
  }

  /// 读/补字幕轨语言：`subtitle_track_languages` 里有检测结果就直接用；
  /// 没有时用轨道标题做一次启发式检测并落库（原版用真实文本检测，克隆暂无
  /// 内嵌字幕解码，故退化为标题线索，见进度文档 D5）。
  List<String> _languagesOfTrack(
    AppState app,
    int? rowId,
    SubtitleTrack track,
  ) {
    if (rowId == null) return const <String>[];
    final cached = app.subtitleTrackLanguages.languages(
      rowId,
      _memoryKey,
      track.id,
    );
    if (cached != null && cached.isNotEmpty) return cached;
    final detected = detectLanguagesFromTitle(track.title);
    if (detected.isNotEmpty) {
      try {
        app.subtitleTrackLanguages.save(rowId, _memoryKey, track.id, detected);
      } catch (_) {
        // 落库失败不影响播放
      }
    }
    return detected;
  }

  /// 打开一片后只跑一次：先恢复手动记忆，再按偏好语言自动选轨。
  ///
  /// 原版对"轨列表到得晚"有明确处理（1.1.1 真机日志逐字）：
  ///
  /// ```text
  /// WARN  [lexinema.playback] Audio tracks not reported in time, selecting them later
  /// INFO  [lexinema.playback] Selected audio track after late track probe
  /// ```
  ///
  /// 即：等 [_trackProbeTimeout] 还等不到音轨就先落 WARN 继续播，之后音轨到了
  /// 再补选并落 INFO。旧实现只要 `tracks` 流来过一次（哪怕只有 auto/no 或只有
  /// 字幕轨）就把 `_trackPreferenceApplied` 置真，迟到的音轨永远选不上——
  /// 观众听到的是默认音轨而不是记忆/偏好那条。
  Future<void> _applyTrackPreferenceOnce() async {
    final audio = realAudioTracks(_tracks);
    final subtitles = realSubtitleTracks(_tracks);
    // mpv 的 track-list 先给 auto/no，真实轨随后才到。
    if (audio.isEmpty && subtitles.isEmpty) return;
    if (_trackPreferenceApplied) {
      // 迟到的音轨：本片还没选过轨，且这次终于看到音轨 → 补选。
      if (audio.isNotEmpty && !_lateAudioDone) {
        _lateAudioDone = true;
        await _applyAudioPreference(audio);
        AppLog.i(
            'lexinema.playback', 'Selected audio track after late track probe');
      }
      return;
    }
    if (audio.isEmpty && !_lateAudioWarned) {
      // 只有字幕轨、还没等到音轨：先按超时放行一次，别让字幕/章节陪等。
      _lateAudioTimer ??= Timer(_trackProbeTimeout, () {
        if (_lateAudioWarned || _trackPreferenceApplied) return;
        if (realAudioTracks(_tracks).isNotEmpty) return;
        _lateAudioWarned = true;
        AppLog.w('lexinema.playback',
            'Audio tracks not reported in time, selecting them later');
      });
      return;
    }
    _lateAudioTimer?.cancel();
    _lateAudioTimer = null;
    _trackPreferenceApplied = true;
    _lateAudioDone = true;
    if (!mounted) return;
    final app = context.read<AppState>();
    final rowId = _sourceRowId(app);

    TrackSelection? memory;
    if (rowId != null && _memoryKey.isNotEmpty) {
      memory = app.trackSelections.get(rowId, _memoryKey);
    }
    // 音轨：记忆里的序号（真实轨列表下标）。
    final audioOrdinal = memory?.audioOrdinal;
    if (audioOrdinal != null &&
        audioOrdinal >= 0 &&
        audioOrdinal < audio.length) {
      await _player.setAudioTrack(audio[audioOrdinal]);
    }
    // 字幕：手动记忆优先于偏好语言。
    if (memory != null && memory.subtitleRemembered) {
      await _restoreRememberedSubtitle(memory, subtitles);
      return;
    }
    if (!app.showAutoTracks) return;
    final choice = pickSubtitleTrack(
      tracks: subtitles,
      preferred: app.settings.preferredSubtitleLanguageValue,
      cachedLanguages: (track) => _languagesOfTrack(app, rowId, track),
    );
    if (choice != null) await _player.setSubtitleTrack(choice.track);
  }

  /// 迟到的音轨补选（只处理音轨，字幕已按前面的逻辑落定）。
  Future<void> _applyAudioPreference(List<AudioTrack> audio) async {
    if (!mounted) return;
    final app = context.read<AppState>();
    final rowId = _sourceRowId(app);
    if (rowId == null || _memoryKey.isEmpty) return;
    final memory = app.trackSelections.get(rowId, _memoryKey);
    final ordinal = memory.audioOrdinal;
    if (ordinal == null || ordinal < 0 || ordinal >= audio.length) return;
    await _player.setAudioTrack(audio[ordinal]);
  }

  /// 恢复手动选过的字幕：外挂路径 → 序号 → 「关掉字幕」。
  Future<void> _restoreRememberedSubtitle(
    TrackSelection memory,
    List<SubtitleTrack> subtitles,
  ) async {
    final path = memory.subtitlePath;
    if (path != null && path.isNotEmpty && await File(path).exists()) {
      await _player.setSubtitleTrack(SubtitleTrack.uri(path));
      return;
    }
    final ordinal = memory.subtitleOrdinal;
    if (ordinal != null && ordinal >= 0 && ordinal < subtitles.length) {
      await _player.setSubtitleTrack(subtitles[ordinal]);
      return;
    }
    // `subtitle_remembered=1` 但没有序号/路径 = 用户当时手动关掉了字幕。
    await _player.setSubtitleTrack(SubtitleTrack.no());
  }

  Future<void> _selectAudioOrdinal(int ordinal) async {
    final audio = realAudioTracks(_tracks);
    if (ordinal < 0 || ordinal >= audio.length) return;
    final app = context.read<AppState>();
    final rowId = _sourceRowId(app);
    await _player.setAudioTrack(audio[ordinal]);
    if (!mounted) return;
    if (rowId != null && _memoryKey.isNotEmpty) {
      app.trackSelections.saveAudio(rowId, _memoryKey, ordinal);
    }
    setState(() {});
  }

  Future<void> _selectSubtitleOrdinal(int ordinal) async {
    final subtitles = realSubtitleTracks(_tracks);
    if (ordinal < 0 || ordinal >= subtitles.length) return;
    final app = context.read<AppState>();
    final rowId = _sourceRowId(app);
    await _player.setSubtitleTrack(subtitles[ordinal]);
    if (!mounted) return;
    if (rowId != null && _memoryKey.isNotEmpty) {
      app.trackSelections.saveSubtitle(rowId, _memoryKey, ordinal: ordinal);
    }
    setState(() {});
  }

  Future<void> _disableSubtitle() async {
    final app = context.read<AppState>();
    final rowId = _sourceRowId(app);
    await _player.setSubtitleTrack(SubtitleTrack.no());
    if (!mounted) return;
    if (rowId != null && _memoryKey.isNotEmpty) {
      // ordinal/path 都空 + remembered=1 → 下次播放继续关着字幕。
      app.trackSelections.saveSubtitle(rowId, _memoryKey);
    }
    setState(() {});
  }

  /// 读 mpv `chapter-list`（media_kit 没有类型化章节 API，走原生属性）。
  Future<void> _loadChapters() async {
    if (_chaptersTried) return;
    _chaptersTried = true;
    try {
      final platform = _player.platform;
      if (platform is! NativePlayer) return;
      final raw = await platform.getProperty('chapter-list');
      final parsed = parseMpvChapters(raw);
      if (!mounted) return;
      setState(() => _chapters = parsed);
    } catch (_) {
      // 属性不可读（尚未就绪/非原生后端）→ 按"没有章节"处理
    }
  }

  /// 切换播放模式：落键 + 改 mpv 列表模式；`单个播放` 与其他模式互换时重建列表
  /// （「单个播放」必须让 mpv 的列表里只有当前项，否则播完会自动前进）。
  Future<void> _applyPlaybackMode(PlaybackMode mode) async {
    final app = context.read<AppState>();
    await app.setPlaybackMode(mode);
    await _player.setPlaylistMode(playlistModeFor(mode));
    final single = mode == PlaybackMode.singleOnce;
    final needsRebuild = single
        ? _playlistQueueIndices.length != 1
        : _playlistQueueIndices.length != app.queue.length;
    if (needsRebuild && app.queue.isNotEmpty) {
      await _openQueue(
        app.queue,
        app.queueIndex < 0 ? 0 : app.queueIndex,
        keepPosition: _position,
      );
    }
    if (mounted) setState(() {});
  }

  /// 换片时结束上一个上报会话并按需开启新会话。
  Future<void> _switchReporter(AppState app, QueueItem it) async {
    final prev = _reporter;
    _reporter = null;
    // 1.2.1：结束播放和换片时不等待服务端状态回报，返回与切换更及时。
    if (prev != null) {
      unawaited(prev.stop(position: _position));
    }
    final src = it.sourceId == null ? null : app.sourceInstance(it.sourceId!);
    final rep = PlaybackReporter.tryCreate(src, it.remoteItemId ?? '');
    _reporter = rep;
    // 退出握手（P6-2 修复）：应用退出前把当前进度以 Stopped 落网。
    app.onQuitFlush = rep == null ? null : () => rep.stop(position: _position);
    if (rep != null) {
      unawaited(rep.start());
    }
  }

  /// 悬停预览来源（P3-3）：同目录 `<stem>.bif` / `Trickplay/index.bif`
  /// 命中即用；否则本地文件交给原生抓帧器（`lexinema_frame_grabber`，独立
  /// isolate，首次悬停才 open）。
  Future<void> _loadTrickplay(QueueItem it) async {
    if (mounted) {
      setState(() {
        _hoverThumb = null;
        _hoverFraction = null;
        _hoverLoading = false;
      });
    }
    _preview.dispose();
    _disposeLastPreviewImage();
    final local = it.target.localPath;
    if (local == null) return;
    BifFile? bif;
    try {
      bif = (await TrickplayPreview.find(local))?.bif;
    } catch (_) {
      // BIF 发现/解析失败不影响播放
    }
    _preview.attach(
        bif: bif, grabber: bif == null ? () => _openGrabber(local) : null);
  }

  Future<SeekPreviewSource?> _openGrabber(String local) async {
    try {
      return await FfmpegPreviewFrameGrabber.openMedia(local, timeoutMs: 5000);
    } catch (e) {
      // 库不可用 / isolate 起不来 / 媒体打不开：落契约文案后降级为「无预览」。
      AppLog.w('lexinema.playback.preview', e.toString());
      return null;
    }
  }

  void _onTrickHover(Offset local, double width) {
    // 原版「播放 → 进度条预览」关闭后不显示缩略图。
    if (!context.read<AppState>().settings.progressPreview) return;
    if (_duration <= Duration.zero) return;
    if (!_preview.hasSource) return;
    final fraction = (local.dx / width).clamp(0.0, 1.0);
    final ts = (fraction * _duration.inMilliseconds).round();
    // 1.2.1 修复：同一次悬停中若目标时间与已请求时间相差不足 500ms，
    // 仅更新指示位置而不重复取帧，避免悬停时闪出两张预览画面。
    final sameBucket =
        _lastHoverReqTs != null && (ts - _lastHoverReqTs!).abs() < 500;
    if (sameBucket && (_hoverThumb != null || _hoverLoading)) {
      setState(() {
        _hoverFraction = fraction;
        _hoverTime = Duration(milliseconds: ts);
      });
      return;
    }
    _lastHoverReqTs = ts;
    final seq = ++_hoverSeq;
    setState(() {
      _hoverFraction = fraction;
      _hoverTime = Duration(milliseconds: ts);
      if (_hoverThumb == null) _hoverLoading = true;
    });
    unawaited(_requestPreview(ts, seq));
  }

  Future<void> _requestPreview(int ts, int seq) async {
    final thumb = await _preview.frameAt(ts);
    if (!mounted || seq != _hoverSeq) return;
    _disposeLastPreviewImage();
    setState(() {
      _hoverLoading = false;
      if (thumb != null) {
        _hoverThumb = thumb;
        _hoverTime = Duration(milliseconds: thumb.timestampMs);
        _lastPreviewImage = thumb.image;
      }
    });
  }

  void _disposeLastPreviewImage() {
    _lastPreviewImage?.dispose();
    _lastPreviewImage = null;
  }

  void _clearTrickHover() {
    _hoverSeq++;
    _lastHoverReqTs = null;
    if (_hoverThumb != null || _hoverFraction != null || _hoverLoading) {
      setState(() {
        _hoverThumb = null;
        _hoverFraction = null;
        _hoverLoading = false;
      });
    }
  }

  Future<void> _loadSidecar(QueueItem it) async {
    _hideHoverWord(resume: false);
    _cues.clear();
    _hoverCue = null;
    _lastPrefetchCue = null;
    _subName = '';
    _externalSubtitlePath = '';
    _subtitleIndex = -1;
    final localPath = it.target.localPath;
    final app = context.read<AppState>();
    if (localPath != null) {
      final sidecars = await findSidecarSubtitles(localPath);
      if (sidecars.isNotEmpty) {
        // 字幕文件常见非 UTF-8 编码(GBK/Big5/Shift_JIS…):
        // 嗅探 → 原生解码,失败退回 UTF-8 宽容解码。
        final content = await _textEncoding.readTextFile(sidecars.first);
        _cues.addAll(parseSubtitleFile(sidecars.first, content));
        _subName = sidecars.first.split('/').last;
        _externalSubtitlePath = sidecars.first;
        _registerExternalSubtitle(app, sidecars.first,
            origin: ExternalSubtitlesRepository.originSidecar);
      }
      // 内封字幕（P3-3/P4 收口）：外挂没有时读容器内嵌文本轨
      // （原版 embedded_subtitle_reader + mkv_subtitle_index + 原生提取）。
      if (_cues.isEmpty) {
        try {
          // P10：内封轨语言检测（无语言标签的轨采样字幕文本 → detect →
          // `subtitle_track_languages` 缓存），再按偏好语言选轨。
          final sourceId = _sourceRowId(app);
          final resolver = (sourceId == null || _memoryKey.isEmpty)
              ? null
              : (MkvSubtitleIndex index) async {
                  final detected = await detectSubtitleTrackLanguages(
                    index: index,
                    detector: app.languageDetector,
                    cache: app.subtitleTrackLanguages,
                    sourceId: sourceId,
                    remoteKey: _memoryKey,
                    learningEnabled: app.learningMode,
                  );
                  return detected.byTrackNumber;
                };
          final cues = await _embeddedSubtitles.read(
            localPath,
            preferredLanguage: app.settings.preferredSubtitleLanguageValue.wire,
            resolveTrackLanguages: resolver,
          );
          _cues.addAll(cues.cues);
          _subName = cues.track.label;
        } on EmbeddedSubtitleException {
          // 没有内封字幕轨是常态，静默。
        } catch (_) {
          // 其他失败同样不影响播放。
        }
      }
    }
    if (mounted) {
      if (_subtitleListOpen) _scrollSubtitleListTo(_subtitleIndex);
    }
  }

  // ─────────────────── 句子导航 / 字幕列表（免费功能） ───────────────────

  /// 右侧字幕列表的自动滚动：行高固定（[LearningSubtitleListPanel.rowExtent]），
  /// 按「句下标 × 行高」定位，避免依赖每行的 GlobalKey。
  void _scrollSubtitleListTo(int index) {
    if (index < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_subtitleScroll.hasClients) return;
      final target = (index * LearningSubtitleListPanel.rowExtent)
          .clamp(0.0, _subtitleScroll.position.maxScrollExtent);
      _subtitleScroll.animateTo(
        target,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    });
  }

  /// 信息栏（顶部）高度：与 build 里的 padding + 按钮尺寸保持一致。
  ///
  /// 抽成常量是因为右侧抽屉/字幕列表的 `top` 必须让开它，否则会盖住
  /// 信息栏按钮导致点不动（P24）。
  static const double _headerBarHeight = 72;

  /// 字幕列表当前是否**真的**显示（学习模式 + 开关 + 已载入字幕三者同时成立）。
  ///
  /// 与 build 里 `showSubtitleList` 同口径；抽成 getter 是为了让 Esc 处理
  /// 和测试都能复用同一判断，避免两处条件漂移。
  bool get _subtitleListPanelVisible {
    final app = _app;
    if (app == null) return false;
    return app.learningMode &&
        app.settings.subtitleList &&
        _cues.isNotEmpty &&
        _subtitleListOpen;
  }

  void _toggleSubtitleList() {
    setState(() => _subtitleListOpen = !_subtitleListOpen);
    if (_subtitleListOpen) _scrollSubtitleListTo(_subtitleIndex);
  }

  void _seekToSentence(Duration target) {
    unawaited(_seekTo(target));
    _pokeControls();
  }

  Future<void> _pickSubtitle() async {
    final typeGroup = XTypeGroup(
        label: S.subtitleList, extensions: ['srt', 'ass', 'ssa', 'vtt']);
    final app = context.read<AppState>();
    final file = await openFile(acceptedTypeGroups: [typeGroup]);
    if (file == null) return;
    final content = await _textEncoding.readTextFile(file.path);
    await _applyExternalSubtitle(app, file.path, content,
        origin: ExternalSubtitlesRepository.originManual);
  }

  /// 外挂字幕落地的唯一入口（手动选择 / 下载 / 后续其他通道共用）：
  /// 解析 cue → 交给 mpv（sid）→ 记轨记忆 → 登记 `external_subtitle_files`。
  Future<void> _applyExternalSubtitle(AppState app, String path, String content,
      {required String origin}) async {
    // 换字幕后旧例句失效：收起悬停浮卡并清掉缓存的旧句，避免收藏/展示错句。
    _hideHoverWord(resume: false);
    final rowId = _sourceRowId(app);
    _cues
      ..clear()
      ..addAll(parseSubtitleFile(path, content));
    _hoverCue = null;
    _lastPrefetchCue = null;
    _subName = path.split('/').last;
    _externalSubtitlePath = path;
    _subtitleIndex = -1;
    _scrollSubtitleListTo(0);
    await _player.setSubtitleTrack(SubtitleTrack.uri(path));
    if (!mounted) return;
    if (rowId != null && _memoryKey.isNotEmpty) {
      app.trackSelections.saveSubtitle(rowId, _memoryKey, path: path);
      _registerExternalSubtitle(app, path, origin: origin);
    }
    setState(() {});
  }

  Future<void> _setRate(double r) async {
    if (!mounted) return;
    final clamped = r.clamp(0.5, 4.0);
    final app = context.read<AppState>();
    await _player.setRate(clamped);
    await app.updateSettings(defaultSpeed: clamped);
    if (app.settings.rememberSpeed) {
      await app.saveSetting((s) => s.setPlaybackSpeed(clamped));
    }
  }

  Future<void> _toggleAlwaysOnTop() async {
    final app = context.read<AppState>();
    final next = !_alwaysOnTop;
    await app.windowHost.setPlayerAlwaysOnTop(next);
    if (!mounted) return;
    setState(() => _alwaysOnTop = next);
    unawaited(app.saveSetting((s) => s.setPlayerAlwaysOnTop(next)));
    final zh = S.locale.languageCode == 'zh';
    _showOsd(
      next
          ? (zh ? '窗口已置顶' : 'Keep on top: On')
          : (zh ? '已取消置顶' : 'Keep on top: Off'),
      icon: next ? Icons.push_pin_rounded : Icons.push_pin_outlined,
    );
  }

  /// 外挂字幕登记（P6 收尾：`external_subtitle_files` 接线）。
  ///
  /// sidecar 自动发现与手动选择都按 `(source_id, remote_key)` 落表
  /// （同路径去重）；语言从文件名后缀线索（`movie.zh.srt`）取，取不到留空。
  void _registerExternalSubtitle(AppState app, String path,
      {required String origin}) {
    final rowId = _sourceRowId(app);
    if (rowId == null || _memoryKey.isEmpty) return;
    app.registerExternalSubtitle(
      sourceId: rowId,
      remoteKey: _memoryKey,
      path: path,
      origin: origin,
      language: _subtitleLanguageOf(path),
      title: path.split('/').last,
    );
  }

  /// 文件名里的语言线索：`xxx.zh.srt` / `xxx.chs.ass` / `xxx.en.srt`。
  static String _subtitleLanguageOf(String path) {
    final stem = path.split('/').last.toLowerCase();
    for (final token in stem.split('.')) {
      switch (token) {
        case 'zh' || 'chs' || 'cht' || 'chi' || 'zho':
          return 'zh';
        case 'en' || 'eng':
          return 'en';
        case 'ja' || 'jpn':
          return 'ja';
        case 'ko' || 'kor':
          return 'ko';
      }
    }
    return '';
  }

  SubtitleCue? get _currentCue => cueAt(_cues, _position);

  // ─────────────────────── 鼠标悬停查词（学习模式） ───────────────────────

  static String _lookupWord(String raw) => normalizeWordToken(raw).trim();

  void _onWordHover(String raw, Offset globalPosition) {
    if (!mounted) return;
    final app = context.read<AppState>();
    if (!app.learningMode || !app.settings.hoverLookup) return;
    final word = _lookupWord(raw);
    if (word.isEmpty) return;
    _hoverWordHide?.cancel();
    if (word == _hoverWord && _hoverWordOverlay != null) return;
    _hoverWordDelay?.cancel();
    _hoverWordDelay = Timer(const Duration(milliseconds: 350), () {
      if (mounted) unawaited(_startHoverLookup(word, globalPosition));
    });
  }

  void _onWordHoverExit() {
    _hoverWordDelay?.cancel();
    _hoverWordHide?.cancel();
    // 单词间隙移动时给一点宽限，避免换词时浮卡闪断。
    _hoverWordHide = Timer(const Duration(milliseconds: 180), () {
      if (mounted) _hideHoverWord();
    });
  }

  Future<void> _startHoverLookup(String word, Offset anchor) async {
    if (!mounted) return;
    final app = context.read<AppState>();
    final seq = ++_hoverWordSeq;
    _hoverWord = word;
    _hoverCue = _currentCue;
    _hoverWordAnchor = anchor;
    _hoverWordEntry = null;
    _hoverWordLoading = true;
    if (_playing && !_hoverPausedForLookup) {
      _hoverPausedForLookup = true;
      unawaited(_player.pause());
    }
    _hoverWordOverlay?.remove();
    final overlay = OverlayEntry(builder: _buildHoverOverlay);
    _hoverWordOverlay = overlay;
    Overlay.of(context, rootOverlay: true).insert(overlay);

    DictionaryEntry? entry;
    try {
      entry = await app.dictionary.lookup(word);
    } catch (_) {
      entry = null;
    }
    if (!mounted || seq != _hoverWordSeq) return;
    _hoverWordEntry = entry;
    _hoverWordLoading = false;
    overlay.markNeedsBuild();
  }

  void _toggleLoopCue(SubtitleCue cue) {
    final isZh = S.locale.languageCode == 'zh';
    final turningOff = _loopingCue?.start == cue.start;
    setState(() {
      if (turningOff) {
        _loopingCue = null;
      } else {
        _loopingCue = cue;
        unawaited(_player.seek(cue.start));
      }
    });
    _showOsd(
      turningOff
          ? (isZh ? '已关闭单句循环' : 'Sentence loop off')
          : (isZh ? '单句循环已开启' : 'Looping sentence'),
      icon: Icons.repeat_one_rounded,
    );
  }

  void _showOsd(String message, {IconData? icon}) {
    if (!mounted) return;
    _osdTimer?.cancel();
    setState(() {
      _osdMessage = message;
      _osdIcon = icon;
    });
    _osdTimer = Timer(const Duration(milliseconds: 1100), () {
      if (mounted) {
        setState(() => _osdMessage = null);
      }
    });
  }

  void _nudgeRate(double delta) {
    final next = (((_rate + delta) * 4).round() / 4.0).clamp(0.5, 4.0);
    unawaited(_setRate(next));
    final label = next == next.roundToDouble()
        ? '${next.toStringAsFixed(1)}x'
        : '${next.toStringAsFixed(2)}x';
    _showOsd(label, icon: Icons.speed_rounded);
  }

  Widget _buildHoverOverlay(BuildContext overlayContext) {
    final cleanWord = normalizeWordToken(_hoverWord);
    final vocab = context.read<VocabStore>();
    final app = context.read<AppState>();
    final saved = cleanWord.isNotEmpty && vocab.contains(cleanWord);
    final contextSentence = _currentCue?.plainText ?? _hoverCue?.plainText;
    return Positioned.fill(
      child: CustomSingleChildLayout(
        delegate: _HoverCardLayoutDelegate(anchor: _hoverWordAnchor),
        child: WordHoverCard(
          word: _hoverWord,
          entry: _hoverWordEntry,
          contextSentence: contextSentence,
          loading: _hoverWordLoading,
          saved: saved,
          onHoverEnter: () => _hoverWordHide?.cancel(),
          onHoverExit: _onWordHoverExit,
          onSpeak: cleanWord.isEmpty
              ? null
              : () => app.tts.speak(cleanWord).catchError((_) {}),
          onToggleVocab: cleanWord.isEmpty
              ? null
              : () async {
                  if (vocab.contains(cleanWord)) {
                    await vocab.remove(cleanWord);
                  } else {
                    final def = _hoverWordEntry?.definitions.firstOrNull;
                    final trans = def == null ? '' : def.meanings.join('；');
                    final mediaTitle = app.queueIndex >= 0 &&
                            app.queueIndex < app.queue.length
                        ? app.queue[app.queueIndex].title
                        : '';
                    await vocab.add(VocabEntry(
                      word: cleanWord,
                      translation: trans,
                      context: contextSentence ?? '',
                      mediaTitle: mediaTitle,
                      addedAt: DateTime.now(),
                    ));
                  }
                  if (mounted) {
                    _hoverWordOverlay?.markNeedsBuild();
                    setState(() {});
                  }
                },
        ),
      ),
    );
  }

  void _hideHoverWord({bool resume = true}) {
    _hoverWordDelay?.cancel();
    _hoverWordHide?.cancel();
    _hoverWordSeq++;
    _hoverWord = '';
    _hoverWordEntry = null;
    _hoverWordLoading = false;
    _hoverWordOverlay?.remove();
    _hoverWordOverlay = null;
    if (resume && _hoverPausedForLookup) {
      _hoverPausedForLookup = false;
      if (mounted) unawaited(_player.play());
    }
  }

  void _disposeHoverLookup() {
    _hoverWordDelay?.cancel();
    _hoverWordHide?.cancel();
    _hoverWordOverlay?.remove();
    _hoverWordOverlay = null;
  }

  /// 取词：词典（Bing）+ 生词本 + TTS（P4 学习层）。
  Future<void> _onWordTap(String word, String sentence) async {
    _hideHoverWord();
    final clean = normalizeWordToken(word);
    if (clean.isEmpty) return;
    final app = context.read<AppState>();
    final vocab = context.read<VocabStore>();

    DictionaryEntry? entry;
    try {
      entry = await app.dictionary.lookup(clean);
    } catch (_) {
      entry = null;
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: LexinemaColors.overlayCard,
      builder: (ctx) => _WordPopup(
        word: clean,
        sentence: sentence,
        entry: entry,
        saved: vocab.contains(clean),
        onSave: () async {
          await vocab.add(VocabEntry(
            word: clean,
            translation: entry?.definitions.firstOrNull?.meanings.firstOrNull ??
                entry?.pronunciation ??
                '',
            context: sentence,
            mediaTitle: _subName,
            addedAt: DateTime.now(),
          ));
        },
        onSpeak: () async {
          // 原版行为：词典页的发音 mp3（`data-mp3link`）优先，
          // 没拿到（缓存旧条目/页面没给）或播放失败时退回 Edge TTS。
          final url = entry?.usAudioUrl ?? entry?.ukAudioUrl;
          if (url != null) {
            try {
              await app.tts.playUrl(url);
              return;
            } catch (_) {/* 落到 TTS */}
          }
          await app.tts.speak(clean).catchError((_) {/* synthesize 已落日志 */});
        },
      ),
    );
  }

  Future<String> _translationFutureFor(String text, String lang) {
    final trimmed = text.trim();
    final key = '$lang::$trimmed';
    final cached = _cachedTranslationFuture;
    if (_cachedTranslationKey == key && cached != null) {
      return cached;
    }
    _cachedTranslationKey = key;
    final fut = _translateCue(trimmed);
    _cachedTranslationFuture = fut;
    unawaited(fut.then((res) {
      if (res.isEmpty && _cachedTranslationKey == key) {
        _cachedTranslationFuture = null;
        _cachedTranslationKey = null;
      }
    }));
    return fut;
  }

  /// 翻译当前句（学习条下方的译文行；命中 translation_cache 即零请求）。
  Future<String> _translateCue(String text) async {
    final app = context.read<AppState>();
    try {
      return await app.translator
          .translate(text, to: app.settings.translationLanguage);
    } catch (_) {
      return '';
    }
  }

  /// 预取当前句之后的翻译（学习模式打开时）。
  void _prefetchAhead(int index) {
    if (!_learningBar) return;
    final app = context.read<AppState>();
    if (!app.learningMode) return;
    final ahead = <String>[
      for (var i = index + 1; i < _cues.length && i <= index + 6; i++)
        _cues[i].plainText,
    ];
    app.translationPrefetch
        .prefetch(ahead, to: app.settings.translationLanguage);
  }

  Widget _svg(String name, double size) => SvgPicture.asset(
        'assets/player/$name.svg',
        width: size,
        colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
      );

  @override
  Widget build(BuildContext context) {
    final slice = context.select<AppState, _PlayerAppSlice>(
      (a) => _PlayerAppSlice(
        playToken: a.playToken,
        queueLength: a.queue.length,
        queueIndex: a.queueIndex,
        title: a.queue.isNotEmpty && a.queueIndex >= 0
            ? a.queue[a.queueIndex].title
            : S.videos,
        learningMode: a.learningMode,
        sentenceNavigation: a.settings.sentenceNavigation,
        subtitleList: a.settings.subtitleList,
        playerFillWindow: a.playerFillWindow,
        danmakuEnabled: a.settings.danmakuEnabled,
        danmakuSettings: _danmakuSettings(a),
        subtitleStyle: a.settings.playerSubtitleStyleValue,
        subtitleScale: a.settings.playerSubtitleScale,
        translationLanguage: a.settings.translationLanguage,
        inPictureInPicture: a.windowHost.inPictureInPicture,
        playbackMode: a.playbackMode,
        interfaceStyle: a.settings.interfaceStyle,
        themeMode: a.themeMode,
        uiLanguage: a.settings.uiLanguage,
      ),
    );
    final app = context.read<AppState>();
    if (_lastToken != slice.playToken) {
      _lastToken = slice.playToken;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (app.queue.isNotEmpty) {
          _openQueue(app.queue, app.queueIndex < 0 ? 0 : app.queueIndex);
        }
      });
    }
    final cue = _currentCue;
    final hasQueue = slice.queueLength > 0;
    final title = hasQueue && slice.queueIndex >= 0 ? slice.title : S.videos;
    // 原 PRO 功能，现为基础免费：学习模式打开 + 对应开关打开 + 已载入字幕。
    final sentenceNav =
        slice.learningMode && slice.sentenceNavigation && _cues.isNotEmpty;
    final subtitleListEnabled =
        slice.learningMode && slice.subtitleList && _cues.isNotEmpty;
    final previousSentence =
        sentenceNav ? previousSentenceTarget(_cues, _position) : null;
    final nextSentence =
        sentenceNav ? nextSentenceTarget(_cues, _position) : null;
    _lastPrevSentenceTarget = previousSentence;
    _lastNextSentenceTarget = nextSentence;
    final showSubtitleList = subtitleListEnabled && _subtitleListOpen;
    final subtitlePanelWidth = _subtitlePanelWidth(context);

    return Scaffold(
      backgroundColor: Colors.black,
      body: PlayerKeyboardShortcuts(
        theaterMode: _fullscreen,
        onPlayPause: () {
          final wasPlaying = _playing;
          _togglePlayPause();
          _showOsd(
            wasPlaying
                ? (S.locale.languageCode == 'zh' ? '已暂停' : 'Paused')
                : (S.locale.languageCode == 'zh' ? '继续播放' : 'Playing'),
            icon: wasPlaying
                ? Icons.pause_rounded
                : Icons.play_arrow_rounded,
          );
        },
        onSeek: (seconds) {
          _seekTo(_position + Duration(seconds: seconds));
          _showOsd(
            seconds > 0 ? '+${seconds}s' : '${seconds}s',
            icon: seconds > 0
                ? Icons.fast_forward_rounded
                : Icons.fast_rewind_rounded,
          );
        },
        onVolume: (delta) {
          _nudgeVolume(delta);
          final nextVol = (_baseVolume + delta).clamp(0, 100).round();
          _showOsd(
            '$nextVol%',
            icon: nextVol == 0
                ? Icons.volume_off_rounded
                : Icons.volume_up_rounded,
          );
        },
        onToggleMute: () {
          final willMute = !_muted;
          _toggleMute();
          _showOsd(
            willMute
                ? (S.locale.languageCode == 'zh' ? '已静音' : 'Muted')
                : '${_baseVolume.round()}%',
            icon: willMute
                ? Icons.volume_off_rounded
                : Icons.volume_up_rounded,
          );
        },
        onToggleFullscreen: _toggleFullscreen,
        onExitFullscreen: _exitFullscreen,
        onEscape: _handleEscape,
        onPreviousSentence: previousSentence == null
            ? null
            : () => _seekToSentence(previousSentence),
        onNextSentence:
            nextSentence == null ? null : () => _seekToSentence(nextSentence),
        onRepeatSentence: cue == null ? null : () => _toggleLoopCue(cue),
        onToggleTranslation: () {
          final next = !_hideTranslation;
          setState(() => _hideTranslation = next);
          unawaited(context.read<AppState>().settings.setShowTranslation(!next));
          _showOsd(
            next
                ? (S.locale.languageCode == 'zh'
                    ? '译文已隐藏'
                    : 'Translation hidden')
                : (S.locale.languageCode == 'zh'
                    ? '已显示译文'
                    : 'Translation shown'),
            icon: next
                ? Icons.visibility_off_outlined
                : Icons.visibility_outlined,
          );
        },
        onSpeedDown: () => _nudgeRate(-0.25),
        onSpeedUp: () => _nudgeRate(0.25),
        onSpeedReset: () {
          unawaited(_setRate(1.0));
          _showOsd('1.0x', icon: Icons.speed_rounded);
        },
        onToggleAlwaysOnTop: _toggleAlwaysOnTop,
        onVideoVersions: () => _openVideoVersionsDialog(context),
        child: MouseRegion(
          onHover: (e) {
            final overBar = _isOverLearningBar(e.position);
            _pointerOverLearningBar = overBar;
            if (overBar) {
              _hideTimer?.cancel();
              return;
            }
            // 锁定控制（1.2.0 `player_lock`）：锁后鼠标移动不唤出任何控件，
            // 已显示的也留在原状直到解锁（防误触）。
            if (_controlsLocked) return;
            if (!context.read<AppState>().settings.autoHideControls) {
              // 关：任意移动显示全部控件且不自动隐藏（原版说明文案）。
              _pokeControls();
              return;
            }
            // 开（默认）：仅**底部边缘**显示控制栏、**顶部边缘**显示信息栏
            // （原版说明文案）；已显示时任何移动续期，3s 无操作隐藏。
            final height = MediaQuery.sizeOf(context).height;
            final atBottom = e.localPosition.dy >= height - _edgeZone;
            final atTop = e.localPosition.dy <= _edgeZone;
            var revealed = false;
            if (atBottom && !_controlsVisible) {
              _controlsVisible = true;
              if (_bufferNotifier.value != _latestBuffer) {
                _bufferNotifier.value = _latestBuffer;
              }
              revealed = true;
            }
            if (atTop && !_infoVisible) {
              _infoVisible = true;
              revealed = true;
            }
            if (revealed) setState(() {});
            if (_controlsVisible || _infoVisible) _armHideTimer();
          },
          onExit: (_) {
            _pointerOverLearningBar = false;
            // 1.2.2：小窗模式下鼠标离开窗口时立即收起控件，避免控件常驻遮挡小画面。
            if (context.read<AppState>().windowHost.inPictureInPicture) {
              _hideTimer?.cancel();
              if (_controlsVisible || _infoVisible) {
                setState(() {
                  _controlsVisible = false;
                  _infoVisible = false;
                });
              }
              return;
            }
            _armHideTimer();
          },
          child: GestureDetector(
            onTap: _pokeControls,
            onPanStart: (_) {
              final a = context.read<AppState>();
              if (!a.windowHost.playerFullscreen &&
                  a.settings.dragToMoveWindow) {
                a.windowHost.startPlayerWindowDragging();
              }
            },
            child: Stack(
              children: [
                // 视频层:黑色背景 + 居中 letterbox(对齐原版)
                const Positioned.fill(
                  child: ColoredBox(color: Colors.black),
                ),
                Positioned.fill(
                  child: RepaintBoundary(
                    child: Video(
                      controller: _controller,
                      // 画面比例：面板三选优先；「适应」时若开着
                      // `settings.player.adaptAspectRatio`（播放器大小自适应 =
                      // 窗口贴合视频）仍按原版语义铺满窗口。
                      fit: _videoFit == VideoFit.contain && app.playerFillWindow
                          ? BoxFit.cover
                          : _videoFit.boxFit,
                      controls: NoVideoControls,
                    ),
                  ),
                ),

                // 播放器错误态（原版文案「播放器遇到意外错误，播放已停止。」；
                // error 流 → 契约日志 + 居中提示，控件仍可操作）。
                if (_playerError)
                  Positioned.fill(
                    child: ColoredBox(
                      color: Colors.black54,
                      child: Center(
                        child: Text(
                          S.unexpectedPlayerError,
                          style: const TextStyle(
                              fontSize: 14, color: Colors.white),
                        ),
                      ),
                    ),
                  ),

                // 弹幕画面层（1.2.0 _DanmakuLayer 同位；设置过滤在层内做）
                if (slice.danmakuEnabled && _danmakuComments.isNotEmpty)
                  Positioned.fill(
                    child: DanmakuLayer(
                      key: ValueKey(
                          'danmaku-$_danmakuKey-${_danmakuComments.length}'),
                      session: _resolveDanmakuSession(slice.danmakuSettings),
                      settings: slice.danmakuSettings,
                      positionListenable: _positionNotifier,
                    ),
                  ),

                // 学习字幕层（原文词组 + 译文行，P4 学习层接线）
                //
                // 1.2.0：字号/颜色/背景/位置来自播放器字幕样式
                // （`settings.player.subtitleStyle` + `subtitleScale`，面板
                // `player_subtitle_style_panel`）。「原始字幕样式」开着时
                // 忽略这些设置（用字幕文件自带 ASS 样式，由 mpv 侧渲染）。
                if (_learningBar && _cues.isNotEmpty && cue != null)
                  Positioned(
                    left: 0,
                    // 字幕列表展开时让出右侧面板宽度，学习条不被遮住。
                    right: showSubtitleList ? subtitlePanelWidth + 16 : 0,
                    // 控制层出现时上抬；「字幕位置」再把字幕按画面高度百分比抬高。
                    bottom: (_controlsVisible ? 120 : 28) +
                        MediaQuery.sizeOf(context).height *
                            (app.settings.playerSubtitleStyleValue
                                    .positionPercent /
                                100),
                    child: KeyedSubtree(
                      key: _learningBarKey,
                      child: _LearningBar(
                        cue: cue,
                        style: _subtitleAssOverride
                            ? null
                            : app.settings.playerSubtitleStyleValue,
                        scale: app.settings.playerSubtitleScale,
                        onWordTap: (w) => _onWordTap(w, cue.plainText),
                        onWordHover: _onWordHover,
                        onWordHoverExit: _onWordHoverExit,
                        onSpeakSentence: () => app.tts
                            .speak(cue.plainText, chinese: false)
                            .catchError((_) {}),
                        onSpeakTranslation: () async {
                          final text = await _translationFutureFor(
                              cue.plainText, slice.translationLanguage);
                          if (text.isNotEmpty) {
                            await app.tts
                                .speak(text, chinese: true)
                                .catchError((_) {});
                          }
                        },
                        hasTranslation: true,
                        translationFuture: _hideTranslation
                            ? null
                            : _translationFutureFor(
                                cue.plainText, slice.translationLanguage),
                        hideTranslation: _hideTranslation,
                        onToggleTranslation: () {
                          final next = !_hideTranslation;
                          setState(() => _hideTranslation = next);
                          unawaited(context
                              .read<AppState>()
                              .settings
                              .setShowTranslation(!next));
                        },
                        looping: _loopingCue?.start == cue.start,
                        onToggleLoop: () => _toggleLoopCue(cue),
                        isWordSaved: (w) {
                          final clean = normalizeWordToken(w);
                          return clean.isNotEmpty &&
                              context.read<VocabStore>().contains(clean);
                        },
                      ),
                    ),
                  ),

                // 跳过片段按钮（1.1.1）：条目带片段数据且模式为「显示按钮/自动检测」
                // 时，进入片头/片尾区间显示对应按钮（Netflix 式右下角浮层）。
                // 快捷键与状态 OSD 反馈胶囊（IINA / Infuse 风格毛玻璃微提示）
                Positioned(
                  top: 64,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: Center(
                      child: AnimatedOpacity(
                        opacity: _osdMessage != null ? 1 : 0,
                        duration: const Duration(milliseconds: 160),
                        curve: Curves.easeOut,
                        child: AnimatedScale(
                          scale: _osdMessage != null ? 1.0 : 0.94,
                          duration: const Duration(milliseconds: 160),
                          curve: Curves.easeOutCubic,
                          child: _osdMessage == null
                              ? const SizedBox.shrink()
                              : GlassSurface(
                                  darkOverlay: true,
                                  borderRadius: BorderRadius.circular(
                                    LexinemaColors.pillRadius,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 14, vertical: 7),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (_osdIcon != null) ...[
                                        Icon(_osdIcon,
                                            size: 16, color: Colors.white),
                                        const SizedBox(width: 6),
                                      ],
                                      Text(
                                        _osdMessage!,
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.white,
                                          fontFeatures: [
                                            FontFeature.tabularFigures()
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ),
                ),

                if (_segmentButtonTarget() case final segment?)
                  Positioned(
                    right: showSubtitleList ? subtitlePanelWidth + 24 : 24,
                    // 字幕列表展开时学习条左移，这里再抬高一层，避免两个浮层叠在一起。
                    bottom: _controlsVisible
                        ? (showSubtitleList ? 235 : 142)
                        : (showSubtitleList ? 145 : 40),
                    child: GlassSurface(
                      darkOverlay: true,
                      borderRadius:
                          BorderRadius.circular(LexinemaColors.pillRadius),
                      child: Material(
                        color: Colors.transparent,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            InkWell(
                              onTap: () {
                                final id = '${segment.startMs}-${segment.endMs}';
                                _cancelSkipCountdown();
                                _autoSkippedSegments.add(id);
                                _player.seek(
                                    Duration(milliseconds: segment.endMs));
                              },
                              hoverColor: Colors.white.withValues(alpha: 0.12),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 16, vertical: 9),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.skip_next_rounded,
                                        size: 18, color: Colors.white),
                                    const SizedBox(width: 6),
                                    Text(
                                      _countdownSegmentId ==
                                                  '${segment.startMs}-${segment.endMs}' &&
                                              _countdownSeconds > 0
                                          ? '${segment.isIntro ? S.skipIntro : S.skipCredits} (${_countdownSeconds}s)'
                                          : (segment.isIntro
                                              ? S.skipIntro
                                              : S.skipCredits),
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            if (_countdownSegmentId ==
                                    '${segment.startMs}-${segment.endMs}' &&
                                _countdownSeconds > 0) ...[
                              Container(
                                width: 1,
                                height: 18,
                                color: Colors.white24,
                              ),
                              InkWell(
                                onTap: () => _cancelSkipCountdown(
                                  suppressSegmentId:
                                      '${segment.startMs}-${segment.endMs}',
                                ),
                                hoverColor:
                                    Colors.white.withValues(alpha: 0.12),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 9),
                                  child: Text(
                                    S.cancel,
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      color: Colors.white70,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),

                // 顶部标题行(信息栏;边缘显隐独立于控制栏,见 _edgeZone)
                //
                // 注意：`Positioned` 必须是 `Stack` 的**直接子项**。早前把它包在
                // `AnimatedOpacity` 里，Positioned 的 parent 就不是 RenderStack，
                // 结果是这些"非定位子项"反过来决定了 Stack 的高度（真机实测 96），
                // 视频区和控件层一起被压扁。正确写法是 Positioned 在外、透明度在内。
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  // 隐藏时必须忽略指针：透明层仍参与命中测试，会吞掉学习条的点击。
                  child: IgnorePointer(
                    ignoring: !_infoVisible,
                    child: AnimatedOpacity(
                      opacity: _infoVisible ? 1 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(74, 14, 18, 18),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: const [0.0, 0.55, 1.0],
                            colors: [
                              Colors.black.withValues(alpha: 0.64),
                              Colors.black.withValues(alpha: 0.22),
                              Colors.transparent,
                            ],
                          ),
                        ),
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 110),
                              child: Text(
                                title,
                                maxLines: 1,
                                textAlign: TextAlign.center,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                  shadows: [
                                    Shadow(
                                      color: Color(0x80000000),
                                      blurRadius: 6,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            Align(
                              alignment: Alignment.centerRight,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (_speedText.isNotEmpty) ...[
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color:
                                            Colors.black.withValues(alpha: 0.42),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: Colors.white
                                              .withValues(alpha: 0.14),
                                        ),
                                      ),
                                      child: Text(
                                        _speedText,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: Colors.white70,
                                          fontFeatures: [
                                            FontFeature.tabularFigures()
                                          ],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                  ],
                                  GlassSurface(
                                    darkOverlay: true,
                                    borderRadius: BorderRadius.circular(
                                      LexinemaColors.pillRadius,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 4, vertical: 2),
                                    showShadow: LexinemaColors.isLiquidGlass,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        _headerIcon(
                                          key: _pinButtonKey,
                                          tooltip: S.locale.languageCode == 'zh'
                                              ? (_alwaysOnTop
                                                  ? '取消置顶 (T)'
                                                  : '窗口置顶 (T)')
                                              : (_alwaysOnTop
                                                  ? 'Unpin window (T)'
                                                  : 'Keep on top (T)'),
                                          icon: _alwaysOnTop
                                              ? Icons.push_pin_rounded
                                              : Icons.push_pin_outlined,
                                          onTap: _toggleAlwaysOnTop,
                                        ),
                                        if (app.settings.danmakuEnabled)
                                          _headerIcon(
                                            key: _danmakuAnchorKey,
                                            tooltip: S.danmaku,
                                            icon: Icons.comment_outlined,
                                            svg: 'danmaku',
                                            onTap: () => _danmakuMenu(context),
                                          ),
                                        _headerIcon(
                                          key: _infoButtonKey,
                                          tooltip: S.playbackDetails,
                                          icon: Icons.info_outline,
                                          onTap: () => _detailsMenu(context),
                                        ),
                                        _headerIcon(
                                          key: _playlistButtonKey,
                                          tooltip: S.playlist,
                                          icon: Icons.menu,
                                          onTap: () => setState(() =>
                                              _showPlaylist = !_showPlaylist),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

                // 底部控制层:进度条贴边 + 按钮行（Positioned 必须是 Stack 直接子项）
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  // 隐藏时忽略指针：透明层仍参与命中测试，会吞掉学习条的点击。
                  child: IgnorePointer(
                    ignoring: !_controlsVisible,
                    child: AnimatedOpacity(
                      opacity: _controlsVisible ? 1 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            stops: const [0.0, 0.55, 1.0],
                            colors: LexinemaColors.isClassic
                                ? [
                                    Colors.black.withValues(alpha: 0.86),
                                    Colors.black.withValues(alpha: 0.42),
                                    Colors.transparent,
                                  ]
                                : [
                                    Colors.black.withValues(
                                      alpha: LexinemaColors.isLiquidGlass
                                          ? 0.48
                                          : 0.68,
                                    ),
                                    Colors.black.withValues(alpha: 0.18),
                                    Colors.transparent,
                                  ],
                          ),
                        ),
                        padding: LexinemaColors.isClassic
                            ? const EdgeInsets.fromLTRB(12, 24, 12, 8)
                            : EdgeInsets.fromLTRB(
                                LexinemaColors.isLiquidGlass ? 22 : 16,
                                22,
                                LexinemaColors.isLiquidGlass ? 22 : 16,
                                LexinemaColors.isLiquidGlass ? 16 : 12,
                              ),
                        child: GlassSurface(
                          darkOverlay: true,
                          sigma: _controlsVisible
                              ? LexinemaColors.glassBlurSigma
                              : 0.0,
                          borderRadius: BorderRadius.circular(
                            LexinemaColors.isClassic
                                ? 0
                                : LexinemaColors.pillRadius,
                          ),
                          color: LexinemaColors.isClassic
                              ? Colors.transparent
                              : LexinemaColors.playerOverlaySurface,
                          border: !LexinemaColors.isClassic,
                          showShadow: !LexinemaColors.isClassic,
                          padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _trickSlider(),
                            Row(
                              children: [
                                // 左组（原版取证：快退15 / 播放 / 快进15 / 时间）。
                                // 队列跳转不在控制栏——原版收在播放列表抽屉里点击跳转。
                                if (sentenceNav)
                                  _ctrlBtn(
                                    S.previousSentence,
                                    null,
                                    previousSentence == null
                                        ? null
                                        : () =>
                                            _seekToSentence(previousSentence),
                                    fallbackIcon: Icons.navigate_before,
                                  ),
                                _ctrlBtn(
                                  S.rewind,
                                  null,
                                  () => _player.seek(
                                      _position - const Duration(seconds: 15)),
                                  icon: const _SkipSecondsIcon(
                                      seconds: 15, forward: false),
                                ),
                                _ctrlBtn(
                                  _playing ? 'pause' : 'play',
                                  _playing ? 'pause' : 'play',
                                  _togglePlayPause,
                                  size: 34,
                                ),
                                _ctrlBtn(
                                  S.fastForward,
                                  null,
                                  () => _player.seek(
                                      _position + const Duration(seconds: 15)),
                                  icon: const _SkipSecondsIcon(
                                      seconds: 15, forward: true),
                                ),
                                if (sentenceNav)
                                  _ctrlBtn(
                                    S.nextSentence,
                                    null,
                                    nextSentence == null
                                        ? null
                                        : () => _seekToSentence(nextSentence),
                                    fallbackIcon: Icons.navigate_next,
                                  ),
                                // 上一集/下一集（1.1.1 起桌面串池已有的
                                // `player_previous_episode` / `player_next_episode`；
                                // 队列里存在同剧集的相邻条目时才可用）。
                                _ctrlBtn(
                                  S.previousEpisode,
                                  'skip-previous',
                                  _previousEpisodeIndex == null
                                      ? null
                                      : () =>
                                          _jumpEpisode(_previousEpisodeIndex!),
                                ),
                                _ctrlBtn(
                                  S.nextEpisode,
                                  'skip-next',
                                  _nextEpisodeIndex == null
                                      ? null
                                      : () => _jumpEpisode(_nextEpisodeIndex!),
                                ),
                                const SizedBox(width: 10),
                                ValueListenableBuilder<Duration>(
                                  valueListenable: _positionNotifier,
                                  builder: (_, position, __) => Text(
                                    '${_fmt(position)} / ${_fmt(_duration)}',
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w500,
                                      color: Colors.white70,
                                      fontFeatures: [
                                        FontFeature.tabularFigures()
                                      ],
                                    ),
                                  ),
                                ),
                                // 右组按钮较少但仍可能遇窄窗：放进横向滚动区，
                                // 宽窗口靠 reverse 贴右，窄窗口可滚动而不溢出。
                                Expanded(
                                  child: ScrollConfiguration(
                                    behavior: ScrollConfiguration.of(context)
                                        .copyWith(scrollbars: false),
                                    child: SingleChildScrollView(
                                      scrollDirection: Axis.horizontal,
                                      reverse: true,
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (subtitleListEnabled)
                                            _ctrlBtn(
                                              _subtitleListOpen
                                                  ? S.hideSubtitleList
                                                  : S.showSubtitleList,
                                              null,
                                              _toggleSubtitleList,
                                              fallbackIcon: Icons.list_alt,
                                            ),
                                          _ctrlBtn(
                                            S.subtitles,
                                            'subtitles',
                                            () => _subtitleMenu(context),
                                            anchorKey: _subtitleButtonKey,
                                          ),
                                          _volumeControl(),
                                          _ctrlBtn(
                                            S.playSpeed,
                                            null,
                                            () => _rateMenu(context),
                                            fallbackIcon: Icons.speed,
                                            anchorKey: _rateButtonKey,
                                          ),
                                          // 原版齿轮开的是**锚定面板**（小窗/音量增强/
                                          // 章节/播放模式），不是播放列表抽屉——
                                          // 抽屉在信息栏的播放列表按钮（见 `_headerActions`）。
                                          _ctrlBtn(
                                            S.settings,
                                            null,
                                            () => _settingsMenu(context),
                                            fallbackIcon: Icons.settings,
                                            anchorKey: _settingsButtonKey,
                                          ),
                                          // 小窗态：全屏钮换**还原钮**（原版
                                          // `_buildPictureInPicture` 在控制层里
                                          // 构建小窗 UI；normalscreen 字形即
                                          // 还原/退出语义，播放器资产无专属图标）。
                                          app.windowHost.inPictureInPicture
                                              ? _ctrlBtn(
                                                  S.smallWindow,
                                                  'normalscreen',
                                                  _togglePictureInPicture,
                                                )
                                              : _ctrlBtn(
                                                  _fullscreen
                                                      ? S.exitFullscreen
                                                      : S.fullscreen,
                                                  _fullscreen
                                                      ? 'normalscreen'
                                                      : 'fullscreen',
                                                  _toggleFullscreen,
                                                ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

                // 抽屉打开期间的全屏透明手势层：点击面板外任意处关闭。
                // 右侧面板（300pt 全高）会盖住控制栏右端自己的开关按钮，
                // 没有这层时抽屉打开后无法收起（P17.1 用户实测）。
                if (_showPlaylist || showSubtitleList || _showChapters)
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() {
                        _showPlaylist = false;
                        _subtitleListOpen = false;
                        _showChapters = false;
                      }),
                    ),
                  ),

                // 章节抽屉（原版：右侧 300pt 全高，三个抽屉互斥）
                if (_showChapters) _chaptersPanel(),

                // 播放列表面板(右侧)
                if (_showPlaylist) _playlistPanel(app),

                // 字幕列表(右侧，原 PRO 功能；学习模式 + settings.learning.subtitleList)
                if (showSubtitleList) _subtitleListPanel(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 进度条 + BIF trickplay 悬停预览（悬停平滑加粗 + 片段与章节标记）。
  Widget _trickSlider() {
    return LayoutBuilder(builder: (context, cons) {
      final w = cons.maxWidth;
      final trackH = _sliderHovered ? 5.5 : 3.5;
      final thumbR = _sliderHovered ? 7.0 : 5.0;
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _sliderHovered = true),
        onHover: (e) => _onTrickHover(e.localPosition, w),
        onExit: (_) {
          if (_sliderHovered) setState(() => _sliderHovered = false);
          _clearTrickHover();
        },
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: trackH,
                activeTrackColor: LexinemaColors.overlayAccent,
                inactiveTrackColor: Colors.white.withValues(alpha: 0.22),
                secondaryActiveTrackColor:
                    Colors.white.withValues(alpha: 0.42),
                thumbColor: Colors.white,
                overlayColor:
                    LexinemaColors.overlayAccent.withValues(alpha: 0.24),
                thumbShape: RoundSliderThumbShape(enabledThumbRadius: thumbR),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
              ),
              child: AnimatedBuilder(
                animation:
                    Listenable.merge([_positionNotifier, _bufferNotifier]),
                builder: (_, __) {
                  final maxMs = _duration.inMilliseconds
                      .toDouble()
                      .clamp(1.0, double.infinity);
                  return Slider(
                    focusNode: _sliderFocusNode,
                    max: maxMs,
                    value: _positionNotifier.value.inMilliseconds
                        .toDouble()
                        .clamp(0.0, maxMs),
                    secondaryTrackValue: _bufferNotifier.value.inMilliseconds
                        .toDouble()
                        .clamp(0.0, maxMs),
                    onChanged: (v) =>
                        _player.seek(Duration(milliseconds: v.round())),
                  );
                },
              ),
            ),
            ..._segmentMarkerWidgets(w),
            if (_hoverFraction != null &&
                (_hoverThumb != null || _hoverLoading))
              Positioned(
                left: (_hoverFraction! * w)
                        .clamp(88.0, (w - 88).clamp(88.0, double.infinity)) -
                    88,
                bottom: 30,
                child: _TrickPreview(
                  thumb: _hoverThumb,
                  loading: _hoverLoading,
                  time: _fmt(_hoverTime),
                ),
              ),
          ],
        ),
      );
    });
  }

  /// 进度条上的片段区间标记几何：Material Slider 两侧各留 thumb 半径的内边距，
  /// 轨道宽 = w - 10；区间按毫秒比例映射到轨道。
  List<Widget> _segmentMarkerWidgets(double w) {
    final segments = _segments;
    final durationMs = _duration.inMilliseconds;
    if (segments == null || durationMs <= 0) return const [];
    final trackWidth = w - 10.0;
    final markers = <Widget>[];
    for (final segment in segments.segments) {
      if (!segment.isSkippable) continue;
      final left = 5.0 + segment.startMs / durationMs * trackWidth;
      final right = 5.0 + segment.endMs / durationMs * trackWidth;
      if (right <= left) continue;
      markers.add(
        Positioned(
          left: left,
          width: right - left,
          top: 0,
          bottom: 0,
          child: IgnorePointer(
            child: Align(
              child: Container(
                  height: 3, color: Colors.amber.withValues(alpha: 0.7)),
            ),
          ),
        ),
      );
    }
    return markers;
  }

  Widget _ctrlBtn(String tooltip, String? svgName, VoidCallback? onTap,
      {double size = 22,
      IconData? fallbackIcon,
      Widget? icon,
      Key? anchorKey}) {
    return IconButton(
      key: anchorKey,
      tooltip: tooltip,
      onPressed: onTap,
      hoverColor: Colors.white.withValues(alpha: 0.14),
      highlightColor: Colors.white.withValues(alpha: 0.22),
      splashRadius: 20,
      icon: icon ??
          (svgName != null
              ? _svg(svgName, size)
              : Icon(
                  fallbackIcon,
                  size: size,
                  color: onTap == null ? Colors.white30 : Colors.white,
                )),
    );
  }

  /// 音量：喇叭（点击静音/恢复）+ 内联滑块（原版控制栏形态，拖动实时生效）。
  Widget _volumeControl() {
    final slider = SizedBox(
      width: 80,
      child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 3,
          activeTrackColor: Colors.white,
          inactiveTrackColor: Colors.white24,
          thumbColor: Colors.white,
          overlayColor: Colors.white24,
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
          overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
        ),
        child: Slider(
          max: 100,
          // 滑块位置跟**基准音量**（不含增强），否则增强后滑块会顶到最右。
          value: _baseVolume.clamp(0, 100),
          onChanged: (v) {
            _muted = false;
            _baseVolume = v;
            _volumeBeforeMute = v > 0 ? v : 100;
            _player.setVolume(effectiveVolume(
              base: v,
              boostPercent: _volumeBoostPercent,
              muted: false,
            ));
          },
          // 松手才落盘（settings.player.volume，0–100 整数形态）。
          onChangeEnd: _persistVolume,
        ),
      ),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: _muted ? S.unmute : S.mute,
          onPressed: _toggleMute,
          icon: _svg(
              _muted || _baseVolume == 0 ? 'volume-mute' : 'volume-high', 20),
        ),
        slider,
      ],
    );
  }

  /// 字幕菜单（原版 `playback_subtitle_menu.dart`，真机取证 2026-10-25）：
  /// 锚定在字幕按钮上方的浮层——「关闭」+ 每条字幕轨 + 分隔线 +
  /// 「搜索字幕…」+「更多设置 ›」（展开后是「添加本地字幕…」/「字幕偏移」）。
  ///
  /// 与原版一致的两点行为差异（较旧克隆）：
  /// * 不再用底部 sheet（原版是贴着按钮的浮层，见 `player_popover.dart`）；
  /// * 「生词本」与「学习条开关」不在字幕菜单里——原版这两个入口不在该菜单
  ///   （字幕菜单只有关闭/轨道/搜索/更多设置），学习条开关留在设置窗口。
  Future<void> _subtitleMenu(BuildContext context) async {
    final subtitles = realSubtitleTracks(_tracks);
    final labels = <String>[
      for (var i = 0; i < subtitles.length; i++)
        _subtitleTrackLabel(subtitles[i], i),
      // 外挂字幕（sidecar / 手动 / 下载）作为额外一行，标签用文件名
      // ——原版就是这个形态（`lexinema_sample.srt`）。
      if (_externalSubtitlePath.isNotEmpty && _cues.isNotEmpty)
        _subName.isEmpty ? _externalSubtitlePath.split('/').last : _subName,
    ];
    var expandMore = false;

    await showPlayerPopover(
      context: context,
      anchor: _anchorOf(_subtitleButtonKey),
      width: PlaybackSubtitleMenu.panelWidth,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setPanelState) => PlaybackSubtitleMenu(
          tracks: labels,
          expandMore: expandMore,
          onDisable: () {
            Navigator.of(ctx).pop();
            _disableSubtitle();
          },
          onSelectTrack: (i) {
            Navigator.of(ctx).pop();
            if (i < subtitles.length) {
              _selectSubtitleOrdinal(i);
            } else {
              _reselectExternalSubtitle();
            }
          },
          onSearch: () {
            Navigator.of(ctx).pop();
            unawaited(_openSubtitleSearch());
          },
          onToggleMore: () => setPanelState(() => expandMore = !expandMore),
          onAddLocal: () {
            Navigator.of(ctx).pop();
            _pickSubtitle();
          },
          onSubtitleOffset: () {
            Navigator.of(ctx).pop();
            unawaited(_openSubtitleOffset());
          },
          onSubtitleStyle: () {
            Navigator.of(ctx).pop();
            unawaited(_openSubtitleStyle());
          },
        ),
      ),
    );
  }

  /// 重新挂回已记住的外挂字幕（外挂行被点选时；mpv 侧可能被切走）。
  Future<void> _reselectExternalSubtitle() async {
    if (_externalSubtitlePath.isEmpty) return;
    await _player.setSubtitleTrack(SubtitleTrack.uri(_externalSubtitlePath));
    if (mounted) setState(() {});
  }

  /// 字幕偏移面板（原版 `playback_subtitle_offset_panel.dart`）：±0.1s 步进 +
  /// 直接输入，写到 mpv `sub-delay`。
  Future<void> _openSubtitleOffset() async {
    final platform = _player.platform;
    var offsetMs = _subtitleOffsetMs;
    final controller =
        TextEditingController(text: (offsetMs / 1000).toStringAsFixed(1));
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: LexinemaColors.overlayCard,
        title: Text(S.subtitleOffset,
            style: const TextStyle(fontSize: 15, color: Colors.white)),
        content: StatefulBuilder(
          builder: (ctx, setDialogState) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.remove, color: Colors.white),
                onPressed: () {
                  offsetMs = (offsetMs - 100).clamp(-60000, 60000);
                  controller.text = (offsetMs / 1000).toStringAsFixed(1);
                  setDialogState(() {});
                  _applySubtitleOffset(offsetMs);
                },
              ),
              SizedBox(
                width: 76,
                child: TextField(
                  controller: controller,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(isDense: true),
                  onSubmitted: (v) {
                    final parsed = double.tryParse(v.trim());
                    if (parsed == null) return;
                    offsetMs = (parsed * 1000).round().clamp(-60000, 60000);
                    _applySubtitleOffset(offsetMs);
                  },
                ),
              ),
              IconButton(
                icon: const Icon(Icons.add, color: Colors.white),
                onPressed: () {
                  offsetMs = (offsetMs + 100).clamp(-60000, 60000);
                  controller.text = (offsetMs / 1000).toStringAsFixed(1);
                  setDialogState(() {});
                  _applySubtitleOffset(offsetMs);
                },
              ),
              TextButton(
                onPressed: () {
                  offsetMs = 0;
                  controller.text = '0.0';
                  setDialogState(() {});
                  _applySubtitleOffset(0);
                },
                child: Text(S.resetDefaults,
                    style:
                        const TextStyle(color: LexinemaColors.overlayAccent)),
              ),
            ],
          ),
        ),
      ),
    );
    controller.dispose();
    // 对话框被点外部关闭时也要把最后一次的值写回 mpv。
    if (platform is NativePlayer) {
      await platform.setProperty('sub-delay', (offsetMs / 1000).toString());
    }
  }

  /// 字幕样式面板（原版 1.2.0 `playback_subtitle_style_panel.dart`）。
  ///
  /// 改动即落两个偏好键（`settings.player.subtitleStyle` 单键 JSON +
  /// `settings.player.subtitleScale`），播放器字幕层按它渲染；「原始字幕样式」
  /// 只改会话状态（契约无对应键）。
  Future<void> _openSubtitleStyle() async {
    final app = context.read<AppState>();
    await showPlayerPopover(
      context: context,
      anchor: _anchorOf(_subtitleButtonKey),
      width: PlaybackSubtitleStylePanel.panelWidth,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setPanelState) => PlaybackSubtitleStylePanel(
          style: app.settings.playerSubtitleStyleValue,
          scale: app.settings.playerSubtitleScale,
          assOverride: _subtitleAssOverride,
          onStyleChanged: (next) {
            setPanelState(() {});
            unawaited(
                app.saveSetting((s) => s.setPlayerSubtitleStyleValue(next)));
          },
          onScaleChanged: (value) {
            setPanelState(() {});
            unawaited(app.saveSetting((s) => s.setPlayerSubtitleScale(value)));
          },
          onAssOverrideChanged: (value) {
            setPanelState(() => _subtitleAssOverride = value);
            setState(() => _subtitleAssOverride = value);
          },
          onReset: () {
            setPanelState(() {});
            unawaited(app.saveSetting((s) => s.resetPlayerSubtitleStyle()));
            unawaited(app.saveSetting((s) => s.setPlayerSubtitleScale(
                SettingsStore.defaultPlayerSubtitleScale)));
          },
          onClose: () => Navigator.of(ctx).pop(),
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  /// 写 mpv `sub-delay`（秒，正数＝字幕延后）。
  Future<void> _applySubtitleOffset(int milliseconds) async {
    setState(() => _subtitleOffsetMs = milliseconds);
    final platform = _player.platform;
    if (platform is NativePlayer) {
      await platform.setProperty('sub-delay', (milliseconds / 1000).toString());
    }
  }

  /// 字幕搜索（原版 `subtitle_search_panel.dart`）：OpenSubtitles 关键词搜索。
  Future<void> _openSubtitleSearch() async {
    final app = context.read<AppState>();
    final queryController =
        TextEditingController(text: _currentMediaSearchQuery(app));
    final results = <OsSubtitleHit>[];
    var loading = false;
    String? error;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          Future<void> runSearch() async {
            final q = queryController.text.trim();
            if (q.isEmpty) return;
            setDialogState(() {
              loading = true;
              error = null;
            });
            try {
              final client = OpenSubtitlesClient(
                  apiKey: app.osApiKey,
                  username: app.osUsername,
                  password: app.osPassword);
              await client.login();
              // 原版按 moviehash + 文件名搜（`subtitles/opensubtitles_client.dart`
              // 的 `search(hash:, fileSize:, fileName:, languages:)`）；本地文件才
              // 有可算的 hash，远端流退化为纯文件名查询。
              final local = _currentLocalPath(app);
              var hash = '';
              var fileSize = 0;
              if (local != null) {
                try {
                  hash = await movieHash(local);
                  fileSize = await File(local).length();
                } catch (_) {
                  hash = '';
                }
              }
              final hits = await client.search(
                hash: hash,
                fileSize: fileSize,
                fileName: q,
                languages: app.settings.searchSubtitleLanguage,
              );
              setDialogState(() => results
                ..clear()
                ..addAll(hits));
            } catch (e) {
              setDialogState(() => error = e.toString());
            } finally {
              setDialogState(() => loading = false);
            }
          }

          return AlertDialog(
            backgroundColor: LexinemaColors.overlayCard,
            title: Text(S.searchSubtitle,
                style: const TextStyle(fontSize: 15, color: Colors.white)),
            content: SizedBox(
              width: 420,
              height: 360,
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: queryController,
                          style: const TextStyle(color: Colors.white),
                          onSubmitted: (_) => runSearch(),
                          decoration: const InputDecoration(isDense: true),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.search, color: Colors.white),
                        onPressed: runSearch,
                      ),
                    ],
                  ),
                  if (loading)
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: LinearProgressIndicator(minHeight: 2),
                    ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(error!,
                          style: const TextStyle(
                              fontSize: 12, color: Colors.redAccent)),
                    ),
                  Expanded(
                    child: results.isEmpty
                        ? Center(
                            child: Text(
                              loading ? S.loadingSubtitle : S.noSubtitles,
                              style: const TextStyle(
                                  fontSize: 12,
                                  color: LexinemaColors.overlayTextSecondary),
                            ),
                          )
                        : ListView.builder(
                            itemCount: results.length,
                            itemBuilder: (ctx, i) {
                              final hit = results[i];
                              return ListTile(
                                dense: true,
                                title: Text(hit.release,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontSize: 12, color: Colors.white)),
                                subtitle: Text(hit.language,
                                    style: const TextStyle(fontSize: 11)),
                                onTap: () async {
                                  final path =
                                      await _downloadSubtitle(app, hit);
                                  if (path == null || !ctx.mounted) return;
                                  Navigator.of(ctx).pop();
                                  await _loadSubtitleFromPath(path);
                                },
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    queryController.dispose();
  }

  /// 搜索框初值：优先当前文件名（去扩展名），否则队列标题。
  String _currentMediaSearchQuery(AppState app) {
    final item = (app.queueIndex >= 0 && app.queueIndex < app.queue.length)
        ? app.queue[app.queueIndex]
        : null;
    final raw = item?.title ?? '';
    final name = raw.isEmpty
        ? ''
        : raw
            .split('/')
            .last
            .replaceAll(RegExp(r'\.(mp4|mkv|avi|mov|webm)$'), '');
    return name;
  }

  /// 当前条目的本地文件路径（远端流返回 null；只有本地文件能算 moviehash）。
  String? _currentLocalPath(AppState app) {
    if (app.queueIndex < 0 || app.queueIndex >= app.queue.length) return null;
    return app.queue[app.queueIndex].target.localPath;
  }

  /// 字幕偏移（毫秒），本片内有效（mpv `sub-delay`；原版无持久化键）。
  int _subtitleOffsetMs = 0;

  /// 下载字幕到播放缓存目录并返回本地路径（失败返回 null，不弹二次错误）。
  Future<String?> _downloadSubtitle(AppState app, OsSubtitleHit hit) async {
    try {
      final client = OpenSubtitlesClient(
          apiKey: app.osApiKey,
          username: app.osUsername,
          password: app.osPassword);
      await client.login();
      // `/download` 返回的是临时下载直链（原版同样两步），再取文件体。
      final link = await client.downloadSubtitle(hit.fileId);
      if (link.isEmpty) return null;
      final http = HttpClient();
      try {
        final res = await (await http.getUrl(Uri.parse(link))).close();
        if (res.statusCode != 200) return null;
        final bytes =
            await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
        final dir = Directory('${app.playbackCacheDir}/subtitles');
        await dir.create(recursive: true);
        final suffix =
            hit.release.isEmpty ? 'subtitle-${hit.fileId}' : hit.release;
        final file = File('${dir.path}/$suffix.srt');
        await file.writeAsBytes(bytes, flush: true);
        return file.path;
      } finally {
        http.close(force: true);
      }
    } catch (_) {
      return null;
    }
  }

  /// 把外挂字幕文件挂到 mpv，同时刷新字幕 cue / 学习层 / 记忆。
  ///
  /// [origin] 区分来源（本地手动选择 / OpenSubtitles 下载），落
  /// `external_subtitle_files.origin`；其余流程与「添加本地字幕…」一致。
  Future<void> _loadSubtitleFromPath(String path,
      {String origin = ExternalSubtitlesRepository.originOpenSubtitles}) async {
    final app = context.read<AppState>();
    final content = await _textEncoding.readTextFile(path);
    await _applyExternalSubtitle(app, path, content, origin: origin);
  }

  /// 音轨菜单：切 mpv audio track 并写 `track_selections.audio_ordinal`。
  Future<void> _audioMenu() async {
    // 轨道是**异步**到达的（真机日志 `Audio tracks not reported in time` 就是
    // 迟到的情形）。此前在点开菜单那一刻把 `realAudioTracks(_tracks)` 抓成快照，
    // 若轨道随后才到，菜单会一直显示「没有可用音轨」，用户以为坏了（P24）。
    // 改成跟着播放器的 tracks/track 流重建，轨道迟到时列表自己长出来。
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: LexinemaColors.overlayCard,
      // 用 StreamBuilder 跟着播放器的 `tracks` / `track` 流走（本 State 不是
      // Listenable，不能直接当 AnimatedBuilder 的 animation）。
      builder: (ctx) => StreamBuilder<Tracks>(
        stream: _player.stream.tracks,
        initialData: _tracks,
        builder: (ctx, tracksSnap) => StreamBuilder<Track>(
          stream: _player.stream.track,
          initialData: _activeTrack,
          builder: (ctx, trackSnap) {
            final audio = realAudioTracks(tracksSnap.data ?? _tracks);
            final selectedId = (trackSnap.data ?? _activeTrack).audio.id;
            return SafeArea(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ListTile(
                      leading:
                          const Icon(Icons.graphic_eq, color: Colors.white70),
                      title: Text(S.audioTracks,
                          style: TextStyle(fontSize: 14, color: Colors.white)),
                    ),
                    for (var i = 0; i < audio.length; i++)
                      ListTile(
                        leading:
                            const Icon(Icons.audiotrack, color: Colors.white70),
                        title: Text(_audioTrackLabel(audio[i], i),
                            style: const TextStyle(
                                fontSize: 14, color: Colors.white)),
                        trailing: selectedId == audio[i].id
                            ? const Icon(Icons.check,
                                size: 18, color: Colors.white70)
                            : null,
                        onTap: () {
                          Navigator.pop(ctx);
                          _selectAudioOrdinal(i);
                        },
                      ),
                    if (audio.isEmpty)
                      ListTile(
                        leading: const Icon(Icons.info_outline,
                            color: Colors.white38),
                        title: Text(S.noAudioTracks,
                            style:
                                TextStyle(fontSize: 14, color: Colors.white54)),
                      ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// 章节菜单：mpv `chapter-list`；空表落原版文案「这个视频没有章节」。
  Future<void> _chaptersMenu() async {
    // 原版形态（真机取证 2026-10-25）：章节是**右侧全高抽屉**（300pt 宽，
    // 通栏到底，滚动区）。旧实现是底部 sheet，与齿轮面板里的「章节 ›」不符。
    setState(() => _showChapters = true);
  }

  /// 播放模式菜单：四项原版文案，落 `settings.player.playbackMode`。
  static IconData _modeIcon(PlaybackMode mode) => switch (mode) {
        PlaybackMode.sequential => Icons.arrow_forward,
        PlaybackMode.listLoop => Icons.repeat,
        PlaybackMode.singleLoop => Icons.repeat_one,
        PlaybackMode.singleOnce => Icons.looks_one,
      };

  /// 当前播放位置所在章节（最后一个起点 ≤ 当前位置）。
  int _currentChapterIndex() {
    var index = -1;
    for (var i = 0; i < _chapters.length; i++) {
      if (_chapters[i].start <= _position) {
        index = i;
      } else {
        break;
      }
    }
    return index;
  }

  String _audioTrackLabel(AudioTrack track, int index) {
    final title = track.title?.trim() ?? '';
    final language = track.language?.trim() ?? '';
    final channels = track.channels?.trim() ?? '';
    final parts = [
      if (title.isNotEmpty) title,
      if (language.isNotEmpty) language,
      if (channels.isNotEmpty) channels,
    ];
    if (parts.isNotEmpty) return parts.join(' · ');
    return S.audioTrackN('${index + 1}');
  }

  String _subtitleTrackLabel(SubtitleTrack track, int index) {
    final title = track.title?.trim() ?? '';
    final language = track.language?.trim() ?? '';
    final parts = [
      if (title.isNotEmpty) title,
      if (language.isNotEmpty) language,
    ];
    if (parts.isNotEmpty) return parts.join(' · ');
    return S.subtitleTrackN('${index + 1}');
  }

  /// 全屏切换（原生 `toggleFullScreen`，动画异步）。
  ///
  /// 与剧场模式（`AppState.theaterMode`）区分：那个管主窗口侧栏，这个管
  /// 播放器窗口的真实全屏。
  Future<void> _toggleFullscreen() async {
    final ok = await _fullscreenCtl?.toggle() ?? false;
    if (!mounted || !ok) return;
    setState(() => _fullscreen = _fullscreenCtl!.isFullscreen);
    // 切换后把控制层亮出来，否则用户看不到状态变化（观感像「没反应」）。
    _pokeControls();
  }

  /// Esc 的统一出口（P24）：按「浮层 → 抽屉 → 小窗 → 全屏」的顺序收一层，
  /// 每按一次只退一层。
  ///
  /// 此前 Esc 只在全屏时绑定「退出全屏」，于是：小窗里按 Esc 没反应、
  /// 抽屉打开时按 Esc 也没反应（只能点画面外）。
  Future<void> _handleEscape() async {
    // 1) 取词/悬停浮层（最上层）。
    if (_hoverWordOverlay != null || _hoverWord.isNotEmpty) {
      _hideHoverWord();
      return;
    }
    // 2) 右侧抽屉（三者互斥，关掉当前打开的那个）。
    // 注意字幕列表的实际显示还取决于「学习模式 + 开关 + 已载入字幕」，
    // 只看 `_subtitleListOpen` 会在没字幕时白吞一次 Esc。
    final subtitleListShown = _subtitleListPanelVisible;
    if (_showPlaylist || _showChapters || subtitleListShown) {
      setState(() {
        _showPlaylist = false;
        _showChapters = false;
        if (subtitleListShown) _subtitleListOpen = false;
      });
      return;
    }
    // 3) 小窗 → 还原。
    final app = _app;
    if (app != null && app.windowHost.inPictureInPicture) {
      if (await app.windowHost.exitPictureInPicture() && mounted) {
        setState(() {});
      }
      return;
    }
    // 4) 全屏 → 退出全屏。
    await _exitFullscreen();
  }

  /// 退出全屏（Esc）；已不在全屏则什么都不做。
  Future<void> _exitFullscreen() async {
    final ok = await _fullscreenCtl?.exit() ?? false;
    if (!mounted || !ok) return;
    setState(() => _fullscreen = _fullscreenCtl!.isFullscreen);
  }

  /// 小窗开关（原版 `_togglePictureInPicture` 符号同径）：小窗里再点 = 还原；
  /// 不在小窗 = 进小窗（成功后收起抽屉——300pt 抽屉比小窗还宽）。
  Future<void> _togglePictureInPicture() async {
    final app = context.read<AppState>();
    if (await app.windowHost.exitPictureInPicture()) {
      if (mounted) setState(() {});
      return;
    }
    // 全屏态下先进小窗会得到两套几何冲突的窗口（原生全屏仍在，小窗就把窗口
    // 缩到 250pt 高但仍在全屏 Space 里）。先退出全屏再进小窗（P24）。
    if (_fullscreen) {
      final exited = await _fullscreenCtl?.setFullscreen(false) ?? false;
      if (!mounted) return;
      if (exited) setState(() => _fullscreen = _fullscreenCtl!.isFullscreen);
    }
    final ratio = _videoAspectRatio();
    if (await app.windowHost.enterPictureInPicture(ratio) && mounted) {
      setState(() {
        _showPlaylist = false;
        _showChapters = false;
        _subtitleListOpen = false;
      });
    }
  }

  /// 齿轮面板（原版 `playback_settings_menu.dart`，真机取证 2026-10-25）。
  ///
  /// 原版齿轮点开的是**锚定在齿轮上方的浮层**，四行内容固定：
  /// 小窗模式 / 音量增强（带 `+N%` 与滑块）/ 章节（右侧 `›` 展开全高侧栏）/
  /// 播放模式（四个方块，选中块底色高亮、图标与文字转强调蓝）。
  ///
  /// 与旧实现的关键差异（旧实现是底部 sheet，且混进了「播放速度」ChoiceChip、
  /// 「视频完全铺满窗口」「音量增强」两个 swtich）——原版这两项属于**设置窗口**的
  /// 播放页（`settings.player.adaptAspectRatio`），播放器面板里没有。
  Future<void> _settingsMenu(BuildContext context) async {
    final app = context.read<AppState>();
    var boostPercent = _volumeBoostPercent;
    var fit = _videoFit;
    var locked = _controlsLocked;
    await showPlayerPopover(
      context: context,
      anchor: _anchorOf(_settingsButtonKey),
      width: PlaybackSettingsPanel.panelWidth,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setPanelState) => PlaybackSettingsPanel(
          mode: app.playbackMode,
          volumeBoostPercent: boostPercent,
          videoFit: fit,
          onSelectVideoFit: (next) {
            setPanelState(() => fit = next);
            setState(() => _videoFit = next);
          },
          controlsLocked: locked,
          onToggleControlsLocked: () {
            final next = !locked;
            setPanelState(() => locked = next);
            setState(() => _controlsLocked = next);
            if (!next) _pokeControls();
          },
          onOpenVideoVersions: () {
            Navigator.of(ctx).pop();
            unawaited(_openVideoVersionsDialog(context));
          },
          onTogglePictureInPicture: () {
            Navigator.of(ctx).pop();
            unawaited(_togglePictureInPicture());
          },
          onVolumeBoostChanged: (percent) {
            setPanelState(() => boostPercent = percent);
            _applyVolumeBoost(percent);
          },
          onOpenChapters: () {
            Navigator.of(ctx).pop();
            unawaited(_chaptersMenu());
          },
          onSelectMode: (mode) {
            Navigator.of(ctx).pop();
            unawaited(_applyPlaybackMode(mode));
          },
        ),
      ),
    );
  }

  // ---------- 弹幕（1.2.0 引擎面：自动匹配 / 搜索 / 导入 / 渲染） ----------

  /// 设置快照（引擎与渲染层都吃它；设置窗口改动即时生效）。
  DanmakuSettings _danmakuSettings(AppState app) => DanmakuSettings(
        enabled: app.settings.danmakuEnabled,
        fontSize: app.settings.danmakuFontSize,
        opacity: app.settings.danmakuOpacity,
        area: app.settings.danmakuArea,
        speed: app.settings.danmakuSpeed,
        showScroll: app.settings.danmakuShowScroll,
        showTop: app.settings.danmakuShowTop,
        showBottom: app.settings.danmakuShowBottom,
        showFixed: app.settings.danmakuShowFixed,
        showColored: app.settings.danmakuShowColored,
        conversion: app.settings.danmakuConversion,
        blockRules: app.settings.danmakuBlockRules.split('\n'),
        offsetMs: _danmakuOffsetMs,
      );

  /// 当前媒体的弹幕 API 基址（`settings.danmaku.apis` 第一行；空=官方源）。
  String? _danmakuApiBase(AppState app) {
    final line = app.settings.danmakuApis
        .split('\n')
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => '');
    return line.isEmpty ? null : line;
  }

  /// 自动匹配（原版口径：启用弹幕后随媒体自动匹配；关闭时不匹配也不显示按钮）。
  ///
  /// 1.2.0 起按 `danmaku_selections` 分三路（串池错误串
  /// `Failed to read danmaku selection`）：
  /// * 记住的是**本地文件**（`kind=local`）→ 重新解析该 XML 装载；
  /// * 记住的是**远端选集**（`kind=episode`）→ 直接按 `episode_id` 重新拉取，
  ///   不再匹配（原版 `Danmaku match failed` / `Danmaku fetched api=` 两条
  ///   日志分别对应「匹配」与「按选集取」）；
  /// * 没有选集 → 走文件名匹配（`matchMode=fileNameOnly`）。
  Future<void> _autoMatchDanmaku(AppState app, QueueItem it) async {
    if (!app.settings.danmakuEnabled) return;
    final key = it.key;
    if (_danmakuKey == key &&
        (_danmakuComments.isNotEmpty || _danmakuLoading)) {
      return;
    }
    _danmakuKey = key;
    // 换片：选集与偏移按 (源行, remote_key) 重新定位。
    final rowId = _sourceRowId(app);
    _danmakuSelection = (rowId == null || _memoryKey.isEmpty)
        ? null
        : app.danmakuSelectionFor(rowId, _memoryKey);
    _danmakuOffsetMs = _danmakuSelection?.offsetMs ?? 0;
    if (mounted) {
      setState(() {
        _danmakuLoading = true;
        _danmakuFailed = false;
      });
    }
    final remembered = _danmakuSelection;
    final apiBase = _danmakuApiBase(app) ??
        (remembered?.apiId?.isNotEmpty == true ? remembered!.apiId : null);
    try {
      if (remembered != null && remembered.kind == DanmakuSelectionKind.local) {
        await _loadDanmakuFromLocalSelection(remembered, expectedKey: key);
        return;
      }
      final client = DandanplayClient(apiBase: apiBase);
      try {
        if (remembered != null &&
            remembered.kind == DanmakuSelectionKind.episode &&
            remembered.episodeId != null) {
          final comments = await client.comments(
            remembered.episodeId!,
            chConvert: _danmakuSettings(app).conversion ? 1 : 0,
          );
          if (!mounted || _danmakuKey != key) return;
          AppLog.i(DandanplayClient.subsystem,
              'Danmaku fetched api=${client.apiBase} episode=${remembered.episodeId}');
          setState(() {
            _danmakuComments = comments;
            _danmakuLoading = false;
            _danmakuFailed = false;
          });
          return;
        }
        final matches = await client.match(it.title);
        if (!mounted || _danmakuKey != key) return;
        if (matches.isEmpty) {
          setState(() => _danmakuLoading = false);
          return;
        }
        AppLog.i(DandanplayClient.subsystem,
            'Danmaku match api=${client.apiBase} matches=${matches.length}');
        await _loadDanmakuComments(
          client,
          matches.first,
          it.title,
          it: it,
          expectedKey: key,
        );
      } finally {
        client.close();
      }
    } catch (_) {
      // 网络失败不打断播放；面板给「弹幕加载失败」+ 重试。
      AppLog.w(DandanplayClient.subsystem, 'Failed to load danmaku');
      if (mounted && _danmakuKey == key) {
        setState(() {
          _danmakuLoading = false;
          _danmakuFailed = true;
        });
      }
    }
  }

  /// 按记住的本地 XML 选集重新装载（文件被删/改坏 → 契约两条错误串）。
  Future<void> _loadDanmakuFromLocalSelection(
    DanmakuSelection sel, {
    String? expectedKey,
  }) async {
    final path = sel.localPath;
    final file = (path == null || path.isEmpty) ? null : File(path);
    if (file == null || !await file.exists()) {
      AppLog.w('lexinema.danmaku', 'Failed to read danmaku selection');
      if (mounted && (expectedKey == null || _danmakuKey == expectedKey)) {
        setState(() {
          _danmakuLoading = false;
          _danmakuFailed = true;
        });
      }
      return;
    }
    try {
      final comments = _parseDanmakuBytes(await file.readAsBytes());
      if (!mounted || (expectedKey != null && _danmakuKey != expectedKey)) {
        return;
      }
      setState(() {
        _danmakuComments = comments;
        _danmakuLoading = false;
        _danmakuFailed = false;
      });
    } on DanmakuFileParseException {
      AppLog.w('lexinema.danmaku', 'Failed to read danmaku selection');
      if (mounted && (expectedKey == null || _danmakuKey == expectedKey)) {
        setState(() {
          _danmakuLoading = false;
          _danmakuFailed = true;
        });
      }
    }
  }

  /// 解析 XML 弹幕字节（UTF-8 优先，非法序列退 latin1 —— 与字幕解码同口径）。
  static List<DanmakuComment> _parseDanmakuBytes(List<int> bytes) {
    String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      text = latin1.decode(bytes, allowInvalid: true);
    }
    return DanmakuFileParser().parse(text);
  }

  /// 记住当前媒体的弹幕选集（`danmaku_selections`，幂等覆盖）。
  void _rememberDanmakuSelection(
    AppState app, {
    required DanmakuSelectionKind kind,
    required String title,
    String? apiId,
    int? episodeId,
    String? localPath,
  }) {
    final rowId = _sourceRowId(app);
    if (rowId == null || _memoryKey.isEmpty) return;
    final selection = DanmakuSelection(
      sourceId: rowId,
      remoteKey: _memoryKey,
      kind: kind,
      title: title,
      apiId: apiId,
      episodeId: episodeId,
      localPath: localPath,
      offsetMs: _danmakuOffsetMs,
    );
    app.saveDanmakuSelection(selection);
    _danmakuSelection = selection;
  }

  /// 拉取并装载某集弹幕。
  ///
  /// 简繁转换走两条路，结果一致：请求侧把开关带给 dandanplay 的 `chConvert`
  /// （0 原始 / 1 简体），渲染侧 `DanmakuSession` 再用本地字符表兜一次
  /// （自建/镜像源可能忽略 `chConvert`）。[it] 非空时顺带落 `danmaku_selections`
  /// 选集，下次开片直接按选集取。
  Future<void> _loadDanmakuComments(
    DandanplayClient client,
    DanmakuMatch match,
    String title, {
    QueueItem? it,
    String? expectedKey,
  }) async {
    final app = context.read<AppState>();
    final settings = _danmakuSettings(app);
    final comments = await client.comments(
      match.episodeId,
      chConvert: settings.conversion ? 1 : 0,
    );
    if (!mounted || (expectedKey != null && _danmakuKey != expectedKey)) {
      return;
    }
    setState(() {
      _danmakuComments = comments;
      _danmakuLoading = false;
      _danmakuFailed = false;
    });
    _rememberDanmakuSelection(
      app,
      kind: DanmakuSelectionKind.episode,
      title: match.label.isEmpty ? title : match.label,
      apiId: client.apiBase,
      episodeId: match.episodeId,
    );
  }

  /// 弹幕面板（信息栏 💬 下方弹出，形态同播放详情）。
  Future<void> _danmakuMenu(BuildContext context) async {
    final app = context.read<AppState>();
    await showPlayerPopover(
      context: context,
      anchor: _anchorOf(_danmakuAnchorKey),
      width: 240,
      below: true,
      builder: (ctx) => _DanmakuPanel(
        status: _danmakuStatusText(app),
        statusFailed: _danmakuFailed,
        onRetry: _danmakuFailed
            ? () {
                Navigator.of(ctx).pop();
                final item =
                    app.queueIndex >= 0 && app.queueIndex < app.queue.length
                        ? app.queue[app.queueIndex]
                        : null;
                if (item != null) unawaited(_autoMatchDanmaku(app, item));
              }
            : null,
        onSearch: () {
          Navigator.of(ctx).pop();
          unawaited(_danmakuSearchDialog(context));
        },
        onAdd: () {
          Navigator.of(ctx).pop();
          unawaited(_danmakuImport(context));
        },
        offsetLabel: _danmakuComments.isEmpty ? null : _danmakuOffsetLabel(),
        onOffset: _danmakuComments.isEmpty
            ? null
            : () {
                Navigator.of(ctx).pop();
                unawaited(_openDanmakuOffset());
              },
        onDelete: _danmakuSelection == null
            ? null
            : () {
                Navigator.of(ctx).pop();
                _deleteDanmakuSelection(app);
              },
      ),
    );
  }

  /// 弹幕偏移的显示文本（`+0.5s` / `-1.2s`，与原版偏移面板同口径）。
  String _danmakuOffsetLabel() {
    final seconds = _danmakuOffsetMs / 1000;
    final sign = seconds > 0 ? '+' : '';
    return '$sign${seconds.toStringAsFixed(1)}s';
  }

  /// 弹幕偏移面板（原版 `player_danmaku_offset_panel`）：±0.1s 步进 + 直接输入，
  /// 落 `danmaku_selections.offset_ms`（失败落 `Failed to save danmaku offset`）。
  Future<void> _openDanmakuOffset() async {
    var offsetMs = _danmakuOffsetMs;
    final controller =
        TextEditingController(text: (offsetMs / 1000).toStringAsFixed(1));
    void apply(int next, StateSetter setPanelState) {
      offsetMs = next.clamp(-60000, 60000);
      controller.text = (offsetMs / 1000).toStringAsFixed(1);
      setPanelState(() {});
      _applyDanmakuOffset(offsetMs);
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('player_danmaku_offset_panel'),
        backgroundColor: LexinemaColors.overlayCard,
        title: Text(S.danmakuOffsetTitle,
            style: const TextStyle(fontSize: 15, color: Colors.white)),
        content: StatefulBuilder(
          builder: (ctx, setPanelState) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.remove, color: Colors.white),
                onPressed: () => apply(offsetMs - 100, setPanelState),
              ),
              SizedBox(
                width: 76,
                child: TextField(
                  controller: controller,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(isDense: true),
                  onSubmitted: (v) {
                    final parsed = double.tryParse(v.trim());
                    if (parsed == null) return;
                    apply((parsed * 1000).round(), setPanelState);
                  },
                ),
              ),
              IconButton(
                icon: const Icon(Icons.add, color: Colors.white),
                onPressed: () => apply(offsetMs + 100, setPanelState),
              ),
              TextButton(
                onPressed: () => apply(0, setPanelState),
                child: Text(S.resetDefaults,
                    style:
                        const TextStyle(color: LexinemaColors.overlayAccent)),
              ),
            ],
          ),
        ),
      ),
    );
    controller.dispose();
  }

  /// 写弹幕偏移：只改渲染快照（`DanmakuSession` 的整体平移）+ 落选集行。
  void _applyDanmakuOffset(int milliseconds) {
    if (!mounted) return;
    setState(() => _danmakuOffsetMs = milliseconds);
    final app = _app;
    final rowId = app == null ? null : _sourceRowId(app);
    if (app == null || rowId == null || _memoryKey.isEmpty) return;
    app.saveDanmakuOffset(rowId, _memoryKey, milliseconds);
    final current = _danmakuSelection;
    if (current != null) {
      _danmakuSelection = current.copyWith(offsetMs: milliseconds);
    }
  }

  /// 删除当前弹幕选集（列表清空 + 落库删除；下次开片重新匹配）。
  void _deleteDanmakuSelection(AppState app) {
    final rowId = _sourceRowId(app);
    if (rowId != null && _memoryKey.isNotEmpty) {
      app.removeDanmakuSelection(rowId, _memoryKey);
    }
    setState(() {
      _danmakuSelection = null;
      _danmakuComments = const [];
      _danmakuOffsetMs = 0;
      _danmakuFailed = false;
      _danmakuKey = '';
    });
  }

  String _danmakuStatusText(AppState app) {
    if (_danmakuLoading) return S.danmakuLoading;
    if (_danmakuFailed) return S.danmakuLoadFailed;
    if (_danmakuComments.isEmpty) return S.danmakuNotLoaded;
    return S.danmakuLoadedCount(_danmakuComments.length);
  }

  /// 搜索弹幕（dandanplay 文件名匹配 → 选集装载）。
  Future<void> _danmakuSearchDialog(BuildContext context) async {
    final app = context.read<AppState>();
    final current = app.queueIndex >= 0 && app.queueIndex < app.queue.length
        ? app.queue[app.queueIndex]
        : null;
    final picked = await showDialog<_DanmakuPick>(
      context: context,
      builder: (ctx) => _DanmakuSearchDialog(
        apiBase: _danmakuApiBase(app),
        initialQuery: current?.title ?? '',
        chConvert: _danmakuSettings(app).conversion ? 1 : 0,
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _danmakuComments = picked.comments;
      _danmakuLoading = false;
      _danmakuFailed = false;
    });
    _rememberDanmakuSelection(
      app,
      kind: DanmakuSelectionKind.episode,
      title: picked.match.label.isEmpty
          ? (current?.title ?? '')
          : picked.match.label,
      apiId: picked.apiBase,
      episodeId: picked.match.episodeId,
    );
  }

  /// 添加弹幕（导入本地 XML 文件；解析失败落契约文案）。
  Future<void> _danmakuImport(BuildContext context) async {
    final app = context.read<AppState>();
    const typeGroup = XTypeGroup(label: 'danmaku', extensions: ['xml']);
    final file = await openFile(acceptedTypeGroups: [typeGroup]);
    if (file == null) {
      AppLog.w(DanmakuFileParser.subsystem, 'Failed to pick a danmaku file');
      return;
    }
    try {
      final comments = _parseDanmakuBytes(await file.readAsBytes());
      if (!mounted) return;
      setState(() {
        _danmakuComments = comments;
        _danmakuLoading = false;
        _danmakuFailed = false;
      });
      _rememberDanmakuSelection(
        app,
        kind: DanmakuSelectionKind.local,
        title: file.name,
        localPath: file.path,
      );
    } on DanmakuFileParseException {
      AppLog.w(DanmakuFileParser.subsystem, 'Failed to import a danmaku file');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(S.danmakuUnparseableFile)),
        );
      }
    } catch (_) {
      AppLog.w(DanmakuFileParser.subsystem, 'Failed to import a danmaku file');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(S.danmakuUnparseableFile)),
        );
      }
    }
  }

  /// 右侧「播放详情」面板（1.3.0：打开时收起其他已展开侧栏，避免叠在一起）。
  Future<void> _detailsMenu(BuildContext context) async {
    if (_showPlaylist) {
      setState(() => _showPlaylist = false);
    }
    final rows = await _collectDetails();
    if (!mounted || !context.mounted) return;
    await showPlayerPopover(
      context: context,
      anchor: _anchorOf(_infoButtonKey),
      width: 296,
      // 原版取证：播放详情贴在信息栏 ⓘ 按钮**下方**（浮层默认朝上生长，
      // ⓘ 在窗口顶部会开出屏外——P19.3 实测「详情看不到」的根因）。
      below: true,
      builder: (ctx) => _DetailsPanel(
        initialRows: rows,
        onRefresh: _collectDetails,
      ),
    );
  }

  /// 并行采集播放详情（容器/大小/码率/分辨率/帧率/编码/解码方式/位深/HDR范围/音频/缓冲）。
  Future<List<({String label, String value})>> _collectDetails() async {
    final app = context.read<AppState>();
    final item = (app.queueIndex >= 0 && app.queueIndex < app.queue.length)
        ? app.queue[app.queueIndex]
        : null;
    final target = item?.target;
    final isRemote = (target?.url ?? '').isNotEmpty;
    final platform = _player.platform;

    Future<String> prop(String name) async {
      if (platform is! NativePlayer) return '';
      try {
        return (await platform.getProperty(name)).trim();
      } catch (_) {
        return '';
      }
    }

    const keys = <String>[
      'file-format', // 0
      'file-size', // 1
      'duration', // 2
      'video-format', // 3
      'video-codec', // 4
      'video-params/w', // 5
      'video-params/h', // 6
      'width', // 7
      'height', // 8
      'container-fps', // 9
      'estimated-vf-fps', // 10
      'video-bitrate', // 11
      'audio-bitrate', // 12
      'video-params/pixelformat', // 13
      'video-params/hw-pixelformat', // 14
      'hwdec-current', // 15
      'video-params/gamma', // 16
      'video-params/primaries', // 17
      'video-params/colormatrix', // 18
      'video-params/sig-peak', // 19
      'video-params/colorlevels', // 20
      'audio-codec-name', // 21
      'audio-codec', // 22
      'audio-params/hr-channels', // 23
      'audio-params/channel-count', // 24
      'audio-params/samplerate', // 25
      'demuxer-cache-duration', // 26
      'cache-speed', // 27
    ];
    final v = await Future.wait(keys.map(prop));

    int parseInt(String s) => int.tryParse(s) ?? (double.tryParse(s)?.round() ?? 0);
    double parseDouble(String s) => double.tryParse(s) ?? 0;

    final localSize = PlaybackDetailsSnapshot.localFileSize(target);
    final mpvSize = parseInt(v[1]);
    final fileSize = localSize ?? (mpvSize > 0 ? mpvSize : null);
    final mpvDuration = parseDouble(v[2]);
    final durationSec = mpvDuration > 0
        ? mpvDuration
        : _duration.inMilliseconds / 1000.0;
    final w = parseInt(v[5]) > 0 ? parseInt(v[5]) : parseInt(v[7]);
    final h = parseInt(v[6]) > 0 ? parseInt(v[6]) : parseInt(v[8]);
    final fps = parseDouble(v[9]) > 0 ? parseDouble(v[9]) : parseDouble(v[10]);

    final snapshot = PlaybackDetailsSnapshot(
      protocol: PlaybackDetailsSnapshot.protocolOf(item),
      extension: PlaybackDetailsSnapshot.extensionOf(target),
      throughCache: item?.throughCache ?? false,
      isRemote: isRemote,
      fileFormat: v[0],
      fileSizeBytes: fileSize,
      durationSec: durationSec,
      videoFormat: v[3],
      videoCodec: v[4],
      width: w,
      height: h,
      fps: fps,
      videoBitrate: parseInt(v[11]),
      audioBitrate: parseInt(v[12]),
      pixelFormat: v[13],
      hwPixelFormat: v[14],
      hwdecCurrent: v[15],
      gamma: v[16],
      primaries: v[17],
      colormatrix: v[18],
      sigPeak: parseDouble(v[19]),
      colorLevels: v[20],
      audioCodec: v[21].isNotEmpty ? v[21] : v[22],
      audioChannels: v[23],
      audioChannelCount: parseInt(v[24]),
      audioSampleRate: parseInt(v[25]),
      cacheDurationSec: parseDouble(v[26]),
      cacheSpeedBytesPerSec: parseDouble(v[27]),
    );
    return snapshot.buildRows();
  }

  /// 播放速度浮层（1.3.0：扩展 3.0x / 4.0x + 自定义 0.5x–4.0x 步长 0.05）。
  Future<void> _rateMenu(BuildContext context) async {
    await showPlayerPopover(
      context: context,
      anchor: _anchorOf(_rateButtonKey),
      width: 136,
      builder: (ctx) => RateMenuPanel(
        rate: _rate,
        extended: true,
        onSelect: (value) {
          Navigator.of(ctx).pop();
          unawaited(_setRate(value));
        },
        onCustom: () {
          Navigator.of(ctx).pop();
          unawaited(_customRateDialog(context));
        },
      ),
    );
  }

  Future<void> _customRateDialog(BuildContext context) async {
    final zh = S.locale.languageCode == 'zh';
    var value = ((_rate * 20).round() / 20.0).clamp(0.5, 4.0);
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(zh ? '自定义播放速度' : 'Custom playback speed'),
          content: SizedBox(
            width: 320,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${value.toStringAsFixed(2)}×',
                  style: const TextStyle(
                      fontSize: 22, fontWeight: FontWeight.w700),
                ),
                Slider(
                  min: 0.5,
                  max: 4.0,
                  divisions: 70, // 0.05 步长
                  value: value,
                  onChanged: (v) {
                    final snapped = ((v * 20).round() / 20.0).clamp(0.5, 4.0);
                    setDialogState(() => value = snapped);
                    unawaited(_setRate(snapped));
                  },
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton(
                      onPressed: () {
                        setDialogState(() => value = 1.0);
                        unawaited(_setRate(1.0));
                      },
                      child: Text(S.resetDefaults),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: Text(S.close),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 1.3.0：播放中切换视频版本（Shift+V）——支持同服务器多版本与跨服务器同名影片切换，保留当前播放进度。
  Future<void> _openVideoVersionsDialog(BuildContext context) async {
    final app = context.read<AppState>();
    final current = (app.queueIndex >= 0 && app.queueIndex < app.queue.length)
        ? app.queue[app.queueIndex]
        : null;
    if (current == null) return;
    final zh = S.locale.languageCode == 'zh';
    final pos = _position;

    final choices = <({
      String title,
      String subtitle,
      Future<void> Function() apply,
    })>[];

    // 1. 当前条目所属服务器的多版本（MediaSources）
    if (current.sourceId != null && current.remoteItemId != null) {
      final src = app.sourceInstance(current.sourceId!);
      if (src is JellyfinEmbySource) {
        try {
          final detail = await src.itemDetail(current.remoteItemId!);
          final versions = detail?.item.mediaVersions ?? const <MediaVersion>[];
          for (final v in versions) {
            choices.add((
              title: v.displayLabel,
              subtitle: zh ? '当前服务器版本' : 'Same server version',
              apply: () async {
                final next = await app.makeQueueItem(
                  key: current.key,
                  title: current.title,
                  target: StreamTarget(url: v.streamRef, headers: v.headers),
                  posterUrl: current.posterUrl,
                  sourceId: current.sourceId,
                  remoteItemId: current.remoteItemId,
                  startPosition: pos,
                  entryKind: current.entryKind,
                  year: current.year,
                  overview: current.overview,
                  seriesId: current.seriesId,
                  seriesName: current.seriesName,
                  seasonNumber: current.seasonNumber,
                  episodeNumber: current.episodeNumber,
                );
                final q = List<QueueItem>.of(app.queue);
                q[app.queueIndex] = next;
                app.playNow(q, index: app.queueIndex);
              },
            ));
          }
        } catch (_) {}
      }
    }

    // 2. 跨其他媒体服务器搜索同名影片/剧集
    final query = (current.seriesName?.isNotEmpty == true
            ? current.seriesName!
            : current.title)
        .trim();
    if (query.isNotEmpty) {
      for (final cfg in app.sourceConfigs) {
        if (!isServerSourceKind(cfg.kind) || cfg.id == current.sourceId) {
          continue;
        }
        final src = app.sourceInstance(cfg.id);
        if (src is! JellyfinEmbySource) continue;
        try {
          await app.loginSource(cfg.id);
          final hits = await app.catalogService.search(src, query);
          for (final hit in hits.where((h) => !h.isFolder).take(5)) {
            choices.add((
              title: hit.title,
              subtitle: cfg.name,
              apply: () async {
                final next = await app.makeQueueItem(
                  key: '${cfg.id}:${hit.id}',
                  title: hit.title,
                  target: StreamTarget(url: hit.streamRef, headers: hit.headers),
                  posterUrl: hit.stillUrl ?? hit.posterUrl,
                  sourceId: cfg.id,
                  remoteItemId: hit.id,
                  startPosition: pos,
                  entryKind: hit.type,
                  year: hit.year,
                  overview: hit.overview,
                  seriesId: hit.seriesId,
                  seriesName: hit.seriesName,
                  seasonNumber: hit.seasonNumber,
                  episodeNumber: hit.episodeNumber,
                );
                final q = List<QueueItem>.of(app.queue);
                q[app.queueIndex] = next;
                app.playNow(q, index: app.queueIndex);
              },
            ));
          }
        } catch (_) {}
      }
    }

    if (!mounted || !context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(zh ? '切换视频版本' : 'Video versions'),
        content: SizedBox(
          width: 420,
          child: choices.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    zh
                        ? '当前条目暂无其他可切换的视频版本。'
                        : 'No other video versions found for this item.',
                  ),
                )
              : ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 340),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: choices.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final c = choices[i];
                      return ListTile(
                        dense: true,
                        leading: const Icon(Icons.video_file_outlined, size: 18),
                        title: Text(c.title,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(c.subtitle,
                            style: const TextStyle(fontSize: 11.5)),
                        onTap: () {
                          Navigator.of(ctx).pop();
                          unawaited(c.apply());
                        },
                      );
                    },
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(S.close),
          ),
        ],
      ),
    );
  }

  /// 当前视频宽高比（VideoTrack 的 `w`/`h`；未知时按 16:9）。
  double _videoAspectRatio() {
    for (final t in _tracks.video) {
      final w = t.w ?? 0;
      final h = t.h ?? 0;
      if (w > 0 && h > 0) return w / h;
    }
    return 16 / 9;
  }

  /// 音量增强百分比（0 = 不增强）。会话内状态：契约里没有对应偏好键
  /// （`contract_111/pref_keys.txt` 无 boost 键，原版面板右侧 `+0%` 重启后复位）。
  int _volumeBoostPercent = 0;

  /// 播放器窗口是否原生全屏（状态机见 [PlayerFullscreenController]）。
  ///
  /// 之前这里只切 `AppState.theaterMode`（那是主窗口隐藏侧栏的剧场模式），
  /// 播放器窗口从未真正全屏 —— 所以「全屏按钮点了没反应」（P23 修）。
  bool _fullscreen = false;
  PlayerFullscreenController? _fullscreenCtl;

  /// 字幕「原始字幕样式」开关（1.2.0 `player_subtitle_ass_override`）：
  /// 契约里没有对应偏好键（`pref_keys.txt` 无 assOverride），随播放器会话。
  bool _subtitleAssOverride = false;

  /// 画面比例（1.2.0 `playback/video_fit.dart`；原版无偏好键，随播放器会话，
  /// 与 `settings.player.adaptAspectRatio`（窗口跟随视频）互不影响）。
  VideoFit _videoFit = VideoFit.contain;

  /// 控制层锁定（1.2.0 `player_lock`）：锁后鼠标移动到边缘不再唤出控件与
  /// 信息栏，只有再次点齿轮面板解锁才恢复。原版是移动端手势锁的桌面同位实现，
  /// 桌面语义为「防误触显隐」（D5：桌面触发路径未取证）。
  bool _controlsLocked = false;

  /// 应用音量增强：`0%` = 当前音量不变，`100%` = 两倍。
  ///
  /// 两个修正（P24）：
  /// * 基准取**当前滑块音量**（`_baseVolume`），此前取落盘偏好 —— 用户拖动
  ///   滑块后偏好还没落盘（松手才写），增强会套在旧值上，音量跳变；
  /// * 增强后 mpv 的 `volume` 超过 100，`stream.volume` 会把 `_volume` 改成
  ///   150 之类的值，于是音量滑块（max=100）位置失真、再拖一下就抹掉增强。
  ///   这里把「滑块基准」与「mpv 实际音量」分开记。
  void _applyVolumeBoost(int percent) {
    _volumeBoostPercent = percent.clamp(0, volumeModelMaxBoostPercent);
    _player.setVolume(effectiveVolume(
      base: _baseVolume,
      boostPercent: _volumeBoostPercent,
      muted: _muted,
    ));
    setState(() {});
  }

  /// 音量滑块基准值（0–100，不含增强；静音时为 0 但基准保留）。
  double _baseVolume = 100.0;

  /// 右侧「字幕列表」面板的宽度：随窗口自适应，并留出边距。
  double _subtitlePanelWidth(BuildContext context) =>
      (MediaQuery.sizeOf(context).width * 0.34).clamp(280.0, 380.0);

  /// 右侧「字幕列表」面板（原版 `LearningSubtitleListPanel` 的等价物）。
  Widget _subtitleListPanel(BuildContext context) {
    return Positioned(
      // 顶边必须让开信息栏：信息栏高约 60pt（padding 14+10 + 26 按钮 + 文字），
      // 此前取 64 会**压住**右侧三个信息栏按钮（弹幕/播放详情/播放列表），
      // 因为它在 Stack 里排在它们之后 → 命中测试先落到面板上，
      // 于是「字幕列表开着时那几个按钮点不动」（P24 实测定位）。
      top: _headerBarHeight,
      right: 12,
      bottom: 104,
      width: _subtitlePanelWidth(context),
      child: LearningSubtitleListPanel(
        cues: _cues,
        currentIndex: _subtitleIndex,
        onSeek: _seekToSentence,
        onClose: () => setState(() => _subtitleListOpen = false),
        scrollController: _subtitleScroll,
        loopingCueStart: _loopingCue?.start,
        onLoopCue: _toggleLoopCue,
      ),
    );
  }

  /// 章节抽屉（原版 `playback_chapter_drawer.dart`，真机取证 2026-10-25）：
  /// 右侧 300pt **全高**面板，标题行「章节」+ 右上 ✕，列表项
  /// `序号  标题  … 时间`，当前章节整行高亮（白字 + 浅底）。
  Widget _chaptersPanel() {
    final current = _currentChapterIndex();
    final isLiquid = LexinemaColors.isLiquidGlass;
    return Positioned(
      top: isLiquid ? 12 : 0,
      right: isLiquid ? 12 : 0,
      bottom: isLiquid ? 12 : 0,
      width: 300,
      child: GlassSurface(
        darkOverlay: true,
        borderRadius: isLiquid
            ? BorderRadius.circular(LexinemaColors.panelRadius)
            : BorderRadius.zero,
        color: LexinemaColors.isClassic
            ? LexinemaColors.overlaySidebar
            : LexinemaColors.playerOverlaySurface,
        border: isLiquid,
        showShadow: isLiquid,
        child: Column(
          children: [
            SizedBox(
              height: 44,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(S.chapters,
                          style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: Colors.white)),
                    ),
                    IconButton(
                      tooltip: S.close,
                      onPressed: () => setState(() => _showChapters = false),
                      icon: const Icon(Icons.close,
                          size: 16, color: Colors.white70),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: _chapters.isEmpty
                  ? Center(
                      child: Text(S.noChapters,
                          style: const TextStyle(
                              fontSize: 12, color: Colors.white54)))
                  : ListView.builder(
                      itemCount: _chapters.length,
                      itemBuilder: (context, i) {
                        final chapter = _chapters[i];
                        final selected = i == current;
                        return InkWell(
                          onTap: () {
                            _player.seek(chapter.start);
                            setState(() => _showChapters = false);
                          },
                          child: Container(
                            height: 34,
                            color:
                                selected ? Colors.white12 : Colors.transparent,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 16,
                                  child: Text('${i + 1}',
                                      style: TextStyle(
                                          fontSize: 11,
                                          color: selected
                                              ? Colors.white
                                              : Colors.white54)),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    chapter.title.isEmpty
                                        ? S.chapterN('${i + 1}')
                                        : chapter.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        fontSize: 12.5,
                                        color: selected
                                            ? Colors.white
                                            : Colors.white70),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(_fmt(chapter.start),
                                    style: TextStyle(
                                        fontSize: 11,
                                        color: selected
                                            ? Colors.white
                                            : Colors.white54)),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _playlistPanel(AppState app) {
    // 原版形态：右侧滑出的抽屉（取证 2026-10-18）。Stack 的非定位子项
    // 默认落左上角，必须显式 Positioned 贴右。
    final isLiquid = LexinemaColors.isLiquidGlass;
    return Positioned(
      top: isLiquid ? 12 : 0,
      right: isLiquid ? 12 : 0,
      bottom: isLiquid ? 12 : 0,
      width: 300,
      child: GlassSurface(
        darkOverlay: true,
        borderRadius: isLiquid
            ? BorderRadius.circular(LexinemaColors.panelRadius)
            : BorderRadius.zero,
        color: LexinemaColors.isClassic
            ? LexinemaColors.overlaySidebar
            : LexinemaColors.playerOverlaySurface,
        border: isLiquid,
        showShadow: isLiquid,
        child: Column(
          children: [
            ListTile(
              contentPadding: const EdgeInsets.fromLTRB(16, 6, 8, 0),
              title: Text(S.playlistWithCount('${app.queue.length}'),
                  style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: LexinemaColors.overlayTextPrimary)),
              // 音轨/章节入口收在抽屉标题行（原版控制栏没有这两个按钮）。
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: S.audioTracks,
                    icon: const Icon(Icons.graphic_eq,
                        size: 20, color: Colors.white70),
                    onPressed: _audioMenu,
                  ),
                  IconButton(
                    tooltip: S.chapters,
                    icon: const Icon(Icons.format_list_bulleted,
                        size: 20, color: Colors.white70),
                    onPressed: _chaptersMenu,
                  ),
                ],
              ),
            ),
            Expanded(
              child: app.queue.isEmpty
                  ? Center(
                      child: Text(S.emptyQueue,
                          style: const TextStyle(color: Colors.grey)))
                  : ListView.builder(
                      itemCount: app.queue.length,
                      itemBuilder: (context, i) => ListTile(
                        dense: true,
                        selected: i == app.queueIndex,
                        leading: Text('${i + 1}',
                            style: const TextStyle(
                                fontSize: 11, color: Colors.grey)),
                        title: Text(app.queue[i].title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 13,
                                color: LexinemaColors.overlayTextPrimary)),
                        trailing: IconButton(
                          icon: const Icon(Icons.close, size: 16),
                          onPressed: () => app.removeFromQueue(i),
                        ),
                        onTap: () => app.jumpTo(i),
                      ),
                    ),
            ),
            // 底部播放模式按钮组（原版抽屉取证：列表下方是播放模式组）。
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  for (final mode in PlaybackMode.values)
                    IconButton(
                      tooltip: mode.label,
                      icon: Icon(
                        _modeIcon(mode),
                        size: 20,
                        color: app.playbackMode == mode
                            ? Colors.white
                            : Colors.white38,
                      ),
                      onPressed: () => _applyPlaybackMode(mode),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 队列里同剧集的上一集下标（判定逻辑见 [episodeNeighbourIndex]）。
  int? get _previousEpisodeIndex {
    final app = _app;
    if (app == null) return null;
    return previousEpisodeIndex(app.queue, app.queueIndex);
  }

  /// 队列里同剧集的下一集下标。
  int? get _nextEpisodeIndex {
    final app = _app;
    if (app == null) return null;
    return nextEpisodeIndex(app.queue, app.queueIndex);
  }

  /// 跳到队列里的某集（复用 `jumpTo`：bump playToken → 播放器重开该条）。
  void _jumpEpisode(int index) {
    final app = _app;
    if (app == null) return;
    app.jumpTo(index);
  }

  static String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}

/// 快退/快进按钮图标：圆弧箭头 + 中央秒数（原版控制栏形态，±15 秒）。
class _SkipSecondsIcon extends StatelessWidget {
  const _SkipSecondsIcon({required this.seconds, required this.forward});

  final int seconds;
  final bool forward;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: const Size(24, 24),
      painter: _SkipSecondsPainter(seconds: seconds, forward: forward),
    );
  }
}

class _SkipSecondsPainter extends CustomPainter {
  _SkipSecondsPainter({required this.seconds, required this.forward});

  final int seconds;
  final bool forward;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..color = Colors.white;
    final c = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2 - 2.5;
    // 约 300° 的圆弧，留出缺口放箭头。
    const gap = 30.0;
    final start = gap * math.pi / 180;
    final sweep = 2 * math.pi - 2 * start;
    // 快退逆时针、快进顺时针。
    canvas.drawArc(Rect.fromCircle(center: c, radius: radius),
        forward ? start : -start, forward ? sweep : -sweep, false, stroke);
    // 箭头画在弧的起端（快退在右侧缺口、快进在左侧缺口）。
    final angle = forward ? start : -start;
    final tip = Offset(
        c.dx + radius * math.cos(angle), c.dy + radius * math.sin(angle));
    const head = 5.0;
    final dir = forward ? angle + math.pi / 2 : angle - math.pi / 2;
    final left = Offset(tip.dx + head * math.cos(dir + 2.6),
        tip.dy + head * math.sin(dir + 2.6));
    final right = Offset(tip.dx + head * math.cos(dir - 2.6),
        tip.dy + head * math.sin(dir - 2.6));
    final fill = Paint()
      ..style = PaintingStyle.fill
      ..color = Colors.white;
    final arrow = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo(left.dx, left.dy)
      ..lineTo(right.dx, right.dy)
      ..close();
    canvas.drawPath(arrow, fill);
    // 中央秒数。
    final tp = TextPainter(
      text: TextSpan(
        text: '$seconds',
        style: const TextStyle(
            color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
  }

  @override
  bool shouldRepaint(_SkipSecondsPainter old) =>
      old.seconds != seconds || old.forward != forward;
}

/// 悬停预览卡片：BIF JPEG 帧 / 原生抓帧的 RGBA 解码图 / 加载占位 + 时间戳。
class _TrickPreview extends StatelessWidget {
  const _TrickPreview({
    required this.time,
    this.thumb,
    this.loading = false,
  });

  final PreviewThumb? thumb;
  final bool loading;
  final String time;

  @override
  Widget build(BuildContext context) {
    final t = thumb;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          width: 176,
          padding: const EdgeInsets.all(5),
          decoration: BoxDecoration(
            color: const Color(0xC818181B),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
            boxShadow: const [
              BoxShadow(
                color: Color(0x73000000),
                blurRadius: 18,
                offset: Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  width: 166,
                  height: 94,
                  child: (t?.jpegBytes != null)
                      ? Image.memory(t!.jpegBytes!,
                          width: 166, fit: BoxFit.cover, gaplessPlayback: true)
                      : (t?.image != null)
                          ? RawImage(
                              image: t!.image,
                              width: 166,
                              height: 94,
                              fit: BoxFit.cover)
                          : (loading)
                              ? const Center(
                                  child: SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2, color: Colors.white70),
                                  ),
                                )
                              : const SizedBox.shrink(),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                time,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 字幕学习栏:逐词可点。
class _LearningBar extends StatelessWidget {
  const _LearningBar({
    required this.cue,
    required this.onWordTap,
    this.onWordHover,
    this.onWordHoverExit,
    this.onSpeakSentence,
    this.onSpeakTranslation,
    this.hasTranslation = false,
    this.translationFuture,
    this.style,
    this.scale = 1.0,
    this.hideTranslation = false,
    this.onToggleTranslation,
    this.looping = false,
    this.onToggleLoop,
    this.isWordSaved,
  });

  static final RegExp _whitespaceRe = RegExp(r'\s+');

  final SubtitleCue cue;
  final bool hideTranslation;
  final VoidCallback? onToggleTranslation;
  final bool looping;
  final VoidCallback? onToggleLoop;
  final bool Function(String word)? isWordSaved;

  /// 播放器字幕样式（1.2.0 `settings.player.subtitleStyle`）；null = 使用字幕
  /// 文件自带样式（「原始字幕样式」开着），此时只按默认外观画。
  final PlayerSubtitleStyle? style;

  /// 字号缩放（1.2.0 `settings.player.subtitleScale`）。
  final double scale;
  final void Function(String word) onWordTap;

  /// 鼠标进入单词（携带全局坐标）；[onWordHoverExit] 离开时回调。
  final void Function(String word, Offset globalPosition)? onWordHover;
  final VoidCallback? onWordHoverExit;

  final VoidCallback? onSpeakSentence;

  /// 朗读译文（原版「朗读译文」入口；无译文时先翻译）。
  final VoidCallback? onSpeakTranslation;

  /// 译文区是否启用（隐藏译文时仍显示揭晓提示）。
  final bool hasTranslation;

  /// 已按当前句缓存的译文 Future（避免每次重建重复查库或发起网络请求）。
  final Future<String>? translationFuture;

  @override
  Widget build(BuildContext context) {
    final words = cue.plainText.split(_whitespaceRe).where((w) => w.isNotEmpty);
    final effective = style;
    // 原版字幕样式生效范围：字体颜色、背景色 + 不透明度、字号缩放。
    final rawFontSize = effective == null ? 20.0 : 20.0 * scale;
    final fontColor =
        effective == null ? Colors.white : Color(effective.fontColor);
    final background = effective == null
        ? Colors.black54
        : Color(effective.backgroundColor)
            .withValues(alpha: effective.backgroundOpacity.clamp(0.0, 1.0));
    final showTextShadow =
        (effective?.backgroundOpacity ?? 0.54).clamp(0.0, 1.0) < 0.25;
    final translationFontSize = (rawFontSize * 0.78).clamp(12.0, 22.0);
    final inner = Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: LexinemaColors.isClassic
              ? LexinemaColors.playerOverlayBorder
              : Colors.white.withValues(alpha: 0.12),
          width: LexinemaColors.isClassic ? 1.0 : 0.5,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final w in words)
                      _SubtitleWordToken(
                        word: w,
                        fontSize: rawFontSize,
                        fontColor: fontColor,
                        saved: isWordSaved?.call(w) ?? false,
                        showShadow: showTextShadow,
                        onTap: () => onWordTap(w),
                        onHover: onWordHover,
                        onHoverExit: onWordHoverExit,
                      ),
                  ],
                ),
              ),
              // 朗读按钮固定在右上角，不参与词条换行（字幕列表展开、学习条变窄时
              // 也不会掉到第二行）。
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: S.readAloudOriginal,
                onPressed: onSpeakSentence,
                icon: const Icon(Icons.volume_up,
                    size: 18, color: Colors.white70),
              ),
              if (onSpeakTranslation != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: S.readAloudTranslation,
                  onPressed: onSpeakTranslation,
                  icon: const Icon(Icons.record_voice_over,
                      size: 18, color: Colors.white70),
                ),
              if (onToggleLoop != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: S.locale.languageCode == 'zh'
                      ? (looping ? '取消单句循环 (R)' : '单句循环 (R)')
                      : (looping ? 'Stop loop (R)' : 'Loop sentence (R)'),
                  onPressed: onToggleLoop,
                  icon: Icon(
                    Icons.repeat_one,
                    size: 18,
                    color: looping
                        ? LexinemaColors.overlayAccent
                        : Colors.white70,
                  ),
                ),
              if (onToggleTranslation != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: S.locale.languageCode == 'zh'
                      ? (hideTranslation ? '显示译文 (T)' : '隐藏译文 (T)')
                      : (hideTranslation
                          ? 'Show translation (T)'
                          : 'Hide translation (T)'),
                  onPressed: onToggleTranslation,
                  icon: Icon(
                    hideTranslation
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    size: 18,
                    color: hideTranslation
                        ? LexinemaColors.overlayAccent
                        : Colors.white70,
                  ),
                ),
            ],
          ),
          // 译文行（支持盲听遮罩：隐藏时显示轻提示，按 T 或点击揭晓）。
          if (hasTranslation && hideTranslation)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: InkWell(
                onTap: onToggleTranslation,
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text(
                    S.locale.languageCode == 'zh'
                        ? '译文已隐藏（按 T 或点击显示）'
                        : 'Translation hidden (press T or click to reveal)',
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Colors.white54,
                      height: 1.3,
                    ),
                  ),
                ),
              ),
            )
          else if (hasTranslation && translationFuture != null)
            FutureBuilder<String>(
              future: translationFuture,
              builder: (context, snap) {
                final text = snap.data ?? '';
                if (snap.connectionState != ConnectionState.done &&
                    text.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(S.translating,
                        style: TextStyle(
                            fontSize: translationFontSize,
                            color: LexinemaColors.overlayTextSecondary,
                            height: 1.25)),
                  );
                }
                if (text.isEmpty) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(text,
                      style: TextStyle(
                          fontSize: translationFontSize,
                          color: LexinemaColors.overlayTextSecondary,
                          height: 1.25)),
                );
              },
            ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 40),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: LexinemaColors.isClassic
            ? inner
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: inner,
              ),
      ),
    );
  }
}

class _SubtitleWordToken extends StatefulWidget {
  const _SubtitleWordToken({
    required this.word,
    required this.fontSize,
    required this.fontColor,
    required this.saved,
    required this.showShadow,
    required this.onTap,
    this.onHover,
    this.onHoverExit,
  });

  final String word;
  final double fontSize;
  final Color fontColor;
  final bool saved;
  final bool showShadow;
  final VoidCallback onTap;
  final void Function(String word, Offset globalPosition)? onHover;
  final VoidCallback? onHoverExit;

  @override
  State<_SubtitleWordToken> createState() => _SubtitleWordTokenState();
}

class _SubtitleWordTokenState extends State<_SubtitleWordToken> {
  bool _hovered = false;

  static const List<Shadow> _legibilityShadow = [
    Shadow(
      color: Color(0xAA000000),
      blurRadius: 4,
      offset: Offset(0, 1),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final underline = widget.saved || _hovered;
    return MouseRegion(
      onEnter: (e) {
        setState(() => _hovered = true);
        widget.onHover?.call(widget.word, e.position);
      },
      onExit: (_) {
        setState(() => _hovered = false);
        widget.onHoverExit?.call();
      },
      cursor: SystemMouseCursors.click,
      child: InkWell(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(4),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
          child: Text(
            widget.word,
            style: TextStyle(
              fontSize: widget.fontSize,
              color: widget.fontColor,
              height: 1.3,
              shadows: widget.showShadow ? _legibilityShadow : null,
              decoration: underline
                  ? TextDecoration.underline
                  : TextDecoration.none,
              decorationColor: widget.saved
                  ? LexinemaColors.marker
                  : Colors.white.withValues(alpha: 0.65),
              decorationThickness: widget.saved ? 1.8 : 1.0,
            ),
          ),
        ),
      ),
    );
  }
}

/// 取词弹窗:翻译 + TTS + 存生词本。
/// 取词弹窗:词典（音标/释义/例句）+ TTS + 生词本。
class _WordPopup extends StatefulWidget {
  const _WordPopup({
    required this.word,
    required this.sentence,
    required this.entry,
    required this.saved,
    required this.onSave,
    required this.onSpeak,
  });

  final String word;
  final String sentence;

  /// 词典查询结果（网络失败时为 null，弹窗给出契约错误文案）。
  final DictionaryEntry? entry;
  final bool saved;
  final Future<void> Function() onSave;
  final VoidCallback onSpeak;

  @override
  State<_WordPopup> createState() => _WordPopupState();
}

class _WordPopupState extends State<_WordPopup> {
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    _saved = widget.saved;
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    return Padding(
      padding: const EdgeInsets.all(20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(widget.word,
                    style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                        color: Colors.white)),
                if ((entry?.pronunciation ?? '').isNotEmpty) ...[
                  const SizedBox(width: 10),
                  Text('/${entry!.pronunciation}/',
                      style:
                          const TextStyle(fontSize: 15, color: Colors.white54)),
                ],
                const Spacer(),
                IconButton(
                  tooltip: S.playPronunciation,
                  onPressed: widget.onSpeak,
                  icon: const Icon(Icons.volume_up, color: Colors.white70),
                ),
              ],
            ),
            // 音标（英/美）。
            if (entry != null && entry.phonetics.isNotEmpty) ...[
              const SizedBox(height: 4),
              Wrap(
                spacing: 12,
                children: [
                  for (final p in entry.phonetics)
                    Text('${p.displayLabel}/${p.value}/',
                        style: const TextStyle(
                            fontSize: 13, color: Colors.white54)),
                ],
              ),
            ],
            const SizedBox(height: 8),
            if (entry == null)
              Text(S.dictLookupFailed,
                  style:
                      const TextStyle(fontSize: 15, color: Colors.orangeAccent))
            else if (entry.definitions.isEmpty)
              Text(S.noDictionaryResult,
                  style: const TextStyle(fontSize: 15, color: Colors.white54))
            else ...[
              for (final d in entry.definitions.take(4)) ...[
                Text(
                  d.pos.isEmpty
                      ? d.meanings.join('；')
                      : '${d.pos} ${d.meanings.join('；')}',
                  style: const TextStyle(
                      fontSize: 16, color: Colors.lightBlueAccent),
                ),
                const SizedBox(height: 4),
              ],
            ],
            // 例句（词典顶部例句区）。
            if (entry != null && entry.examples.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final ex in entry.examples.take(2)) ...[
                Text(ex.text,
                    style:
                        const TextStyle(fontSize: 13, color: Colors.white70)),
                if ((ex.translation ?? '').isNotEmpty)
                  Text(ex.translation!,
                      style:
                          const TextStyle(fontSize: 12, color: Colors.white38)),
                const SizedBox(height: 4),
              ],
            ],
            const SizedBox(height: 8),
            Text(widget.sentence,
                style: const TextStyle(fontSize: 13, color: Colors.grey)),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(S.close),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _saved
                      ? null
                      : () async {
                          await widget.onSave();
                          setState(() => _saved = true);
                        },
                  icon: Icon(_saved ? Icons.check : Icons.star_border),
                  label: Text(_saved ? S.alreadyInVocab : S.addToVocab),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 播放详情面板（右侧固定宽，标签灰、值白，支持点击刷新实时码率与缓冲状态）。
class _DetailsPanel extends StatefulWidget {
  const _DetailsPanel({
    required this.initialRows,
    this.onRefresh,
  });

  final List<({String label, String value})> initialRows;
  final Future<List<({String label, String value})>> Function()? onRefresh;

  @override
  State<_DetailsPanel> createState() => _DetailsPanelState();
}

class _DetailsPanelState extends State<_DetailsPanel> {
  late List<({String label, String value})> _rows = widget.initialRows;
  bool _refreshing = false;

  Future<void> _refresh() async {
    final fn = widget.onRefresh;
    if (fn == null || _refreshing) return;
    setState(() => _refreshing = true);
    try {
      final next = await fn();
      if (mounted) setState(() => _rows = next);
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 8, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(S.playbackDetails,
                    style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Colors.white)),
              ),
              if (widget.onRefresh != null)
                IconButton(
                  tooltip: S.refresh,
                  onPressed: _refreshing ? null : _refresh,
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints.tightFor(width: 24, height: 24),
                  icon: Icon(
                    Icons.refresh,
                    size: 14,
                    color: _refreshing ? Colors.white38 : Colors.white70,
                  ),
                ),
              IconButton(
                tooltip: S.close,
                onPressed: () => Navigator.of(context).pop(),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints:
                    const BoxConstraints.tightFor(width: 24, height: 24),
                icon: const Icon(Icons.close, size: 14, color: Colors.white70),
              ),
            ],
          ),
        ),
        for (final row in _rows)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 76,
                  child: Text(row.label,
                      style: const TextStyle(
                          fontSize: 11.5,
                          color: LexinemaColors.overlayTextSecondary)),
                ),
                Expanded(
                  child: Text(row.value,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style:
                          const TextStyle(fontSize: 11.5, color: Colors.white)),
                ),
              ],
            ),
          ),
        const SizedBox(height: 10),
      ],
    );
  }
}

/// 弹幕面板（信息栏弹幕按钮下方弹出）：状态行 + 搜索弹幕 + 添加弹幕。
class _DanmakuPanel extends StatelessWidget {
  const _DanmakuPanel({
    required this.status,
    required this.onSearch,
    required this.onAdd,
    this.statusFailed = false,
    this.onRetry,
    this.offsetLabel,
    this.onOffset,
    this.onDelete,
  });

  final String status;
  final bool statusFailed;
  final VoidCallback? onRetry;
  final VoidCallback onSearch;
  final VoidCallback onAdd;

  /// 当前偏移的显示文本（`+0.5s` / `-1.2s`）；null = 没有可偏移的弹幕。
  final String? offsetLabel;

  /// 打开「时间偏移」面板（原版 `player_danmaku_offset_panel`）。
  final VoidCallback? onOffset;

  /// 删除当前选集（原版「删除弹幕」）。
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12.5,
                      color: statusFailed
                          ? Colors.orangeAccent
                          : LexinemaColors.overlayTextSecondary),
                ),
              ),
              if (onRetry != null)
                TextButton(
                  onPressed: onRetry,
                  child: Text(S.retry, style: const TextStyle(fontSize: 12.5)),
                ),
            ],
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 10),
          child: PlayerPopoverDivider(),
        ),
        PlayerPopoverRow(
          icon: Icons.search,
          title: S.danmakuSearch,
          onTap: onSearch,
        ),
        PlayerPopoverRow(
          icon: Icons.file_open_outlined,
          title: S.danmakuAdd,
          onTap: onAdd,
        ),
        if (onOffset != null)
          PlayerPopoverRow(
            key: const ValueKey('player_danmaku_offset'),
            icon: Icons.timer_outlined,
            title: S.danmakuOffsetTitle,
            trailing: Text(
              offsetLabel ?? '0.0s',
              style: TextStyle(
                  fontSize: 12.5, color: LexinemaColors.overlayTextSecondary),
            ),
            onTap: onOffset,
          ),
        if (onDelete != null)
          PlayerPopoverRow(
            icon: Icons.delete_outline,
            title: S.danmakuDelete,
            onTap: onDelete,
          ),
        const SizedBox(height: 10),
      ],
    );
  }
}

/// 搜索弹幕的结果：选中的匹配项 + 已拉到的弹幕 + 实际使用的 API 基址
/// （落 `danmaku_selections.api_id`，下次开片直接按选集取）。
class _DanmakuPick {
  const _DanmakuPick({
    required this.match,
    required this.comments,
    required this.apiBase,
  });

  final DanmakuMatch match;
  final List<DanmakuComment> comments;
  final String apiBase;
}

/// 搜索弹幕对话框：关键词 → dandanplay 文件名匹配 → 选集装载。
class _DanmakuSearchDialog extends StatefulWidget {
  const _DanmakuSearchDialog({
    required this.apiBase,
    required this.initialQuery,
    required this.chConvert,
  });

  final String? apiBase;
  final String initialQuery;
  final int chConvert;

  @override
  State<_DanmakuSearchDialog> createState() => _DanmakuSearchDialogState();
}

class _DanmakuSearchDialogState extends State<_DanmakuSearchDialog> {
  final _controller = TextEditingController();
  bool _busy = false;
  String? _error;
  List<DanmakuMatch> _matches = const [];

  @override
  void initState() {
    super.initState();
    _controller.text = widget.initialQuery;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    final query = _controller.text.trim();
    if (query.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final client = DandanplayClient(apiBase: widget.apiBase);
    try {
      final matches = await client.match(query);
      if (!mounted) return;
      setState(() {
        _matches = matches;
        _busy = false;
        if (matches.isEmpty) _error = S.danmakuEmpty;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = S.danmakuLoadFailed;
      });
    } finally {
      client.close();
    }
  }

  Future<void> _pick(DanmakuMatch match) async {
    if (_busy) return;
    setState(() => _busy = true);
    final client = DandanplayClient(apiBase: widget.apiBase);
    try {
      final comments =
          await client.comments(match.episodeId, chConvert: widget.chConvert);
      if (!mounted) return;
      Navigator.of(context).pop(_DanmakuPick(
        match: match,
        comments: comments,
        apiBase: client.apiBase,
      ));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = S.danmakuLoadFailed;
      });
    } finally {
      client.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: LexinemaColors.overlayCard,
      title: Text(S.danmakuSearch,
          style: const TextStyle(fontSize: 16, color: Colors.white)),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              style: const TextStyle(fontSize: 13, color: Colors.white),
              decoration: InputDecoration(
                isDense: true,
                hintText: S.danmakuSearchHint,
                hintStyle: TextStyle(
                    fontSize: 13, color: LexinemaColors.overlayTextSecondary),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.search, size: 20),
                  onPressed: _run,
                ),
              ),
              onSubmitted: (_) => _run(),
            ),
            const SizedBox(height: 10),
            if (_busy)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Center(
                    child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2))),
              )
            else if (_error != null)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(_error!,
                    style: TextStyle(
                        fontSize: 12.5,
                        color: LexinemaColors.overlayTextSecondary)),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: _matches.length,
                  itemBuilder: (context, i) => ListTile(
                    dense: true,
                    title: Text(_matches[i].label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            const TextStyle(fontSize: 13, color: Colors.white)),
                    onTap: () => _pick(_matches[i]),
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(S.close),
        ),
      ],
    );
  }
}

class _HoverCardLayoutDelegate extends SingleChildLayoutDelegate {
  const _HoverCardLayoutDelegate({required this.anchor});

  static const double _cardWidth = 310.0;
  static const double _margin = 12.0;
  static const double _aboveGap = 14.0;
  static const double _belowGap = 26.0;

  final Offset anchor;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final maxWidth = _cardWidth.clamp(
      0.0,
      (constraints.maxWidth - _margin * 2).clamp(0.0, double.infinity),
    );
    final maxHeight =
        (constraints.maxHeight - _margin * 2).clamp(0.0, double.infinity);
    return BoxConstraints(
      minWidth: maxWidth,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxLeft =
        (size.width - childSize.width - _margin).clamp(_margin, double.infinity);
    final left = (anchor.dx - childSize.width / 2).clamp(_margin, maxLeft);
    var top = anchor.dy - childSize.height - _aboveGap;
    if (top < _margin) {
      top = anchor.dy + _belowGap;
    }
    final maxTop =
        (size.height - childSize.height - _margin).clamp(_margin, double.infinity);
    top = top.clamp(_margin, maxTop);
    return Offset(left, top);
  }

  @override
  bool shouldRelayout(covariant _HoverCardLayoutDelegate oldDelegate) =>
      oldDelegate.anchor != anchor;
}

class _PlayerAppSlice {
  const _PlayerAppSlice({
    required this.playToken,
    required this.queueLength,
    required this.queueIndex,
    required this.title,
    required this.learningMode,
    required this.sentenceNavigation,
    required this.subtitleList,
    required this.playerFillWindow,
    required this.danmakuEnabled,
    required this.danmakuSettings,
    required this.subtitleStyle,
    required this.subtitleScale,
    required this.translationLanguage,
    required this.inPictureInPicture,
    required this.playbackMode,
    required this.interfaceStyle,
    required this.themeMode,
    required this.uiLanguage,
  });

  final int playToken;
  final int queueLength;
  final int queueIndex;
  final String title;
  final bool learningMode;
  final bool sentenceNavigation;
  final bool subtitleList;
  final bool playerFillWindow;
  final bool danmakuEnabled;
  final DanmakuSettings danmakuSettings;
  final PlayerSubtitleStyle subtitleStyle;
  final double subtitleScale;
  final String translationLanguage;
  final bool inPictureInPicture;
  final PlaybackMode playbackMode;
  final InterfaceStyle interfaceStyle;
  final AppThemeMode themeMode;
  final AppLanguage uiLanguage;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _PlayerAppSlice &&
          other.playToken == playToken &&
          other.queueLength == queueLength &&
          other.queueIndex == queueIndex &&
          other.title == title &&
          other.learningMode == learningMode &&
          other.sentenceNavigation == sentenceNavigation &&
          other.subtitleList == subtitleList &&
          other.playerFillWindow == playerFillWindow &&
          other.danmakuEnabled == danmakuEnabled &&
          other.danmakuSettings == danmakuSettings &&
          other.subtitleStyle == subtitleStyle &&
          other.subtitleScale == subtitleScale &&
          other.translationLanguage == translationLanguage &&
          other.inPictureInPicture == inPictureInPicture &&
          other.playbackMode == playbackMode &&
          other.interfaceStyle == interfaceStyle &&
          other.themeMode == themeMode &&
          other.uiLanguage == uiLanguage;

  @override
  int get hashCode => Object.hash(
        playToken,
        queueLength,
        queueIndex,
        title,
        learningMode,
        sentenceNavigation,
        subtitleList,
        playerFillWindow,
        danmakuEnabled,
        danmakuSettings,
        subtitleStyle,
        subtitleScale,
        translationLanguage,
        inPictureInPicture,
        playbackMode,
        interfaceStyle,
        themeMode,
        uiLanguage,
      );
}
