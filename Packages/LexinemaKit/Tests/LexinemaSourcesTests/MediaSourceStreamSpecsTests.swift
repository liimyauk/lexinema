import XCTest
@testable import LexinemaSources
import LexinemaCore

final class MediaSourceStreamSpecsTests: XCTestCase {
    // MARK: - Emby / Jellyfin Full Stream Parsing & Zero PlaybackInfo

    func testJellyfinItemDetailAndEpisodesParseAllStreamsWithoutPlaybackInfo() async throws {
        let requestedPaths = PathRecorder()

        let richMediaSource: [String: Any] = [
            "Id": "ms-4k",
            "Name": "4K DV Remux",
            "Path": "https://user:pass@cdn.example.com/movies/dune.mkv?api_key=secret&X-Emby-Token=tok&sig=abc&dl=1",
            "Protocol": "Http",
            "IsRemote": true,
            "Container": "mkv",
            "Size": 42_000_000_000,
            "Bitrate": 58_000_000,
            "MediaStreams": [
                // Non-default video appears first to verify IsDefault priority.
                [
                    "Type": "Video",
                    "Codec": "h264",
                    "Width": 1920,
                    "Height": 1080,
                    "IsDefault": false,
                ],
                [
                    "Type": "Video",
                    "Codec": "hevc",
                    "Profile": "Main 10",
                    "Width": 3840,
                    "Height": 2160,
                    "BitDepth": 10,
                    "AverageFrameRate": 23.976,
                    "RealFrameRate": 24.0,
                    "BitRate": 50_000_000,
                    "VideoRange": "HDR",
                    "VideoRangeType": "DOVIWithHDR10",
                    "ColorPrimaries": "bt2020",
                    "ColorTransfer": "smpte2084",
                    "ColorSpace": "bt2020nc",
                    "DisplayTitle": "4K HEVC Dolby Vision",
                    "IsDefault": true,
                ],
                [
                    "Type": "Audio",
                    "Codec": "truehd",
                    "Profile": "Dolby TrueHD + Dolby Atmos",
                    "Channels": 8,
                    "ChannelLayout": "7.1",
                    "Language": "eng",
                    "SampleRate": 48_000,
                    "BitRate": 4_200_000,
                    "IsDefault": true,
                    "Title": "Main Atmos",
                    "DisplayTitle": "English TrueHD 7.1 Atmos",
                ],
                [
                    "Type": "Audio",
                    "Codec": "ac3",
                    "Channels": 6,
                    "ChannelLayout": "5.1",
                    "Language": "chi",
                    "SampleRate": 48_000,
                    "BitRate": 640_000,
                    "IsDefault": false,
                    "Title": "Mandarin Dub",
                ],
                [
                    "Type": "Subtitle",
                    "Codec": "pgssub",
                    "Language": "eng",
                    "IsExternal": false,
                    "IsDefault": false,
                    "IsForced": true,
                    "Title": "Forced",
                ],
                [
                    "Type": "Subtitle",
                    "Codec": "ass",
                    "Language": "chi",
                    "IsExternal": true,
                    "IsDefault": true,
                    "IsForced": false,
                    "Title": "简体中文",
                    "DisplayTitle": "Chinese ASS",
                ],
            ],
        ]

        let strmSource: [String: Any] = [
            "Id": "ms-strm",
            "Name": "STRM Unprobed",
            "Path": "https://alist.example.com/d/movie.mkv?sign=secret123",
            "Protocol": "Http",
            "IsRemote": true,
            "MediaStreams": [],
        ]

        let detailPayload: [String: Any] = [
            "Id": "m1",
            "Name": "Dune",
            "Type": "Movie",
            "MediaSources": [richMediaSource, strmSource],
        ]

        let episodesPayload: [String: Any] = [
            "Items": [
                [
                    "Id": "ep1",
                    "Name": "Pilot",
                    "Type": "Episode",
                    "ParentIndexNumber": 1,
                    "IndexNumber": 1,
                    "MediaSources": [strmSource],
                ]
            ],
            "TotalRecordCount": 1,
        ]

        let detailResponse = jsonResponse(detailPayload)
        let episodesResponse = jsonResponse(episodesPayload)
        let transport = MockHTTPTransport { req in
            requestedPaths.record(req.url.path)
            if req.url.path == "/Users/u1/Items/m1" {
                return detailResponse
            }
            if req.url.path == "/Users/u1/Items" {
                return episodesResponse
            }
            return HTTPResponse(statusCode: 404)
        }

        let source = JellyfinEmbySource(
            config: SourceConfig(
                id: "emby1",
                kind: .emby,
                name: "Emby",
                address: "http://emby.local:8096",
                extra: ["accessToken": "tok", "userId": "u1", "userName": "Alice"]
            ),
            transport: transport
        )

        let detail = try await source.itemDetail(itemId: "m1")
        let versions = try XCTUnwrap(detail?.item.mediaVersions)
        XCTAssertEqual(versions.count, 2)

        let v0 = versions[0]
        XCTAssertTrue(v0.isRemote)
        // remoteDirectUrl / streamRef must NOT be broken by filePath sanitization.
        XCTAssertEqual(v0.streamRef, "https://user:pass@cdn.example.com/movies/dune.mkv?api_key=secret&X-Emby-Token=tok&sig=abc&dl=1")
        // Exposed filePath MUST be sanitized.
        XCTAssertEqual(v0.filePath, "https://cdn.example.com/movies/dune.mkv?dl=1")
        XCTAssertEqual(v0.width, 3840)
        XCTAssertEqual(v0.height, 2160)
        XCTAssertEqual(v0.videoCodec, "hevc")
        XCTAssertEqual(v0.videoStream?.profile, "Main 10")
        XCTAssertEqual(v0.videoStream?.bitDepth, 10)
        XCTAssertEqual(v0.videoStream?.videoRangeType, "DOVIWithHDR10")
        XCTAssertEqual(v0.videoStream?.colorPrimaries, "bt2020")
        XCTAssertEqual(v0.videoStream?.colorTransfer, "smpte2084")
        XCTAssertEqual(v0.audioStreams.count, 2)
        XCTAssertEqual(v0.audioStreams[0].codec, "truehd")
        XCTAssertTrue(v0.audioStreams[0].isDefault)
        XCTAssertEqual(v0.audioStreams[1].language, "chi")
        XCTAssertEqual(v0.subtitleStreams.count, 2)
        XCTAssertTrue(v0.subtitleStreams[0].isForced)
        XCTAssertTrue(v0.subtitleStreams[1].isExternal)
        XCTAssertTrue(v0.subtitleStreams[1].isDefault)

        let specs = v0.toTechSpecs()
        XCTAssertEqual(specs.heroBadges, ["4K", "DV", "HEVC", "Atmos", "MKV", "39.1 GB"])

        // Unprobed .strm returns cleanly with empty streams and no fake values.
        let v1 = versions[1]
        XCTAssertNil(v1.videoStream)
        XCTAssertTrue(v1.audioStreams.isEmpty)
        XCTAssertTrue(v1.subtitleStreams.isEmpty)
        XCTAssertEqual(v1.filePath, "https://alist.example.com/d/movie.mkv")

        // Episodes fetch also avoids PlaybackInfo.
        let episodes = try await source.catalogEpisodes(parentId: "series1", recursive: true)
        XCTAssertEqual(episodes.count, 1)
        XCTAssertTrue(episodes[0].mediaVersions.first?.audioStreams.isEmpty == true)

        // P1 red line: zero PlaybackInfo calls.
        let paths = requestedPaths.all()
        XCTAssertFalse(paths.contains(where: { $0.lowercased().contains("playbackinfo") }))
    }

