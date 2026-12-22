import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../learning/vocab_store.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'app_shell.dart';
import 'widgets/infuse_widgets.dart';

/// 生词本（Infuse 影院风格：顶部搜索与片源筛选胶囊 + 悬停卡片 + CSV / Anki 导出）。
class VocabScreen extends StatefulWidget {
  const VocabScreen({
    super.key,
    this.collapsed = false,
    this.showBackButton = false,
  });

  /// 侧栏收起时与首页/收藏页保持一致的顶部布局。
  final bool collapsed;

  /// 从首页等页面 push 打开时显示返回按钮。
  final bool showBackButton;

  /// 按关键词与媒体来源筛选生词（纯函数，便于单元测试）。
  static List<VocabEntry> filterEntries(
    List<VocabEntry> entries, {
    String query = '',
    String? mediaTitle,
  }) {
    final q = query.trim().toLowerCase();
    return entries.where((e) {
      if (mediaTitle != null && e.mediaTitle != mediaTitle) {
        return false;
      }
      if (q.isEmpty) return true;
      return e.word.toLowerCase().contains(q) ||
          e.translation.toLowerCase().contains(q) ||
          e.context.toLowerCase().contains(q) ||
          e.mediaTitle.toLowerCase().contains(q);
    }).toList(growable: false);
  }

  /// 导出标准 UTF-8（带 BOM）CSV，方便 Excel / Numbers 直接打开不乱码。
  static String toCsv(List<VocabEntry> entries) {
    final buf =
        StringBuffer('\uFEFFword,translation,context,media_title,added_at\n');
    for (final e in entries) {
      buf.writeln([
        _csvCell(e.word),
        _csvCell(e.translation),
        _csvCell(e.context),
        _csvCell(e.mediaTitle),
        _csvCell(e.addedAt.toIso8601String()),
      ].join(','));
    }
    return buf.toString();
  }

  /// 导出 Anki 可直接导入的制表符分隔文本（正面：单词；背面：释义 + 原句 + 来源）。
  static String toAnkiTsv(List<VocabEntry> entries) {
    final buf = StringBuffer();
    for (final e in entries) {
      final word = _tsvCell(e.word);
      final translation = _tsvCell(e.translation);
      final context = _tsvCell(e.context);
      final media = _tsvCell(e.mediaTitle);
      buf.writeln('$word\t$translation\t$context\t$media');
    }
    return buf.toString();
  }

  static String _csvCell(String raw) {
    final normalized = raw.replaceAll('\r\n', ' ').replaceAll('\n', ' ');
    if (normalized.contains(',') ||
        normalized.contains('"') ||
        normalized.contains('\r')) {
      return '"${normalized.replaceAll('"', '""')}"';
    }
    return normalized;
  }

  static String _tsvCell(String raw) => raw
      .replaceAll('\r\n', ' ')
      .replaceAll('\n', ' ')
      .replaceAll('\t', ' ')
      .trim();

  @override
  State<VocabScreen> createState() => _VocabScreenState();
}

class _VocabScreenState extends State<VocabScreen> {
  final _searchController = TextEditingController();
  String _query = '';
  String? _selectedMedia;

