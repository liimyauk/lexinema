import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaPlayback
import LexinemaSources
import LexinemaState
@testable import LexinemaUI
import Testing

@Suite("Media Tech Specs Wave 2 Tests")
struct MediaTechSpecsWave2Tests {
    @Test("PlayerViewModel.makeTechSpecs maps video, HDR, audio, subtitles and blocks loopback proxy URLs")
    func makeTechSpecsMappingAndLoopbackFilter() {
        let details = PlaybackDetailsSnapshot(
            protocolName: "http",
            fileExtension: "mkv",
            throughCache: true,
            isRemote: true,
            fileFormat: "matroska,webm",
            fileSizeBytes: 8_000_000_000,
            durationSec: 7200,
            videoFormat: "hevc",
            videoCodec: "hevc"
        )
        let snapshot = MPVPlaybackSnapshot(
            audioTrackId: 2,
            subtitleTrackId: 3,
            tracks: [
                MPVTrack(id: 1, kind: .video, codec: "hevc", isDefault: true, isSelected: true),
                MPVTrack(id: 2, kind: .audio, title: "Main Atmos", lang: "eng", codec: "truehd", isDefault: true, isSelected: true),
                MPVTrack(id: 4, kind: .audio, title: "Commentary", lang: "eng", codec: "ac3", isDefault: false, isSelected: false),
                MPVTrack(id: 3, kind: .subtitle, title: "简体中文", lang: "chi", codec: "ass", isDefault: true, isForced: false, isExternal: true, isSelected: true),
                MPVTrack(id: 5, kind: .subtitle, title: "Forced", lang: "eng", codec: "pgssub", isDefault: false, isForced: true, isExternal: false, isSelected: false),
            ],
            videoParams: MPVVideoParams(
                width: 3840,
                height: 2160,
                pixelFormat: "yuv420p10le",
                hwPixelFormat: "p010",
                colormatrix: "bt.2020-ncl",
                primaries: "bt.2020",
                gamma: "pq",
                sigPeak: 4.0
            ),
            audioParams: MPVAudioParams(
                sampleRate: 48_000,
                channelCount: 8,
                hrChannels: "7.1"
            ),
            videoBitrate: 18_000_000,
            audioBitrate: 4_000_000,
            estimatedFps: 23.976
        )
        let loopbackItem = QueueItem(
            key: "emby1:m1",
            title: "Test Movie",
            target: StreamTarget(url: "http://127.0.0.1:45678/stream?token=secret"),
            sourceId: "emby1",
            remoteItemId: "m1",
            throughCache: true,
            sourceType: "emby"
        )

        let specs = PlayerViewModel.makeTechSpecs(from: details, snapshot: snapshot, item: loopbackItem)
        #expect(specs.container == "mkv")
        #expect(specs.sizeBytes == 8_000_000_000)
        #expect(specs.bitrate == 22_000_000)
        #expect(specs.filePath == nil)
        #expect(specs.sourceLabel == "MPV")
        #expect(specs.video?.codec == "hevc")
        #expect(specs.video?.width == 3840)
        #expect(specs.video?.height == 2160)
        #expect(specs.video?.bitDepth == 10)
        #expect(specs.video?.videoRangeType == "HDR10")
        #expect(specs.video?.frameRate == 23.976)
        #expect(specs.audioStreams.count == 2)
        #expect(specs.audioStreams[0].codec == "truehd")
        #expect(specs.audioStreams[0].channels == 8)
        #expect(specs.audioStreams[0].channelLayout == "7.1")
        #expect(specs.audioStreams[0].sampleRate == 48_000)
        #expect(specs.audioStreams[0].bitrate == 4_000_000)
        #expect(specs.audioStreams[1].channels == nil)
        #expect(specs.subtitleStreams.count == 2)
        #expect(specs.subtitleStreams[0].isExternal == true)
        #expect(specs.subtitleStreams[0].isDefault == true)
        #expect(specs.subtitleStreams[1].isForced == true)
        #expect(specs.heroBadges == ["4K", "HDR10", "HEVC", "TrueHD 7.1", "MKV", "7.5 GB"])

        // Real remote URL has credentials/tokens stripped and is kept.
        let remoteItem = QueueItem(
            key: "emby1:m2",
            title: "Direct",
            target: StreamTarget(url: "https://alice:pw@cdn.example.com/movie.mkv?api_key=abc&sign=xyz&dl=1"),
            sourceId: "emby1",
            remoteItemId: "m2",
            sourceType: "emby"
        )
        let remoteSpecs = PlayerViewModel.makeTechSpecs(from: details, snapshot: snapshot, item: remoteItem)
        #expect(remoteSpecs.filePath == "https://cdn.example.com/movie.mkv?dl=1")
    }

    @Test("Shared cache keys align versioned writes with item-level fallback and local server-item lookup")
    func cacheKeyAlignmentAndFallbackLookup() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_wave2_keys_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = MediaTechSpecsCache(fileURL: dir.appendingPathComponent("specs.json"))

        let writeKeys = MediaTechSpecsCacheKeys.remoteWriteKeys(sourceId: "s1", itemId: "7584", versionId: "ms-1")
        #expect(writeKeys == ["remote:s1:7584:ms-1", "remote:s1:7584"])

        let versionedSpecs = MediaTechSpecs(
            container: "mkv",
            video: MediaVideoStreamInfo(codec: "hevc", width: 3840, height: 2160)
        )
        let itemLevelSpecs = MediaTechSpecs(
            container: "mp4",
            video: MediaVideoStreamInfo(codec: "h264", width: 1920, height: 1080)
        )
        await cache.store(versionedSpecs, forKey: writeKeys[0])
        await cache.store(itemLevelSpecs, forKey: writeKeys[1])

