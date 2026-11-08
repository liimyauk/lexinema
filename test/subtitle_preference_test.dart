import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:lexinema/models/app_settings.dart';
import 'package:lexinema/playback/subtitle_preference.dart';

/// 自动选轨的契约。
///
/// 依据：`settings.subtitles.preferredLanguage`（原版 UI 文案「未手动选择字幕时，
/// 根据偏好语言自动选择字幕」）+ `settings.player.showAutoTracks`（原版实测落盘 `0`）。
/// `tracks.*` 列表头部固定是 media_kit 塞进去的 `auto`/`no` 两条伪轨，
/// 真实轨下标（落库的 `subtitle_ordinal`）必须把它们排除在外。
void main() {
  const zhHans = SubtitleTrack('2', '简体字幕', 'zh-Hans');
  const zhHant = SubtitleTrack('3', '繁體字幕', 'zh-Hant');
  const english = SubtitleTrack('4', 'English SDH', 'en');
  const noLanguage = SubtitleTrack('6', 'Commentary', null);

  Tracks tracksWith(List<SubtitleTrack> subs) => Tracks(
        subtitle: [SubtitleTrack.auto(), SubtitleTrack.no(), ...subs],
      );

  test('真实轨列表剔除 auto/no', () {
    final tracks = tracksWith([zhHans, english]);
    expect(realSubtitleTracks(tracks).map((t) => t.id), ['2', '4']);
    expect(realAudioTracks(tracks).map((t) => t.id), isEmpty);
  });

  test('偏好「自动」不干预 mpv 的默认轨选择', () {
    expect(
      pickSubtitleTrack(
        tracks: realSubtitleTracks(tracksWith([zhHans, english])),
        preferred: SubtitleLanguage.auto,
      ),
      isNull,
    );
  });

  test('偏好中文（简体）→ zh-Hans，序号是真实轨下标', () {
    final choice = pickSubtitleTrack(
      tracks: realSubtitleTracks(tracksWith([english, zhHans, zhHant])),
      preferred: SubtitleLanguage.simplifiedChinese,
    );
    expect(choice?.track.id, '2');
    expect(choice?.ordinal, 1); // english=0, zh-Hans=1
  });

  test('偏好中文（繁體）→ zh-Hant', () {
    final choice = pickSubtitleTrack(
      tracks: realSubtitleTracks(tracksWith([zhHans, zhHant])),
      preferred: SubtitleLanguage.traditionalChinese,
    );
    expect(choice?.track.id, '3');
    expect(choice?.ordinal, 1);
  });

  test('简繁都缺时退回同语言族（zh 优先于其他语言）', () {
    final choice = pickSubtitleTrack(
      tracks: realSubtitleTracks(
        tracksWith([const SubtitleTrack('9', '中文', 'zh'), english]),
      ),
      preferred: SubtitleLanguage.simplifiedChinese,
    );
    expect(choice?.track.id, '9');
  });

  test('语言标签缺省时用 subtitle_track_languages 的检测缓存', () {
    final subs = realSubtitleTracks(tracksWith([noLanguage, english]));
    final choice = pickSubtitleTrack(
      tracks: subs,
      preferred: SubtitleLanguage.japanese,
      cachedLanguages: (track) =>
          track.id == '6' ? const ['ja'] : const <String>[],
    );
    expect(choice?.track.id, '6');
    expect(choice?.ordinal, 0);
  });

  test('没有缓存时退化到轨道标题线索（中文/English/日本語/한국어）', () {
    final subs = realSubtitleTracks(tracksWith([
      const SubtitleTrack('7', '英语评论音轨', null),
      const SubtitleTrack('8', '简体中文', null),
    ]));
    expect(
      pickSubtitleTrack(tracks: subs, preferred: SubtitleLanguage.english)?.track.id,
      '7',
    );
    expect(
      pickSubtitleTrack(
              tracks: subs, preferred: SubtitleLanguage.simplifiedChinese)
          ?.track
          .id,
      '8',
    );
  });

  test('完全没有匹配 → null（保留 mpv 当前轨）', () {
    expect(
      pickSubtitleTrack(
        tracks: realSubtitleTracks(tracksWith([english])),
        preferred: SubtitleLanguage.korean,
      ),
      isNull,
    );
    expect(
      pickSubtitleTrack(tracks: const [], preferred: SubtitleLanguage.english),
      isNull,
    );
  });

  group('语言标签归一化', () {
    test('family', () {
      expect(languageFamily('zh_CN'), 'zh');
      expect(languageFamily('zh-Hans-CN'), 'zh');
      expect(languageFamily('en-US'), 'en');
      expect(languageFamily('jp'), 'ja');
      expect(languageFamily('kr'), 'ko');
      expect(languageFamily('chi'), 'zh');
      expect(languageFamily(null), isNull);
      expect(languageFamily('  '), isNull);
    });

    test('script', () {
      expect(languageScript('zh-Hans'), 'hans');
      expect(languageScript('zh-CN'), 'hans');
      expect(languageScript('zh-Hant'), 'hant');
      expect(languageScript('zh-TW'), 'hant');
      expect(languageScript('zh-HK'), 'hant');
      expect(languageScript('zh'), isNull);
      expect(languageScript('en'), isNull);
    });
  });

  test('detectLanguagesFromTitle：只认明确线索，不乱猜', () {
    expect(detectLanguagesFromTitle('简体中文'), ['zh-CN']);
    expect(detectLanguagesFromTitle('繁體中文'), ['zh-TW']);
    // 泛化词「中文」不算线索（否则繁体轨会被误判成简体）
    expect(detectLanguagesFromTitle('中文'), isEmpty);
    expect(detectLanguagesFromTitle('English'), ['en']);
    expect(detectLanguagesFromTitle('日本語'), ['ja']);
    expect(detectLanguagesFromTitle('한국어'), ['ko']);
    expect(detectLanguagesFromTitle('Stereo'), isEmpty);
    expect(detectLanguagesFromTitle(null), isEmpty);
  });
}
