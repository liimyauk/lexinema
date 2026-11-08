import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../learning/vocab_store.dart';
import '../state/app_state.dart';
import '../l10n/app_strings.dart';
import '../theme/lexinema_colors.dart';

/// 生词本(对应 widgets/player/word_dictionary_panel.dart、
/// learning_subtitle_list.dart 的数据面)。
class VocabScreen extends StatelessWidget {
  const VocabScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final vocab = context.watch<VocabStore>();
    return Scaffold(
      appBar: AppBar(
        title: Text(S.vocabTitle('${vocab.entries.length}')),
      ),
      body: vocab.entries.isEmpty
          ? Center(
              child: Text(S.vocabEmptyHint,
                  style: TextStyle(color: LexinemaColors.textSecondary)))
          : ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: vocab.entries.length,
              itemBuilder: (context, i) {
                final e = vocab.entries[i];
                return Card(
                  child: ListTile(
                    title: Text(e.word,
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (e.translation.isNotEmpty)
                          Text(e.translation,
                              style: const TextStyle(color: Colors.lightBlueAccent)),
                        if (e.context.isNotEmpty)
                          Text(e.context,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 11,
                                  color: LexinemaColors.textSecondary)),
                        Text(
                          '${e.mediaTitle.isEmpty ? S.unknownSource : e.mediaTitle} · '
                          '${e.addedAt.month}/${e.addedAt.day}',
                          style: TextStyle(fontSize: 10, color: LexinemaColors.textSecondary),
                        ),
                      ],
                    ),
                    isThreeLine: true,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: S.speak,
                          onPressed: () => context.read<AppState>().tts.speak(e.word),
                          icon: const Icon(Icons.volume_up),
                        ),
                        IconButton(
                          tooltip: S.delete,
                          onPressed: () => vocab.remove(e.word),
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}