  bool get _isZh => S.locale.languageCode == 'zh';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _exportFile({
    required List<VocabEntry> entries,
    required bool asAnkiTsv,
  }) async {
    if (entries.isEmpty) return;
    final suggestedName =
        asAnkiTsv ? 'lexinema_vocab_anki.txt' : 'lexinema_vocab.csv';
    final typeGroup = asAnkiTsv
        ? const XTypeGroup(label: 'Anki TSV', extensions: ['txt', 'tsv'])
        : const XTypeGroup(label: 'CSV', extensions: ['csv']);
    final location = await getSaveLocation(
      suggestedName: suggestedName,
      acceptedTypeGroups: [typeGroup],
    );
    if (location == null) return;

    final content = asAnkiTsv
        ? VocabScreen.toAnkiTsv(entries)
        : VocabScreen.toCsv(entries);
    await File(location.path).writeAsString(content);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _isZh
              ? '已导出 ${entries.length} 个生词到 ${location.path}'
              : 'Exported ${entries.length} words to ${location.path}',
        ),
      ),
    );
  }

  Future<void> _copyWord(VocabEntry e) async {
    final text = e.translation.isEmpty ? e.word : '${e.word} — ${e.translation}';
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 1),
        content: Text(_isZh ? '已复制：${e.word}' : 'Copied: ${e.word}'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vocab = context.watch<VocabStore>();
    final allEntries = vocab.entries;

    // 收集去重后的媒体来源用于筛选胶囊。
    final mediaTitles = <String>{
      for (final e in allEntries)
        if (e.mediaTitle.isNotEmpty) e.mediaTitle,
    }.toList()
      ..sort();
    final activeMedia =
        mediaTitles.contains(_selectedMedia) ? _selectedMedia : null;

    final filtered = VocabScreen.filterEntries(
      allEntries,
      query: _query,
      mediaTitle: activeMedia,
    );

    return Column(
      children: [
        PageHeader(
          title: S.vocabTitle('${allEntries.length}'),
          leading: widget.showBackButton
              ? Tooltip(
                  message: S.back,
                  child: Material(
                    color: LexinemaColors.card,
                    shape: CircleBorder(
                      side: BorderSide(color: LexinemaColors.divider),
                    ),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => Navigator.of(context).maybePop(),
                      child: SizedBox(
                        width: 34,
                        height: 34,
                        child: Icon(
                          Icons.arrow_back,
                          size: 18,
                          color: LexinemaColors.textPrimary,
                        ),
                      ),
                    ),
                  ),
                )
              : null,
          actions: [
            if (allEntries.isNotEmpty) ...[
              _exportButton(
                label: _isZh ? '导出 CSV' : 'Export CSV',
                icon: Icons.table_chart_outlined,
                onPressed: () =>
                    _exportFile(entries: filtered, asAnkiTsv: false),
              ),
              const SizedBox(width: 8),
              _exportButton(
                label: _isZh ? '导出 Anki' : 'Export Anki',
                icon: Icons.style_outlined,
                onPressed: () =>
                    _exportFile(entries: filtered, asAnkiTsv: true),
              ),
            ],
          ],
        ),
        if (allEntries.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 10, 24, 6),
            child: SizedBox(
              height: 40,
              child: TextField(
                controller: _searchController,
                onChanged: (v) => setState(() => _query = v),
                style: TextStyle(
                  fontSize: 13.5,
                  color: LexinemaColors.textPrimary,
                ),
                decoration: InputDecoration(
                  hintText: _isZh
                      ? '搜索生词、释义、例句或影片…'
                      : 'Search words, definitions, context, or media...',
                  hintStyle: TextStyle(
                    fontSize: 13.5,
                    color: LexinemaColors.textSecondary,
                  ),
                  prefixIcon: Icon(
                    Icons.search_rounded,
                    size: 18,
                    color: LexinemaColors.textSecondary,
                  ),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: S.clearFilters,
                          icon: Icon(
                            Icons.close_rounded,
                            size: 16,
                            color: LexinemaColors.textSecondary,
                          ),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                        ),
                  filled: true,
                  fillColor: LexinemaColors.card,
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(11),
                    borderSide: BorderSide(color: LexinemaColors.divider),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(11),
                    borderSide:
                        BorderSide(color: LexinemaColors.accent, width: 1.4),
                  ),
                ),
              ),
            ),
          ),
          if (mediaTitles.length > 1)
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(28, 4, 24, 4),
                children: [
                  _mediaChip(
                    label: S.tabAll,
                    selected: activeMedia == null,
                    onTap: () => setState(() => _selectedMedia = null),
                  ),
                  for (final title in mediaTitles)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: _mediaChip(
                        label: title,
                        selected: activeMedia == title,
                        onTap: () => setState(() => _selectedMedia = title),
                      ),
                    ),
                ],
              ),
            ),
        ],
        Expanded(
          child: allEntries.isEmpty
              ? InfuseEmptyState(
                  icon: Icons.menu_book_rounded,
                  title: S.vocabEmptyHint,
                )
              : filtered.isEmpty
                  ? InfuseEmptyState(
                      icon: Icons.search_off_rounded,
                      title: _isZh ? '没有匹配的生词' : 'No matching words',
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(28, 12, 24, 28),
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, i) => _InfuseVocabCard(
                        entry: filtered[i],
                        isZh: _isZh,
                        onSpeak: () =>
                            context.read<AppState>().tts.speak(filtered[i].word),
                        onCopy: () => _copyWord(filtered[i]),
                        onDelete: () => vocab.remove(filtered[i].word),
                      ),
                    ),
        ),
      ],
    );
  }

  Widget _exportButton({
    required String label,
    required IconData icon,
    required VoidCallback onPressed,
  }) {
    return TextButton.icon(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: LexinemaColors.textPrimary,
        backgroundColor: LexinemaColors.card,
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(9),
          side: BorderSide(color: LexinemaColors.divider),
        ),
      ),
      icon: Icon(icon, size: 15.5, color: LexinemaColors.accent),
      label: Text(
        label,
        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
      ),
    );
  }

  Widget _mediaChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected ? LexinemaColors.accent : LexinemaColors.card,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 5),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? LexinemaColors.accent : LexinemaColors.divider,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? Colors.white : LexinemaColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _InfuseVocabCard extends StatefulWidget {
  const _InfuseVocabCard({
    required this.entry,
    required this.isZh,
    required this.onSpeak,
    required this.onCopy,
    required this.onDelete,
  });

  final VocabEntry entry;
  final bool isZh;
  final VoidCallback onSpeak;
  final VoidCallback onCopy;
  final VoidCallback onDelete;

  @override
  State<_InfuseVocabCard> createState() => _InfuseVocabCardState();
}

