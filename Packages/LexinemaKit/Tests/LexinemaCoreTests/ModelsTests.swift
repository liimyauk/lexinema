import XCTest
@testable import LexinemaCore

/// Settings model contract: wire values match the original `NSUserDefaults`
/// measurements (settings_window evidence).
final class ModelsTests: XCTestCase {
    func testSubtitleStyleEncodesVerbatimLikeTheOriginalDefaultsString() {
        let expected = "{\"originalColor\":4292401368,\"originalSize\":20,\"originalWeight\":400,"
            + "\"translationColor\":4294967295,\"translationSize\":23,\"translationWeight\":500,"
            + "\"backgroundColor\":4278190080,\"backgroundOpacity\":0.55}"
        XCTAssertEqual(SubtitleStyle.fallback.encode(), expected)
    }

    func testSubtitleStyleRoundTripAndLenientDecode() {
        XCTAssertEqual(SubtitleStyle.decode(SubtitleStyle.fallback.encode()), SubtitleStyle.fallback)
        XCTAssertEqual(SubtitleStyle.decode(nil), SubtitleStyle.fallback)
        XCTAssertEqual(SubtitleStyle.decode(""), SubtitleStyle.fallback)
        XCTAssertEqual(SubtitleStyle.decode("{bad json"), SubtitleStyle.fallback)
        XCTAssertEqual(SubtitleStyle.decode("[]"), SubtitleStyle.fallback)

        // Missing keys / stringified numbers still decode (plist may hold strings).
        let partial = SubtitleStyle.decode("{\"originalSize\":\"24\",\"backgroundOpacity\":\"0.8\"}")
        XCTAssertEqual(partial.originalSize, 24)
        XCTAssertEqual(partial.backgroundOpacity, 0.8)
        XCTAssertEqual(partial.originalColor, SubtitleStyle.fallback.originalColor)
    }

    func testSubtitleStyleCopyOnlyChangesGivenField() {
        let style = SubtitleStyle.fallback.copyWith(translationSize: 30)
        XCTAssertEqual(style.translationSize, 30)
        XCTAssertEqual(style.originalSize, SubtitleStyle.fallback.originalSize)
        XCTAssertNotEqual(style, SubtitleStyle.fallback)
    }

    func testSubtitleStyleCandidateSetsCoverDefaults() {
        XCTAssertTrue(SubtitleStyle.colorOptions.contains(SubtitleStyle.fallback.originalColor))
        XCTAssertTrue(SubtitleStyle.colorOptions.contains(SubtitleStyle.fallback.translationColor))
        XCTAssertTrue(SubtitleStyle.backgroundOptions.contains(SubtitleStyle.fallback.backgroundColor))
        XCTAssertTrue(SubtitleStyle.fontWeightOptions.contains(SubtitleStyle.fallback.translationWeight))
        XCTAssertEqual(SubtitleStyle.minFontSize, 10)
        XCTAssertEqual(SubtitleStyle.maxFontSize, 48)
    }

    func testPlaybackModeWireValuesMatchTheMeasuredOnes() {
        XCTAssertEqual(PlaybackMode.sequential.wire, "sequential")
        XCTAssertEqual(PlaybackMode.singleOnce.wire, "single")
        XCTAssertEqual(PlaybackMode.singleLoop.wire, "repeatOne")
        XCTAssertEqual(PlaybackMode.listLoop.wire, "repeatAll")
        XCTAssertEqual(PlayerCacheMode.followLearning.wire, "followLearning")
        XCTAssertEqual(AppLanguage.simplifiedChinese.wire, "zh-CN")
        XCTAssertEqual(AppThemeMode.dark.wire, "dark")
        XCTAssertEqual(AccentColor.allCases.map(\.wire), ["blue", "purple", "pink", "red", "orange", "green"])
    }

    func testAccentColorArgbConstants() {
        XCTAssertEqual(AccentColor.blue.argb, 0xFF0A84FF)
        XCTAssertEqual(AccentColor.purple.argb, 0xFFBF5AF2)
        XCTAssertEqual(AccentColor.pink.argb, 0xFFFF375F)
        XCTAssertEqual(AccentColor.red.argb, 0xFFFF453A)
        XCTAssertEqual(AccentColor.orange.argb, 0xFFFF9F0A)
        XCTAssertEqual(AccentColor.green.argb, 0xFF32D74B)
    }

