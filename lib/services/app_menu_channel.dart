import 'package:flutter/services.dart';

/// App 菜单 —— 对应原版 `services/app_menu_channel.dart` +
/// `widgets/app_menu_binding.dart`。
///
/// 菜单契约来自**原版 AX 实测**（2026-10-17，`System Events` 菜单栏全量导出）：
/// ```
/// 原版 : About Lexinema / --- / Settings…[⌘,] / Check for Updates… / ---
///          Services / --- / Hide Lexinema[⌘H] / Hide Others / Show All / --- / Quit Lexinema[⌘Q]
/// Edit   : Undo/Redo --- Cut/Copy/Paste/Paste and Match Style/Delete/Select All
///          --- Find / Spelling and Grammar / Substitutions / Transformations / Speech
/// View   : Enter Full Screen[⌘F]（系统自动注入）
/// Window : Minimize/Zoom/平铺/Bring All to Front/窗口列表（系统注入 windowsMenu）
/// Help   : （空）
/// ```
/// 菜单文案是英文（应用 locale 为中文时也是），逐字照抄。
///
/// 系统注入项（Enter Full Screen / Minimize / Services 子项）由原生侧把
/// `windowsMenu` / `servicesMenu` 等指到对应菜单后自动出现，无需逐条定义。
class AppMenuChannel {
  AppMenuChannel({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('lexinema/app_menu');

  final MethodChannel _channel;

  /// 自定义动作回调（`Settings…` / `Check for Updates…`）。
  void Function(String id)? onAction;

  /// 把菜单定义交给原生建 `NSMenu`（整棵重建，Dart 是唯一事实源）。
  Future<void> setMenu(AppMenuDefinition def) async {
    _channel.setMethodCallHandler(_handle);
    await _channel.invokeMethod<void>('setMenu', def.toJson());
  }

  Future<dynamic> _handle(MethodCall call) async {
    if (call.method == 'onAction') {
      final id = call.arguments as String?;
      if (id != null) onAction?.call(id);
    }
    return null;
  }
}

/// 菜单项：[role] 交给原生标准选择子；[id] 为自定义动作（回 Dart）。
class AppMenuItem {
  const AppMenuItem({
    this.title,
    this.id,
    this.role,
    this.key,
    this.shortcut = false,
    this.separator = false,
  });

  const AppMenuItem.separator()
      : this(title: null, separator: true);

  /// 标准角色：about / hide / hideOthers / showAll / quit / services。
  const AppMenuItem.role(String title, String role,
      {String? key, bool shortcut = false})
      : this(title: title, role: role, key: key, shortcut: shortcut);

  const AppMenuItem.action(String title,
      {required String id, String? key, bool shortcut = false})
      : this(title: title, id: id, key: key, shortcut: shortcut);

  final String? title;
  final String? id;
  final String? role;
  final String? key;
  final bool shortcut;
  final bool separator;

  Map<String, Object?> toJson() => <String, Object?>{
        'title': title,
        'id': id,
        'role': role,
        'key': key,
        'shortcut': shortcut,
        'separator': separator,
      }..removeWhere((_, v) => v == null || v == false);
}

/// 菜单定义。App 菜单 = 原版 AX 实测逐字；标准菜单按开关挂载。
class AppMenuDefinition {
  const AppMenuDefinition({
    required this.appTitle,
    required this.items,
    this.editMenu = true,
    this.viewMenu = true,
    this.windowMenu = true,
    this.helpMenu = true,
  });

  final String appTitle;
  final List<AppMenuItem> items;
  final bool editMenu;
  final bool viewMenu;
  final bool windowMenu;
  final bool helpMenu;

  /// 原版菜单（AX 实测逐字，见类注释）。注意「Services」项**不**在这里定义：
  /// AppKit 会自动往 App 菜单注入 Services（自定义一份会出现两项）。
  static const AppMenuDefinition orig = AppMenuDefinition(
    appTitle: 'Lexinema',
    items: [
      AppMenuItem.role('About Lexinema', 'about'),
      AppMenuItem.separator(),
      AppMenuItem.action('Settings…', id: 'settings', key: ',', shortcut: true),
      AppMenuItem.action('Check for Updates…', id: 'checkUpdates'),
      AppMenuItem.separator(),
      AppMenuItem.role('Hide Lexinema', 'hide', key: 'h', shortcut: true),
      AppMenuItem.role('Hide Others', 'hideOthers'),
      AppMenuItem.role('Show All', 'showAll'),
      AppMenuItem.separator(),
      AppMenuItem.role('Quit Lexinema', 'quit', key: 'q', shortcut: true),
    ],
  );

  Map<String, Object?> toJson() => <String, Object?>{
        'appTitle': appTitle,
        'items': [for (final item in items) item.toJson()],
        'editMenu': editMenu,
        'viewMenu': viewMenu,
        'windowMenu': windowMenu,
        'helpMenu': helpMenu,
      };
}