class _InfuseVocabCardState extends State<_InfuseVocabCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final e = widget.entry;
    final dateText =
        '${e.addedAt.year}-${e.addedAt.month.toString().padLeft(2, '0')}-${e.addedAt.day.toString().padLeft(2, '0')}';
    final sourceLabel = e.mediaTitle.isEmpty ? S.unknownSource : e.mediaTitle;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.fromLTRB(18, 14, 12, 14),
        decoration: BoxDecoration(
          color: LexinemaColors.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: _hovered
                ? LexinemaColors.accent.withValues(alpha: 0.45)
                : LexinemaColors.divider,
          ),
          boxShadow: _hovered
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(
                      alpha: LexinemaColors.isLight ? 0.08 : 0.28,
                    ),
                    blurRadius: 14,
                    offset: const Offset(0, 4),
                  ),
                ]
              : const [],
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        e.word,
                        style: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                          color: LexinemaColors.textPrimary,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2.5),
                        decoration: BoxDecoration(
                          color: LexinemaColors.background
                              .withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: LexinemaColors.divider),
                        ),
                        child: Text(
                          '$sourceLabel · $dateText',
                          style: TextStyle(
                            fontSize: 11,
                            color: LexinemaColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (e.translation.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      e.translation,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: LexinemaColors.accent,
                      ),
                    ),
                  ],
                  if (e.context.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
                      decoration: BoxDecoration(
                        color: LexinemaColors.background.withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(8),
                        border: Border(
                          left: BorderSide(
                            color:
                                LexinemaColors.accent.withValues(alpha: 0.55),
                            width: 2.5,
                          ),
                        ),
                      ),
                      child: Text(
                        e.context,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.45,
                          color: LexinemaColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _actionBtn(
                  tooltip: S.speak,
                  icon: Icons.volume_up_rounded,
                  color: LexinemaColors.textPrimary,
                  onTap: widget.onSpeak,
                ),
                const SizedBox(width: 4),
                _actionBtn(
                  tooltip: widget.isZh ? '复制' : 'Copy',
                  icon: Icons.copy_rounded,
                  color: LexinemaColors.textSecondary,
                  onTap: widget.onCopy,
                ),
                const SizedBox(width: 4),
                _actionBtn(
                  tooltip: S.delete,
                  icon: Icons.delete_outline_rounded,
                  color: LexinemaColors.textSecondary,
                  onTap: widget.onDelete,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _actionBtn({
    required String tooltip,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        shape: const CircleBorder(),
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: 34,
            height: 34,
            child: Icon(icon, size: 18, color: color),
          ),
        ),
      ),
    );
  }
}
