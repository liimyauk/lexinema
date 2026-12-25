import XCTest
@testable import LexinemaCore

/// ARB / generated resource contract: EN and ZH key sets must be 100 % aligned,
/// every ARB key must resolve through `S`, and the runtime switch must work.
final class L10nTests: XCTestCase {
    private static func arb(_ name: String) throws -> [String: Any] {
        let text = try Fixtures.text("Resources/l10n/\(name)")
        let data = try XCTUnwrap(text.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func messageKeys(_ arb: [String: Any]) -> [String] {
        arb.keys.filter { !$0.hasPrefix("@") }.sorted()
    }

    func testEnAndZhArbKeySetsAreIdentical() throws {
        let en = Self.messageKeys(try Self.arb("app_en.arb"))
        let zh = Self.messageKeys(try Self.arb("app_zh.arb"))
        XCTAssertEqual(en, zh)
        XCTAssertFalse(en.isEmpty)
        XCTAssertEqual(en.count, S.messageCount)
    }

    func testNoEmptyMessagesAndPlaceholderSetsMatchPerKey() throws {
        let en = try Self.arb("app_en.arb")
        let zh = try Self.arb("app_zh.arb")
        let keys = Self.messageKeys(en)
        let placeholder = try NSRegularExpression(pattern: #"\{(\w+)\}"#)
        for key in keys {
            let enValue = try XCTUnwrap(en[key] as? String, "en:\(key)")
            let zhValue = try XCTUnwrap(zh[key] as? String, "zh:\(key)")
            XCTAssertFalse(enValue.trimmingCharacters(in: .whitespaces).isEmpty, "en:\(key)")
            XCTAssertFalse(zhValue.trimmingCharacters(in: .whitespaces).isEmpty, "zh:\(key)")
            func placeholders(_ text: String) -> Set<String> {
                let ns = text as NSString
                return Set(placeholder.matches(in: text, range: NSRange(location: 0, length: ns.length))
                    .map { ns.substring(with: $0.range(at: 1)) })
            }
            XCTAssertEqual(placeholders(enValue), placeholders(zhValue), "placeholder mismatch: \(key)")
        }
    }

    func testGeneratedStringTablesCoverEveryArbKeyInBothLanguages() throws {
        let en = Self.messageKeys(try Self.arb("app_en.arb"))
        let zh = Self.messageKeys(try Self.arb("app_zh.arb"))
        XCTAssertEqual(en.count, 442)
        XCTAssertEqual(zh.count, 442)
        for key in en {
            let english = S.lookup(key, language: .english)
            let chinese = S.lookup(key, language: .simplifiedChinese)
            XCTAssertNotEqual(english, key, "missing en entry: \(key)")
            XCTAssertNotEqual(chinese, key, "missing zh entry: \(key)")
        }
        // Unknown keys return the key unchanged.
        XCTAssertEqual(S.lookup("noSuchMessageKey"), "noSuchMessageKey")
    }

    func testRuntimeSwitchChangesGettersWithoutRestart() {
        defer { S.useLanguage(.simplifiedChinese) }
        S.useLanguage(.simplifiedChinese)
        XCTAssertEqual(S.lookup("videos", language: .simplifiedChinese), "视频", "direct lookup")
        XCTAssertEqual(S.currentLanguage, .simplifiedChinese)
        XCTAssertEqual(S.videos, "视频")
        XCTAssertEqual(S.openFailed(error: "e"), "打开失败: e")
        S.useLanguage(.english)
        XCTAssertEqual(S.videos, "Videos")
        XCTAssertEqual(S.settingsGeneral, "General")
        XCTAssertEqual(S.openFailed(error: "boom"), "Failed to open: boom")
        XCTAssertEqual(S.playlistWithCount(count: "4"), "Playlist (4)")

        S.useLanguage(.simplifiedChinese)
        XCTAssertEqual(S.videos, "视频")
        XCTAssertEqual(S.openFailed(error: "e"), "打开失败: e")
        XCTAssertEqual(S.playlistWithCount(count: "4"), "播放列表(4)")
    }

    func testUseLocaleMapsEnglishToEnglishAndEverythingElseToChinese() {
        defer { S.useLanguage(.simplifiedChinese) }
        S.useLocale(Locale(identifier: "en_US"))
        XCTAssertEqual(S.currentLanguage, .english)
        S.useLocale(Locale(identifier: "zh_CN"))
        XCTAssertEqual(S.currentLanguage, .simplifiedChinese)
        S.useLocale(Locale(identifier: "fr"))
        XCTAssertEqual(S.currentLanguage, .simplifiedChinese)
    }

    func testPlaceholderMessagesAreFunctionsAndOthersGetters() {
        defer { S.useLanguage(.simplifiedChinese) }
        S.useLanguage(.simplifiedChinese)
        XCTAssertEqual(S.audioTrackN(index: "2"), "音轨 2")
        XCTAssertEqual(S.hoursMinutesDuration(hours: "1", minutes: "5"), "1 小时 5 分钟")
        XCTAssertEqual(S.seasonTitle(season: "3"), "第 3 季")
        XCTAssertEqual(S.vocabTitle(count: "7"), "生词本(7)")
        XCTAssertTrue(S.placeholderMessages.contains("openFailed"))
        XCTAssertTrue(S.placeholderMessages.contains("danmakuLoadedCount"))
        XCTAssertFalse(S.placeholderMessages.contains("videos"))
    }

    func testEnumLabelsFollowTheActiveLanguage() {
        defer { S.useLanguage(.simplifiedChinese) }
        S.useLanguage(.english)
        XCTAssertEqual(AppLanguage.system.label, "Follow system")
        XCTAssertEqual(AppThemeMode.dark.label, "Dark")
        XCTAssertEqual(AccentColor.pink.label, "Pink")
        XCTAssertEqual(PlaybackMode.singleOnce.label, "Play once")
        XCTAssertEqual(PlayerCacheMode.off.label, "No cache")
        XCTAssertEqual(SubtitleLanguage.simplifiedChinese.label, "Chinese (Simplified)")
        XCTAssertEqual(AppLanguage.english.wire, "en")
        XCTAssertEqual(ProxyMode.system.label, "System Proxy")
        XCTAssertEqual(SourceProxyMode.follow.label, "Follow App")
        XCTAssertEqual(InterfaceStyle.classic.label, "Classic")

        S.useLanguage(.simplifiedChinese)
        XCTAssertEqual(AppLanguage.system.label, "跟随系统")
        XCTAssertEqual(SubtitleLanguage.auto.label, "自动")
        XCTAssertEqual(PlaybackMode.listLoop.label, "列表循环")
        XCTAssertEqual(ProxyMode.off.label, "关闭代理")
        XCTAssertEqual(HomeHeroSource.featured.label, "精选推荐")
        XCTAssertEqual(HomeSectionId.libraries.label, "我的媒体")
    }

    func testResourceLocaleIdentifiers() {
        XCTAssertEqual(L10nLanguage.english.resourceLocale, "en")
        XCTAssertEqual(L10nLanguage.simplifiedChinese.resourceLocale, "zh-Hans")
        XCTAssertEqual(L10nLanguage.allCases.count, 2)
    }
}