    func testEnumWireReadBackAndLegacySingleOnceCompatibility() {
        XCTAssertEqual(AppLanguage.fromWire("fr"), AppLanguage.system)
        XCTAssertEqual(AppThemeMode.fromWire(nil), .system)
        XCTAssertEqual(AccentColor.fromWire("magenta"), .blue)
        XCTAssertEqual(PlaybackMode.fromWire("shuffle"), .sequential)
        // Measured values read directly.
        XCTAssertEqual(PlaybackMode.fromWire("single"), .singleOnce)
        XCTAssertEqual(PlaybackMode.fromWire("repeatOne"), .singleLoop)
        XCTAssertEqual(PlaybackMode.fromWire("repeatAll"), .listLoop)
        // Early-clone inferred values are read-compatible only (writes use the measured wire).
        XCTAssertEqual(PlaybackMode.fromWire("singleOnce"), .singleOnce)
        XCTAssertEqual(PlaybackMode.fromWire("singleLoop"), .singleLoop)
        XCTAssertEqual(PlaybackMode.fromWire("listLoop"), .listLoop)
        XCTAssertEqual(PlayerCacheMode.fromWire("turbo"), .followLearning)
        XCTAssertEqual(SubtitleLanguage.fromWire("xx"), .auto)
    }

    func testPlaybackModeLegacyAliasesWriteTheMeasuredWireValue() {
        XCTAssertEqual(PlaybackMode.fromWire("singleOnce").wire, "single")
        XCTAssertEqual(PlaybackMode.fromWire("singleLoop").wire, "repeatOne")
        XCTAssertEqual(PlaybackMode.fromWire("listLoop").wire, "repeatAll")
    }

    func testProxyModeFromWireLegacyEnabled() {
        XCTAssertEqual(ProxyMode.fromWire(nil), .system)
        XCTAssertEqual(ProxyMode.fromWire(nil, legacyEnabled: true), .custom)
        XCTAssertEqual(ProxyMode.fromWire(""), .system)
        XCTAssertEqual(ProxyMode.fromWire("off"), .off)
        XCTAssertEqual(ProxyMode.fromWire("bogus"), .system)
        XCTAssertEqual(SourceProxyMode.fromWire("nope"), .follow)
        XCTAssertEqual(InterfaceStyle.fromWire("nope"), .liquidGlass)
        XCTAssertEqual(InterfaceStyle.fromWire("classic").wire, "classic")
    }

    func testFormatBytesUsesBase1024WithOneDecimal() {
        XCTAssertEqual(formatBytes(0), "0 B")
        XCTAssertEqual(formatBytes(1023), "1023 B")
        XCTAssertEqual(formatBytes(10854), "10.6 KB") // original log line measurement
        XCTAssertEqual(formatBytes(23173529), "22.1 MB") // original image cache measurement
        XCTAssertEqual(formatBytes(2 * 1024 * 1024 * 1024), "2.0 GB")
    }

    func testPlayerSubtitleStyleFixedKeyOrderAndClamp() {
        let style = PlayerSubtitleStyle(
            fontColor: 0xFFFFD60A,
            backgroundColor: 0xFF1B1B1D,
            backgroundOpacity: 0.4,
            positionPercent: 12.5
        )
        XCTAssertEqual(style.encode(), "{\"fontColor\":4294956554,\"backgroundColor\":4279966493,\"backgroundOpacity\":0.4,\"positionPercent\":12.5}")

        let fallback = PlayerSubtitleStyle.fallback.encode()
        XCTAssertEqual(fallback, "{\"fontColor\":4292401368,\"backgroundColor\":4278190080,\"backgroundOpacity\":0.55,\"positionPercent\":8.0}")
        XCTAssertEqual(PlayerSubtitleStyle.decode(fallback), .fallback)
        XCTAssertEqual(PlayerSubtitleStyle.decode(nil), .fallback)
        XCTAssertEqual(PlayerSubtitleStyle.decode("garbage"), .fallback)

        // Out-of-range values clamp.
        let clamped = PlayerSubtitleStyle.decode("{\"backgroundOpacity\":2,\"positionPercent\":99}")
        XCTAssertEqual(clamped.backgroundOpacity, 1)
        XCTAssertEqual(clamped.positionPercent, 40)
        let clampedLow = PlayerSubtitleStyle.decode("{\"backgroundOpacity\":-1,\"positionPercent\":-5}")
        XCTAssertEqual(clampedLow.backgroundOpacity, 0)
        XCTAssertEqual(clampedLow.positionPercent, 0)
        XCTAssertEqual(PlayerSubtitleStyle.decode("{\"fontColor\":\"4294967295\"}").fontColor, 0xFFFFFFFF)
    }

