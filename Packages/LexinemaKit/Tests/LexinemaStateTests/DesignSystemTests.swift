import CoreGraphics
import Foundation
import LexinemaCore
import LexinemaState
import LexinemaUI
import Testing

@Suite("DesignSystem & PiP Contract Tests")
struct DesignSystemTests {
    @Test("LexinemaPalette dark and light expose exact 4-layer surface hex values")
    func paletteSurfaceHexValues() {
        #expect(LexinemaPalette.dark.backgroundHex == 0xFF121215)
        #expect(LexinemaPalette.dark.sidebarHex == 0xFF1A1A1F)
        #expect(LexinemaPalette.dark.cardHex == 0xFF222228)
        #expect(LexinemaPalette.dark.cardHoverHex == 0xFF2C2C33)

        #expect(LexinemaPalette.light.backgroundHex == 0xFFFFFFFF)
        #expect(LexinemaPalette.light.sidebarHex == 0xFFF5F6F8)
        #expect(LexinemaPalette.light.cardHex == 0xFFEEEFF2)
        #expect(LexinemaPalette.light.cardHoverHex == 0xFFE4E6EB)
    }

    @Test("LexTheme resolves radii, blur sigma, specular gradient, and shadows for all 3 interface styles")
    func themeMetricsAcrossStyles() {
        let liquid = LexTheme(isLight: false, accentColor: .blue, interfaceStyle: .liquidGlass)
        #expect(liquid.panelRadius == 18)
        #expect(liquid.pillRadius == 22)
        #expect(liquid.controlRadius == 12)
        #expect(liquid.cardRadius == 14)
        #expect(liquid.glassBlurSigma == 24.0)
        #expect(liquid.liquidSpecularGradient != nil)
        #expect(liquid.glassShadows.count == 2)
        #expect(liquid.cardBorderWidth == 0.5)

        let frosted = LexTheme(isLight: true, accentColor: .purple, interfaceStyle: .frostedGlass)
        #expect(frosted.panelRadius == 13)
        #expect(frosted.pillRadius == 13)
        #expect(frosted.controlRadius == 9)
        #expect(frosted.cardRadius == 11)
        #expect(frosted.glassBlurSigma == 14.0)
        #expect(frosted.liquidSpecularGradient == nil)
        #expect(frosted.glassShadows.count == 1)
        #expect(frosted.cardBorderWidth == 0.5)

        let classic = LexTheme(isLight: false, accentColor: .orange, interfaceStyle: .classic)
        #expect(classic.panelRadius == 8)
        #expect(classic.pillRadius == 8)
        #expect(classic.controlRadius == 6)
        #expect(classic.cardRadius == 7)
        #expect(classic.glassBlurSigma == 0.0)
        #expect(classic.liquidSpecularGradient == nil)
        #expect(classic.glassShadows.isEmpty)
        #expect(classic.cardBorderWidth == 1.0)
    }

    @Test("LexTheme respects system color scheme when themeMode is system")
    func themeSystemColorSchemeResolution() {
        let darkSys = LexTheme(themeMode: .system, systemColorScheme: .dark)
        #expect(!darkSys.isLight)
        let lightSys = LexTheme(themeMode: .system, systemColorScheme: .light)
        #expect(lightSys.isLight)
        let forcedDark = LexTheme(themeMode: .dark, systemColorScheme: .light)
        #expect(!forcedDark.isLight)
        let forcedLight = LexTheme(themeMode: .light, systemColorScheme: .dark)
        #expect(forcedLight.isLight)
    }

    @Test("PiPLogFormatter produces verbatim contract log lines and AppKit bottom-right geometry")
    func pipLogFormatterAndGeometry() {
        let from = CGRect(x: 200, y: 108, width: 1100, height: 734)
        let area = CGRect(x: 0, y: 25, width: 1500, height: 900)
        let enterFrame = PiPLogFormatter.pipFrame(aspectRatio: 1.5, visibleFrame: area)

        // Height constant 250pt, width = 250 * 1.5 = 375pt
        #expect(enterFrame.height == 250)
        #expect(enterFrame.width == 375)
        // AppKit origin is bottom-left: maxX - 375 - 16 = 1109, minY + 16 = 41
        #expect(enterFrame.origin.x == 1109)
        #expect(enterFrame.origin.y == 41)

        let enterLog = PiPLogFormatter.enterLog(
            from: from,
            to: enterFrame.size,
            at: enterFrame.origin,
            area: area
        )
        #expect(enterLog == "Entering picture in picture: from 200,108 1100x734 to 375x250 at 1109,41 area=0,25 1500x900 ratio=1.499")

        let exitLog = PiPLogFormatter.exitLog(restore: from)
        #expect(exitLog == "Leaving picture in picture: restore=200,108 1100x734 via=logical")
    }

