import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/danmaku/danmaku_comment.dart';
import 'package:lexinema/danmaku/danmaku_filter.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/learning_cache_repository.dart';
import 'package:lexinema/learning/subtitle_translator.dart';
import 'package:lexinema/playback/cache/block_store.dart';
import 'package:lexinema/playback/cache/media_cache_server.dart';
import 'package:lexinema/playback/danmaku_session.dart';
import 'package:lexinema/playback/subtitle_index/mkv_subtitle_index.dart';
import 'package:lexinema/services/image_cache_service.dart';
import 'package:lexinema/services/settings_store.dart';
import 'package:lexinema/sources/nfs/nfs_client.dart';
import 'package:lexinema/sources/nfs/onc_rpc.dart';
import 'package:lexinema/sources/nfs/xdr.dart';
import 'package:lexinema/store/secure_store.dart';
import 'package:lexinema/ui/widgets/player/danmaku_layer.dart';

class _PassThroughHttpOverrides extends HttpOverrides {}

void main() {
  test('Item 1: migrateAllLegacy 单次 dump-keychain 迁移双旧服务且不破坏 57 键契约',
      () async {
    final entries = <String, String>{
      'vidzer-desktop|vidzer-v1.source:s1:password':
          base64Encode(utf8.encode('pw-one')),
      'vidzer-clone|source:s2:password': base64Encode(utf8.encode('pw-two')),
    };
    var dumpCount = 0;
    Future<ProcessResult> fakeRun(String exe, List<String> args) async {
      switch (args.first) {
        case 'dump-keychain':
          dumpCount++;
          return ProcessResult(
            0,
            0,
            '"svce"<blob>="vidzer-desktop"\n'
                '"acct"<blob>="vidzer-v1.source:s1:password"\n'
                'keychain: "/Users/test/Library/Keychains/login.keychain-db"\n'
                '"svce"<blob>="vidzer-clone"\n'
                '"acct"<blob>="source:s2:password"\n',
            '',
          );
        case 'find-generic-password':
          final s = args[args.indexOf('-s') + 1];
          final a = args[args.indexOf('-a') + 1];
          final val = entries['$s|$a'];
          return val == null
              ? ProcessResult(0, 44, '', '')
              : ProcessResult(0, 0, '$val\n', '');
        case 'add-generic-password':
          final s = args[args.indexOf('-s') + 1];
          final a = args[args.indexOf('-a') + 1];
          final w = args[args.indexOf('-w') + 1];
          entries['$s|$a'] = w;
          return ProcessResult(0, 0, '', '');
        case 'delete-generic-password':
          final s = args[args.indexOf('-s') + 1];
          final a = args[args.indexOf('-a') + 1];
          entries.remove('$s|$a');
          return ProcessResult(0, 0, '', '');
      }
      return ProcessResult(0, 1, '', '');
    }

    final store = SecureStore(run: fakeRun);
    final ok = await store.migrateAllLegacy();
    expect(ok, isTrue);
    expect(dumpCount, 1);
    expect(
      entries['lexinema-desktop|lexinema-v1.source:s1:password'],
      base64Encode(utf8.encode('pw-one')),
    );
    expect(
      entries['lexinema-desktop|lexinema-v1.source:s2:password'],
      base64Encode(utf8.encode('pw-two')),
    );
    expect(
      entries.containsKey('vidzer-desktop|vidzer-v1.source:s1:password'),
      isFalse,
    );
    expect(
      entries.containsKey('vidzer-clone|source:s2:password'),
      isFalse,
    );

    final settings = SettingsStore(MemoryPrefs());
    await settings.load();
    expect(settings.keychainMigratedV2, isFalse);
    await settings.setKeychainMigratedV2(true);
    expect(settings.keychainMigratedV2, isTrue);
    expect(SettingsStore.keys.length, 57);
  });

  test('Item 2: SubtitleTranslator 对同键并发请求去重', () async {
    final dir = Directory.systemTemp.createTempSync('lexinema_dedup_test_');
    final db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
    addTearDown(() {
      db.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    final gate = Completer<void>();
    var requests = 0;
    final translator = SubtitleTranslator(
      repository: LearningCacheRepository(db),
      client: MockClient((req) async {
        requests++;
        await gate.future;
        return http.Response.bytes(
          utf8.encode(jsonEncode([
            [
              ['你好'],
              null,
            ]
          ])),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );

    final f1 = translator.translate('hello world');
    final f2 = translator.translate('hello world');
    final f3 = translator.translate('  hello world  ');
    gate.complete();
    final results = await Future.wait([f1, f2, f3]);

    expect(requests, 1);
    expect(results, ['你好', '你好', '你好']);
  });

  testWidgets('Item 3: DanmakuLayer 通过 positionListenable 独立推进且无需父级重建',
      (tester) async {
    const settings = DanmakuSettings();
    final session = DanmakuSession(
      settings: settings,
      comments: const [
        DanmakuComment(
          time: Duration(milliseconds: 500),
          mode: 1,
          color: 0xFFFFFF,
          text: '独立推进弹幕',
        ),
      ],
    );
    final position = ValueNotifier<Duration>(Duration.zero);
    addTearDown(position.dispose);

    var parentBuilds = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(builder: (_) {
          parentBuilds++;
          return DanmakuLayer(
            session: session,
            settings: settings,
            positionListenable: position,
          );
        }),
      ),
    ));
    await tester.pump();
    final initialParentBuilds = parentBuilds;

    position.value = const Duration(milliseconds: 600);
    await tester.pump();

    expect(parentBuilds, initialParentBuilds);
    final customPaint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byType(DanmakuLayer),
        matching: find.byType(CustomPaint),
      ),
    );
    final painter = customPaint.painter! as DanmakuPainter;
    expect(painter.live, hasLength(1));
    expect(painter.live.single.comment.text, '独立推进弹幕');
    expect(painter.positionMs, 600);
  });

  test('Item 4: MkvSubtitleIndex 跳过大体积音视频块后仍准确提取目标字幕', () async {
    List<int> vintSize(int length) {
      if (length < 0x7F) return [0x80 | length];
      if (length < 0x3FFF) {
        return [0x40 | (length >> 8), length & 0xFF];
      }
      return [
        0x20 | (length >> 16),
        (length >> 8) & 0xFF,
        length & 0xFF,
      ];
    }

    List<int> el(List<int> id, List<int> payload) =>
        [...id, ...vintSize(payload.length), ...payload];

    final ebmlHeader = el([0x1A, 0x45, 0xDF, 0xA3], [0x42, 0x86, 0x81, 0x01]);
    final trackEntry = el([0xAE], [
      ...el([0xD7], [2]),
      ...el([0x83], [17]),
      ...el([0x86], utf8.encode('S_TEXT/UTF8')),
    ]);
    final tracks = el([0x16, 0x54, 0xAE, 0x6B], trackEntry);
    // Track 1: 大体积视频 SimpleBlock（> 128 KiB，跨过 64 KiB 缓冲触发 setPosition skip）。
    final bigVideoBlock = el([0xA3], [
      0x81, // track 1
      0x00, 0x00, 0x80, // relMs=0, keyframe
      ...List<int>.filled(140 * 1024, 0xAA),
    ]);
    // Track 2: 目标字幕 SimpleBlock。
    final subBlock = el([0xA3], [
      0x82, // track 2
      0x00, 0xFA, 0x00, // +250ms
      ...utf8.encode('After big video'),
    ]);
    final cluster = el([0x1F, 0x43, 0xB6, 0x75], [
      ...el([0xE7], [0x03, 0xE8]), // 1000ms
      ...bigVideoBlock,
      ...subBlock,
    ]);
    final segment = el([0x18, 0x53, 0x80, 0x67], [...tracks, ...cluster]);

    final dir = Directory.systemTemp.createTempSync('lexinema_mkv_skip_');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final f = File('${dir.path}/skip.mkv')
      ..writeAsBytesSync([...ebmlHeader, ...segment]);

    final idx = await MkvSubtitleIndex.open(f.path);
    final cues = await idx.sampleCues(idx.tracks.single);
    expect(cues.cues, hasLength(1));
    expect(cues.cues.single.text, 'After big video');
    expect(cues.cues.single.start, const Duration(milliseconds: 1250));
  });

  test('Item 5: ImageCacheService.prune 与 evictTranslations 在未超预算时返回 0，超预算正确驱逐',
      () async {
    final dir = Directory.systemTemp.createTempSync('lexinema_evict_test_');
    final db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
    final imageCache = ImageCacheService(supportDir: dir, maxBytes: 100);
    await imageCache.open();
    addTearDown(() {
      imageCache.close();
      db.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    await imageCache.put(Uint8List.fromList(List.filled(40, 1)), key: 'k1');
    expect(await imageCache.prune(maxBytes: 100), 0);
    await imageCache.put(Uint8List.fromList(List.filled(40, 2)), key: 'k2');
    await imageCache.put(Uint8List.fromList(List.filled(40, 3)), key: 'k3');
    expect(imageCache.count, 2); // put 内已驱逐至 <= 100B
    expect(await imageCache.prune(maxBytes: 40), 1);
    expect(imageCache.count, 1);

    final repo = LearningCacheRepository(db);
    repo.putTranslation(cacheKey: 'en::a', translation: '1234', nowMs: 1);
    repo.putTranslation(cacheKey: 'en::b', translation: '5678', nowMs: 2);
    expect(repo.evictTranslations(maxBytes: 10), 0);
    expect(repo.evictTranslations(maxBytes: 4), 1);
    expect(repo.translation('en::a'), isNull);
    expect(repo.translation('en::b'), '5678');
  });

  test('Item 6: NfsClient.fsinfo 正确解析 RFC 1813 字段，MediaCacheServer 零拷贝分片读取',
      () async {
    final transport = MemoryRpcTransport((request) async {
      final r = XdrReader(Uint8List.fromList(request));
      final xid = r.u32();
      final out = XdrWriter()
        ..u32(xid)
        ..u32(1) // REPLY
        ..u32(0) // MSG_ACCEPTED
        ..u32(0) // AUTH_NULL
        ..opaque(const [])
        ..u32(0) // SUCCESS
        ..u32(0) // NFS3_OK
        ..boolean(false) // post_op_attr absent
        ..u32(524288) // rtmax
        ..u32(262144) // rtpref
        ..u32(4096) // rtmult
        ..u32(1048576) // wtmax
        ..u32(262144) // wtpref
        ..u32(4096) // wtmult
        ..u32(65536) // dtpref
        ..u64(1 << 40); // maxFileSize
      return out.takeBytes();
    });
    final nfs = NfsClient(
      nfsRpc: OncRpcClient(
        transport: transport,
        sysAuth: const RpcSysAuth(
          stamp: 1,
          machineName: 'lexinema',
          uid: 0,
          gid: 0,
        ),
      ),
    );
    final info = await nfs.fsinfo(NfsFileHandle(Uint8List.fromList([1, 2, 3])));
    expect(info.rtmax, 524288);
    expect(info.rtpref, 262144);
    expect(info.wtmax, 1048576);
    expect(info.dtpref, 65536);

    // MediaCacheServer zero-copy multi-chunk ranged read.
    // testWidgets 运行后 TestWidgetsFlutterBinding 会注入拦截 HTTP 的 HttpOverrides，
    // 这里局部恢复真实 loopback HttpClient 以验证完整的分片流式响应。
    await HttpOverrides.runZoned(
      () async {
        final payload =
            Uint8List.fromList(List<int>.generate(1024, (i) => i % 251));
        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final dir = Directory.systemTemp.createTempSync('lexinema_mc_zc_');
        final cache = MediaCacheServer(
          store: BlockStore(directory: dir, blockSize: 512),
        );
        final client = HttpClient();
        try {
          upstream.listen((req) async {
            if (req.method == 'HEAD') {
              req.response.statusCode = HttpStatus.ok;
              req.response.contentLength = payload.length;
              await req.response.close();
              return;
            }
            final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
            final match =
                RegExp(r'bytes=(\d+)-(\d+)').firstMatch(rangeHeader ?? '');
            final start = int.parse(match!.group(1)!);
            final rawEnd = int.parse(match.group(2)!);
            final end = rawEnd >= payload.length ? payload.length - 1 : rawEnd;
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-$end/${payload.length}',
            );
            req.response.contentLength = end - start + 1;
            var pos = start;
            for (final step in const [100, 150, 9999]) {
              if (pos > end) break;
              final chunkEnd = (pos + step - 1) > end ? end : (pos + step - 1);
              req.response
                  .add(Uint8List.sublistView(payload, pos, chunkEnd + 1));
              await req.response.flush();
              pos = chunkEnd + 1;
            }
            await req.response.close();
          });

          await cache.start();
          final url = cache.registerMpv(
            'http://127.0.0.1:${upstream.port}/video.mkv',
          );
          final req = await client.getUrl(url);
          req.headers.set(HttpHeaders.rangeHeader, 'bytes=100-750');
          final res = await req.close();
          expect(res.statusCode, HttpStatus.partialContent);
          final got = await res.fold<List<int>>(<int>[], (acc, chunk) {
            acc.addAll(chunk);
            return acc;
          });
          expect(got, payload.sublist(100, 751));
        } finally {
          client.close(force: true);
          await cache.stop();
          await upstream.close(force: true);
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        }
      },
      createHttpClient: (ctx) => _PassThroughHttpOverrides().createHttpClient(ctx),
    );
  });
}
