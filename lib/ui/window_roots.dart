import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/generated/app_localizations.dart';
import '../l10n/locale_resolution.dart';
import '../state/app_state.dart';
import '../theme/app_themes.dart';
import '../theme/lexinema_colors.dart';
import 'player_screen.dart';
import 'settings_screen.dart';
import 'updates/update_window_screen.dart';

/// 子窗口外壳：每个独立窗口一个 MaterialApp（同一 isolate、同一 AppState），
/// 主题/语言与主窗口同源（`settings.themeMode` / `settings.accentColor`）。
///
/// Provider 在 `runMultiApp(globalScope: ...)` 之下，所有视图共享，
/// 因此子窗口里 `context.watch<AppState>()` 与主窗口一致。
class LexinemaSubApp extends StatelessWidget {
  const LexinemaSubApp({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final accent = app.accentColor.color;
    // 配色与主窗口同源（`settings.themeMode` / `accentColor`）。
    LexinemaColors.configure(
      brightness: resolvedBrightness(app.settings.uiThemeMode),
      accent: accent,
      interfaceStyle: app.settings.interfaceStyle,
    );
    final locale = applyAppLocale(app.settings.uiLanguage);
    return MaterialApp(
      title: 'Lexinema',
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      debugShowCheckedModeBanner: false,
      themeMode: materialThemeMode(app.themeMode),
      theme: buildLexinemaTheme(Brightness.light, accent),
      darkTheme: buildLexinemaTheme(Brightness.dark, accent),
      home: child,
    );
  }
}

/// 各窗口根内容（`MultiviewWindowHost` 的 root 工厂）。

Widget settingsWindowRoot() =>
    const LexinemaSubApp(child: SettingsScreen(windowed: true));

Widget playerWindowRoot() => const LexinemaSubApp(child: PlayerScreen());

Widget updateWindowRoot() => const LexinemaSubApp(child: UpdateWindowScreen());
