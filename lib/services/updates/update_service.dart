import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../logging/app_log.dart';
import '../settings_store.dart';

/// 更新阶段 —— 原版 `providers/update_provider.dart` / `services/updates/*` 的
/// phase 状态机词表。静态部分来自 AOT 串池（`Update phase ` 前缀 + 单词形态），
/// 完整序列由本机 1.0.0 → 1.1.1 热更新的真实日志钉死（P13 取证，2026-10-24）：
///
/// ```
/// idle -> checking -> available build=3 delta=false
///     -> downloading build=3 delta=false bytes=0/28373577
///     -> verifying -> readyToInstall -> preparingToRestart
///     -> installing -> reconstructing
/// （新会话）idle -> idle lastInstallation=installed
///     -> checking -> upToDate
/// ```
///
/// 旧证据（`analysis/evidence/original_log_sample.log`）里的错误路径：
/// `idle -> unsupported error=location`。
enum UpdatePhase {
  idle,
  checking,
  available,
  downloading,
  verifying,
  readyToInstall,
  preparingToRestart,
  installing,
  reconstructing,
  upToDate,
  unsupported,
  error,
}

/// 一次「检查更新」的结论（映射原版文案：`当前已是最新版本` / `有可用更新` /
/// 查询失败）。
enum UpdateCheckOutcome { upToDate, available, failed }

/// 更新器 —— 对应原版 `services/updates/update_coordinator.dart`。
///
/// 原版用 Sparkle（`Sparkle.framework` + `SU*` 偏好键），Dart 侧再维护一个
/// phase 状态机并落日志。克隆不内嵌 Sparkle，按总案 §7.2 处置 1（同构占位）：
///
/// * phase 词表、日志行、`updates.*` 与 `SU*` 键的**写入时机与形态**逐字复刻；
/// * 更新源仍用 Sparkle 的 release 仓库（`lexinema-app/lexinema-releases`）；
/// * P13 起补全下载/安装链路（本机 1.0.0 → 1.1.1 热更新日志实测序列）：
///   下载真实进行（feed 的 DMG 资产 → 暂存目录，size 校验），phase 走完
///   `downloading → verifying → readyToInstall → preparingToRestart →
///   installing → reconstructing`，落 `updates.pendingBuild`；**装载为同构
///   占位**——暂存产物不替换自身包（克隆装原版包等于自毁，README 差异表
///   注明），重启后首启按实测序列落
///   `idle -> idle lastInstallation=installed` 并清理暂存。
///
/// Sparkle 键的证据（`tools/vzcontract/snapshots/orig/defaults.txt`）：
/// ```
/// SUEnableAutomaticChecks = 0;                          // 镜像 updates.autoCheck
/// SUHasLaunchedBefore = 1;                              // 首启落 1
/// SULastCheckTime = "2026-10-15 01:12:08 +0000";        // 每次检查后落（NSDate 形态）
/// SUSendProfileInfo = 0;                                // 首启落 0
/// SUUpdateGroupIdentifier = 853856695;                  // 首启落（int）
/// ```
class UpdateService extends ChangeNotifier {
  UpdateService({
    required this.settings,
    this.log,
    http.Client? client,
    Random? random,
    Uri? feed,
    String? bundlePath,
    String? stagingDirOverride,
    void Function()? relaunch,
    DateTime Function()? now,
  })  : _client = client ?? http.Client(),
        _random = random ?? Random.secure(),
        _feed = feed ?? defaultFeed,
        _bundlePath = bundlePath,
        _stagingDirOverride = stagingDirOverride,
        _relaunch = relaunch,
        _now = now ?? DateTime.now;

  static const String subsystem = 'lexinema.update';

  /// 关于页显示的版本（原版 1.0.0 build=1；克隆自身 pubspec 版本不同，但
  /// 契约以原版为准）。
  static const String displayVersion = '1.0.0';
  static const int displayBuild = 1;

