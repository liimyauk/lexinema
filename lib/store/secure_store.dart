import 'dart:convert';
import 'dart:io';

/// 供测试注入的进程执行器。
typedef SecurityRunner = Future<ProcessResult> Function(
    String executable, List<String> args);

/// 供 `security -i` stdin 写入通道使用的执行器（避免秘密出现在 argv/ps）。
typedef SecurityStdinRunner = Future<ProcessResult> Function(
    String executable, List<String> args, String stdin);

/// macOS Keychain 存取(经 /usr/bin/security,零额外依赖)。
/// 对应原版 flutter_secure_storage 通道(README 差异表「持久层」一行:
/// 原版凭据走 keychain,克隆此前为明文 JSON)。
///
/// 命名契约（P13 收尾对齐,1.0.0/1.1.1 池均含同名串）:
/// * service = `lexinema-desktop`（原版 flutter_secure_storage 的服务名；
///   原版另走 data-protection keychain（池里 `usesDataProtectionKeychain`）,
///   CLI 只能进登录钥匙串——存的内容无法跨应用互通,对齐的是命名面）;
/// * account = `lexinema-v1.<键名>`（原版池里的版本化前缀）+ 既有键名
///   `settings:<字段>` / `source:<id>:password`。
///
/// 编码:security CLI 对非 ASCII 密码会以 hex 形式输出(实测 `-w` 读回
/// 「s3cret值」得 `733363726574e580bc`),因此存取一律走 base64
/// (纯 ASCII,不受该行为影响),读时解码。
class SecureStore {
  SecureStore({
    this.service = defaultService,
    this.keyPrefix = defaultKeyPrefix,
    SecurityRunner? run,
    SecurityStdinRunner? runWithStdin,
  })  : _run = run ?? _defaultRun,
        _runWithStdin = runWithStdin,
        _usesCustomRun = run != null;

  /// 原版 flutter_secure_storage 服务名（1.0.0/1.1.1 串池同名）。
  static const String defaultService = 'lexinema-desktop';

  /// 原版密钥的版本化前缀（串池 `lexinema-v1.`,动态后缀）。
  static const String defaultKeyPrefix = 'lexinema-v1.';

  /// P12 之前的克隆服务名（迁移源）。
  static const String legacyService = 'vidzer-clone';

  /// P20.2 产品改名前的服务名/前缀（`vidzer-desktop` + `vidzer-v1.`），
  /// 首启一次性搬到 [defaultService]/`lexinema-v1.`（读旧写新删旧，幂等）。
  static const String renamedLegacyService = 'vidzer-desktop';
  static const String renamedLegacyPrefix = 'vidzer-v1.';

  SecureStore._raw(this.service, this.keyPrefix, this._run)
      : _runWithStdin = null,
        _usesCustomRun = true;

  final String service;
  final String keyPrefix;
  final SecurityRunner _run;
  final SecurityStdinRunner? _runWithStdin;
  final bool _usesCustomRun;

  static Future<ProcessResult> _defaultRun(String exe, List<String> args) =>
      Process.run(exe, args);

  static Future<ProcessResult> _defaultRunWithStdin(
    String exe,
    List<String> args,
    String stdinData,
  ) async {
    final proc = await Process.start(exe, args);
    final stdoutFuture = proc.stdout.transform(utf8.decoder).join();
    final stderrFuture = proc.stderr.transform(utf8.decoder).join();
    proc.stdin.write(stdinData);
    await proc.stdin.flush();
    await proc.stdin.close();
    final exitCode = await proc.exitCode;
    return ProcessResult(
      proc.pid,
      exitCode,
      await stdoutFuture,
      await stderrFuture,
    );
  }

  static String _quoteSecurityArg(String value) {
    if (value.contains('\n') || value.contains('\r')) {
      throw ArgumentError.value(value, 'value', 'keychain 参数不允许包含换行符');
    }
    final escaped = value.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
    return '"$escaped"';
  }

  /// 带前缀的实际 keychain account 名。
  String key(String account) => '$keyPrefix$account';

  /// 读取;不存在或条目不可访问时返回 null。
  Future<String?> read(String account) async {
    final r = await _run('/usr/bin/security',
        ['find-generic-password', '-s', service, '-a', key(account), '-w']);
    if (r.exitCode != 0) return null;
    final raw = ((r.stdout as String?) ?? '').trim();
    if (raw.isEmpty) return null;
    try {
      return utf8.decode(base64Decode(raw));
    } on FormatException {
      return raw; // 非 base64 的历史条目按原文返回
    }
  }

