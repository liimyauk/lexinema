import 'dart:ui';

import 'package:flutter/material.dart';

import '../../../l10n/app_strings.dart';
import '../../../subtitles/subtitle_parsers.dart';
import '../../../theme/lexinema_colors.dart';

/// 播放器右侧「字幕列表」面板 —— 对应原版
/// `widgets/player/learning_subtitle_list.dart`（`LearningSubtitleListPanel` /
/// `SubtitleListSurface` / `_SubtitleListIcon`）。
///
/// 行为：逐句列出字幕（时间 + 文本），当前句高亮；点击任意句 seek 到该句开头；
/// 顶部关闭按钮收起重回视频。是否显示由 `settings.learning.subtitleList`
/// 与播放器内的展开状态共同决定（见 player_screen）。
class LearningSubtitleListPanel extends StatelessWidget {
  const LearningSubtitleListPanel({
    super.key,
    required this.cues,
    required this.currentIndex,
    required this.onSeek,
    required this.onClose,
    this.scrollController,
  });

  /// 每行固定高度：让播放器能按 `index * rowExtent` 做确定性自动滚动。
  static const double rowExtent = 64;

  final List<SubtitleCue> cues;

  /// 当前句下标（`sentenceIndexAt`）；-1 表示还没到第一句。
  final int currentIndex;

  final ValueChanged<Duration> onSeek;
  final VoidCallback onClose;
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context) {
    const accent = LexinemaColors.overlayAccent;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: Material(
          color: LexinemaColors.overlaySidebar.withValues(alpha: 0.84),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: Colors.white.withValues(alpha: 0.10)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
        children: [
          SizedBox(
            height: 46,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 6, 0),
              child: Row(
                children: [
                  const Icon(Icons.subject, size: 16, color: Colors.white70),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      S.subtitleList,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: LexinemaColors.overlayTextPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: S.hideSubtitleList,
                    onPressed: onClose,
                    icon: const Icon(Icons.close, size: 18),
                    color: Colors.white70,
                  ),
                ],
              ),
            ),
          ),
          const Divider(height: 1, thickness: 1, color: LexinemaColors.overlayDivider),
          Expanded(
            child: cues.isEmpty
                ? Center(
                    child: Text(
                      S.noSubtitles,
                      style: const TextStyle(
                          fontSize: 12.5, color: LexinemaColors.overlayTextSecondary),
                    ),
                  )
                : ListView.builder(
                    controller: scrollController,
                    itemExtent: rowExtent,
                    itemCount: cues.length,
                    itemBuilder: (context, i) {
                      final cue = cues[i];
                      final selected = i == currentIndex;
                      return InkWell(
                        onTap: () => onSeek(cue.start),
                        child: Container(
                          decoration: BoxDecoration(
                            color: selected
                                ? LexinemaColors.overlaySelected
                                : Colors.transparent,
                            border: Border(
                              left: BorderSide(
                                width: 3,
                                color: selected ? accent : Colors.transparent,
                              ),
                            ),
                          ),
                          padding: const EdgeInsets.fromLTRB(10, 7, 12, 7),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 42,
                                child: Text(
                                  _format(cue.start),
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    height: 1.5,
                                    color: selected
                                        ? accent
                                        : LexinemaColors.overlayTextSecondary,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  cue.plainText,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    height: 1.35,
                                    color: selected
                                        ? LexinemaColors.overlayTextPrimary
                                        : Colors.white70,
                                  ),
                                ),
                              ),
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
      ),
    );
  }

  static String _format(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}
