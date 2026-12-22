import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// OpenSubtitles.com 客户端 + moviehash(对应 subtitles/opensubtitles_client.dart、
/// moviehash.dart)。
class OpenSubtitlesClient {
  OpenSubtitlesClient({
    required this.apiKey,
    this.username = '',
    this.password = '',
  });

  final String apiKey;
  final String username;
  final String password;
  String? _token;

  Map<String, String> get _headers => {
        'ApiKey': apiKey,
        'User-Agent': 'Lexinema/1.0.0',
        'Content-Type': 'application/json',
        if (_token != null) 'Authorization': 'Bearer $_token',
      };

  Future<bool> login() async {
    if (username.isEmpty || password.isEmpty) return false;
    try {
      final res = await _post('/login', {
        'username': username,
        'password': password,
      });
      if (res.statusCode == 200) {
        _token = ((res.data as Map)['token'])?.toString();
        return _token != null;
      }
    } catch (_) {
      // 忽略网络错误,由调用方按 false 处理。
    }
    return false;
  }

  Future<List<OsSubtitleHit>> search({
    required String hash,
    required int fileSize,
    String? fileName,
    String languages = 'zh-CN,en',
  }) async {
    final q = <String, String>{
      'moviehash': hash,
      if (fileName != null) 'query': fileName,
      'languages': languages,
    };
    final res = await _get('/subtitles', q);
    if (res.statusCode != 200) return [];
    final data = ((res.data as Map)['data'] ?? []) as List;
    return data.map<OsSubtitleHit>((raw) {
      final e = raw as Map;
      final attrs = (e['attributes'] ?? {}) as Map;
      final files = (attrs['files'] ?? []) as List;
      return OsSubtitleHit(
        fileId: files.isNotEmpty
            ? (((files.first as Map)['file_id'] ?? 0) as num).toInt()
            : 0,
        release: (attrs['release'] ?? '').toString(),
        language: (attrs['language'] ?? '').toString(),
        downloadCount: (((attrs['download_count'] ?? 0) ?? 0) as num).toInt(),
        url: (attrs['url'] ?? '').toString(),
      );
    }).toList();
  }

  Future<String> downloadSubtitle(int fileId) async {
    final res = await _post('/download', {'file_id': fileId});
    if (res.statusCode != 200) {
      throw Exception('下载字幕失败 HTTP ${res.statusCode}');
    }
    return (((res.data as Map)['link'] ?? '') ?? '').toString();
  }

  Future<_OsRes> _get(String path, Map<String, String> query) async {
    final client = HttpClient();
    try {
      final uri = Uri.https('api.opensubtitles.com', '/api/v1$path', query);
      final req = await client.getUrl(uri);
      _headers.forEach(req.headers.set);
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      return _OsRes(res.statusCode, body.isEmpty ? <String, dynamic>{} : jsonDecode(body));
    } finally {
      client.close();
    }
  }

  Future<_OsRes> _post(String path, Map<String, dynamic> body) async {
    final client = HttpClient();
    try {
      final uri = Uri.https('api.opensubtitles.com', '/api/v1$path');
      final req = await client.postUrl(uri);
      _headers.forEach(req.headers.set);
      req.add(utf8.encode(jsonEncode(body)));
      final res = await req.close();
      final text = await res.transform(utf8.decoder).join();
      return _OsRes(res.statusCode, text.isEmpty ? <String, dynamic>{} : jsonDecode(text));
    } finally {
      client.close();
    }
  }
}

class _OsRes {
  _OsRes(this.statusCode, this.data);
  final int statusCode;
  final dynamic data;
}

class OsSubtitleHit {
  const OsSubtitleHit({
    required this.fileId,
    required this.release,
    required this.language,
    required this.downloadCount,
    required this.url,
  });
  final int fileId;
  final String release;
  final String language;
  final int downloadCount;
  final String url;
}

/// OpenSubtitles moviehash(与原版 subtitles/moviehash.dart 同算法):
/// 取文件头尾各 64KB,按 8 字节小端累加,再加文件大小。
Future<String> movieHash(String filePath) async {
  final f = File(filePath);
  final stat = await f.stat();
  final size = stat.size;
  var hash = size;
  final raf = await f.open();
  try {
    final head = await raf.read(65536);
    hash = _hashChunk(hash, head);
    final tailOffset = size < 65536 ? 0 : size - 65536;
    await raf.setPosition(tailOffset);
    final tail = await raf.read(65536);
    hash = _hashChunk(hash, tail);
  } finally {
    await raf.close();
  }
  final hi = ((hash >>> 32) & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
  final lo = (hash & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
  return '$hi$lo';
}

int _hashChunk(int hash, Uint8List bytes) {
  final bd = ByteData.sublistView(bytes);
  for (var off = 0; off + 8 <= bytes.length; off += 8) {
    hash += bd.getUint64(off, Endian.little);
    hash &= 0xFFFFFFFFFFFFFFFF;
  }
  return hash;
}