        // Versioned lookup hits exact version.
        let hitVersioned = await MediaTechSpecsCacheKeys.remoteLookup(in: cache, sourceId: "s1", itemId: "7584", versionId: "ms-1")
        #expect(hitVersioned?.video?.codec == "hevc")

        // Unknown versionId falls back cleanly to item-level key.
        let hitFallback = await MediaTechSpecsCacheKeys.remoteLookup(in: cache, sourceId: "s1", itemId: "7584", versionId: "ms-new")
        #expect(hitFallback?.video?.codec == "h264")

        // Local VersionRow representing an Emby item ("7584") falls back to remote item-level key.
        let localRow = VersionRow(entryId: 10, sourceId: 3, remoteKey: "7584")
        let localHit = await MediaTechSpecsCacheKeys.localLookup(in: cache, version: localRow, fallbackRemoteSourceId: "s1")
        #expect(localHit?.container == "mp4")

        // Direct localKey takes precedence over remote fallback.
        let localDirect = MediaTechSpecs(container: "ts", video: MediaVideoStreamInfo(codec: "av1", width: 1280, height: 720))
        await cache.store(localDirect, forKey: MediaTechSpecsCacheKeys.localKey(for: localRow))
        let directHit = await MediaTechSpecsCacheKeys.localLookup(in: cache, version: localRow, fallbackRemoteSourceId: "s1")
        #expect(directHit?.container == "ts")
    }

    @Test("MediaDetailTechSpecsHelper handles multi-version switching, episode subtitles, and unprobed STRM")
    func detailHelpersAndInspectorPayload() {
        let v4k = MediaVersion(
            id: "v-4k",
            name: "4K DV",
            streamRef: "u1",
            container: "mkv",
            videoCodec: "hevc",
            width: 3840,
            height: 2160,
            sizeBytes: Int(4.5 * 1024 * 1024 * 1024)
        )
        let v1080 = MediaVersion(
            id: "v-1080",
            name: "1080p",
            streamRef: "u2",
            container: "mp4",
            videoCodec: "h264",
            width: 1920,
            height: 1080,
            sizeBytes: Int(1.2 * 1024 * 1024 * 1024)
        )
        let cached = MediaTechSpecs(
            video: MediaVideoStreamInfo(bitDepth: 10, frameRate: 23.976),
            audioStreams: [MediaAudioStreamInfo(codec: "ac3", channels: 6, isDefault: true)]
        )

        let resolved4k = MediaDetailTechSpecsHelper.resolveVersionSpecs(version: v4k, cachedSpecs: cached)
        #expect(resolved4k.video?.codec == "hevc")
        #expect(resolved4k.video?.bitDepth == 10)
        #expect(resolved4k.audioStreams.first?.codec == "ac3")

        let resolved1080 = MediaDetailTechSpecsHelper.resolveVersionSpecs(version: v1080, cachedSpecs: cached)
        #expect(resolved1080.video?.codec == "h264")
        #expect(resolved1080.container == "mp4")

        #expect(MediaDetailTechSpecsHelper.episodeSubtitle(runtimeText: "45m", specs: resolved1080) == "45m · 1080p · H.264 · 1.2 GB")
        #expect(MediaDetailTechSpecsHelper.episodeSubtitle(runtimeText: "45m", specs: nil) == "45m")
        #expect(MediaDetailTechSpecsHelper.episodeSubtitle(runtimeText: nil, specs: MediaTechSpecs()) == nil)

        #expect(MediaDetailTechSpecsHelper.localEpisodeSubtitle(episodeNumber: 3, specs: resolved1080, isZh: true) == "第 3 集 · 1080p · H.264 · 1.2 GB")
        #expect(MediaDetailTechSpecsHelper.localEpisodeSubtitle(episodeNumber: 3, specs: nil, isZh: false) == "Episode 3")

        // Unprobed STRM with empty specs returns isEmpty = true gracefully.
        let unprobed = MediaVersion(id: "strm", name: "STRM", streamRef: "https://cdn/x.strm", isRemote: true)
        let payload = MediaTechSpecsInspectorPayload(
            id: "ep-strm",
            title: "S01E01 · Pilot",
            versions: [unprobed],
            specsByVersionId: ["strm": unprobed.toTechSpecs()],
            fallbackSpecs: MediaTechSpecs()
        )
        #expect(payload.resolvedSpecs(versionIndex: 0).isEmpty)

        // Multi-version inspector switches cleanly.
        let multiPayload = MediaTechSpecsInspectorPayload(
            id: "ep-multi",
            title: "S01E02",
            versions: [v4k, v1080],
            specsByVersionId: ["v-4k": resolved4k, "v-1080": resolved1080]
        )
        #expect(multiPayload.resolvedSpecs(versionIndex: 0).video?.codec == "hevc")
        #expect(multiPayload.resolvedSpecs(versionIndex: 1).video?.codec == "h264")
        #expect(multiPayload.resolvedSpecs(versionIndex: 99).video?.codec == "h264")

        // Loopback detection helper.
        #expect(MediaDetailTechSpecsHelper.isLoopbackProxyURL("http://127.0.0.1:8080/a.mkv"))
        #expect(MediaDetailTechSpecsHelper.isLoopbackProxyURL("http://localhost:9000/b.mp4"))
        #expect(MediaDetailTechSpecsHelper.isLoopbackProxyURL("http://[::1]:8080/c.mkv"))
        #expect(!MediaDetailTechSpecsHelper.isLoopbackProxyURL("https://cdn.example.com/a.mkv"))
    }
}
