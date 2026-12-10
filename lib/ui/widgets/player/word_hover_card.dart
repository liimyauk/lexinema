import 'dart:ui';

import 'package:flutter/material.dart';

import '../../../l10n/app_strings.dart';
import '../../../learning/dictionary_entry.dart';
import '../../../theme/lexinema_colors.dart';

/// 鼠标悬停查词的浮卡 —— 对应原版 `_hoverWord` / `_showPendingHover` /
/// `_hoverEnabled` / `handleHoverExit` 一组符号（`Look up words on hover`）。
///
/// 只做展示、不参与命中测试（`IgnorePointer`）：鼠标移到卡片上仍算离开单词，
/// 卡片随即收起并恢复播放；要发音/存生词本请点击单词走完整弹窗。
class WordHoverCard extends StatelessWidget {
  const WordHoverCard({
    super.key,
    required this.word,
    this.entry,
    this.loading = false,
  });

  final String word;
  final DictionaryEntry? entry;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final phonetic = e?.pronunciation ?? '';
    final definitions = e?.definitions ?? const <DictionaryDefinition>[];
    return IgnorePointer(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Material(
            color: const Color(0xD41E1E22),
            elevation: 0,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              width: 300,
              padding: const EdgeInsets.fromLTRB(14, 11, 14, 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.14),
                ),
              ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      word,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: LexinemaColors.overlayTextPrimary,
                      ),
                    ),
                  ),
                  if (phonetic.isNotEmpty)
                    Text(
                      '/$phonetic/',
                      style: const TextStyle(
                          fontSize: 12, color: LexinemaColors.overlayTextSecondary),
                    ),
                  if (loading) ...[
                    const SizedBox(width: 8),
                    const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 1.6),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              if (loading)
                Text(
                  S.lookingUp,
                  style: TextStyle(
                      fontSize: 12.5, color: LexinemaColors.overlayTextSecondary),
                )
              else if (e == null)
                Text(
                  S.dictLookupFailed,
                  style: const TextStyle(
                      fontSize: 12.5, color: Colors.orangeAccent),
                )
              else if (definitions.isEmpty)
                Text(
                  S.noDictionaryResult,
                  style: const TextStyle(
                      fontSize: 12.5, color: LexinemaColors.overlayTextSecondary),
                )
              else
                for (final d in definitions.take(3))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Text(
                      d.pos.isEmpty
                          ? d.meanings.join('；')
                          : '${d.pos} ${d.meanings.join('；')}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 13, height: 1.35, color: Color(0xFFE5E5EA)),
                    ),
                  ),
            ],
          ),
        ),
      ),
        ),
      ),
    );
  }
}
