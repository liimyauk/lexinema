import XCTest
@testable import LexinemaCore

final class MediaTechSpecsAndCacheTests: XCTestCase {
    // MARK: - Formatter: Container, Bitrate, FPS, Resolution, Size

    func testContainerFormattingMatchesPlaybackDetailsSemantics() {
        XCTAssertEqual(MediaTechSpecFormatter.formatContainer(fileFormat: "matroska,webm", fileExtension: "mkv"), "mkv")
        XCTAssertEqual(MediaTechSpecFormatter.formatContainer(fileFormat: "matroska,webm", fileExtension: ""), "mkv")
        XCTAssertEqual(MediaTechSpecFormatter.formatContainer(fileFormat: "mpegts", fileExtension: "ts"), "ts")
        XCTAssertEqual(MediaTechSpecFormatter.formatContainer(fileFormat: "hls", fileExtension: "m3u8"), "hls")
        XCTAssertEqual(MediaTechSpecFormatter.formatContainer(fileFormat: "mov,mp4,m4a,3gp", fileExtension: ""), "mp4")
        XCTAssertEqual(MediaTechSpecFormatter.formatContainer(fileFormat: "", fileExtension: "MKV"), "mkv")
        XCTAssertEqual(MediaTechSpecFormatter.formatContainer(fileFormat: nil, fileExtension: nil), "—")
    }

    func testBitrateAndFpsAndResolutionAndFileSizeFormatting() {
        XCTAssertEqual(MediaTechSpecFormatter.formatBitrate(bps: 15_400_000), "15.4 Mbps")
        XCTAssertEqual(MediaTechSpecFormatter.formatBitrate(bps: 512_300), "512 kbps")
        XCTAssertEqual(MediaTechSpecFormatter.formatBitrate(bps: 0), "—")
        XCTAssertEqual(MediaTechSpecFormatter.formatBitrate(bps: nil), "—")

        XCTAssertEqual(MediaTechSpecFormatter.formatFps(23.976), "23.98 fps")
        XCTAssertEqual(MediaTechSpecFormatter.formatFps(24.001), "24 fps")
        XCTAssertEqual(MediaTechSpecFormatter.formatFps(0), "—")
        XCTAssertEqual(MediaTechSpecFormatter.formatFps(nil), "—")

        XCTAssertEqual(MediaTechSpecFormatter.formatResolutionBadge(width: 3840, height: 2160), "4K")
        XCTAssertEqual(MediaTechSpecFormatter.formatResolutionBadge(width: 3840, height: 1600), "4K")
        XCTAssertEqual(MediaTechSpecFormatter.formatResolutionBadge(width: 2560, height: 1440), "1440p")
        XCTAssertEqual(MediaTechSpecFormatter.formatResolutionBadge(width: 1920, height: 1080), "1080p")
        XCTAssertEqual(MediaTechSpecFormatter.formatResolutionBadge(width: 1920, height: 804), "1080p")
        XCTAssertEqual(MediaTechSpecFormatter.formatResolutionBadge(width: 1280, height: 720), "720p")
        XCTAssertEqual(MediaTechSpecFormatter.formatResolutionBadge(width: 1280, height: 534), "720p")
        XCTAssertEqual(MediaTechSpecFormatter.formatResolutionBadge(width: 720, height: 480), "480p")
        XCTAssertEqual(MediaTechSpecFormatter.formatResolutionBadge(width: nil, height: 360), "360p")
        XCTAssertNil(MediaTechSpecFormatter.formatResolutionBadge(width: nil, height: nil))

        XCTAssertEqual(MediaTechSpecFormatter.formatResolutionDimensions(width: 3840, height: 2160), "3840 × 2160")
        XCTAssertNil(MediaTechSpecFormatter.formatResolutionDimensions(width: 3840, height: 0))

        XCTAssertEqual(MediaTechSpecFormatter.formatFileSize(4 * 1024 * 1024 * 1024 + 200 * 1024 * 1024), "4.2 GB")
        XCTAssertEqual(MediaTechSpecFormatter.formatFileSize(23_173_529), "22.1 MB")
        XCTAssertNil(MediaTechSpecFormatter.formatFileSize(0))
        XCTAssertNil(MediaTechSpecFormatter.formatFileSize(nil))
    }

