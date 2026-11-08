import 'dart:io';

/// 进程执行器（测试注入）。
typedef ProxyCommandRunner = Future<ProcessResult> Function(
    String executable, List<String> arguments);

/// 系统代理读数 —— 对应原版 `services/proxy_service.dart`。
///
/// 原版启动时读系统代理并打一行（实测）：
/// ```
/// [lexinema.net] Applied proxy settings enabled=false usable=false requiresAuth=false
/// ```
/// macOS 上系统代理在 `scutil --proxy` 的字典里。用户也可以在设置里手工覆盖
/// （`settings.proxy.*`，见 [SettingsStore]），手工覆盖优先。
class ProxySettings {
  const ProxySettings({
    this.enabled = false,
    this.host = '',
    this.port = 0,
    this.username = '',
    this.password = '',
    this.requiresAuth = false,
  });

  /// 是否有代理被启用。
  final bool enabled;

  /// 代理主机（空表示直连）。
  final String host;
  final int port;
  final String username;
  final String password;

  /// 是否需要认证（有用户名即视为需要）。
  final bool requiresAuth;

  /// 是否可用：启用且主机/端口完整。
  bool get usable => enabled && host.isNotEmpty && port > 0;

  /// 原版日志行的字段部分。
  String describe() =>
      'Applied proxy settings enabled=$enabled usable=$usable requiresAuth=$requiresAuth';

  /// 给 `HttpClient`/`http` 用的代理 URL；不可用时 null。
  Uri? get proxyUri => usable ? Uri.parse('http://$host:$port') : null;

  @override
  String toString() => describe();
}

/// 读取系统代理。
class ProxyService {
  ProxyService({ProxyCommandRunner run = _defaultRun}) : _run = run;

  final ProxyCommandRunner _run;

  static Future<ProcessResult> _defaultRun(String exe, List<String> args) =>
      Process.run(exe, args);

  /// 读 macOS 系统代理（`scutil --proxy`）。
  Future<ProxySettings> readSystemProxy() async {
    if (!Platform.isMacOS) return const ProxySettings();
    try {
      final result = await _run('/usr/sbin/scutil', ['--proxy']);
      if (result.exitCode != 0) return const ProxySettings();
      return parseScutilProxy((result.stdout as String?) ?? '');
    } on ProcessException {
      return const ProxySettings();
    }
  }

  /// 解析 `scutil --proxy` 的 `key : value` 行。
  static ProxySettings parseScutilProxy(String output) {
    final values = <String, String>{};
    for (final line in output.split('\n')) {
      final index = line.indexOf(':');
      if (index <= 0) continue;
      values[line.substring(0, index).trim()] = line.substring(index + 1).trim();
    }
    final http = _enabled(values['HTTPEnable']);
    final https = _enabled(values['HTTPSEnable']);
    final socks = _enabled(values['SOCKSEnable']);
    final enabled = http || https || socks;

    final host = <String?>[
      if (http) values['HTTPProxy'],
      if (https) values['HTTPSProxy'],
      if (socks) values['SOCKSProxy'],
    ].firstWhere((value) => value != null && value.isNotEmpty, orElse: () => null);
    final port = <int?>[
      if (http) int.tryParse(values['HTTPPort'] ?? ''),
      if (https) int.tryParse(values['HTTPSPort'] ?? ''),
      if (socks) int.tryParse(values['SOCKSPort'] ?? ''),
    ].firstWhere((value) => value != null, orElse: () => null);

    final username = values['HTTPProxyUsername'] ??
        values['HTTPSProxyUsername'] ??
        values['SOCKSProxyUsername'] ??
        '';

    return ProxySettings(
      enabled: enabled,
      host: host ?? '',
      port: port ?? 0,
      username: username,
      requiresAuth: enabled && username.isNotEmpty,
    );
  }

  static bool _enabled(String? value) => value == '1' || value == 'true';
}
