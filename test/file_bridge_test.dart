import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/services/logging/app_log.dart';
import 'package:lexinema/services/logging/log_file_sink.dart';
import 'package:lexinema/sources/remote_files/bridge/file_bridge.dart';
import 'package:lexinema/sources/remote_files/bridge/file_bridge_server.dart';
import 'package:lexinema/sources/remote_files/bridge/remote_file_reader.dart';

/// 内存里的一块「远端文件」。
class FakeReader implements RemoteFileReader {
  FakeReader(this._bytes);

  final Uint8List _bytes;
  int readCalls = 0;
  bool closed = false;
  final reads = <List<int>>[]; // 每次为 (offset, length)

  @override
  Future<int> length() async => _bytes.length;

  @override
  Future<Uint8List> read(int offset, int length) async {
    readCalls++;
    reads.add([offset, length]);
    if (offset >= _bytes.length) return Uint8List(0);
    final end = (offset + length).clamp(0, _bytes.length);
    return Uint8List.sublistView(_bytes, offset, end);
  }

  @override
  Future<void> close() async => closed = true;

  @override
  String? get contentType => null;
}

Uint8List sampleBytes({int length = 1024}) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = i & 0xff;
  }
  return out;
}

/// P2 收尾：文件桥（原版 `sources/remote_files/bridge/`）。
///
/// 契约：`The file bridge is unavailable`（`contract/errors.txt`）、
/// `[lexinema.source.bridge] File bridge started`、Range/后缀 Range/HEAD/404。
void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_bridge_test');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('FileBridge.handle', () {
    test('未知 token：404 + 原版文案', () async {
      final bridge = FileBridge();
      final res = await bridge.handle('nope');
      expect(res.unavailable, isTrue);
      expect(res.statusCode, 404);
      expect(FileBridge.unavailableMessage, 'The file bridge is unavailable');
    });

    test('整文件 GET：200 + Accept-Ranges + Content-Length', () async {
      final bridge = FileBridge();
      final reader = FakeReader(sampleBytes());
      final path = bridge.register(reader, name: 'movie.mkv');
      expect(path, startsWith('/bridge/'));

      final res = await bridge.handle(path.substring('/bridge/'.length));
      expect(res.statusCode, 200);
      expect(res.headers['Accept-Ranges'], 'bytes');
      expect(res.headers['Content-Length'], '1024');
      expect(res.headers['Content-Disposition'], 'inline; filename="movie.mkv"');
      final body = await res.readAll();
      expect(body.length, 1024);
      expect(body[0], 0);
      expect(body[255], 255);
    });

    test('Range `bytes=a-b`：206 + Content-Range，且只读请求段', () async {
      final bridge = FileBridge();
      final reader = FakeReader(sampleBytes());
      final token = bridge.register(reader).substring('/bridge/'.length);

      final res = await bridge.handle(token, rangeHeader: 'bytes=100-199');
      expect(res.statusCode, 206);
      expect(res.isPartial, isTrue);
      expect(res.headers['Content-Range'], 'bytes 100-199/1024');
      expect(res.headers['Content-Length'], '100');
      final body = await res.readAll();
      expect(body.length, 100);
      expect(body[0], 100 & 0xff);
      // 读请求从 offset=100 开始。
      expect(reader.reads.single, [100, 100]);
    });

    test('Range 开放结尾 `bytes=a-`：到文件尾', () async {
      final bridge = FileBridge();
      final reader = FakeReader(sampleBytes(length: 500));
      final token = bridge.register(reader).substring('/bridge/'.length);

      final res = await bridge.handle(token, rangeHeader: 'bytes=480-');
      expect(res.statusCode, 206);
      expect(res.headers['Content-Range'], 'bytes 480-499/500');
      final body = await res.readAll();
      expect(body.length, 20);
    });

    test('后缀 Range `bytes=-N`：最后 N 字节', () async {
      final bridge = FileBridge();
      final reader = FakeReader(sampleBytes(length: 500));
      final token = bridge.register(reader).substring('/bridge/'.length);

      final res = await bridge.handle(token, rangeHeader: 'bytes=-10');
      expect(res.statusCode, 206);
      expect(res.headers['Content-Range'], 'bytes 490-499/500');
      final body = await res.readAll();
      expect(body.length, 10);
    });

    test('语法非法 Range 回落 200，越界 Range 返回 416', () async {
      final bridge = FileBridge();
      final reader = FakeReader(sampleBytes(length: 100));
      final token = bridge.register(reader).substring('/bridge/'.length);

      for (final header in ['bytes=abc', 'malformed']) {
        final res = await bridge.handle(token, rangeHeader: header);
        expect(res.statusCode, 200, reason: header);
        expect(await res.readAll(), hasLength(100));
      }
      for (final header in ['bytes=-0', 'bytes=100-']) {
        final res = await bridge.handle(token, rangeHeader: header);
        expect(res.statusCode, 416, reason: header);
        expect(res.headers['Content-Range'], 'bytes */100');
      }
    });

    test('HEAD 探长：头齐全、无 body', () async {
      final bridge = FileBridge();
      final reader = FakeReader(sampleBytes());
      final token = bridge.register(reader, contentType: 'video/x-matroska')
          .substring('/bridge/'.length);

      final res = await bridge.handle(token, method: 'HEAD',
          rangeHeader: 'bytes=0-1023');
      expect(res.statusCode, 206);
      expect(res.headers['Content-Length'], '1024');
      expect(res.headers['Content-Type'], 'video/x-matroska');
      expect(res.headers['Accept-Ranges'], 'bytes');
      expect(await res.readAll(), isEmpty);
      expect(reader.readCalls, 0, reason: 'HEAD 不应触发读');
    });

    test('其它方法：405 + Allow', () async {
      final bridge = FileBridge();
      final token = bridge.register(FakeReader(sampleBytes())).substring('/bridge/'.length);
      final res = await bridge.handle(token, method: 'POST');
      expect(res.statusCode, 405);
      expect(res.headers['Allow'], 'GET, HEAD');
    });

    test('unregister / closeAll 会关闭底层读取器', () async {
      final bridge = FileBridge();
      final a = FakeReader(sampleBytes());
      final b = FakeReader(sampleBytes());
      final pa = bridge.register(a);
      bridge.register(b);

      await bridge.unregister(pa.substring('/bridge/'.length));
      expect(a.closed, isTrue);
      expect(b.closed, isFalse);

      await bridge.closeAll();
      expect(b.closed, isTrue);
      expect(bridge.entryCount, 0);
    });

    test('Content-Disposition 注入防护', () async {
      final server = FileBridgeServer();
      await server.start();
      addTearDown(server.stop);
      final url = server.register(FakeReader(sampleBytes()), name: 'a"b\rc\nd');

      final client = HttpClient();
      addTearDown(client.close);
      final request = await client.getUrl(Uri.parse(url));
      final response = await request.close();
      // 换行会把响应头切开（头注入）；替换后仍是单行头。
      final disposition = response.headers.value('content-disposition');
      expect(disposition, isNotNull);
      expect(disposition, 'inline; filename="a_b_c_d"');
    });
  });

  group('FileBridgeServer（真 HTTP）', () {
    test('启动落 `File bridge started`，端到端 Range 读', () async {
      final log = AppLog(
        sink: LogFileSink(directory: Directory('${dir.path}/logs')),
      );
      final server = FileBridgeServer(log: log);
      await server.start();
      addTearDown(server.stop);
      expect(server.running, isTrue);
      expect(server.baseUrl, startsWith('http://127.0.0.1:'));

      final logFile = File(
          '${dir.path}/logs/lexinema-${DateTime.now().toIso8601String().substring(0, 10)}.log');
      expect(logFile.readAsStringSync(),
          contains('[lexinema.source.bridge] File bridge started'));

      final data = sampleBytes(length: 4096);
      final url = server.register(FakeReader(data), name: 'sample.bin',
          contentType: 'application/octet-stream');

      final client = http.Client();
      addTearDown(client.close);

      // 整文件
      final full = await client.get(Uri.parse(url));
      expect(full.statusCode, 200);
      expect(full.bodyBytes.length, 4096);

      // Range
      final part = await client.get(Uri.parse(url),
          headers: {'Range': 'bytes=10-19'});
      expect(part.statusCode, 206);
      expect(part.headers['content-range'], 'bytes 10-19/4096');
      expect(part.bodyBytes, data.sublist(10, 20));

      // mpv 的探长
      final head = await client.head(Uri.parse(url));
      expect(head.statusCode, 200);
      expect(head.headers['accept-ranges'], 'bytes');
      expect(int.parse(head.headers['content-length']!), 4096);
    });

    test('未注册路径 404 + 文案', () async {
      final server = FileBridgeServer();
      await server.start();
      addTearDown(server.stop);

      final client = http.Client();
      addTearDown(client.close);
      final res = await client.get(
          Uri.parse('${server.baseUrl}/bridge/does-not-exist'));
      expect(res.statusCode, 404);
      expect(res.body, 'The file bridge is unavailable');

      final other = await client.get(Uri.parse('${server.baseUrl}/other'));
      expect(other.statusCode, 404);
      expect(other.body, 'The file bridge is unavailable');
    });
  });

  group('HttpRangeReader', () {
    test('length 走 HEAD，read 走 Range GET', () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        if (request.method == 'HEAD') {
          return http.Response('', 200,
              headers: {'content-length': '1000'});
        }
        final range = request.headers['Range']!;
        expect(range, 'bytes=100-199');
        return http.Response('x' * 100, 206);
      });
      final reader = HttpRangeReader(
        url: Uri.parse('http://example.com/video.mkv'),
        headers: {'Authorization': 'Bearer t0k'},
        client: client,
      );

      expect(await reader.length(), 1000);
      final chunk = await reader.read(100, 100);
      expect(chunk.length, 100);

      expect(requests[0].method, 'HEAD');
      expect(requests[0].url, Uri.parse('http://example.com/video.mkv'));
      expect(requests[0].headers['Authorization'], 'Bearer t0k');
      expect(requests[1].method, 'GET');
      expect(requests[1].headers['Range'], 'bytes=100-199');
      expect(requests[1].headers['Authorization'], 'Bearer t0k');
    });

    test('length 缓存（第二次不再 HEAD）', () async {
      var heads = 0;
      final client = MockClient((request) async {
        if (request.method == 'HEAD') heads++;
        return http.Response('', 200, headers: {'content-length': '7'});
      });
      final reader = HttpRangeReader(
          url: Uri.parse('http://example.com/a'), client: client);
      await reader.length();
      await reader.length();
      expect(heads, 1);
    });

    test('Range 失败抛错', () async {
      final client = MockClient((request) async => http.Response('', 403));
      final reader = HttpRangeReader(
          url: Uri.parse('http://example.com/a'), client: client);
      await expectLater(reader.read(0, 10), throwsStateError);
    });

    test('read(0 字节) 不发请求', () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        return http.Response('', 200);
      });
      final reader = HttpRangeReader(
          url: Uri.parse('http://example.com/a'), client: client);
      expect(await reader.read(5, 0), isEmpty);
      expect(calls, 0);
      await reader.close();
    });
  });
}
