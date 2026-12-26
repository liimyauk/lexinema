import XCTest
@testable import LexinemaCore

final class HomeLayoutScopeBarRegressionTests: XCTestCase {
    func testShowScopeBarDefaultsToFalse() {
        XCTAssertFalse(HomeLayoutConfig.defaults.showScopeBar)
        XCTAssertFalse(HomeLayoutConfig().showScopeBar)
    }

    func testLegacyJsonWithoutShowScopeBarDecodesToFalse() {
        let legacyJson = #"{"heroSource":"featured","libraryStyle":"cards","density":"standard","mergeUpNext":true,"groupLatestByLibrary":true,"sectionOrder":["upNext","latest"],"hiddenSections":[]}"#
        let decoded = HomeLayoutConfig.decode(legacyJson)
        XCTAssertFalse(decoded.showScopeBar)
        XCTAssertEqual(decoded.heroSource, .featured)
        XCTAssertEqual(decoded.normalizedOrder.prefix(2), [.upNext, .latest])
    }

    func testNonBooleanShowScopeBarFallsBackToFalse() {
        XCTAssertFalse(HomeLayoutConfig.decode(#"{"showScopeBar":1}"#).showScopeBar)
        XCTAssertFalse(HomeLayoutConfig.decode(#"{"showScopeBar":"true"}"#).showScopeBar)
        XCTAssertFalse(HomeLayoutConfig.decode(#"{"showScopeBar":null}"#).showScopeBar)
    }

    func testShowScopeBarRoundTripAndCopyWith() {
        let enabled = HomeLayoutConfig.defaults.copyWith(showScopeBar: true)
        XCTAssertTrue(enabled.showScopeBar)
        XCTAssertTrue(enabled.copyWith(density: .compact).showScopeBar)
        XCTAssertNotEqual(enabled, HomeLayoutConfig.defaults)
        XCTAssertNotEqual(enabled.hashValue, HomeLayoutConfig.defaults.hashValue)

        let json = enabled.toJson()
        XCTAssertEqual(json["showScopeBar"] as? Bool, true)

        let decodedEnabled = HomeLayoutConfig.decode(enabled.encode())
        XCTAssertTrue(decodedEnabled.showScopeBar)
        XCTAssertEqual(decodedEnabled, enabled)

        let disabledAgain = enabled.copyWith(showScopeBar: false)
        XCTAssertFalse(HomeLayoutConfig.decode(disabledAgain.encode()).showScopeBar)
        XCTAssertEqual(disabledAgain, HomeLayoutConfig.defaults)
    }

    func testSettingsStorePersistsAndPreservesShowScopeBar() async {
        let backend = MemoryPrefsBackend()
        let store = SettingsStore(backend: backend, secrets: SecureStore(backend: MemoryKeychainBackend()))
        await store.load()
        XCTAssertFalse(store.homeLayout.showScopeBar)

        let enabled = HomeLayoutConfig.defaults.copyWith(showScopeBar: true)
        await store.setHomeLayout(enabled)
        XCTAssertTrue(store.homeLayout.showScopeBar)

        // Updating the carousel toggle re-encodes home layout and must preserve showScopeBar.
        await store.setShowServerCarousel(false)
        XCTAssertEqual(store.homeLayout.heroSource, .off)
        XCTAssertTrue(store.homeLayout.showScopeBar)

        // Fresh store hydrated from the same persisted backend restores showScopeBar.
        let reloaded = SettingsStore(backend: backend, secrets: SecureStore(backend: MemoryKeychainBackend()))
        await reloaded.load()
        XCTAssertTrue(reloaded.homeLayout.showScopeBar)
        XCTAssertEqual(reloaded.homeLayout.heroSource, .off)
    }
}