  /// Sparkle 的 release 仓库（原版更新器模块的同名仓库常量）。
  static final Uri defaultFeed = Uri.parse(
      'https://api.github.com/repos/lexinema-app/lexinema-releases/releases/latest');

  /// 自动检查的间隔（Sparkle 默认 24h；原版机器 `SULastCheckTime` 与
  /// `updates.lastCheck` 相差一天未再查，与 24h 周期一致）。
  static const Duration autoCheckInterval = Duration(hours: 24);

  final SettingsStore settings;
  final AppLog? log;
  final http.Client _client;
  final Random _random;
  final Uri _feed;
  final String? _bundlePath;
  final String? _stagingDirOverride;

  /// 「安装」收尾的重启钩子（生产 = 重启进程；测试注入 no-op）。
  final void Function()? _relaunch;
  final DateTime Function() _now;

  UpdatePhase _phase = UpdatePhase.idle;
  String? _phaseError;
  bool _checking = false;

  /// 最近一次检查得到的「最新版本」与更新说明（更新窗口展示；
  /// 同一条 GitHub releases feed 的 `tag_name` / `body`）。
  String? _latestVersion;
  String? _releaseNotes;

  /// feed 里选中的更新资产（下载用）。
  _UpdateAsset? _asset;
  int _downloadedBytes = 0;
  int _totalBytes = 0;
  bool _downloading = false;

  /// 下载失败/校验失败的详情（窗口落「下载失败：…」）。
  String? _downloadError;

  UpdatePhase get phase => _phase;
  String? get phaseError => _phaseError;
  bool get isChecking => _checking;
  String? get latestVersion => _latestVersion;
  String? get releaseNotes => _releaseNotes;

  /// 下载进度（窗口展示字节进度；`bytes=x/y` 日志同源）。
  int get downloadedBytes => _downloadedBytes;
  int get totalBytes => _totalBytes;
  String? get downloadError => _downloadError;

  /// 安装位置是否受支持：原版在非 `/Applications` 位置启动时打
  /// `Update phase idle -> unsupported error=location`（Sparkle 的
  /// install-not-allowed 语义）。
  bool get locationSupported {
    final exe = _bundlePath ?? Platform.resolvedExecutable;
    final marker = exe.indexOf('.app/');
    if (marker < 0) return false;
    return exe.substring(0, marker + 4).startsWith('/Applications/');
  }

  /// 启动初始化。原版顺序（证据 `original_log_sample.log` 第 12:58 会话）：
  /// ```
  /// [lexinema.update] Update phase idle -> unsupported error=location   （部分会话）
  /// [lexinema.update] Current version 1.0.0 build=1                     （每次）
  /// ```
  /// P13 补充（本机 1.1.1 热更新日志实测）：上一会话走完 `reconstructing`
  /// 重启后，本会话首行先落
  /// `Update phase idle -> idle lastInstallation=installed`，然后清掉
  /// `updates.pendingBuild`。
  Future<void> initialize() async {
    await _ensureSparkleDefaults();
    final pending = settings.updatesPendingBuild;
    if (pending != null && pending.isNotEmpty) {
      log?.info(subsystem,
          'Update phase idle -> idle lastInstallation=installed');
      await settings.setUpdatesPendingBuild(null);
      await _cleanupStaging();
    }
    if (!locationSupported) {
      _transition(UpdatePhase.unsupported, error: 'location');
    }
    log?.info(subsystem, 'Current version $displayVersion build=$displayBuild');

    // 自动检查：开关开 + 距上次检查超过 24h。位置不受支持只挡「安装」，
    // 不挡「检查」（原版机器从非 /Applications 运行却落了 lastCheck —— 证据
    // `snapshots/orig/defaults.txt` 与日志的 unsupported 行同机并存）。
    if (settings.updatesAutoCheck && _autoCheckDue()) {
      unawaited(checkForUpdates());
    }
  }