    func testHomeLayoutConfigDefaultsAndRoundTrip() {
        let cfg = HomeLayoutConfig.defaults
        XCTAssertEqual(cfg.heroSource, .featured)
        XCTAssertEqual(cfg.libraryStyle, .cards)
        XCTAssertEqual(cfg.density, .standard)
        XCTAssertTrue(cfg.mergeUpNext)
        XCTAssertTrue(cfg.groupLatestByLibrary)
        XCTAssertEqual(cfg.visibleSections, HomeSectionId.allCases)
        XCTAssertEqual(cfg.normalizedOrder, HomeSectionId.allCases)

        let custom = cfg.copyWith(
            heroSource: .upNext,
            libraryStyle: .chips,
            density: .comfortable,
            mergeUpNext: false,
            groupLatestByLibrary: false,
            sectionOrder: [.upNext, .libraries, .favorites],
            hiddenSections: [.collections]
        )
        let decoded = HomeLayoutConfig.decode(custom.encode())
        XCTAssertEqual(decoded.heroSource, .upNext)
        XCTAssertEqual(decoded.libraryStyle, .chips)
        XCTAssertEqual(decoded.density, .comfortable)
        XCTAssertFalse(decoded.mergeUpNext)
        XCTAssertFalse(decoded.groupLatestByLibrary)
        XCTAssertEqual(decoded.normalizedOrder.count, HomeSectionId.allCases.count)
        XCTAssertEqual(Array(decoded.normalizedOrder.prefix(3)), [.upNext, .libraries, .favorites])
        XCTAssertFalse(decoded.isSectionVisible(.collections))
    }

    func testHomeLayoutCorruptOrDuplicateInputFallsBackSafely() {
        XCTAssertEqual(HomeLayoutConfig.decode("{bad json"), .defaults)
        XCTAssertEqual(HomeLayoutConfig.decode("[]"), .defaults)
        XCTAssertEqual(HomeLayoutConfig.decode(nil), .defaults)
        XCTAssertEqual(HomeLayoutConfig.decode("   "), .defaults)
        let decoded = HomeLayoutConfig.decode(
            "{\"sectionOrder\":[\"latest\",\"latest\",\"unknown\",\"upNext\"],\"hiddenSections\":[\"collections\",\"unknown\"]}"
        )
        XCTAssertEqual(decoded.normalizedOrder.first, .latest)
        XCTAssertEqual(decoded.normalizedOrder[1], .upNext)
        XCTAssertEqual(decoded.normalizedOrder.count, HomeSectionId.allCases.count)
        XCTAssertEqual(decoded.hiddenSections, [.collections])
        XCTAssertTrue(decoded.normalizedOrder.contains(.becauseYouWatched))
        XCTAssertTrue(decoded.normalizedOrder.contains(.topRatedUnwatched))
    }

    func testHomeLayoutEncodeKeyOrderAndWireOrder() {
        let encoded = HomeLayoutConfig.decode(
            "{\"sectionOrder\":[\"latest\",\"upNext\"],\"hiddenSections\":[\"collections\"]}"
        ).encode()
        // Keys keep the Dart map's order and missing sections are appended in enum order.
        XCTAssertTrue(encoded.hasPrefix("{\"heroSource\":\"featured\",\"libraryStyle\":\"cards\",\"density\":\"standard\",\"mergeUpNext\":true,\"groupLatestByLibrary\":true,\"sectionOrder\":[\"latest\",\"upNext\""))
        XCTAssertTrue(encoded.hasSuffix("\"hiddenSections\":[\"collections\"]}"))
    }

    func testHomeCardDensityGeometry() {
        XCTAssertEqual(HomeCardDensity.compact.landscapeWidth, 224)
        XCTAssertEqual(HomeCardDensity.standard.landscapeWidth, 264)
        XCTAssertEqual(HomeCardDensity.comfortable.landscapeWidth, 306)
        XCTAssertEqual(HomeCardDensity.standard.landscapeShelfHeight, 264 * 9 / 16 + 60)
        XCTAssertEqual(HomeCardDensity.standard.posterWidth, 136)
        XCTAssertEqual(HomeCardDensity.standard.posterShelfHeight, 136 * 1.5 + 52)
    }

