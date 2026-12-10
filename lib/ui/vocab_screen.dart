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

/// 生词本（接入主壳侧边栏：支持关键词搜索、按剧集筛选、发音、删除、
/// CSV 与 Anki TSV 导出；亮/暗双主题语义色对齐）。
class VocabScreen extends StatefulWidget {
  const VocabScreen({super.key, this.collapsed = false});

  /// 侧栏收起时与首页/收藏页保持一致的顶部布局。
  final bool collapsed;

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
    final buf = StringBuffer('\uFEFFword,translation,context,media_title,added_at\n');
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
            padding: const EdgeInsets.fromLTRB(28, 10, 20, 4),
            child: SizedBox(
              height: 40,
              child: TextField(
                controller: _searchController,
                onChanged: (v) => setState(() => _query = v),
                style: TextStyle(
                  fontSize: 14,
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
                    Icons.search,
                    size: 18,
                    color: LexinemaColors.textSecondary,
                  ),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: S.clearFilters,
                          icon: Icon(
                            Icons.close,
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
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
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
                padding: const EdgeInsets.fromLTRB(28, 6, 20, 4),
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
              ? EmptyHint(text: S.vocabEmptyHint)
              : filtered.isEmpty
                  ? EmptyHint(
                      text: _isZh ? '没有匹配的生词' : 'No matching words',
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(28, 12, 20, 24),
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, i) =>
                          _vocabCard(context, vocab, filtered[i]),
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
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      icon: Icon(icon, size: 16, color: LexinemaColors.accent),
      label: Text(label, style: const TextStyle(fontSize: 12.5)),
    );
  }

  Widget _mediaChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? LexinemaColors.selected : LexinemaColors.card,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected
                ? LexinemaColors.selectedForeground
                : LexinemaColors.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _vocabCard(BuildContext context, VocabStore vocab, VocabEntry e) {
    final dateText =
        '${e.addedAt.year}-${e.addedAt.month.toString().padLeft(2, '0')}-${e.addedAt.day.toString().padLeft(2, '0')}';
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
      decoration: BoxDecoration(
        color: LexinemaColors.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: LexinemaColors.divider),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        e.word,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: LexinemaColors.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '${e.mediaTitle.isEmpty ? S.unknownSource : e.mediaTitle} · $dateText',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: LexinemaColors.textSecondary,
                      ),
                    ),
                  ],
                ),
                if (e.translation.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    e.translation,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: LexinemaColors.accent,
                    ),
                  ),
                ],
                if (e.context.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    e.context,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.4,
                      color: LexinemaColors.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: S.speak,
                onPressed: () => context.read<AppState>().tts.speak(e.word),
                icon: Icon(
                  Icons.volume_up_outlined,
                  size: 19,
                  color: LexinemaColors.textPrimary,
                ),
              ),
              IconButton(
                tooltip: _isZh ? '复制' : 'Copy',
                onPressed: () => _copyWord(e),
                icon: Icon(
                  Icons.copy_outlined,
                  size: 18,
                  color: LexinemaColors.textSecondary,
                ),
              ),
              IconButton(
                tooltip: S.delete,
                onPressed: () => vocab.remove(e.word),
                icon: Icon(
                  Icons.delete_outline,
                  size: 19,
                  color: LexinemaColors.textSecondary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