    func testVideoCodecAndBitDepthAndDynamicRangeFormatting() {
        XCTAssertEqual(MediaTechSpecFormatter.formatVideoCodec("hevc"), "HEVC (H.265)")
        XCTAssertEqual(MediaTechSpecFormatter.formatVideoCodec("h264"), "H.264 (AVC)")
        XCTAssertEqual(MediaTechSpecFormatter.formatVideoCodec("av1"), "AV1")
        XCTAssertEqual(MediaTechSpecFormatter.formatVideoCodec(nil, fallback: "vp9"), "VP9")
        XCTAssertEqual(MediaTechSpecFormatter.formatVideoCodec(nil), "—")

        XCTAssertEqual(MediaTechSpecFormatter.formatVideoCodecShort("hevc"), "HEVC")
        XCTAssertEqual(MediaTechSpecFormatter.formatVideoCodecShort("avc"), "H.264")
        XCTAssertEqual(MediaTechSpecFormatter.formatVideoCodecShort("av1"), "AV1")
        XCTAssertNil(MediaTechSpecFormatter.formatVideoCodecShort("  "))

        XCTAssertEqual(MediaTechSpecFormatter.formatBitDepth(bitDepth: 10), "10-bit")
        XCTAssertEqual(MediaTechSpecFormatter.formatBitDepth(hwPixelFormat: "p010"), "10-bit")
        XCTAssertEqual(MediaTechSpecFormatter.formatBitDepth(pixelFormat: "yuv420p12le"), "12-bit")
        XCTAssertEqual(MediaTechSpecFormatter.formatBitDepth(pixelFormat: "nv12"), "8-bit")
        XCTAssertEqual(MediaTechSpecFormatter.formatBitDepth(), "—")

        XCTAssertEqual(
            MediaTechSpecFormatter.formatVideoRange(primaries: "bt2020", gamma: "smpte2084", videoRangeType: "HDR10"),
            "HDR10 · BT.2020"
        )
        XCTAssertEqual(
            MediaTechSpecFormatter.formatVideoRange(videoRange: "HDR", videoRangeType: "DOVIWithHDR10"),
            "Dolby Vision"
        )
        XCTAssertEqual(
            MediaTechSpecFormatter.formatVideoRangeShort(videoRangeType: "DOVIWithHDR10"),
            "DV"
        )
        XCTAssertEqual(
            MediaTechSpecFormatter.formatVideoRangeShort(videoRangeType: "HDR10Plus"),
            "HDR10+"
        )
        XCTAssertEqual(
            MediaTechSpecFormatter.formatVideoRangeShort(gamma: "arib-std-b67"),
            "HLG"
        )
        XCTAssertEqual(
            MediaTechSpecFormatter.formatVideoRangeShort(videoRange: "SDR"),
            "SDR"
        )
        XCTAssertNil(MediaTechSpecFormatter.formatVideoRangeShort())
    }

    func testAudioFormatting() {
        let atmos = MediaAudioStreamInfo(codec: "truehd", profile: "Dolby TrueHD + Dolby Atmos", channels: 8, channelLayout: "7.1", isDefault: true)
        XCTAssertEqual(MediaTechSpecFormatter.formatAudioShort(atmos), "Atmos")

        let ac3 = MediaAudioStreamInfo(codec: "ac3", channels: 6, channelLayout: "5.1")
        XCTAssertEqual(MediaTechSpecFormatter.formatAudioShort(ac3), "AC3 5.1")

        let aac = MediaAudioStreamInfo(codec: "aac", channels: 2, channelLayout: "stereo")
        XCTAssertEqual(MediaTechSpecFormatter.formatAudioShort(aac), "AAC 2.0")

        XCTAssertEqual(
            MediaTechSpecFormatter.formatAudio(codec: "eac3", channels: "5.1", sampleRate: 48_000),
            "EAC3 · 5.1 · 48 kHz"
        )
        XCTAssertEqual(MediaTechSpecFormatter.formatAudio(codec: nil), "—")
    }