    @Test("PiPLogFormatter falls back to 16:9 when aspectRatio is invalid")
    func pipInvalidAspectRatioFallback() {
        let area = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frameZero = PiPLogFormatter.pipFrame(aspectRatio: 0, visibleFrame: area)
        let frameNaN = PiPLogFormatter.pipFrame(aspectRatio: .nan, visibleFrame: area)

        #expect(frameZero.height == 250)
        #expect(frameZero.width == 444)
        #expect(frameNaN == frameZero)
    }

    @Test("LexinemaSwitch geometry constants match pixel-measured original")
    func switchGeometryConstants() {
        #expect(LexinemaSwitch.trackWidth == 34)
        #expect(LexinemaSwitch.trackHeight == 20)
        #expect(LexinemaSwitch.thumbDiameter == 16)
        #expect(LexinemaSwitch.inset == 2)
    }

    @Test("HeroSpotlightSlide formats year without grouping separators and localizes actions")
    func heroSpotlightYearAndLocalization() {
        let slide2026 = HeroSpotlightSlide(id: "s1", title: "Dune", year: 2026, isFavorite: false)
        #expect(slide2026.formattedYear == "2026")
        #expect(slide2026.formattedYear?.contains(",") == false)

        let slideZero = HeroSpotlightSlide(id: "s2", title: "Untitled", year: 0)
        #expect(slideZero.formattedYear == nil)

        let slideNil = HeroSpotlightSlide(id: "s3", title: "Unknown", year: nil)
        #expect(slideNil.formattedYear == nil)

        #expect(HeroSpotlightView.playButtonTitle(isZh: true) == "播放")
        #expect(HeroSpotlightView.playButtonTitle(isZh: false) == "Play")
        #expect(HeroSpotlightView.detailsButtonTitle(isZh: true) == "详情")
        #expect(HeroSpotlightView.detailsButtonTitle(isZh: false) == "Details")
        #expect(HeroSpotlightView.favoriteHelpTitle(isFavorite: true, isZh: true) == "取消收藏")
        #expect(HeroSpotlightView.favoriteHelpTitle(isFavorite: false, isZh: true) == "收藏")
        #expect(HeroSpotlightView.favoriteHelpTitle(isFavorite: true, isZh: false) == "Remove Favorite")
        #expect(HeroSpotlightView.favoriteHelpTitle(isFavorite: false, isZh: false) == "Favorite")
    }

    @Test("Light liquidGlass uses a single neutral shadow without accent tinting")
    func lightLiquidGlassNeutralShadow() {
        let lightLiquid = LexTheme(isLight: true, accentColor: .blue, interfaceStyle: .liquidGlass)
        #expect(lightLiquid.glassShadows.count == 1)
        #expect(lightLiquid.glassShadows[0].colorARGB == 0x08000000)
        #expect(lightLiquid.glassShadows[0].radius == 12)
        #expect(lightLiquid.glassShadows[0].x == 0)
        #expect(lightLiquid.glassShadows[0].y == 3)

        let darkLiquid = LexTheme(isLight: false, accentColor: .blue, interfaceStyle: .liquidGlass)
        #expect(darkLiquid.glassShadows.count == 2)
    }

    @Test("ImageLoaderCache exposes expanded limits and synchronous peek hit after load")
    @MainActor
    func imageLoaderCachePeekAndLimits() async throws {
        #expect(ImageLoaderCache.defaultCountLimit == 500)
        #expect(ImageLoaderCache.defaultTotalCostLimit == 220 * 1024 * 1024)

        // Minimal 1x1 PNG
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2ZkAAAAASUVORK5CYII="
        let pngData = try #require(Data(base64Encoded: pngBase64))
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-peek-test-\(UUID().uuidString).png")
        try pngData.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let cache = ImageLoaderCache(countLimit: 10, totalCostLimit: 4 * 1024 * 1024)
        let urlString = tempURL.absoluteString

        // Cold miss before load
        #expect(cache.peek(url: urlString, maxPixelSize: 360) == nil)

        let loaded = await cache.load(url: urlString, maxPixelSize: 360)
        #expect(loaded != nil)

        // Synchronous memory hit immediately after load
        let hit = cache.peek(url: urlString, maxPixelSize: 360)
        #expect(hit != nil)

        // Different maxPixelSize misses its own bucket
        #expect(cache.peek(url: urlString, maxPixelSize: 560) == nil)

        // CachedRemoteImage initializes cleanly with a memory-cached primary or fallback URL
        _ = CachedRemoteImage(url: urlString, maxPixelSize: 360, loader: cache)
        _ = CachedRemoteImage(url: nil, fallbackURL: urlString, maxPixelSize: 360, loader: cache)

        cache.clearMemory()
        #expect(cache.peek(url: urlString, maxPixelSize: 360) == nil)
    }
}