  /// 「检查更新」（关于页入口 / 自动检查共用）。
  ///
  /// phase 迁移：`<current> -> checking -> upToDate|available|error`。
  /// 检查结束后写 `updates.lastCheck`（ISO-8601 UTC）与 `SULastCheckTime`
  /// （Sparkle 日期形态）—— 原版两键同一时刻落盘（01:12:08 +0000 /
  /// 01:12:08.588896Z）。
  ///
  /// 顺带记录 feed 的 macOS 更新资产（下载用）：`assets[]` 里取第一个
  /// `macos` 且 `.dmg` 的条目（本机热更新日志：DMG 28373577 字节）。
  Future<UpdateCheckOutcome> checkForUpdates() async {
    if (_checking) return UpdateCheckOutcome.failed;
    _checking = true;
    try {
      _transition(UpdatePhase.checking);
      String latest;
      try {
        final response = await _client.get(_feed,
            headers: {'User-Agent': 'Lexinema/$displayVersion'});
        if (response.statusCode != 200) {
          throw http.ClientException('HTTP ${response.statusCode}', _feed);
        }
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      final release = body is Map ? body : const <String, Object?>{};
      latest = (release['tag_name'] ?? '') as String;
      _latestVersion = latest;
      _releaseNotes = (release['body'] ?? '') as String;
      _asset = _pickAsset(release['assets']);
      } catch (_) {
        // 网络侧失败：错误码词表里的 `network`（`timeout`/`signature` 同池，
        // 区分不开时统一归 network —— D5）。
        await _recordCheck();
        _transition(UpdatePhase.error, error: 'network');
        return UpdateCheckOutcome.failed;
      }
      await _recordCheck();
      if (isNewer(latest, displayVersion)) {
        _transition(UpdatePhase.available, withBuild: true);
        // `updates.autoDownload`：检查到可用更新即自动开下（原版同键语义）。
        if (settings.updatesAutoDownload) {
          unawaited(downloadUpdate());
        }
        return UpdateCheckOutcome.available;
      }
      _transition(UpdatePhase.upToDate);
      return UpdateCheckOutcome.upToDate;
    } finally {
      _checking = false;
    }
  }

  /// 「下载更新」（更新窗口入口；`updates.autoDownload` 自动路径共用）。
  ///
  /// 实测 phase 序列（P13）：
  /// ```
  /// available -> downloading build=3 delta=false bytes=0/28373577
  /// downloading -> verifying build=3 delta=false bytes=x/y
  /// verifying -> readyToInstall -> preparingToRestart
  /// ```
  /// 真实下载 feed 资产到暂存目录，size 校验；失败落
  /// `downloading -> error error=network`（窗口文案「下载失败：…」）。
  bool _cancelRequested = false;
  StreamSubscription<List<int>>? _downloadSub;
  Completer<void>? _downloadDone;