    // MARK: - Plex Multi-Version Media / Part / Stream Parsing

    func testPlexMultiVersionMediaPartStreamParsing() async throws {
        let payload: [String: Any] = [
            "MediaContainer": [
                "Metadata": [
                    [
                        "ratingKey": "555",
                        "title": "Interstellar",
                        "type": "movie",
                        "year": 2014,
                        "Media": [
                            [
                                "id": "mv-4k",
                                "container": "mkv",
                                "bitrate": 45_000, // kbps
                                "width": 3840,
                                "height": 2160,
                                "videoCodec": "hevc",
                                "Part": [
                                    [
                                        "id": "p1",
                                        "key": "/library/parts/1/file.mkv",
                                        "size": 30_000_000_000,
                                        "file": "https://u:p@plex-remote.example.com/Interstellar.mkv?X-Plex-Token=ptok&token=secret",
                                        "Stream": [
                                            [
                                                "streamType": 1,
                                                "codec": "hevc",
                                                "profile": "main 10",
                                                "width": 3840,
                                                "height": 2160,
                                                "bitDepth": 10,
                                                "frameRate": 23.976,
                                                "bitrate": 40_000,
                                                "DOVIPresent": true,
                                                "colorTrc": "smpte2084",
                                                "colorPrimaries": "bt2020",
                                                "colorSpace": "bt2020nc",
                                                "selected": true,
                                            ],
                                            [
                                                "streamType": 2,
                                                "codec": "truehd",
                                                "profile": "Dolby Atmos",
                                                "channels": 8,
                                                "audioChannelLayout": "7.1",
                                                "languageCode": "eng",
                                                "samplingRate": 48_000,
                                                "bitrate": 4_000,
                                                "selected": true,
                                                "displayTitle": "English TrueHD 7.1 Atmos",
                                            ],
                                            [
                                                "streamType": 3,
                                                "codec": "srt",
                                                "languageCode": "zho",
                                                "key": "/library/streams/99",
                                                "forced": 1,
                                                "default": true,
                                                "title": "CHS Forced",
                                            ],
                                        ],
                                    ]
                                ],
                            ],
                            [
                                "id": "mv-1080",
                                "container": "mp4",
                                "bitrate": 8_000,
                                "width": 1920,
                                "height": 1080,
                                "videoCodec": "h264",
                                "Part": [
                                    [
                                        "id": "p2",
                                        "key": "/library/parts/2/file.mp4",
                                        "size": 4_000_000_000,
                                        "file": "/media/Interstellar-1080p.mp4",
                                        "Stream": [],
                                    ]
                                ],
                            ],
                        ],
                    ]
                ]
            ]
        ]

        let payloadResponse = jsonResponse(payload)
        let transport = MockHTTPTransport { req in
            switch req.url.path {
            case "/identity":
                return jsonResponse(["MediaContainer": ["machineIdentifier": "plex-id"]])
            case "/library/metadata/555":
                return payloadResponse
            default:
                return HTTPResponse(statusCode: 404)
            }
        }

        let source = PlexSource(
            config: SourceConfig(
                id: "plex1",
                kind: .plex,
                name: "Plex",
                address: "http://plex.local:32400",
                extra: ["token": "ptok"]
            ),
            transport: transport
        )

        let detail = try await source.itemDetail(itemId: "555")
        let item = try XCTUnwrap(detail?.item)
        // Primary partKey behavior preserved.
        XCTAssertEqual(item.streamRef, "http://plex.local:32400/library/parts/1/file.mkv?X-Plex-Token=ptok")
        XCTAssertEqual(item.mediaVersions.count, 2)

        let v0 = item.mediaVersions[0]
        XCTAssertEqual(v0.id, "mv-4k")
        XCTAssertEqual(v0.container, "mkv")
        XCTAssertEqual(v0.bitrate, 45_000_000)
        XCTAssertEqual(v0.sizeBytes, 30_000_000_000)
        XCTAssertEqual(v0.filePath, "https://plex-remote.example.com/Interstellar.mkv")
        XCTAssertEqual(v0.videoStream?.videoRangeType, "DOVIWithHDR10")
        XCTAssertEqual(v0.videoStream?.bitDepth, 10)
        XCTAssertEqual(v0.videoStream?.bitrate, 40_000_000)
        XCTAssertEqual(v0.audioStreams.count, 1)
        XCTAssertEqual(v0.audioStreams[0].codec, "truehd")
        XCTAssertEqual(v0.audioStreams[0].bitrate, 4_000_000)
        XCTAssertTrue(v0.audioStreams[0].isDefault)
        XCTAssertEqual(v0.subtitleStreams.count, 1)
        XCTAssertTrue(v0.subtitleStreams[0].isExternal)
        XCTAssertTrue(v0.subtitleStreams[0].isForced)
        XCTAssertTrue(v0.subtitleStreams[0].isDefault)

        let v1 = item.mediaVersions[1]
        XCTAssertEqual(v1.id, "mv-1080")
        XCTAssertEqual(v1.streamRef, "http://plex.local:32400/library/parts/2/file.mp4?X-Plex-Token=ptok")
        XCTAssertEqual(v1.container, "mp4")
        XCTAssertEqual(v1.width, 1920)
        XCTAssertEqual(v1.height, 1080)
        XCTAssertEqual(v1.videoCodec, "h264")
        XCTAssertEqual(v1.filePath, "/media/Interstellar-1080p.mp4")
        XCTAssertEqual(v1.toTechSpecs().compactEpisodeLine, "1080p · H.264 · 3.7 GB")
    }
}

private final class PathRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []

    func record(_ path: String) {
        lock.lock()
        paths.append(path)
        lock.unlock()
    }

    func all() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }
}