  /// 读取旧条目并区分「不存在」与「读得到但失败」：迁移时 `find-generic-password`
  /// 非 0 退出码可能是条目已不存在（44），也可能是钥匙串被锁/交互被禁
  /// （-25308/-128/-25293 等）。后者静默跳过会让完成标记被错误置位，必须
  /// 让调用方知道本条没迁成。
  Future<({String? value, bool missing})> _readLegacy(String account) async {
    final r = await _run('/usr/bin/security',
        ['find-generic-password', '-s', service, '-a', key(account), '-w']);
    if (r.exitCode != 0) {
      // 44 = errSecItemNotFound（条目不存在，安全跳过）；其余按失败算。
      return (value: null, missing: r.exitCode == 44);
    }
    final raw = ((r.stdout as String?) ?? '').trim();
    if (raw.isEmpty) return (value: null, missing: true);
    try {
      return (value: utf8.decode(base64Decode(raw)), missing: false);
    } on FormatException {
      return (value: raw, missing: false); // 非 base64 的历史条目按原文返回
    }
  }

  /// 写入;-U 表示已存在则原位更新。空值等价于删除。
  Future<void> write(String account, String value) async {
    if (value.isEmpty) {
      await delete(account);
      return;
    }
    final encoded = base64Encode(utf8.encode(value));
    final ProcessResult r;
    if (_runWithStdin != null || !_usesCustomRun) {
      final runner = _runWithStdin ?? _defaultRunWithStdin;
      final cmd = 'add-generic-password '
          '-s ${_quoteSecurityArg(service)} '
          '-a ${_quoteSecurityArg(key(account))} '
          '-w $encoded -U\n';
      r = await runner('/usr/bin/security', const ['-i'], cmd);
      final stderrText = ((r.stderr as String?) ?? '').trim();
      if (r.exitCode != 0 || stderrText.isNotEmpty) {
        final detail = stderrText.isEmpty ? 'exit ${r.exitCode}' : stderrText;
        throw Exception('keychain 写入失败($detail)');
      }
      return;
    } else {
      r = await _run('/usr/bin/security', [
        'add-generic-password',
        '-s',
        service,
        '-a',
        key(account),
        '-w',
        encoded,
        '-U',
      ]);
    }
    if (r.exitCode != 0) {
      throw Exception('keychain 写入失败(exit ${r.exitCode})');
    }
  }

  /// 删除;条目不存在视为成功。
  Future<void> delete(String account) async {
    await _run('/usr/bin/security',
        ['delete-generic-password', '-s', service, '-a', key(account)]);
  }

  /// 迁移用删除：返回是否真正删掉（条目不存在也算成功）。
  Future<bool> _deleteLegacy(String account) async {
    final r = await _run('/usr/bin/security',
        ['delete-generic-password', '-s', service, '-a', key(account)]);
    if (r.exitCode == 0) return true;
    return _isItemNotFoundExit(r);
  }

  /// `find-generic-password` / `delete-generic-password` 的「条目不存在」退出码。
  /// 44 = errSecItemNotFound；`security` 的 `-25300` 错误码在不同版本也可能
  /// 以 `rc & 0xff` 落到 44，这里以 44 为准，其余非 0 一律视为失败。
  static bool _isItemNotFoundExit(ProcessResult r) => r.exitCode == 44;

  static final RegExp _svceRe = RegExp(r'"svce"<blob>="(.*)"');
  static final RegExp _svceHexRe = RegExp(r'0x00000007 <blob>="(.*)"');
  static final RegExp _acctRe = RegExp(r'"acct"<blob>="(.*)"');

  /// 单次 `security dump-keychain` 按服务名批量枚举 account。
  /// 返回 null 表示命令失败或抛错（调用方不应据此标记迁移完成）。
  Future<Map<String, List<String>>?> legacyAccountsByServices(
      Set<String> legacyServices) async {
    try {
      final r = await _run('/usr/bin/security', ['dump-keychain']);
      if (r.exitCode != 0) return null;
      final out = <String, List<String>>{
        for (final s in legacyServices) s: <String>[],
      };
      String? service;
      String? account;
      void flush() {
        if (service != null && account != null) {
          out[service!]?.add(account!);
        }
        service = null;
        account = null;
      }

      for (final line in ((r.stdout as String?) ?? '').split('\n')) {
        // 每个条目块以 `keychain: ` 开头。
        if (line.startsWith('keychain: ')) {
          flush();
          continue;
        }
        // 属性按字母序输出（acct 在 svce 之前）：块内只收集，块结束才配对。
        if (service == null) {
          final svce =
              _svceRe.firstMatch(line) ?? _svceHexRe.firstMatch(line);
          if (svce != null) {
            service = svce.group(1);
            continue;
          }
        }
        if (account == null) {
          final acct = _acctRe.firstMatch(line);
          if (acct != null) account = acct.group(1);
        }
      }
      flush();
      return out;
    } catch (_) {
      return null;
    }
  }

