import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/store/secure_store.dart';

/// 内存版 security CLI：按 (service, account) 存取，模拟真实钥匙串语义。
class FakeKeychain {
  FakeKeychain({this.dump = ''});

  final entries = <String, String>{}; // '$service|$account' -> base64
  final calls = <(String, List<String>)>[];

  /// `security dump-keychain` 的输出。
  String dump;

  Future<ProcessResult> run(String exe, List<String> args) async {
    calls.add((exe, List.of(args)));
    switch (args.first) {
      case 'dump-keychain':
        return ProcessResult(0, 0, dump, '');
      case 'find-generic-password':
        final stored = entries['${_arg(args, "-s")}|${_arg(args, "-a")}'];
        if (stored == null) return ProcessResult(0, 44, '', '');
        return ProcessResult(0, 0, '$stored\n', '');
      case 'add-generic-password':
        entries['${_arg(args, "-s")}|${_arg(args, "-a")}'] =
            args[args.indexOf('-w') + 1];
        return ProcessResult(0, 0, '', '');
      case 'delete-generic-password':
        entries.remove('${_arg(args, "-s")}|${_arg(args, "-a")}');
        return ProcessResult(0, 0, '', '');
    }
    return ProcessResult(0, 2, '', '');
  }

  static String _arg(List<String> args, String flag) =>
      args[args.indexOf(flag) + 1];
}

