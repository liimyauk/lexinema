import 'dart:ui';

import 'package:flutter/material.dart';

import '../../../l10n/app_strings.dart';
import '../../../learning/dictionary_entry.dart';
import '../../../theme/lexinema_colors.dart';

/// 鼠标悬停查词的浮卡（毛玻璃材质；提供 [onSpeak]/[onToggleVocab] 时支持
/// 鼠标移入卡片直接发音与一键收词，省去二次弹窗）。
class WordHoverCard extends StatelessWidget {
  const WordHoverCard({
    super.key,
    required this.word,
    this.entry,
    this.loading = false,
    this.saved = false,
    this.onSpeak,
    this.onToggleVocab,
    this.onHoverEnter,
    this.onHoverExit,
  });

  final String word;
  final DictionaryEntry? entry;
  final bool loading;
  final bool saved;
  final VoidCallback? onSpeak;
  final VoidCallback? onToggleVocab;
  final VoidCallback? onHoverEnter;
  final VoidCallback? onHoverExit;

  bool get _interactive =>
      onSpeak != null ||
      onToggleVocab != null ||
      onHoverEnter != null ||
      onHoverExit != null;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final phonetic = e?.pronunciation ?? '';
    final definitions = e?.definitions ?? const <DictionaryDefinition>[];

    final card = ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Material(
          color: const Color(0xD41E1E22),
          elevation: 0,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: 310,
            padding: const EdgeInsets.fromLTRB(14, 11, 12, 12),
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
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Text(
                          '/$phonetic/',
                          style: const TextStyle(
                            fontSize: 12,
                            color: LexinemaColors.overlayTextSecondary,
                          ),
                        ),
                      ),
                    if (loading)
                      const Padding(
                        padding: EdgeInsets.only(left: 4),
                        child: SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(strokeWidth: 1.6),
                        ),
                      ),
                    if (onSpeak != null)
                      _cardAction(
                        icon: Icons.volume_up_outlined,
                        tooltip: S.speak,
                        active: false,
                        onTap: onSpeak!,
                      ),
                    if (onToggleVocab != null)
                      _cardAction(
                        icon: saved ? Icons.bookmark : Icons.bookmark_border,
                        tooltip: saved ? S.alreadyInVocab : S.addToVocab,
                        active: saved,
                        onTap: onToggleVocab!,
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                if (loading)
                  Text(
                    S.lookingUp,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: LexinemaColors.overlayTextSecondary,
                    ),
                  )
                else if (e == null)
                  Text(
                    S.dictLookupFailed,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Colors.orangeAccent,
                    ),
                  )
                else if (definitions.isEmpty)
                  Text(
                    S.noDictionaryResult,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: LexinemaColors.overlayTextSecondary,
                    ),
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
                          fontSize: 13,
                          height: 1.35,
                          color: Color(0xFFE5E5EA),
                        ),
                      ),
                    ),
              ],
            ),
          ),
        ),
      ),
    );

    if (!_interactive) {
      return IgnorePointer(child: card);
    }

    return MouseRegion(
      onEnter: (_) => onHoverEnter?.call(),
      onExit: (_) => onHoverExit?.call(),
      child: card,
    );
  }

  Widget _cardAction({
    required IconData icon,
    required String tooltip,
    required bool active,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(
            icon,
            size: 16,
            color: active
                ? LexinemaColors.overlayAccent
                : LexinemaColors.overlayTextSecondary,
          ),
        ),
      ),
    );
  }
}
