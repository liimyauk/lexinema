import 'dart:io' show Platform;
import 'dart:ui' show Locale;

import '../models/app_settings.dart';
import 'app_strings.dart';

/// 把 `settings.language` 求值成实际 locale（只支持 zh / en 两套 ARB）。
///
/// * `en` → `en`
/// * `zh-CN` → `zh`
/// * `system` → 跟随系统语言：`en*` 取英文，其余（含 `zh*` 与未知）取简体中文
///   （与原版在本机的默认表现一致，也是 ARB 模板语言）。
///
/// 用 `Platform.localeName` 而不是 `PlatformDispatcher.instance.locales`：
/// 前者不依赖 `WidgetsBinding`，纯 Dart 测试（`AppState.bootstrap`）也能求值。
Locale resolvedAppLocale(AppLanguage language) {
  switch (language) {
    case AppLanguage.english:
      return const Locale('en');
    case AppLanguage.simplifiedChinese:
      return const Locale('zh');
    case AppLanguage.system:
      return _systemLocale();
  }
}

Locale _systemLocale() {
  final name = Platform.localeName.toLowerCase();
  return name.startsWith('en') ? const Locale('en') : const Locale('zh');
}

/// 求值并同步 [S]（返回给 `MaterialApp.locale` 用）。
Locale applyAppLocale(AppLanguage language) {
  final locale = resolvedAppLocale(language);
  S.useLocale(locale);
  return locale;
}