    func testWindowPlacementSerializesVerbatim() {
        let placement = WindowPlacement(x: 56, y: 426, width: 720, height: 520, scale: 1.0, state: WindowPlacement.normal)
        XCTAssertEqual(placement.toJsonString(), "{\"version\":1,\"x\":56.0,\"y\":426.0,\"width\":720.0,\"height\":520.0,\"scale\":1.0,\"state\":\"normal\"}")
    }

    func testWindowPlacementParseAndBadInput() {
        let original = "{\"version\":1,\"x\":56.0,\"y\":426.0,\"width\":720.0,\"height\":520.0,\"scale\":1.0,\"state\":\"normal\"}"
        let parsed = WindowPlacement.tryParse(original)!
        XCTAssertEqual(parsed.x, 56)
        XCTAssertEqual(parsed.y, 426)
        XCTAssertEqual(parsed.width, 720)
        XCTAssertEqual(parsed.height, 520)
        XCTAssertEqual(parsed.scale, 1.0)
        XCTAssertEqual(parsed.state, "normal")
        XCTAssertEqual(parsed.toJsonString(), original)

        XCTAssertNil(WindowPlacement.tryParse(nil))
        XCTAssertNil(WindowPlacement.tryParse(""))
        XCTAssertNil(WindowPlacement.tryParse("not json"))
        XCTAssertNil(WindowPlacement.tryParse("{\"x\":1}"))
        XCTAssertNil(WindowPlacement.tryParse("{\"width\":0,\"height\":0}"))

        let ints = WindowPlacement.tryParse("{\"version\":1,\"x\":0,\"y\":0,\"width\":720,\"height\":520,\"scale\":2,\"state\":\"maximized\"}")!
        XCTAssertEqual(ints.width, 720)
        XCTAssertEqual(ints.scale, 2.0)
        XCTAssertEqual(ints.state, "maximized")
    }

    func testSegmentSkipModeHelpers() {
        XCTAssertEqual(SegmentSkipMode.fromName("countdown"), .countdown)
        XCTAssertEqual(SegmentSkipMode.fromName("ask"), .ask)
        XCTAssertEqual(SegmentSkipMode.fromName("detect"), .detect)
        XCTAssertEqual(SegmentSkipMode.fromName("auto"), .auto)
        XCTAssertEqual(SegmentSkipMode.fromName("nope"), .never)
        XCTAssertEqual(SegmentSkipMode.fromName(nil), .never)

        XCTAssertFalse(segmentModeWantsExternalLookup(.never))
        XCTAssertFalse(segmentModeWantsExternalLookup(.ask))
        XCTAssertTrue(segmentModeWantsExternalLookup(.detect))
        XCTAssertTrue(segmentModeWantsExternalLookup(.countdown))
        XCTAssertTrue(segmentModeWantsExternalLookup(.auto))

        XCTAssertTrue(segmentModeShowsButton(.ask))
        XCTAssertTrue(segmentModeShowsButton(.countdown))
        XCTAssertTrue(segmentModeShowsButton(.detect))
        XCTAssertFalse(segmentModeShowsButton(.auto))
        XCTAssertFalse(segmentModeShowsButton(.never))
    }

    func testScrapeRunSummaryAccumulatesOutcomes() {
        var summary = ScrapeRunSummary()
        summary = summary.add(.matched).add(.fallback).add(.failed).add(.unmatched)
        XCTAssertEqual(summary.total, 4)
        XCTAssertEqual(summary.matched, 1)
        XCTAssertEqual(summary.fallback, 1)
        XCTAssertEqual(summary.failed, 1)
    }

    func testSourceKindWireMapAndClassification() {
        XCTAssertEqual(SourceKind.remoteFiles.wire, "remote_files")
        XCTAssertEqual(SourceKind.emby.wire, "emby")
        XCTAssertEqual(SourceKind.fromString("remote_files"), .remoteFiles)
        XCTAssertEqual(SourceKind.fromString("remoteFiles"), .remoteFiles)
        XCTAssertEqual(SourceKind.fromString("bridge"), .remoteFiles)
        XCTAssertEqual(SourceKind.fromString("smb"), .smb)
        XCTAssertEqual(SourceKind.fromString("nope"), .local)

        XCTAssertTrue(SourceKind.emby.isServer)
        XCTAssertTrue(SourceKind.jellyfin.isServer)
        XCTAssertTrue(SourceKind.plex.isServer)
        XCTAssertFalse(SourceKind.local.isServer)
        XCTAssertTrue(SourceKind.local.isFile)
        XCTAssertTrue(SourceKind.smb.isFile)
        XCTAssertFalse(SourceKind.emby.isFile)
        XCTAssertFalse(SourceKind.remoteFiles.isFile)
        XCTAssertFalse(SourceKind.remoteFiles.isServer)
    }

