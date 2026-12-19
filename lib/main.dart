import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:multiview_desktop/multiview_desktop.dart' as mvd;
import 'package:provider/provider.dart';

import 'debug/icon_probe_screen.dart';
import 'l10n/generated/app_localizations.dart';
import 'l10n/locale_resolution.dart';
import 'learning/vocab_store.dart';
import 'services/window_host.dart';
import 'state/app_state.dart';
import 'theme/app_themes.dart';
import 'theme/lexinema_colors.dart';
import 'ui/app_shell.dart';
import 'ui/window_roots.dart';

Future<void> main() async {
  // bootstrap（偏好/日志/数据库）要用平台通道，必须先建绑定；
  // runMultiApp 内部的 ensureInitialized 对它们来说太晚。
  WidgetsFlutterBinding.ensureInitialized();
  // runMultiApp 内部会 ensureInitialized，这里先建 MediaKit（libmpv）。
  MediaKit.ensureInitialized(); // 加载 libmpv(对应原版 Mpv.framework)

  if (File('/tmp/lexinema_icon_probe').existsSync()) {
    runApp(const MaterialApp(
        debugShowCheckedModeBanner: false, home: IconProbeScreen()));
    return;
  }

  // 多窗口宿主先于 AppState 构造（要进 runMultiApp 的 observers）。
  final host = MultiviewWindowHost(
    settingsRoot: settingsWindowRoot,
    playerRoot: playerWindowRoot,
    updateRoot: updateWindowRoot,
  );

  final app = AppState(windowHost: host);
  await app.bootstrap();
  // P7：生词本走 `dictionary_cache`（word: 前缀键），不再有独立 JSON 文档。
  final vocab = VocabStore(app.learningCache);
  vocab.load();

  // 原版同构：multiview_desktop 单引擎多窗口 —— `runMultiApp` 替代 `runApp`，
  // Provider 挂在 globalScope 上，所有窗口共享同一 isolate 的 AppState。
  mvd.runMultiApp(
    config: mvd.MultiAppConfig(
      observers: [host],
      macosParams: mvd.MacosPlatformParams(
        // 退出握手（Cmd+Q / 关主窗口）：先落日志 + 播放上报收尾再终止。
        onTerminate: () async {
          await app.prepareQuit();
          return true;
        },
      ),
    ),
    globalScope: (child) => MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: app),
        ChangeNotifierProvider.value(value: vocab),
      ],
      child: child,
    ),
    home: (_, __) => const LexinemaApp(),
  );
}

class LexinemaApp extends StatefulWidget {
  const LexinemaApp({super.key});

  @override
  State<LexinemaApp> createState() => _LexinemaAppState();
}

/// 主题由设置驱动：`settings.themeMode`（跟随系统/亮色/暗色）+
/// `settings.accentColor`（六色强调色）。对应原版「通用 → 外观」。
///
/// `system` 时监听 macOS 外观切换：AppState 发一次通知，让主窗口与所有子窗口
/// 一起重绘（配色是静态 palette，必须显式触发重建）。
class _LexinemaAppState extends State<LexinemaApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    if (!mounted) return;
    setState(() {});
    context.read<AppState>().refreshTheme();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final accent = app.accentColor.color;
    // 配色先于主题/页面构建：buildLexinemaTheme 与所有 `LexinemaColors.*` 都读它。
    final brightness = resolvedBrightness(app.settings.uiThemeMode);
    LexinemaColors.configure(
      brightness: brightness,
      accent: accent,
      interfaceStyle: app.settings.interfaceStyle,
    );
    // 语言：`settings.language`（跟随系统 / English / 简体中文）→ ARB locale。
    // S.useLocale 在这里同步，保证本帧内所有 `S.xxx` 已切到新语言。
    final locale = applyAppLocale(app.settings.uiLanguage);
    return MaterialApp(
      title: 'Lexinema',
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      debugShowCheckedModeBanner: false,
      themeMode: materialThemeMode(app.settings.uiThemeMode),
      theme: buildLexinemaTheme(Brightness.light, accent),
      darkTheme: buildLexinemaTheme(Brightness.dark, accent),
      home: const AppShell(),
    );
  }
}
