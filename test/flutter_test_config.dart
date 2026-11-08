import 'dart:async';
import 'dart:ui' show Locale;

import 'package:lexinema/l10n/app_strings.dart';

/// 全量测试的语言固定为简体中文。
///
/// 应用默认 `settings.language = system`，会跟随运行机器语言；测试机若是
/// 英文系统，`AppState.bootstrap` 会把 `S` 切到英文，导致既有「默认中文 UI」
/// 断言失败。这里注入 override，让 `S.useLocale` 恒等映射到 zh；本地化测试
/// 自身会临时清空 override 再断言英文。
///
/// 注意：这里**不能** `TestWidgetsFlutterBinding.ensureInitialized()` ——
/// 它会把 HttpClient 替换成恒 400 的假实现，导致 `playback_cache_test` /
/// `file_bridge_test` / `cover_cache_service_test` 这类"真起本地 HTTP 服务"
/// 的纯 Dart 测试全部失败。widget 测试各自会建 binding。
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  S.debugLocaleOverride = const Locale('zh');
  await testMain();
}