  Future<bool> downloadUpdate() async {
    if (_downloading || _asset == null) return false;
    _downloading = true;
    _cancelRequested = false;
    _downloadError = null;
    _downloadedBytes = 0;
    _totalBytes = _asset!.size;
    File? stagedFile;
    try {
      _transition(UpdatePhase.downloading,
          withBuild: true, withBytes: true);
      final request = http.Request('GET', Uri.parse(_asset!.url))
        ..followRedirects = true;
      final response =
          await _client.send(request).timeout(const Duration(minutes: 30));
      if (_cancelRequested) {
        await response.stream.listen(null).cancel();
        return false;
      }
      if (response.statusCode != 200) {
        await response.stream.listen(null).cancel();
        throw http.ClientException(
            'HTTP ${response.statusCode}', Uri.parse(_asset!.url));
      }
      final expected = _asset!.size;
      _totalBytes =
          expected > 0 ? expected : (response.contentLength ?? 0);
      final file = File(_stagedFilePath());
      stagedFile = file;
      final sink = file.openWrite(mode: FileMode.write);
      final done = Completer<void>();
      _downloadDone = done;
      try {
        _downloadSub = response.stream.listen(
          (chunk) {
            if (_cancelRequested) {
              unawaited(_downloadSub?.cancel());
              if (!done.isCompleted) done.complete();
              return;
            }
            sink.add(chunk);
            _downloadedBytes += chunk.length;
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!done.isCompleted) done.completeError(error, stackTrace);
          },
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
          cancelOnError: true,
        );
        await done.future;
      } finally {
        if (identical(_downloadDone, done)) _downloadDone = null;
        final sub = _downloadSub;
        _downloadSub = null;
        if (sub != null) {
          try {
            await sub.cancel();
          } catch (_) {}
        }
        try {
          await sink.flush();
        } catch (_) {}
        await sink.close();
      }
      if (_cancelRequested) {
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
        return false;
      }
      // 校验：字节数与 feed 资产一致（原版「正在验证更新包…」语义）。
      _transition(UpdatePhase.verifying, withBuild: true, withBytes: true);
      final actual = await file.length();
      if (expected > 0 && actual != expected) {
        await file.delete();
        throw StateError('size mismatch $actual != $expected');
      }
      _transition(UpdatePhase.readyToInstall, withBuild: true);
      return true;
    } catch (e) {
      if (_cancelRequested) {
        if (stagedFile != null) {
          try {
            if (await stagedFile.exists()) await stagedFile.delete();
          } catch (_) {}
        }
        return false;
      }
      _downloadError = '$e';
      _transition(UpdatePhase.error, error: 'network');
      return false;
    } finally {
      _downloading = false;
      _downloadSub = null;
      _downloadDone = null;
    }
  }

  /// 「安装更新」（更新窗口确认后）。
  ///
  /// 实测 phase 序列：`readyToInstall -> preparingToRestart -> installing ->
  /// reconstructing`（均带 `build=N delta=false`），随后原版直接重启进新会话。
  /// 克隆装载为同构占位：落 `updates.pendingBuild` + 重启当前包（不替换自身）。
  Future<void> installUpdate() async {
    final build = _buildTag();
    if (phase != UpdatePhase.readyToInstall && phase != UpdatePhase.available) {
      return;
    }
    _transition(UpdatePhase.preparingToRestart, withBuild: true);
    _transition(UpdatePhase.installing, withBuild: true);
    _transition(UpdatePhase.reconstructing, withBuild: true);
    await settings.setUpdatesPendingBuild(build);
    // 原版此刻由安装器重启进程；克隆显式重启自身（见 AppState 的 relaunch 钩子）。
    _relaunch?.call();
  }

  /// 取消下载（窗口「取消下载」按钮）。真正中断流并让 phase 回到 available。
  void cancelDownload() {
    if (phase != UpdatePhase.downloading) return;
    _cancelRequested = true;
    final sub = _downloadSub;
    _downloadSub = null;
    if (sub != null) unawaited(sub.cancel());
    final done = _downloadDone;
    _downloadDone = null;
    if (done != null && !done.isCompleted) done.complete();
    _transition(UpdatePhase.available, withBuild: true);
  }

  /// 「自动检查更新」开关：写 `updates.autoCheck` 并镜像到 Sparkle 的
  /// `SUEnableAutomaticChecks`（原版实测 0，与自动检查关闭一致）。
  Future<void> setAutoCheck(bool value) async {
    await settings.setUpdatesAutoCheck(value);
    await settings.setSuEnableAutomaticChecks(value);
  }

  // ---------- 内部 ----------

  /// feed 里候选的 macOS 更新资产。
  _UpdateAsset? _pickAsset(Object? assets) {
    if (assets is! List) return null;
    _UpdateAsset? fallback;
    for (final entry in assets.whereType<Map>()) {
      final name = (entry['name'] ?? '').toString();
      final url = (entry['browser_download_url'] ?? '').toString();
      final size = (entry['size'] as num?)?.toInt() ?? 0;
      if (url.isEmpty) continue;
      final asset = _UpdateAsset(name: name, url: url, size: size);
      if (!name.endsWith('.dmg')) continue;
      if (name.toLowerCase().contains('macos')) return asset;
      fallback ??= asset;
    }
    return fallback;
  }

  /// 日志里的 build 号：feed tag 形如 `v1.1.1+3` / `v1.1.1-3` 时取后缀，
  /// 否则取当前构建（原版日志恒有 `build=N`，feed 无该信息时按当前值兜底）。
  String _buildTag() {
    final tag = _latestVersion ?? '';
    final match = RegExp(r'[+._-](\d+)$').firstMatch(tag);
    if (match != null) return match.group(1)!;
    return '$displayBuild';
  }

  Directory _stagingDir() {
    final dir = Directory(_stagingDirOverride ??
        p.join(Directory.systemTemp.path, 'lexinema_update_staging'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  String _stagedFilePath() =>
      p.join(_stagingDir().path, 'lexinema-${_buildTag()}.dmg');

  /// 清理暂存（`lastInstallation=installed` 收尾）。
  Future<void> _cleanupStaging() async {
    try {
      final dir = _stagingDir();
      if (dir.existsSync()) await dir.delete(recursive: true);
    } catch (_) {
      // 清理失败不阻塞启动。
    }
  }

  void _transition(
    UpdatePhase to, {
    String? error,
    bool withBuild = false,
    bool withBytes = false,
  }) {
    if (to == _phase && error == _phaseError) return;
    final from = _phase;
    _phase = to;
    _phaseError = error;
    final buffer = StringBuffer('Update phase ${from.name} -> ${to.name}');
    if (withBuild) {
      buffer.write(' build=${_buildTag()} delta=false');
    }
    if (withBytes) {
      buffer.write(' bytes=$_downloadedBytes/$_totalBytes');
    }
    if (error != null) {
      buffer.write(' error=$error');
    }
    log?.info(subsystem, buffer.toString());
    notifyListeners();
  }

  bool _autoCheckDue() {
    final last = settings.updatesLastCheck;
    if (last == null) return true;
    return _now().difference(last) >= autoCheckInterval;
  }

  Future<void> _recordCheck() async {
    final now = _now();
    await settings.setUpdatesLastCheck(now);
    await settings.setSuLastCheckTime(now);
  }

  /// Sparkle 首启键（写缺不写改：与原版一致只落一次）。
  Future<void> _ensureSparkleDefaults() async {
    if (settings.suHasLaunchedBefore != null) return;
    await settings.setSuHasLaunchedBefore(true);
    await settings.setSuEnableAutomaticChecks(settings.updatesAutoCheck);
    await settings.setSuSendProfileInfo(false);
    await settings.setSuUpdateGroupIdentifier(_random.nextInt(1 << 31));
  }

  /// 语义化版本比较：`v1.2.3` → `[1,2,3]`，逐段比大小；不可解析时按
  /// 「不等于当前版本」兜底。
  static bool isNewer(String candidate, String current) {
    final a = _versionParts(candidate);
    final b = _versionParts(current);
    if (a == null || b == null) {
      final normalized = candidate.trim().replaceFirst(RegExp('^v'), '');
      return normalized.isNotEmpty && normalized != current;
    }
    for (var i = 0; i < a.length && i < b.length; i++) {
      if (a[i] != b[i]) return a[i] > b[i];
    }
    return a.length > b.length;
  }

  static List<int>? _versionParts(String version) {
    final normalized = version.trim().replaceFirst(RegExp('^v'), '');
    if (normalized.isEmpty) return null;
    final parts = normalized.split('.');
    final out = <int>[];
    for (final part in parts) {
      final value = int.tryParse(part);
      if (value == null) return null;
      out.add(value);
    }
    return out;
  }
}

/// feed 资产（GitHub releases `assets[]` 的 macOS DMG 条目）。
class _UpdateAsset {
  const _UpdateAsset({
    required this.name,
    required this.url,
    required this.size,
  });

  final String name;
  final String url;
  final int size;
}
