import 'dart:ui';

import 'package:flutter/material.dart';

import '../../../l10n/app_strings.dart';
import '../../../learning/dictionary_entry.dart';
import '../../../theme/lexinema_colors.dart';
import '../../../theme/tokens.dart';

/// 鼠标悬停查词的浮卡（Lexicon 书页排版：衬线词头 + 等宽音标 + 序号释义 +
/// 荧光笔高亮例句；遵循 Classic 风格关闭模糊）。
class WordHoverCard extends StatelessWidget {
  const WordHoverCard({
    super.key,
    required this.word,
    this.entry,
    this.loading = false,
    this.saved = false,
    this.contextSentence,
    this.onSpeak,
    this.onToggleVocab,
    this.onHoverEnter,
    this.onHoverExit,
  });

  static final RegExp _nonWordRe = RegExp(r"[^A-Za-z'-]");

  final String word;
  final DictionaryEntry? entry;
  final bool loading;
  final bool saved;
  final String? contextSentence;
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
    final shownDefinitions = definitions.take(3).toList(growable: false);
    final sentence = contextSentence?.trim() ?? '';
    final classic = LexinemaColors.isClassic;
    final radius = BorderRadius.circular(12);

    final inner = Material(
      color: classic
          ? LexinemaColors.overlayCard
          : LexinemaColors.playerOverlaySurface.withValues(alpha: 0.88),
      elevation: 0,
      borderRadius: radius,
      child: Container(
        width: 310,
        padding: const EdgeInsets.fromLTRB(
          LexSpace.lg - 2,
          LexSpace.md,
          LexSpace.md,
          LexSpace.md,
        ),
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(
            color: LexinemaColors.playerOverlayBorder,
            width: classic ? 1.0 : 0.5,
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
                    style: LexType.serifHeadword.copyWith(
                      color: LexinemaColors.overlayTextPrimary,
                    ),
                  ),
                ),
                if (loading)
                  const Padding(
                    padding: EdgeInsets.only(left: LexSpace.xs),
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
            if (phonetic.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                '/$phonetic/',
                style: LexType.footnote.copyWith(
                  color: LexinemaColors.overlayTextSecondary,
                  fontFeatures: LexType.tabular,
                ),
              ),
            ],
            const SizedBox(height: LexSpace.sm),
            Container(
              height: 1,
              color: LexinemaColors.overlayDivider,
            ),
            const SizedBox(height: LexSpace.sm),
            if (loading)
              Text(
                S.lookingUp,
                style: LexType.footnote.copyWith(
                  color: LexinemaColors.overlayTextSecondary,
                ),
              )
            else if (e == null)
              Text(
                S.dictLookupFailed,
                style: LexType.footnote.copyWith(
                  color: LexinemaColors.warning,
                ),
              )
            else if (shownDefinitions.isEmpty)
              Text(
                S.noDictionaryResult,
                style: LexType.footnote.copyWith(
                  color: LexinemaColors.overlayTextSecondary,
                ),
              )
            else
              for (var i = 0; i < shownDefinitions.length; i++)
                Padding(
                  padding: EdgeInsets.only(
                    bottom: i + 1 < shownDefinitions.length ? LexSpace.xs : 0,
                  ),
                  child: _definitionRow(
                    index: i,
                    showIndex: shownDefinitions.length > 1,
                    definition: shownDefinitions[i],
                  ),
                ),
            if (sentence.isNotEmpty) ...[
              const SizedBox(height: LexSpace.sm),
              Container(
                height: 1,
                color: LexinemaColors.overlayDivider,
              ),
              const SizedBox(height: LexSpace.sm),
              _contextQuote(sentence),
            ],
          ],
        ),
      ),
    );

    final surfaced = classic
        ? ClipRRect(borderRadius: radius, child: inner)
        : ClipRRect(
            borderRadius: radius,
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
              child: inner,
            ),
          );

    final animated = TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: LexMotion.fast,
      curve: LexMotion.enter,
      builder: (_, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, (1 - t) * 4),
          child: Transform.scale(
            scale: 0.97 + 0.03 * t,
            child: child,
          ),
        ),
      ),
      child: surfaced,
    );

    if (!_interactive) {
      return IgnorePointer(child: animated);
    }

    return MouseRegion(
      onEnter: (_) => onHoverEnter?.call(),
      onExit: (_) => onHoverExit?.call(),
      child: animated,
    );
  }

  Widget _definitionRow({
    required int index,
    required bool showIndex,
    required DictionaryDefinition definition,
  }) {
    final meaningsText = definition.meanings.join('；');
    final textWidget = definition.pos.isEmpty
        ? Text(
            meaningsText,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: LexType.body.copyWith(
              height: 1.35,
              color: LexinemaColors.overlayTextPrimary,
            ),
          )
        : Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '${definition.pos} ',
                  style: LexType.footnote.copyWith(
                    fontWeight: FontWeight.w600,
                    color: LexinemaColors.overlayTextSecondary,
                  ),
                ),
                TextSpan(
                  text: meaningsText,
                  style: LexType.body.copyWith(
                    height: 1.35,
                    color: LexinemaColors.overlayTextPrimary,
                  ),
                ),
              ],
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          );
    if (!showIndex) return textWidget;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        SizedBox(
          width: 16,
          child: Text(
            '${index + 1}.',
            style: LexType.caption.copyWith(
              color: LexinemaColors.overlayTextTertiary,
              fontFeatures: LexType.tabular,
            ),
          ),
        ),
        Expanded(child: textWidget),
      ],
    );
  }

  Widget _contextQuote(String sentence) {
    final cleanTarget = word.replaceAll(_nonWordRe, '');
    final baseStyle = LexType.footnote.copyWith(
      fontStyle: FontStyle.italic,
      color: LexinemaColors.overlayTextSecondary,
    );
    if (cleanTarget.isEmpty) {
      return Text(
        '“$sentence”',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: baseStyle,
      );
    }
    final pattern = RegExp(
      "(?<![A-Za-z'-])${RegExp.escape(cleanTarget)}(?![A-Za-z'-])",
      caseSensitive: false,
    );
    final spans = <InlineSpan>[const TextSpan(text: '“')];
    var cursor = 0;
    for (final m in pattern.allMatches(sentence)) {
      if (m.start > cursor) {
        spans.add(TextSpan(text: sentence.substring(cursor, m.start)));
      }
      spans.add(
        TextSpan(
          text: sentence.substring(m.start, m.end),
          style: TextStyle(
            color: LexinemaColors.marker,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
      cursor = m.end;
    }
    if (cursor < sentence.length) {
      spans.add(TextSpan(text: sentence.substring(cursor)));
    }
    spans.add(const TextSpan(text: '”'));
    return Text.rich(
      TextSpan(style: baseStyle, children: spans),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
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
          padding: const EdgeInsets.all(LexSpace.xs),
          child: Icon(
            icon,
            size: 16,
            color: active
                ? LexinemaColors.marker
                : LexinemaColors.overlayTextSecondary,
          ),
        ),
      ),
    );
  }
}
