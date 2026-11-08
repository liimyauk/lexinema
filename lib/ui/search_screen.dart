import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/queue_item.dart';
import '../l10n/app_strings.dart';
import '../state/app_state.dart';
import '../theme/lexinema_colors.dart';
import 'app_shell.dart';

/// 搜索页(对齐原版侧栏「搜索」):本地资料库 + 收藏 + 历史全文匹配。
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _controller = TextEditingController();
  List<QueueItem> _results = const [];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _run(String q) {
    setState(() => _results = context.read<AppState>().searchLibrary(q));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // 原版搜索页标题「搜索」（展开/收起侧栏都在，真机取证）。
        SizedBox(
          height: 48,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(28, 12, 20, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                S.search,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: LexinemaColors.textPrimary,
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 4, 20, 0),
          child: SizedBox(
            height: 44,
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    autofocus: true,
                    onSubmitted: _run,
                    onChanged: _run,
                    style: TextStyle(
                        fontSize: 15, color: LexinemaColors.textPrimary),
                    decoration: InputDecoration(
                      hintText: S.searchInAllSources,
                      hintStyle: TextStyle(
                          color: LexinemaColors.textSecondary, fontSize: 14),
                      prefixIcon: Icon(Icons.search,
                          size: 20, color: LexinemaColors.textSecondary),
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
              ],
            ),
          ),
        ),
        Expanded(
          child: _results.isEmpty
              ? EmptyHint(text: S.searchInAllSources)
              : MediaGrid(items: _results),
        ),
      ],
    );
  }
}