  /// 旧服务名下的全部 account（`security dump-keychain` 按块解析。
  /// 服务名有两种落法：常规 `"svce"<blob>` 与 add-generic-password 历史
  /// 形态的 `0x00000007 <blob>`（本机源密码条目实测后者）;历史源密码是
  /// 动态键——旧时代的时间戳 id 不在当前配置里,只能枚举发现。）
  Future<List<String>> legacyAccounts(
      {String legacyService = legacyService}) async {
    final map = await legacyAccountsByServices({legacyService});
    return map?[legacyService] ?? const [];
  }

  /// 合并一次 `dump-keychain` 同时迁移两个历史服务名（返回是否全部成功）。
  Future<bool> migrateAllLegacy() async {
    final grouped = await legacyAccountsByServices({
      renamedLegacyService,
      legacyService,
    });
    if (grouped == null) return false;
    var allSucceeded = true;

    final renamedLegacy = SecureStore._raw(renamedLegacyService, '', _run);
    for (final fullAccount
        in grouped[renamedLegacyService] ?? const <String>[]) {
      if (!fullAccount.startsWith(renamedLegacyPrefix)) continue;
      try {
        final old = await renamedLegacy._readLegacy(fullAccount);
        if (old.missing) continue;
        if (old.value == null || old.value!.isEmpty) {
          // 条目在钥匙串里但读不出（锁屏/交互被禁/认证失败）：迁移未完成，
          // 必须上报失败，否则完成标记会把这次跳过永久化。
          allSucceeded = false;
          continue;
        }
        final account = fullAccount.substring(renamedLegacyPrefix.length);
        final existing = await _readLegacy(account);
        if (!existing.missing && existing.value == null) {
          // 目标位存在但读不出（锁屏/ACL 拒绝）：不能覆盖，也不能删旧件丢密码。
          allSucceeded = false;
          continue;
        }
        if ((existing.value ?? '').isEmpty) {
          await write(account, old.value!);
        }
        if (!await renamedLegacy._deleteLegacy(fullAccount)) {
          allSucceeded = false;
        }
      } catch (_) {
        allSucceeded = false;
      }
    }

    final legacy = SecureStore._raw(legacyService, '', _run);
    for (final account in grouped[legacyService] ?? const <String>[]) {
      try {
        final old = await legacy._readLegacy(account);
        if (old.missing) continue;
        if (old.value == null || old.value!.isEmpty) {
          allSucceeded = false;
          continue;
        }
        final existing = await _readLegacy(account);
        if (!existing.missing && existing.value == null) {
          allSucceeded = false;
          continue;
        }
        if ((existing.value ?? '').isEmpty) {
          await write(account, old.value!);
        }
        if (!await legacy._deleteLegacy(account)) {
          allSucceeded = false;
        }
      } catch (_) {
        allSucceeded = false;
      }
    }
    return allSucceeded;
  }

  /// 一次性迁移：把旧服务名（`vidzer-clone`,无前缀）下**发现到的全部条目**
  /// 搬到新命名（lexinema-desktop + lexinema-v1. 前缀）下,成功后删除旧条目。
  /// 目标位置已有值时只删旧条目。迁移失败静默（下次启动再试）。
  /// P20.2：服务改名迁移（vidzer-desktop/vidzer-v1.* → 当前服务/前缀）。
  Future<void> migrateRenamedService() async {
    // 枚举出的账户串自带旧前缀（`vidzer-v1.<键名>`），读取用**空前缀**的
    // 旧服务句柄，避免再叠一层前缀（P20.2 首版实测踩坑：双前缀读不到）。
    final legacy = SecureStore._raw(renamedLegacyService, '', _run);
    for (final fullAccount
        in await legacyAccounts(legacyService: renamedLegacyService)) {
      try {
        final old = await legacy.read(fullAccount);
        if (old == null || old.isEmpty) continue;
        if (!fullAccount.startsWith(renamedLegacyPrefix)) continue;
        final account = fullAccount.substring(renamedLegacyPrefix.length);
        final existing = await read(account);
        if (existing == null || existing.isEmpty) {
          await write(account, old);
        }
        await legacy.delete(fullAccount);
      } catch (_) {
        // 单条失败不影响其余迁移。
      }
    }
  }

  Future<void> migrateFromLegacy(
      {String legacyService = legacyService}) async {
    final legacy = SecureStore._raw(legacyService, '', _run);
    for (final account in await legacyAccounts(legacyService: legacyService)) {
      try {
        final old = await legacy.read(account);
        if (old == null || old.isEmpty) continue;
        final existing = await read(account);
        if (existing == null || existing.isEmpty) {
          await write(account, old);
        }
        await legacy.delete(account);
      } catch (_) {
        // 单条失败不影响其余迁移。
      }
    }
  }
}
