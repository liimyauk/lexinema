import 'dart:ui';

import 'package:flutter/material.dart';

import '../../../l10n/app_strings.dart';
import '../../../subtitles/subtitle_parsers.dart';
import '../../../theme/lexinema_colors.dart';

/// 播放器右侧「字幕列表」面板（毛玻璃材质 + 台词实时搜索 + 单句循环快捷按钮）。
class LearningSubtitleListPanel extends StatefulWidget {
  const LearningSubtitleListPanel({
    super.key,
    required this.cues,
    required this.currentIndex,
    required this.onSeek,
    required this.onClose,
    this.scrollController,
    this.loopingCueStart,
    this.onLoopCue,
  });

  /// 每行固定高度：让播放器能按 `index * rowExtent` 做确定性自动滚动。
  static const double rowExtent = 64;

  final List<SubtitleCue> cues;

  /// 当前句下标（`sentenceIndexAt`）；-1 表示还没到第一句。
  final int currentIndex;

  final ValueChanged<Duration> onSeek;
  final VoidCallback onClose;
  final ScrollController? scrollController;

  /// 正在单句循环的字幕起始时间（用于高亮循环图标）。
  final Duration? loopingCueStart;

  /// 点击某句右侧循环按钮的回调。
  final ValueChanged<SubtitleCue>? onLoopCue;

  @override
  State<LearningSubtitleListPanel> createState() =>
      _LearningSubtitleListPanelState();
}

class _LearningSubtitleListPanelState extends State<LearningSubtitleListPanel> {
  final _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const accent = LexinemaColors.overlayAccent;
    final q = _query.trim().toLowerCase();
    final indexed = <(int, SubtitleCue)>[
      for (var i = 0; i < widget.cues.length; i++)
        if (q.isEmpty || widget.cues[i].plainText.toLowerCase().contains(q))
          (i, widget.cues[i]),
    ];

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
                      const Icon(Icons.subject,
                          size: 16, color: Colors.white70),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          S.subtitleList,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: LexinemaColors.overlayTextPrimary,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: S.hideSubtitleList,
                        onPressed: widget.onClose,
                        icon: const Icon(Icons.close, size: 18),
                        color: Colors.white70,
                      ),
                    ],
                  ),
                ),
              ),
              if (widget.cues.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                  child: SizedBox(
                    height: 32,
                    child: TextField(
                      controller: _searchController,
                      onChanged: (v) => setState(() => _query = v),
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: LexinemaColors.overlayTextPrimary,
                      ),
                      decoration: InputDecoration(
                        hintText: S.searchSubtitle,
                        hintStyle: const TextStyle(
                          fontSize: 12,
                          color: LexinemaColors.overlayTextSecondary,
                        ),
                        prefixIcon: const Icon(
                          Icons.search,
                          size: 15,
                          color: LexinemaColors.overlayTextSecondary,
                        ),
                        suffixIcon: _query.isEmpty
                            ? null
                            : IconButton(
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                                icon: const Icon(
                                  Icons.close,
                                  size: 14,
                                  color: LexinemaColors.overlayTextSecondary,
                                ),
                                onPressed: () {
                                  _searchController.clear();
                                  setState(() => _query = '');
                                },
                              ),
                        filled: true,
                        fillColor: Colors.white.withValues(alpha: 0.08),
                        contentPadding: const EdgeInsets.symmetric(vertical: 6),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                ),
              const Divider(
                height: 1,
                thickness: 1,
                color: LexinemaColors.overlayDivider,
              ),
              Expanded(
                child: widget.cues.isEmpty
                    ? Center(
                        child: Text(
                          S.noSubtitles,
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: LexinemaColors.overlayTextSecondary,
                          ),
                        ),
                      )
                    : indexed.isEmpty
                        ? Center(
                            child: Text(
                              S.locale.languageCode == 'zh'
                                  ? '没有匹配的台词'
                                  : 'No matching lines',
                              style: const TextStyle(
                                fontSize: 12.5,
                                color: LexinemaColors.overlayTextSecondary,
                              ),
                            ),
                          )
                        : ListView.builder(
                            controller:
                                q.isEmpty ? widget.scrollController : null,
                            itemExtent: LearningSubtitleListPanel.rowExtent,
                            itemCount: indexed.length,
                            itemBuilder: (context, idx) {
                              final (origIndex, cue) = indexed[idx];
                              final selected = origIndex == widget.currentIndex;
                              final isLooping =
                                  widget.loopingCueStart == cue.start;
                              return InkWell(
                                onTap: () => widget.onSeek(cue.start),
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? LexinemaColors.overlaySelected
                                        : Colors.transparent,
                                    border: Border(
                                      left: BorderSide(
                                        width: 3,
                                        color: selected
                                            ? accent
                                            : Colors.transparent,
                                      ),
                                    ),
                                  ),
                                  padding:
                                      const EdgeInsets.fromLTRB(10, 7, 8, 7),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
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
                                                : LexinemaColors
                                                    .overlayTextSecondary,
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
                                                ? LexinemaColors
                                                    .overlayTextPrimary
                                                : Colors.white70,
                                          ),
                                        ),
                                      ),
                                      if (widget.onLoopCue != null)
                                        Tooltip(
                                          message: S.locale.languageCode == 'zh'
                                              ? (isLooping ? '取消单句循环' : '循环此句')
                                              : (isLooping
                                                  ? 'Stop looping'
                                                  : 'Loop sentence'),
                                          child: InkWell(
                                            onTap: () =>
                                                widget.onLoopCue!(cue),
                                            borderRadius:
                                                BorderRadius.circular(12),
                                            child: Padding(
                                              padding: const EdgeInsets.all(4),
                                              child: Icon(
                                                Icons.repeat_one,
                                                size: 15,
                                                color: isLooping
                                                    ? accent
                                                    : Colors.white38,
                                              ),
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