    // MARK: - URL / Path Sanitization

    func testSanitizeFilePathStripsCredentialsAndSensitiveQueryParameters() {
        let raw = "https://alice:secret@cdn.example.com/path/video.mkv?API_KEY=abc&X-Emby-Token=e1&x-plex-token=p1&Token=t1&auth=a1&key=k1&sig=s1&signature=sg1&quality=4k"
        XCTAssertEqual(
            MediaTechSpecFormatter.sanitizeFilePath(raw),
            "https://cdn.example.com/path/video.mkv?quality=4k"
        )

        let onlySecrets = "https://user:pass@stream.example.com/file.mp4?api_key=123&sig=xyz"
        XCTAssertEqual(
            MediaTechSpecFormatter.sanitizeFilePath(onlySecrets),
            "https://stream.example.com/file.mp4"
        )

        // Malformed URL with spaces still gets best-effort sanitization.
        let spaced = "https://bob:pw@cdn.example.com/my movie/ep 1.mkv?token=secret&dl=1"
        let sanitizedSpaced = MediaTechSpecFormatter.sanitizeFilePath(spaced)
        XCTAssertNotNil(sanitizedSpaced)
        XCTAssertFalse(sanitizedSpaced!.contains("bob:pw"))
        XCTAssertFalse(sanitizedSpaced!.contains("token=secret"))
        XCTAssertTrue(sanitizedSpaced!.contains("dl=1"))

        // Plain POSIX paths remain untouched even if filenames contain sensitive words.
        let localPath = "/Volumes/Media/token_movie_key.mkv"
        XCTAssertEqual(MediaTechSpecFormatter.sanitizeFilePath(localPath), localPath)
        XCTAssertNil(MediaTechSpecFormatter.sanitizeFilePath("   "))
        XCTAssertNil(MediaTechSpecFormatter.sanitizeFilePath(nil))
    }

    func testSanitizeFilePathStrips115AndCloudDriveQueryParameters() {
        let strm115 = "http://media.example.com:12333/115/url/video.mkv?pickcode=abc&userid=123"
        XCTAssertEqual(
            MediaTechSpecFormatter.sanitizeFilePath(strm115),
            "http://media.example.com:12333/115/url/video.mkv"
        )

        let mixedSecrets = "http://media.example.com:12333/115/url/video.mkv?PickCode=abc&UserID=1&user_id=2&UID=3&Sign=s1&Cookie=c1&Access_Token=t1&Pass=p1&Password=p2&dl=1"
        XCTAssertEqual(
            MediaTechSpecFormatter.sanitizeFilePath(mixedSecrets),
            "http://media.example.com:12333/115/url/video.mkv?dl=1"
        )

        let allCloudSecrets = "https://pan.example.com/file.mkv?pickcode=x&user_id=9&uid=8&sign=sg&cookie=ck&access_token=at&pass=pw&password=pw2"
        XCTAssertEqual(
            MediaTechSpecFormatter.sanitizeFilePath(allCloudSecrets),
            "https://pan.example.com/file.mkv"
        )

        let spaced115 = "http://media.example.com:12333/115/my movie/ep 1.mkv?pickcode=abc&userid=123"
        let sanitizedSpaced115 = MediaTechSpecFormatter.sanitizeFilePath(spaced115)
        XCTAssertNotNil(sanitizedSpaced115)
        XCTAssertFalse(sanitizedSpaced115!.contains("pickcode"))
        XCTAssertFalse(sanitizedSpaced115!.contains("userid"))
        XCTAssertFalse(sanitizedSpaced115!.contains("?"))
    }

    // MARK: - Pre-derived Badges & Merge Semantics

