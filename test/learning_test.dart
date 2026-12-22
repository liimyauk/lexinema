import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/learning_cache_repository.dart';
import 'package:lexinema/learning/dictionary_client.dart';
import 'package:lexinema/learning/dictionary_entry.dart';
import 'package:lexinema/learning/dictionary_service.dart';
import 'package:lexinema/learning/microsoft_tts.dart';
import 'package:lexinema/learning/subtitle_translation_prefetch.dart';
import 'package:lexinema/learning/subtitle_translator.dart';

/// P4 学习层：词典（Bing）/ 翻译（Google + Edge）/ 预取 / Edge TTS。
///
/// 契约锚点：`Dictionary lookup failed`、`Failed to read/write translation
/// cache`、`Failed to synthesize/play/clear speech cache`（errors.txt）、
/// Edge TTS 端点/令牌/SSML（原版二进制逐字取证）。
void main() {
  late Directory dir;
  late LexinemaDatabase db;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_learning_test');
    db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
  });

  tearDown(() {
    db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('DictionaryEntry（JSON 往返 = dictionary_cache.entry_json）', () {
    test('encode/decode 往返', () {
      const entry = DictionaryEntry(
        word: 'word',
        pronunciation: 'wɜːd',
        phonetics: [
          DictionaryPhonetic(label: '英', value: 'wɜːd'),
          DictionaryPhonetic(label: '美', value: 'wɝːd'),
        ],
        definitions: [
          DictionaryDefinition(pos: 'n.', meanings: ['单词', '字']),
          DictionaryDefinition(pos: 'v.', meanings: ['措辞']),
        ],
        examples: [
          DictionaryExample(text: 'a word of warning', translation: '一句警告'),
        ],
      );
      final decoded = DictionaryEntry.decode(entry.encode());
      expect(decoded.word, 'word');
      expect(decoded.pronunciation, 'wɜːd');
      expect(decoded.phonetics.map((p) => p.label), ['英', '美']);
      expect(decoded.definitions[0].meanings, ['单词', '字']);
      expect(decoded.examples.single.translation, '一句警告');
    });

    test('坏 JSON / 缺键容错', () {
      final entry = DictionaryEntry.decode('not json', fallbackWord: 'x');
      expect(entry.word, 'x');
      expect(entry.definitions, isEmpty);
      final partial = DictionaryEntry.decode(jsonEncode({'word': 'y'}));
      expect(partial.word, 'y');
      expect(partial.definitions, isEmpty);
    });
  });

  group('parseBingDictionary（原版函数名逐字）', () {
    const sampleHtml = '''
    <html><body>
      <div class="hd_prUS b_phon">US&nbsp;/wɝːd/</div>
      <div class="hd_prUK b_phon">UK&nbsp;/wɜːd/</div>
      <ul>
        <li class="small"><span class="pos">n.</span>
            <span class="def">字, 词, 言词</span></li>
        <li class="small"><span class="pos">n.</span>
            <span class="def">消息</span></li>
        <li class="small"><span class="pos">v.</span>
            <span class="def">措辞</span></li>
      </ul>
      <div class="sen_li">
        <b class="sen_eg">a word of warning</b>
        <b class="sen_ch">一句警告</b>
      </div>
    </body></html>
    ''';

    test('音标 / 释义（同词性合并）/ 例句', () {
      final entry = parseBingDictionary('word', sampleHtml);
      expect(entry.word, 'word');
      expect(entry.phonetics.map((p) => '${p.label}${p.value}'),
          ['美wɝːd', '英wɜːd'], reason: '按文档出现顺序');
      expect(entry.definitions, hasLength(2));
      expect(entry.definitions[0].pos, 'n.');
      expect(entry.definitions[0].meanings, ['字, 词, 言词', '消息']);
      expect(entry.definitions[1].meanings, ['措辞']);
      expect(entry.examples.single.text, 'a word of warning');
      expect(entry.examples.single.translation, '一句警告');
      expect(entry.pronunciation, 'wɝːd', reason: '缺整体发音时取首个音标');
    });

    test('空 HTML → 结构为空', () {
      final entry = parseBingDictionary('x', '<html></html>');
      expect(entry.phonetics, isEmpty);
      expect(entry.definitions, isEmpty);
      expect(entry.examples, isEmpty);
    });

    test('2026-10 cn.bing 真实标记（对拍实录）', () {
      // 结构取自 2026-10-18 抓取的 cn.bing.com/dict/search?q=switch 页面
      // （词头/音标/释义/例句四个区块的原始标记，细节见进度文档）。
      const cnHtml = '''
<div class="hd_div" id="headword"><h1><strong>switch</strong></h1></div>
<div class="hd_tf_lh"><div class="hd_p1_1" lang="en">
<div class="hd_prUS b_primtxt">美&#160;[swɪtʃ] </div>
<div class="hd_tf"><a id="bigaud_us" data-mp3link="/dict/mediamp3?blob=x.mp3"></a></div>
<div class="hd_pr b_primtxt">英国&#160;[swɪtʃ] </div>
</div></div>
<ul>
<li><span class="pos">v.</span><span class="def b_regtxt"><a href="/dict/search?q=%E4%BA%A4%E6%8D%A2">交换</a><span>；</span><a href="/dict/search?q=%E8%BD%AC%E6%8D%A2">转换</a><span>；</span><a>转变</a><span>；</span><a>掉换</a></span></li>
<li><span class="pos">n.</span><span class="def b_regtxt"><a>道岔</a><span>；</span><a>转变</a></span></li>
<li><span class="pos web">网络</span><span class="def b_regtxt"><a>开关</a><span>；</span><a>交换机</a></span></li>
</ul>
<div id="sentenceSeg"><div class="se_li"><div class="se_n_d">1.</div><div class="se_li1">
<div class="sen_en b_regtxt"><a class="p1-8 b_regtxt">What</a><span class="b_regtxt"> </span><a class="p1-8 b_regtxt">happened</a><span class="b_regtxt"> </span><a class="p1-8 b_regtxt">was</a><span class="b_regtxt"> </span><a class="p1-8 b_regtxt">just</a><span class="b_regtxt"> </span><a class="p1-8 b_regtxt">this</a></div>
<div class="sen_cn b_regtxt">所发生的仅仅是这样</div>
</div></div></div>
''';
      final entry = parseBingDictionary('switch', cnHtml,
          audioBaseForAudio: 'https://cn.bing.com');
      // 音标：美（hd_prUS，中文前缀「美」）/ 英（class=hd_pr，前缀「英国」）。
      expect(entry.phonetics.map((p) => '${p.label}${p.value}'),
          ['美swɪtʃ', '英swɪtʃ']);
      // 释义：一个 li 内「；」分隔的多个词义拆开；「网络」行也是 pos。
      expect(entry.definitions, hasLength(3));
      expect(entry.definitions[0].pos, 'v.');
      expect(entry.definitions[0].meanings, ['交换', '转换', '转变', '掉换']);
      expect(entry.definitions[1].pos, 'n.');
      expect(entry.definitions[2].pos, '网络');
      expect(entry.definitions[2].meanings, ['开关', '交换机']);
      // 例句：逐词 <a> 拼接 + 中文翻译。
      expect(entry.examples.single.text, 'What happened was just this');
      expect(entry.examples.single.translation, '所发生的仅仅是这样');
      expect(entry.pronunciation, 'swɪtʃ', reason: '取首个音标');
      // 发音 mp3：bigaud_us 的 data-mp3link 按传入主机解析为绝对 URL。
      expect(entry.usAudioUrl, 'https://cn.bing.com/dict/mediamp3?blob=x.mp3');
      expect(entry.ukAudioUrl, isNull, reason: '该页面形态没有 bigaud_uk');
    });

    test('发音 mp3：data-mp3link 提取 / 属性顺序颠倒 / 默认主机 / JSON 往返',
        () {
      const html = '''
<div class="hd_tf"><a data-mp3link="/dict/mediamp3?blob=us.mp3" id="bigaud_us"></a></div>
<div class="hd_tf"><a id="bigaud_uk" data-mp3link="https://audio.example/uk.mp3"></a></div>
''';
      // 默认主机 = 契约主机 www.bing.com。
      final entry = parseBingDictionary('switch', html);
      expect(entry.usAudioUrl, 'https://www.bing.com/dict/mediamp3?blob=us.mp3',
          reason: '属性顺序颠倒（data-mp3link 在 id 前）也要能匹配');
      expect(entry.ukAudioUrl, 'https://audio.example/uk.mp3',
          reason: '已是绝对 URL 时原样保留');
      // JSON 往返（dictionary_cache.entry_json 形态）：有值写字段，无值不写。
      final round = DictionaryEntry.decode(entry.encode());
      expect(round.usAudioUrl, entry.usAudioUrl);
      expect(round.ukAudioUrl, entry.ukAudioUrl);
      final legacy = DictionaryEntry.decode(
          '{"word":"switch","phonetics":[],"definitions":[],"examples":[]}');
      expect(legacy.usAudioUrl, isNull, reason: '旧缓存条目缺字段容错');
    });
  });

  test('www 空壳 → 自动走 cn.bing 兜底（2026-10 区域分流行为）', () async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      if (request.url.host == 'www.bing.com') {
        // 国际版对本机网络返回的空壳页（No results found）。
        return http.Response(
            '<html><body><div class="no_results">No results found for word.'
            '</div></body></html>', 200);
      }
      expect(request.url.host, 'cn.bing.com');
      return http.Response.bytes(utf8.encode(
          '<div class="hd_prUS b_primtxt">美&#160;[wɝːd] </div>'
          '<li><span class="pos">n.</span><span class="def b_regtxt">字</span></li>'),
          200);
    });
    final entry = await DictionaryClient(client: client).lookup('word');
    expect(calls, 2);
    expect(entry.phonetics.single.value, 'wɝːd');
  });

  group('DictionaryService（dictionary_cache 落库）', () {
    test('未命中 → 请求 → 落库；二次查命中缓存不发请求', () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        expect(request.url.toString(), 'https://www.bing.com/dict/search?q=word');
        return http.Response.bytes(utf8.encode('''
          <div class="hd_prUS">US /wɝːd/</div>
          <span class="pos">n.</span><span class="def">单词</span>
        '''), 200, headers: {'content-type': 'text/html; charset=utf-8'});
      });
      final service = DictionaryService(
        repository: LearningCacheRepository(db),
        client: DictionaryClient(client: client),
      );

      final first = await service.lookup('word');
      expect(calls, 1);
      expect(first.definitions.single.meanings, ['单词']);

      final second = await service.lookup('WORD');
      expect(calls, 1, reason: '键规范化（小写）后命中缓存');
      expect(second.definitions.single.meanings, ['单词']);
      expect(LearningCacheRepository(db).dictionaryCount(), 1);
    });

    test('客户端失败 → Dictionary lookup failed（契约文案）', () async {
      final client = MockClient((request) async => http.Response('', 500));
      final service = DictionaryService(
        repository: LearningCacheRepository(db),
        client: DictionaryClient(client: client),
      );
      await expectLater(
        service.lookup('word'),
        throwsA(isA<DictionaryException>().having(
          (e) => e.message, 'message', contains('Dictionary lookup failed'))),
      );
    });

    test('200 但页面结构对不上（空壳）→ 按失败处理，不缓存', () async {
      final client = MockClient((request) async =>
          http.Response('<html><body>verify</body></html>', 200));
      final service = DictionaryService(
        repository: LearningCacheRepository(db),
        client: DictionaryClient(client: client),
      );
      await expectLater(
        service.lookup('word'),
        throwsA(isA<DictionaryException>()),
      );
      expect(LearningCacheRepository(db).dictionaryCount(), 0);
    });

    test('缓存里的空壳条目视为未命中（重新查询）', () async {
      final repo = LearningCacheRepository(db);
      // 模拟历史缺陷写入的空壳条目。
      repo.putDictionaryEntry(
        cacheKey: 'bing:word',
        entryJson: jsonEncode({'word': 'word'}),
        fetchedAtMs: DateTime.now().millisecondsSinceEpoch,
      );

      var calls = 0;
      final service = DictionaryService(
        repository: repo,
        client: DictionaryClient(client: MockClient((request) async {
          calls++;
          return http.Response.bytes(utf8.encode('''
            <div class="hd_prUS">US /wɝːd/</div>
            <span class="pos">n.</span><span class="def">单词</span>
          '''), 200, headers: {'content-type': 'text/html; charset=utf-8'});
        })),
      );
      final entry = await service.lookup('word');
      expect(calls, 1, reason: '空壳缓存不命中，重新请求');
      expect(entry.definitions.single.meanings, ['单词']);
    });
  });

  group('SubtitleTranslator（translation_cache LRU）', () {
    test('未命中 → Google 主通道 → 落库；命中返回缓存', () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        expect(request.url.host, 'translate.google.com');
        return http.Response.bytes(utf8.encode(jsonEncode([
          [['你好'], null, null, null],
        ])), 200, headers: {'content-type': 'application/json; charset=utf-8'});
      });
      final translator = SubtitleTranslator(
        repository: LearningCacheRepository(db),
        client: client,
      );

      expect(await translator.translate('hello'), '你好');
      expect(calls, 1);
      // 命中：不再请求。
      expect(await translator.translate('hello'), '你好');
      expect(calls, 1);

      final repo = LearningCacheRepository(db);
      expect(repo.translation('zh-CN::hello'), '你好');
      // touchTranslation 刷新 LRU。
      final before = db.select(
          'SELECT last_access_ms FROM translation_cache WHERE cache_key = ?',
          ['zh-CN::hello']).first['last_access_ms'] as int;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await translator.translate('hello');
      final after = db.select(
          'SELECT last_access_ms FROM translation_cache WHERE cache_key = ?',
          ['zh-CN::hello']).first['last_access_ms'] as int;
      expect(after, greaterThanOrEqualTo(before));
    });

    test('Google 挂了走 Edge 备用（先取 auth 再 translatetext）', () async {
      final hosts = <String>[];
      final client = MockClient((request) async {
        hosts.add(request.url.host);
        if (request.url.host == 'translate.google.com') {
          return http.Response('', 503);
        }
        if (request.url.path == '/translate/auth') {
          return http.Response('edge-token', 200);
        }
        expect(request.url.host, 'edge.microsoft.com');
        expect(request.headers['Authorization'], 'Bearer edge-token');
        return http.Response.bytes(utf8.encode(jsonEncode([
          {
            'Translations': [
              {'Text': '世界'}
            ],
          },
        ])), 200, headers: {'content-type': 'application/json; charset=utf-8'});
      });
      final translator = SubtitleTranslator(
        repository: LearningCacheRepository(db),
        client: client,
      );
      expect(await translator.translate('world'), '世界');
      expect(hosts, [
        'translate.google.com',
        'edge.microsoft.com',
        'edge.microsoft.com',
      ]);
    });

    test('全失败返回空串（不落库）', () async {
      final client = MockClient((request) async => http.Response('', 500));
      final translator = SubtitleTranslator(
        repository: LearningCacheRepository(db),
        client: client,
      );
      expect(await translator.translate('x'), '');
      expect(LearningCacheRepository(db).translationBytes(), 0);
    });

    test('超出预算按 last_access_ms 驱逐（LRU 语义）', () async {
      final repo = LearningCacheRepository(db);
      final translator = SubtitleTranslator(
        repository: repo,
        client: MockClient((request) async => http.Response.bytes(
            utf8.encode(jsonEncode([[['译文'], null]])),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'})),
        maxCacheBytes: 20,
      );
      await translator.translate('a');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await translator.translate('bb');
      // 两条各 6 字节（utf8.encode('译文').length）：预算 6B 驱逐更旧的 'a'。
      final removed = repo.evictTranslations(maxBytes: utf8.encode('译文').length);
      expect(removed, 1);
      expect(repo.translation('zh-CN::a'), isNull);
      expect(repo.translation('zh-CN::bb'), '译文');
    });
  });

  group('SubtitleTranslationPrefetch', () {
    test('只取 lookahead 内的句子、去重、空串跳过', () async {
      final translated = <String>[];
      final translator = SubtitleTranslator(
        repository: LearningCacheRepository(db),
        client: MockClient((request) async {
          final q = request.url.queryParameters['q'] ?? '';
          translated.add(q);
          return http.Response.bytes(utf8.encode(jsonEncode([[['x'], null]])),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'});
        }),
      );
      final prefetch = SubtitleTranslationPrefetch(
          translator: translator, lookahead: 3);
      prefetch.prefetch(['a', '', 'b', 'c', 'd', 'e']);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(translated, ['a', 'b', 'c'],
          reason: '空串跳过，lookahead=3');

      // 同批次重复 prefetch 不再请求。
      prefetch.prefetch(['a', 'b', 'c']);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(translated, ['a', 'b', 'c']);
    });

    test('reset 后同一句可重取', () async {
      var calls = 0;
      final translator = SubtitleTranslator(
        repository: LearningCacheRepository(db),
        client: MockClient((request) async {
          calls++;
          return http.Response.bytes(utf8.encode(jsonEncode([[['x'], null]])),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'});}),
      );
      final prefetch = SubtitleTranslationPrefetch(translator: translator);
      prefetch.prefetch(['hello']);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      prefetch.reset();
      // 注意：第二次仍会调 translate，但命中 translation_cache，不发 HTTP。
      prefetch.prefetch(['hello']);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(calls, 1, reason: '第二次命中数据库缓存');
    });
  });

  group('MicrosoftTts（Edge TTS，二进制取证对拍）', () {
    test('端点与令牌逐字', () {
      expect(MicrosoftTts.endpoint,
          'wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1');
      expect(MicrosoftTts.trustedClientToken,
          '6A5AA1D4EAFF4E9FB37E23D68491D6F4');
      expect(MicrosoftTts.clientVersion, '143.0.3650.75');
      expect(MicrosoftTts.speechConfigJson,
          '{"context":{"synthesis":{"audio":{"metadataoptions":'
          '{"sentenceBoundaryEnabled":"false","wordBoundaryEnabled":"false"},'
          '"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}');
      expect(MicrosoftTts.defaultEnglishVoice, 'en-US-AriaNeural');
      expect(MicrosoftTts.defaultChineseVoice, 'zh-CN-XiaoxiaoNeural');
      expect(MicrosoftTts.prosodyRate, '-10%');
    });

    test('Sec-MS-GEC：5 分钟对齐 ticks 的 SHA-256 大写 hex（独立公式对拍）', () {
      final now = DateTime.utc(2026, 10, 17, 8, 30, 15);
      final gec = MicrosoftTts.secMsGec(now: now);
      // 独立计算：FILETIME ticks → 5 分钟对齐 → sha256(token+ticks)。
      final epoch1600 = DateTime.utc(1601, 1, 1);
      var ticks = now.difference(epoch1600).inMilliseconds * 10000;
      ticks -= ticks % 3000000000;
      final expected = crypto.sha256
          .convert(utf8.encode('${MicrosoftTts.trustedClientToken}$ticks'))
          .toString()
          .toUpperCase();
      expect(gec, expected);
      expect(gec.length, 64);
      // 同一 5 分钟窗口内结果一致。
      expect(
        MicrosoftTts.secMsGec(now: now.add(const Duration(minutes: 2))),
        gec,
      );
      // 跨窗口变化。
      expect(
        MicrosoftTts.secMsGec(now: now.add(const Duration(minutes: 5))),
        isNot(gec),
      );
    });

    test('endpointUrl 形态', () {
      final url = MicrosoftTts.endpointUrl(now: DateTime.utc(2026, 10, 17));
      expect(url.scheme, 'wss');
      expect(url.host, 'speech.platform.bing.com');
      expect(url.path,
          '/consumer/speech/synthesize/readaloud/edge/v1');
      expect(url.queryParameters['TrustedClientToken'],
          MicrosoftTts.trustedClientToken);
      expect(url.queryParameters['Sec-MS-GEC-Version'], '1-143.0.3650.75');
      expect(url.queryParameters['Sec-MS-GEC']!.length, 64);
    });

    test('ssml 报文逐字（模板取自二进制骨架）', () {
      final message = utf8.decode(MicrosoftTts.buildSsmlMessage(
        text: 'Hello & <world>',
        voice: 'en-US-AriaNeural',
        lang: 'en-US',
        requestId: 'ABC123',
        timestamp: 'Sat Oct 17 2026 00:00:00 GMT+0000 (Coordinated Universal Time)Z',
      ));
      expect(
        message,
        'X-RequestId:ABC123'
        '\r\nContent-Type:application/ssml+xml'
        '\r\nX-Timestamp:Sat Oct 17 2026 00:00:00 GMT+0000 (Coordinated Universal Time)Z'
        '\r\nPath:ssml\r\n\r\n'
        "<speak version='1.0' "
        "xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='en-US'>"
        "<voice name='en-US-AriaNeural'>"
        "<prosody rate='-10%'>"
        'Hello &amp; &lt;world&gt;'
        '</prosody></voice></speak>',
      );
    });

    test('speech.config 报文逐字', () {
      final message = utf8.decode(MicrosoftTts.buildSpeechConfigMessage('TS'));
      expect(
        message,
        'X-Timestamp:TS'
        '\r\nContent-Type:application/json; charset=utf-8'
        '\r\nPath:speech.config\r\n\r\n${MicrosoftTts.speechConfigJson}',
      );
    });

    test('WS 合成端到端：本地服务器对拍请求并回音频帧', () async {
      final seen = <String>[];
      final audioBytes = Uint8List.fromList(
          List<int>.generate(64, (i) => i));

      // 本地 WebSocket 服务器：speech.config → ssml → 回 audio 帧 + turn.end。
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) async {
        final ws = await WebSocketTransformer.upgrade(request);
        ws.listen((data) {
          if (data is String) {
            seen.add(data);
            if (data.contains('Path:ssml')) {
              final header =
                  utf8.encode('X-RequestId:1\r\nContent-Type:audio/mpeg\r\n');
              final marker = utf8.encode('\r\nPath:audio\r\n\r\n');
              ws.add([...header, ...marker, ...audioBytes]);
              ws.add('X-RequestId:1\r\nPath:turn.end\r\n\r\n');
            }
          }
        });
      });

      final tts = MicrosoftTts(
        wsConnect: (uri) async {
          expect(uri.queryParameters['TrustedClientToken'],
              MicrosoftTts.trustedClientToken);
          expect(uri.queryParameters['Sec-MS-GEC-Version'],
              '1-143.0.3650.75');
          return WebSocket.connect('ws://127.0.0.1:${server.port}');
        },
      );
      final out = await tts.synthesize('hello');
      expect(out, audioBytes);
      expect(seen, hasLength(2));
      expect(seen[0], contains('Path:speech.config'));
      expect(seen[1], contains('Path:ssml'));
      expect(seen[1], contains("voice name='en-US-AriaNeural'"));
      expect(seen[1], contains("<prosody rate='-10%'>hello"));

      // 第二次同文本命中缓存，不发请求。
      final requestsBefore = seen.length;
      final again = await tts.synthesize('hello');
      expect(again, audioBytes);
      expect(seen.length, requestsBefore);

      tts.clearCache();
      expect(tts.cacheCount, 0);
    });

    test('服务器不给音频 → Failed to synthesize speech', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) async {
        final ws = await WebSocketTransformer.upgrade(request);
        ws.listen((_) {
          ws.add('X-RequestId:1\r\nPath:turn.end\r\n\r\n');
        });
      });
      final tts = MicrosoftTts(
        wsConnect: (uri) =>
            WebSocket.connect('ws://127.0.0.1:${server.port}'),
      );
      await expectLater(
        tts.synthesize('hello'),
        throwsA(isA<TtsException>().having(
          (e) => e.message, 'message', 'Failed to synthesize speech')),
      );
    });

    test('连接失败 → Failed to synthesize speech', () async {
      final tts = MicrosoftTts(
        wsConnect: (uri) async => throw SocketException('no route'),
      );
      await expectLater(
        tts.synthesize('hello'),
        throwsA(isA<TtsException>().having(
          (e) => e.message, 'message', 'Failed to synthesize speech')),
      );
    });
  });
}