void main() {
  group('SecureStore(macOS keychain 经 security CLI,base64 编码存取)', () {
    test('read:base64 解码成功,失败返回 null,非 base64 原文返回', () async {
      final keychain = FakeKeychain();
      final store = SecureStore(service: 'svc', keyPrefix: '', run: keychain.run);
      // 直接写入原始 base64（绕过被测的 write，专测 read 的解码路径）。
      keychain.entries['svc|acc'] = base64Encode(utf8.encode('s3cret值'));
      expect(await store.read('acc'), 's3cret值');

      keychain.entries['svc|acc'] = 'plain-text';
      expect(await store.read('acc'), 'plain-text');

      keychain.entries.remove('svc|acc');
      expect(await store.read('acc'), isNull);
    });

    test('write:非空值 base64 后 add-generic-password -U;空值转 delete', () async {
      final keychain = FakeKeychain();
      final store = SecureStore(service: 'svc', keyPrefix: '', run: keychain.run);

      await store.write('acc', 'v1值');
      var (_, args) = keychain.calls.single;
      expect(args.first, 'add-generic-password');
      expect(args.contains('-U'), isTrue);
      expect(args[args.indexOf('-w') + 1], base64Encode(utf8.encode('v1值')));
      expect(keychain.entries['svc|acc'], base64Encode(utf8.encode('v1值')));

      keychain.calls.clear();
      await store.write('acc', '');
      (_, args) = keychain.calls.single;
      expect(args.first, 'delete-generic-password');
      expect(keychain.entries.containsKey('svc|acc'), isFalse);
    });

    test('delete:透传 account,条目不存在也不抛', () async {
      final keychain = FakeKeychain();
      final store = SecureStore(service: 'svc', keyPrefix: '', run: keychain.run);
      await store.delete('acc');
      final (exe, args) = keychain.calls.single;
      expect(exe, '/usr/bin/security');
      expect(args.take(3), ['delete-generic-password', '-s', 'svc']);
      expect(args.last, 'acc');
    });

    test('write 失败抛异常(防静默丢凭据)', () async {
      // 用拒绝写入的假执行器。
      Future<ProcessResult> deny(String exe, List<String> args) async =>
          ProcessResult(0, 1, '', '');
      final store = SecureStore(service: 'svc', keyPrefix: '', run: deny);
      await expectLater(store.write('acc', 'v'), throwsException);
    });
  });

  group('命名契约（P13 收尾：与原版 secure storage 命名对齐）', () {
    test('默认 service=lexinema-desktop,account 带 lexinema-v1. 前缀', () async {
      final keychain = FakeKeychain();
      final store = SecureStore(run: keychain.run);
      await store.write('source:emby-1:password', 'pw');
      final (_, args) = keychain.calls.single;
      expect(store.service, 'lexinema-desktop');
      expect(args[args.indexOf('-a') + 1], 'lexinema-v1.source:emby-1:password');
      expect(keychain.entries['lexinema-desktop|lexinema-v1.source:emby-1:password'],
          base64Encode(utf8.encode('pw')));
    });

    test('migrateFromLegacy：dump-keychain 发现旧条目并搬到新命名', () async {
      final keychain = FakeKeychain(dump: '"svce"<blob>="vidzer-clone"\n'
          '"acct"<blob>="source:emby-1:password"\n'
          '"svce"<blob>="other"\n'
          '"acct"<blob>="unrelated"\n');
      final store = SecureStore(run: keychain.run);
      // 旧形态：service=vidzer-clone、无前缀。
      keychain.entries['vidzer-clone|source:emby-1:password'] =
          base64Encode(utf8.encode('legacy-pw'));

      await store.migrateFromLegacy();

      expect(
        keychain.entries['lexinema-desktop|lexinema-v1.source:emby-1:password'],
        base64Encode(utf8.encode('legacy-pw')),
      );
      expect(keychain.entries.containsKey('vidzer-clone|source:emby-1:password'),
          isFalse);

      // 幂等：目标位已有值时不再覆盖，旧位已空直接跳过。
      keychain.dump = '"svce"<blob>="lexinema-desktop"\n'
          '"acct"<blob>="lexinema-v1.source:emby-1:password"\n';
      keychain.calls.clear();
      await store.migrateFromLegacy();
      expect(
        keychain.entries['lexinema-desktop|lexinema-v1.source:emby-1:password'],
        base64Encode(utf8.encode('legacy-pw')),
      );
    });

    test('migrateRenamedService：剥离旧前缀不双拼，写入新名并删旧条目', () async {
      final keychain = FakeKeychain(
        dump: '"svce"<blob>="vidzer-desktop"\n'
            '"acct"<blob>="vidzer-v1.source:emby-9:password"\n',
      );
      keychain.entries['vidzer-desktop|vidzer-v1.source:emby-9:password'] =
          base64Encode(utf8.encode('migrated-pw'));
      final store = SecureStore(run: keychain.run);

      await store.migrateRenamedService();

      expect(
        keychain.entries['lexinema-desktop|lexinema-v1.source:emby-9:password'],
        base64Encode(utf8.encode('migrated-pw')),
      );
      expect(
        keychain.entries
            .containsKey('lexinema-desktop|lexinema-v1.lexinema-v1.source:emby-9:password'),
        isFalse,
      );
      expect(
        keychain.entries
            .containsKey('vidzer-desktop|vidzer-v1.source:emby-9:password'),
        isFalse,
      );
    });

    test('migrateAllLegacy：旧条目读取失败（非 44）必须返回 false，不得误标完成',
        () async {
      final keychain = FakeKeychain(
        dump: '"svce"<blob>="vidzer-desktop"\n'
            '"acct"<blob>="vidzer-v1.source:emby-1:password"\n'
            '"svce"<blob>="vidzer-clone"\n'
            '"acct"<blob>="source:emby-2:password"\n',
      );
      // dump 能枚举到条目，但 find-generic-password 对旧服务返回 36
      // （errSecInteractionNotAllowed，模拟钥匙串锁定/交互被禁）。
      final entries = <String, String>{
        'vidzer-desktop|vidzer-v1.source:emby-1:password':
            base64Encode(utf8.encode('pw-one')),
        'vidzer-clone|source:emby-2:password':
            base64Encode(utf8.encode('pw-two')),
      };
      Future<ProcessResult> run(String exe, List<String> args) async {
        switch (args.first) {
          case 'dump-keychain':
            return ProcessResult(0, 0, keychain.dump, '');
          case 'find-generic-password':
            final s = args[args.indexOf('-s') + 1];
            final a = args[args.indexOf('-a') + 1];
            if (s.startsWith('vidzer-')) return ProcessResult(0, 36, '', '');
            final v = entries['$s|$a'];
            return v == null
                ? ProcessResult(0, 44, '', '')
                : ProcessResult(0, 0, '$v\n', '');
          case 'add-generic-password':
            entries['${args[args.indexOf('-s') + 1]}|${args[args.indexOf('-a') + 1]}'] =
                args[args.indexOf('-w') + 1];
            return ProcessResult(0, 0, '', '');
          case 'delete-generic-password':
            entries.remove(
                '${args[args.indexOf('-s') + 1]}|${args[args.indexOf('-a') + 1]}');
            return ProcessResult(0, 0, '', '');
        }
        return ProcessResult(0, 2, '', '');
      }

      final store = SecureStore(run: run);
      final ok = await store.migrateAllLegacy();
      expect(ok, isFalse);
      expect(entries.keys.any((k) => k.startsWith('vidzer-')), isTrue);
      expect(entries.keys.any((k) => k.startsWith('lexinema-desktop|')), isFalse);
    });

    test('migrateAllLegacy：旧条目已不存在（find 退出码 44）视为可跳过，返回 true',
        () async {
      final keychain = FakeKeychain(
        dump: '"svce"<blob>="vidzer-clone"\n'
            '"acct"<blob>="source:emby-gone:password"\n',
      );
      final store = SecureStore(run: keychain.run);
      // entries 为空 → find 返回 44（条目不存在）。
      expect(await store.migrateAllLegacy(), isTrue);
    });

    test('migrateAllLegacy：删除旧条目失败（非 0/44）必须返回 false', () async {
      final dump = '"svce"<blob>="vidzer-clone"\n'
          '"acct"<blob>="source:emby-3:password"\n';
      final entries = <String, String>{
        'vidzer-clone|source:emby-3:password': base64Encode(utf8.encode('pw')),
      };
      Future<ProcessResult> run(String exe, List<String> args) async {
        switch (args.first) {
          case 'dump-keychain':
            return ProcessResult(0, 0, dump, '');
          case 'find-generic-password':
            final v =
                entries['${args[args.indexOf('-s') + 1]}|${args[args.indexOf('-a') + 1]}'];
            return v == null
                ? ProcessResult(0, 44, '', '')
                : ProcessResult(0, 0, '$v\n', '');
          case 'add-generic-password':
            entries['${args[args.indexOf('-s') + 1]}|${args[args.indexOf('-a') + 1]}'] =
                args[args.indexOf('-w') + 1];
            return ProcessResult(0, 0, '', '');
          case 'delete-generic-password':
            // 删除被拒（模拟交互禁止）。
            return ProcessResult(0, 36, '', '');
        }
        return ProcessResult(0, 2, '', '');
      }

      final store = SecureStore(run: run);
      expect(await store.migrateAllLegacy(), isFalse);
    });

    test('migrateAllLegacy：目标位读取被拒（非 44）不得覆盖新密码也不删旧条目',
        () async {
      final dump = '"svce"<blob>="vidzer-clone"\n'
          '"acct"<blob>="source:emby-4:password"\n';
      final entries = <String, String>{
        'vidzer-clone|source:emby-4:password': base64Encode(utf8.encode('old')),
        'lexinema-desktop|lexinema-v1.source:emby-4:password':
            base64Encode(utf8.encode('new')),
      };
      Future<ProcessResult> run(String exe, List<String> args) async {
        switch (args.first) {
          case 'dump-keychain':
            return ProcessResult(0, 0, dump, '');
          case 'find-generic-password':
            final s = args[args.indexOf('-s') + 1];
            final a = args[args.indexOf('-a') + 1];
            // 目标位存在但读不出（模拟 ACL 拒绝）；旧位正常可读。
            if (s == 'lexinema-desktop') return ProcessResult(0, 36, '', '');
            final v = entries['$s|$a'];
            return v == null
                ? ProcessResult(0, 44, '', '')
                : ProcessResult(0, 0, '$v\n', '');
          case 'add-generic-password':
            entries['${args[args.indexOf('-s') + 1]}|${args[args.indexOf('-a') + 1]}'] =
                args[args.indexOf('-w') + 1];
            return ProcessResult(0, 0, '', '');
          case 'delete-generic-password':
            entries.remove(
                '${args[args.indexOf('-s') + 1]}|${args[args.indexOf('-a') + 1]}');
            return ProcessResult(0, 0, '', '');
        }
        return ProcessResult(0, 2, '', '');
      }

      final store = SecureStore(run: run);
      expect(await store.migrateAllLegacy(), isFalse);
      // 新密码未被覆盖，旧条目也没被删掉丢凭据。
      expect(entries['lexinema-desktop|lexinema-v1.source:emby-4:password'],
          base64Encode(utf8.encode('new')));
      expect(entries.containsKey('vidzer-clone|source:emby-4:password'), isTrue);
    });

    test('write：经 security -i stdin 传入密钥而非 argv', () async {
      String? capturedExe;
      List<String>? capturedArgs;
      String? capturedStdin;
      final store = SecureStore(
        runWithStdin: (exe, args, stdin) async {
          capturedExe = exe;
          capturedArgs = args;
          capturedStdin = stdin;
          return ProcessResult(0, 0, '', '');
        },
      );

      await store.write('source:emby-2:password', 'top-secret');

      expect(capturedExe, '/usr/bin/security');
      expect(capturedArgs, const ['-i']);
      final encoded = base64Encode(utf8.encode('top-secret'));
      expect(capturedArgs!.join(' '), isNot(contains(encoded)));
      expect(capturedStdin, contains('add-generic-password'));
      expect(capturedStdin, contains('-w $encoded -U'));
      expect(capturedStdin, contains('"lexinema-v1.source:emby-2:password"'));
    });

    test('write：security -i 退出码为 0 但 stderr 非空时仍抛异常', () async {
      final store = SecureStore(
        runWithStdin: (exe, args, stdin) async => ProcessResult(
          0,
          0,
          '',
          'security: SecKeychainAddGenericPassword: User interaction is not allowed.\n',
        ),
      );
      await expectLater(
        store.write('source:emby-3:password', 'secret'),
        throwsException,
      );
    });

    test('write：service 或 account 含换行符时拒绝调用 security -i', () async {
      var invoked = false;
      Future<ProcessResult> runner(
          String exe, List<String> args, String stdin) async {
        invoked = true;
        return ProcessResult(0, 0, '', '');
      }

      final badService = SecureStore(service: 'svc\nbad', runWithStdin: runner);
      await expectLater(
        badService.write('acc', 'secret'),
        throwsArgumentError,
      );
      final badServiceCr =
          SecureStore(service: 'svc\rbad', runWithStdin: runner);
      await expectLater(
        badServiceCr.write('acc', 'secret'),
        throwsArgumentError,
      );
      final store = SecureStore(runWithStdin: runner);
      await expectLater(
        store.write('acc\nbad', 'secret'),
        throwsArgumentError,
      );
      await expectLater(
        store.write('acc\rbad', 'secret'),
        throwsArgumentError,
      );
      expect(invoked, isFalse);
    });
  });
}