    func testHeroBadgesAndSummaryLinesAndPrimaryAudioSelection() {
        let specs = MediaTechSpecs(
            container: "mkv",
            sizeBytes: Int64(4.2 * 1024 * 1024 * 1024),
            video: MediaVideoStreamInfo(
                codec: "hevc",
                width: 3840,
                height: 2160,
                bitDepth: 10,
                frameRate: 23.976,
                videoRange: "HDR",
                videoRangeType: "DOVIWithHDR10"
            ),
            audioStreams: [
                MediaAudioStreamInfo(codec: "aac", channels: 2, channelLayout: "stereo", isDefault: false),
                MediaAudioStreamInfo(codec: "truehd", profile: "Dolby TrueHD + Dolby Atmos", channels: 8, channelLayout: "7.1", isDefault: true),
            ]
        )

        XCTAssertFalse(specs.isEmpty)
        XCTAssertEqual(specs.primaryAudioStream?.codec, "truehd")
        XCTAssertEqual(specs.heroBadges, ["4K", "DV", "HEVC", "Atmos", "MKV", "4.2 GB"])
        XCTAssertEqual(specs.compactEpisodeLine, "4K · HEVC · 4.2 GB")
        XCTAssertEqual(specs.collapsedSummaryLine, "4K · DV · HEVC (H.265) · Atmos · MKV · 4.2 GB")

        // SDR items omit dynamic range micro-badge and never output "—".
        let sdrSpecs = MediaTechSpecs(
            container: "mkv",
            sizeBytes: Int64(1.2 * 1024 * 1024 * 1024),
            video: MediaVideoStreamInfo(codec: "h264", width: 1920, height: 1080, videoRange: "SDR"),
            audioStreams: [MediaAudioStreamInfo(codec: "aac", channels: 2)]
        )
        XCTAssertEqual(sdrSpecs.heroBadges, ["1080p", "H.264", "AAC 2.0", "MKV", "1.2 GB"])
        XCTAssertEqual(sdrSpecs.compactEpisodeLine, "1080p · H.264 · 1.2 GB")
        XCTAssertEqual(sdrSpecs.collapsedSummaryLine, "1080p · H.264 (AVC) · AAC 2.0 · MKV · 1.2 GB")

        // Empty specs return empty badges and nil summary lines.
        let empty = MediaTechSpecs(sourceLabel: "Unprobed")
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(empty.heroBadges, [])
        XCTAssertNil(empty.compactEpisodeLine)
        XCTAssertNil(empty.collapsedSummaryLine)
    }

    func testMergedPrefersPrimaryAndFillsMissingFromFallback() {
        let primary = MediaTechSpecs(
            container: "mkv",
            video: MediaVideoStreamInfo(codec: "hevc", width: 3840, height: 2160)
        )
        let fallback = MediaTechSpecs(
            container: "mp4",
            sizeBytes: 2_000_000_000,
            bitrate: 12_000_000,
            filePath: "/media/movie.mkv",
            video: MediaVideoStreamInfo(codec: "h264", width: 1920, height: 1080, bitDepth: 10, frameRate: 24.0, videoRangeType: "HDR10"),
            audioStreams: [MediaAudioStreamInfo(codec: "ac3", channels: 6, isDefault: true)],
            subtitleStreams: [MediaSubtitleStreamInfo(codec: "srt", language: "zh", isExternal: true)],
            sourceLabel: "MPV"
        )
        let merged = primary.merged(fallback: fallback)
        XCTAssertEqual(merged.container, "mkv")
        XCTAssertEqual(merged.sizeBytes, 2_000_000_000)
        XCTAssertEqual(merged.bitrate, 12_000_000)
        XCTAssertEqual(merged.filePath, "/media/movie.mkv")
        XCTAssertEqual(merged.video?.codec, "hevc")
        XCTAssertEqual(merged.video?.width, 3840)
        XCTAssertEqual(merged.video?.bitDepth, 10)
        XCTAssertEqual(merged.video?.videoRangeType, "HDR10")
        XCTAssertEqual(merged.audioStreams.count, 1)
        XCTAssertEqual(merged.subtitleStreams.count, 1)
        XCTAssertEqual(merged.sourceLabel, "MPV")
    }

    // MARK: - MediaTechSpecsCache

    func testCachePersistReloadMergeCorruptRecoveryAndEviction() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_specs_cache_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheURL = dir.appendingPathComponent("specs.json")