    func testQueueItemJsonAndSignature() {
        let item = QueueItem(
            key: "db:1",
            title: "Movie",
            target: StreamTarget(localPath: "/tmp/movie.mkv", headers: ["Authorization": "token"]),
            sourceId: "s1",
            remoteItemId: "r1",
            throughCache: true,
            startPosition: 1.5,
            entryKind: "movie",
            sourceType: "emby"
        )
        let json = item.toJson()
        XCTAssertEqual(json["key"] as? String, "db:1")
        XCTAssertEqual(json["localPath"] as? String, "/tmp/movie.mkv")
        XCTAssertEqual(json["startPositionMs"] as? Int, 1500)
        XCTAssertEqual(json["throughCache"] as? Bool, true)
        XCTAssertNil(json["posterUrl"] as? String)

        let signature = queueItemSignature(item)
        XCTAssertEqual(signature, "[\"db:1\",\"/tmp/movie.mkv\",null]")
        let urlItem = QueueItem(key: "k", title: "T", target: StreamTarget(url: "http://host/a.mkv"))
        XCTAssertEqual(queueItemSignature(urlItem), "[\"k\",null,\"http://host/a.mkv\"]")
        // Fields outside the signature do not change it.
        let other = QueueItem(key: "k", title: "Different", target: StreamTarget(url: "http://host/a.mkv"), posterUrl: "p")
        XCTAssertEqual(queueItemSignature(other), queueItemSignature(urlItem))
    }

    func testRemoteEntryPlayableByExtension() {
        XCTAssertTrue(RemoteEntry(path: "/a", name: "Movie.MKV", isDir: false).playable)
        XCTAssertFalse(RemoteEntry(path: "/a", name: "readme.txt", isDir: false).playable)
        XCTAssertFalse(RemoteEntry(path: "/a", name: "video.mp4", isDir: true).playable)
        XCTAssertFalse(RemoteEntry(path: "/a", name: "noext", isDir: false).playable)
    }

    func testSourceConfigJsonRoundTrip() {
        let config = SourceConfig(id: "s1", kind: .remoteFiles, name: "Remote", address: "http://x", username: "u", password: "p", extra: ["proxyMode": "off"])
        let json = config.toJson()
        XCTAssertEqual(json["kind"] as? String, "remote_files")
        let decoded = SourceConfig.fromJson(json)
        XCTAssertEqual(decoded.kind, .remoteFiles)
        XCTAssertEqual(decoded.extra["proxyMode"], "off")
    }

    func testNetworkErrorMessagesAndClassification() {
        XCTAssertEqual(SourceUnreachableError.message, "Could not reach the source. Check the address and your network.")
        XCTAssertEqual(SourceUnreachableError(detail: "x").description, "Could not reach the source. Check the address and your network. (x)")
        XCTAssertEqual(SessionEstablishError(target: "srv").description, "Failed to establish session with srv")
        XCTAssertEqual(SessionEstablishError(target: "srv", detail: "timeout").description, "Failed to establish session with srv: timeout")
        XCTAssertEqual(failedToEstablishSession, "Failed to establish session with ")

        XCTAssertTrue(isStaleConnectionError(text: "Connection reset by peer"))
        XCTAssertTrue(isStaleConnectionError(text: "BROKEN PIPE"))
        XCTAssertTrue(isStaleConnectionError(text: "software caused connection abort"))
        XCTAssertFalse(isStaleConnectionError(text: "timed out"))
        XCTAssertFalse(isStaleConnectionError(URLError(.networkConnectionLost)))
        XCTAssertTrue(isStaleConnectionError(URLError(.networkConnectionLost, userInfo: [NSLocalizedDescriptionKey: "connection closed"])))
        XCTAssertEqual(classifyNetworkError(URLError(.timedOut)), .timeout)
        XCTAssertEqual(classifyNetworkError(URLError(.cancelled)), .cancelled)
        XCTAssertEqual(classifyNetworkError(SourceUnreachableError(detail: "d")), .unreachable)
        XCTAssertEqual(localizedNetworkErrorMessage(SourceUnreachableError(detail: "d")), SourceUnreachableError.message)
    }
}
