import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_strings.dart';
import '../../services/updates/update_service.dart';
import '../../state/app_state.dart';
import '../../theme/lexinema_colors.dart';

/// 更新窗口 —— 对应原版 `widgets/updates/update_window.dart` +
/// `update_prompter.dart`（独立窗口承载检查/下载/安装全链路）。
///
/// 文案全部取自原版字符串池（`contract/strings_zh_hc.txt`）：
/// `正在检查更新…` `有可用更新` `下载` `取消下载` `正在下载更新…`
/// `正在验证更新包…` `更新已下载，等待你确认安装` `安装更新`
/// `安装更新会停止播放、保存进度并重启` `正在安装更新…` `正在准备软件更新`
/// `下载失败：` `更新未完成。…`。
///
/// P13：下载/安装链路按本机热更新日志实测序列补全（phase 词表 +
/// `bytes=x/y` 进度）；装载为同构占位（不替换自身包，见 update_service.dart）。
class UpdateWindowScreen extends StatelessWidget {
  const UpdateWindowScreen({super.key, this.updates});

  /// 测试注入：直接给一个 [UpdateService]（缺省取 [AppState] 的实例）。
  final UpdateService? updates;

  @override
  Widget build(BuildContext context) {
    // 注入了 service（测试）时不触碰 Provider。
    final service =
        updates ?? context.read<AppState>().updates;
    return Scaffold(
      backgroundColor: LexinemaColors.settingsBackground,
      body: AnimatedBuilder(
        animation: service,
        builder: (context, _) {
          final updates = service;
          return Center(
            child: Container(
              width: 380,
              padding: const EdgeInsets.all(28),
              decoration: BoxDecoration(
                color: LexinemaColors.settingsCard,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _headline(updates),
                  const SizedBox(height: 18),
                  _detail(context, updates),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _headline(UpdateService updates) {
    final String title;
    switch (updates.phase) {
      case UpdatePhase.checking:
      case UpdatePhase.idle:
        title = S.checkingUpdatesEllipsis;
      case UpdatePhase.available:
        title = S.updateAvailable;
      case UpdatePhase.downloading:
        title = S.downloadingUpdates;
      case UpdatePhase.verifying:
        title = S.verifyingUpdate;
      case UpdatePhase.readyToInstall:
        title = S.updateDownloadedAwaitingInstall;
      case UpdatePhase.preparingToRestart:
        title = S.preparingUpdate;
      case UpdatePhase.installing:
      case UpdatePhase.reconstructing:
        title = S.installingUpdate;
      case UpdatePhase.upToDate:
        title = S.upToDate;
      case UpdatePhase.error:
        title = updates.downloadError == null
            ? S.updateCheckFailed
            : '$S.downloadFailed${updates.downloadError}';
      case UpdatePhase.unsupported:
        title = S.upToDate;
    }
    return Text(
      title,
      style: TextStyle(
        fontSize: 19,
        fontWeight: FontWeight.w700,
        color: LexinemaColors.textPrimary,
      ),
    );
  }

  Widget _detail(BuildContext context, UpdateService updates) {
    switch (updates.phase) {
      case UpdatePhase.available:
        final notes = updates.releaseNotes?.trim();
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${S.latestVersion} ${updates.latestVersion ?? ''}',
              style: TextStyle(
                  fontSize: 14, color: LexinemaColors.settingsRowTitle),
            ),
            const SizedBox(height: 12),
            Text(
              notes == null || notes.isEmpty ? S.noReleaseNotes : notes,
              maxLines: 8,
              overflow: TextOverflow.fade,
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: LexinemaColors.textSecondary,
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: Text(S.later),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => updates.downloadUpdate(),
                  child: Text(S.downloadAction),
                ),
              ],
            ),
          ],
        );
      case UpdatePhase.checking:
      case UpdatePhase.idle:
        return _SpinnerRow(S.checkingUpdatesEllipsis);
      case UpdatePhase.downloading:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _SpinnerRow(S.downloadingUpdates),
            const SizedBox(height: 12),
            Text(
              _bytesText(updates.downloadedBytes, updates.totalBytes),
              style: TextStyle(
                  fontSize: 12, color: LexinemaColors.textSecondary),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => updates.cancelDownload(),
                child: Text(S.cancelDownload),
              ),
            ),
          ],
        );
      case UpdatePhase.verifying:
        return _SpinnerRow(S.verifyingUpdate);
      case UpdatePhase.readyToInstall:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              S.installUpdateConfirm,
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: LexinemaColors.textSecondary,
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: Text(S.later),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => updates.installUpdate(),
                  child: Text(S.installUpdate),
                ),
              ],
            ),
          ],
        );
      case UpdatePhase.preparingToRestart:
        return _SpinnerRow(S.preparingUpdate);
      case UpdatePhase.installing:
      case UpdatePhase.reconstructing:
        return _SpinnerRow(S.installingUpdate);
      case UpdatePhase.upToDate:
      case UpdatePhase.unsupported:
        return Text(
          '${S.currentVersion} ${UpdateService.displayVersion}',
          style: TextStyle(
              fontSize: 14, color: LexinemaColors.settingsRowTitle),
        );
      case UpdatePhase.error:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${S.currentVersion} ${UpdateService.displayVersion}',
              style: TextStyle(
                  fontSize: 14, color: LexinemaColors.settingsRowTitle),
            ),
            if (updates.downloadError != null) ...[
              const SizedBox(height: 12),
              Text(
                S.updateIncompleteHint,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: LexinemaColors.textSecondary,
                ),
              ),
            ],
          ],
        );
    }
  }

  static String _bytesText(int downloaded, int total) {
    if (total <= 0) return '';
    String fmt(int v) {
      if (v >= 1024 * 1024) {
        return '${(v / 1024 / 1024).toStringAsFixed(1)} MB';
      }
      if (v >= 1024) return '${(v / 1024).toStringAsFixed(0)} KB';
      return '$v B';
    }

    return '${fmt(downloaded)} / ${fmt(total)}';
  }
}

class _SpinnerRow extends StatelessWidget {
  const _SpinnerRow(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        const SizedBox(width: 10),
        Text(label,
            style: TextStyle(
                fontSize: 13, color: LexinemaColors.textSecondary)),
      ],
    );
  }
}