        let key1 = MediaTechSpecsCache.remoteKey(sourceId: "s1", itemId: "m1", versionId: "v1")
        let key2 = MediaTechSpecsCache.remoteKey(sourceId: "s1", itemId: "m2", versionId: nil)
        let localKey = MediaTechSpecsCache.localKey(sourceId: "2", remoteKey: "/a/b.mkv")
        XCTAssertEqual(key1, "remote:s1:m1:v1")
        XCTAssertEqual(key2, "remote:s1:m2")
        XCTAssertEqual(localKey, "local:2:/a/b.mkv")

        // Corrupt file degrades cleanly to empty cache.
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{not valid json".utf8).write(to: cacheURL)

        let cache = MediaTechSpecsCache(fileURL: cacheURL, maxEntries: 2)
        let initial = await cache.specs(forKey: key1)
        XCTAssertNil(initial)

        // Empty specs are ignored and do not overwrite corrupt file.
        await cache.store(MediaTechSpecs(sourceLabel: "empty"), forKey: key1)
        let afterEmpty = await cache.specs(forKey: key1)
        XCTAssertNil(afterEmpty)

        // Store + merge keeps richer fields from older entry.
        await cache.store(
            MediaTechSpecs(
                container: "mkv",
                sizeBytes: 1_500_000_000,
                video: MediaVideoStreamInfo(codec: "hevc", width: 3840, height: 2160, bitDepth: 10)
            ),
            forKey: key1
        )
        await cache.store(
            MediaTechSpecs(
                video: MediaVideoStreamInfo(width: 3840, height: 2160, frameRate: 23.976),
                audioStreams: [MediaAudioStreamInfo(codec: "truehd", channels: 8, isDefault: true)]
            ),
            forKey: key1
        )

        // Store second and third entries -> oldest (key1) should be evicted.
        await cache.store(MediaTechSpecs(container: "mp4"), forKey: key2)
        await cache.store(MediaTechSpecs(container: "ts"), forKey: localKey)

        let evicted = await cache.specs(forKey: key1)
        XCTAssertNil(evicted)

        // Reload from disk in a fresh actor instance.
        let reloaded = MediaTechSpecsCache(fileURL: cacheURL, maxEntries: 2)
        let loadedKey2 = await reloaded.specs(forKey: key2)
        let loadedLocal = await reloaded.specs(forKey: localKey)
        XCTAssertEqual(loadedKey2?.container, "mp4")
        XCTAssertEqual(loadedLocal?.container, "ts")

        // Verify merge worked before eviction using a fresh higher-cap cache.
        let mergeURL = dir.appendingPathComponent("merge.json")
        let mergeCache = MediaTechSpecsCache(fileURL: mergeURL, maxEntries: 10)
        await mergeCache.store(
            MediaTechSpecs(container: "mkv", sizeBytes: 1_500_000_000, video: MediaVideoStreamInfo(codec: "hevc", width: 3840, height: 2160, bitDepth: 10)),
            forKey: key1
        )
        await mergeCache.store(
            MediaTechSpecs(video: MediaVideoStreamInfo(frameRate: 23.976), audioStreams: [MediaAudioStreamInfo(codec: "eac3", channels: 6, isDefault: true)]),
            forKey: key1
        )
        let merged = await mergeCache.specs(forKey: key1)
        XCTAssertEqual(merged?.container, "mkv")
        XCTAssertEqual(merged?.sizeBytes, 1_500_000_000)
        XCTAssertEqual(merged?.video?.codec, "hevc")
        XCTAssertEqual(merged?.video?.bitDepth, 10)
        XCTAssertEqual(merged?.video?.frameRate, 23.976)
        XCTAssertEqual(merged?.audioStreams.first?.codec, "eac3")

        // Remove persists deletion.
        await mergeCache.remove(forKey: key1)
        let afterRemoveReload = MediaTechSpecsCache(fileURL: mergeURL, maxEntries: 10)
        let removedSpec = await afterRemoveReload.specs(forKey: key1)
        XCTAssertNil(removedSpec)
    }
}
