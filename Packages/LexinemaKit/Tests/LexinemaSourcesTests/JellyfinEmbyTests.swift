import XCTest
import LexinemaCore
@testable import LexinemaSources

final class JellyfinEmbyTests: XCTestCase {
    func testAuthenticateHeadersAnd401AuthException() async throws {
        let transport = MockHTTPTransport { req in
            let auth = req.headers["X-Emby-Authorization"] ?? ""
            XCTAssertTrue(auth.contains("MediaBrowser Client=\"Lexinema\""))
            XCTAssertTrue(auth.contains("DeviceId=\"lexinema\""))
            XCTAssertEqual(req.headers["X-Emby-Client"], "Lexinema") // isEmby = true
            let body = try? JSONSerialization.jsonObject(with: req.body ?? Data()) as? [String: Any]
            if body?["Pw"] as? String == "wrong" {
                return HTTPResponse(statusCode: 401)
            }
            return jsonResponse([
                "AccessToken": "tok-123",
                "User": ["Id": "u1", "Name": "Alice", "Policy": ["IsAdministrator": true]],
            ])
        }

        let gw = JellyfinApiGateway(baseUrl: "http://emby.local:8096/", sourceId: "0", transport: transport, isEmby: true)
        do {
            try await gw.authenticate(username: "alice", password: "wrong")
            XCTFail("Expected JellyfinAuthException")
        } catch let err as JellyfinAuthException {
            XCTAssertEqual(err.statusCode, 401)
            XCTAssertFalse(err.expired)
        }

        let session = try await gw.authenticate(username: "alice", password: "ok")
        XCTAssertEqual(session.accessToken, "tok-123")
        XCTAssertEqual(session.userId, "u1")
        XCTAssertEqual(session.userName, "Alice")
        XCTAssertTrue(session.isAdministrator)

        let meHeaders = await gw.authHeaders()
        XCTAssertEqual(meHeaders["X-Emby-Token"], "tok-123")
        XCTAssertTrue(meHeaders["X-Emby-Authorization"]!.contains("Token=\"tok-123\""))
    }

    func testViewsItemsLatestResumeNextUpFiltersAndFallbacks() async throws {
        let transport = MockHTTPTransport { req in
            let path = req.url.path
            let q = req.url.query ?? ""
            switch path {
            case "/Users/u1/Views":
                return HTTPResponse(statusCode: 404)
            case "/UserViews":
                return jsonResponse([
                    "Items": [
                        ["Id": "v1", "Name": "Movies", "CollectionType": "movies", "ImageTags": ["Primary": "pt1"], "ChildCount": 42],
                    ],
                ])
            case "/Users/u1/Items":
                if q.contains("Filters=IsFavorite") {
                    return jsonResponse(["Items": [["Id": "fav1", "Name": "Fav Movie", "Type": "Movie", "UserData": ["IsFavorite": true]]]])
                }
                if q.contains("SearchTerm=Dune") {
                    return jsonResponse(["Items": [["Id": "dune", "Name": "Dune", "Type": "Movie"]]])
                }
                return jsonResponse([
                    "TotalRecordCount": 2,
                    "Items": [
                        [
                            "Id": "m1",
                            "Name": "Blade Runner",
                            "Type": "Movie",
                            "ProductionYear": 1982,
                            "CommunityRating": 8.1,
                            "OfficialRating": "R",
                            "Genres": ["Sci-Fi"],
                            "ImageTags": ["Primary": "p1", "Logo": "l1"],
                            "BackdropImageTags": ["b1"],
                            "UserData": ["Played": false, "IsFavorite": true, "PlaybackPositionTicks": 5_000_000],
                            "MediaSources": [
                                [
                                    "Id": "ms-4k",
                                    "Name": "4K HDR",
                                    "Container": "mkv",
                                    "Size": 50_000_000,
                                    "Bitrate": 25_000_000,
                                    "MediaStreams": [["Type": "Video", "Codec": "hevc", "Width": 3840, "Height": 2160]],
                                ],
                                [
                                    "Id": "ms-strm",
                                    "Name": "Cloud STRM",
                                    "Path": "https://cdn.example.com/movie.m3u8",
                                    "Protocol": "Http",
                                    "IsRemote": true,
                                ],
                            ],
                        ],
                    ],
                ])
            case "/Users/u1/Items/Latest":
                // Bare array format returned by real Emby/Jellyfin servers.
                return jsonResponse([["Id": "lat1", "Name": "New Film", "Type": "Movie"]])
            case "/Users/u1/Items/Resume":
                XCTAssertTrue(q.contains("MediaTypes=Video"))
                return HTTPResponse(statusCode: 404)
            case "/UserItems/Resume":
                return jsonResponse(["Items": [["Id": "r1", "Name": "Resumed", "Type": "Episode", "SeriesId": "s1"]]])
            case "/Shows/NextUp":
                XCTAssertTrue(q.contains("EnableResumable=false"))
                return jsonResponse(["Items": [
                    ["Id": "ep-dup", "Name": "Dup", "Type": "Episode", "SeriesId": "s1"],
                    ["Id": "ep-ok", "Name": "Next", "Type": "Episode", "SeriesId": "s2"],
                ]])
            case "/Items/Filters":
                return jsonResponse(["Genres": ["Sci-Fi", "Drama"], "Years": [2024, 1982], "OfficialRatings": ["PG-13", "R"]])
            case "/Users/u1/Items/m1":
                if q.contains("Fields=MediaStreams") {
                    return jsonResponse([
                        "MediaSources": [
                            [
                                "Id": "ms1",
                                "MediaStreams": [
                                    ["Type": "Subtitle", "IsExternal": true, "Index": 3, "Language": "zh", "DisplayTitle": "Chinese", "DeliveryUrl": "/Videos/m1/ms1/Subtitles/3/Stream.srt"],
                                ],
                            ],
                        ],
                    ])
                }
                return jsonResponse([
                    "Id": "m1",
                    "Name": "Blade Runner",
                    "Type": "Movie",
                    "Genres": ["Sci-Fi"],
                    "BackdropImageTags": ["b1"],
                    "CommunityRating": 8.1,
                    "OfficialRating": "R",
                    "People": [["Id": "p1", "Name": "Ridley Scott", "Type": "Director", "PrimaryImageTag": "pt"]],
                ])
            case "/Items/m1/Similar":
                return jsonResponse(["Items": [["Id": "sim1", "Name": "Alien", "Type": "Movie"]]])
            case "/Users/u1/FavoriteItems/m1":
                return HTTPResponse(statusCode: 404)
            case "/UserFavoriteItems/m1":
                return HTTPResponse(statusCode: 204)
            case "/Users/u1/PlayedItems/m1":
                return HTTPResponse(statusCode: 204)
            case "/Users/u1/Items/m1/HideFromResume":
                return HTTPResponse(statusCode: 404)
            case "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped":
                return HTTPResponse(statusCode: 204)
            default:
                return HTTPResponse(statusCode: 404)
            }
        }

        let source = JellyfinEmbySource(
            config: SourceConfig(
                id: "10",
                kind: .emby,
                name: "Emby",
                address: "http://emby.local:8096",
                extra: ["accessToken": "tok", "userId": "u1", "userName": "Alice"]
            ),
            transport: transport
        )

        let views = try await source.catalogViews()
        XCTAssertEqual(views.count, 1)
        XCTAssertEqual(views[0].id, "v1")
        XCTAssertEqual(views[0].childCount, 42)

        let items = try await source.catalogItems(viewId: "v1")
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].mediaVersions.count, 2)
        XCTAssertEqual(items[0].primaryQualityBadge, "4K")
        XCTAssertEqual(items[0].mediaVersions[1].streamRef, "https://cdn.example.com/movie.m3u8")
        XCTAssertTrue(items[0].mediaVersions[1].isRemote)
        XCTAssertTrue(items[0].hasResume)

        let latest = try await source.latestItems()
        XCTAssertEqual(latest.first?.id, "lat1")

        let resume = try await source.resumeItems()
        let nextUp = try await source.nextUpItems()
        let deduped = JellyfinEmbySource.deduplicateNextUp(resume: resume, nextUp: nextUp)
        XCTAssertEqual(deduped.map(\.id), ["ep-ok"])

        let filters = try await source.filters()
        XCTAssertEqual(filters.genres, ["Sci-Fi", "Drama"])
        XCTAssertEqual(filters.years, [2024, 1982])

        let detail = try await source.itemDetail(itemId: "m1")
        XCTAssertEqual(detail?.people.first?.name, "Ridley Scott")
        XCTAssertEqual(detail?.backdropUrls.count, 1)

        let similar = try await source.similarItems(itemId: "m1")
        XCTAssertEqual(similar.first?.title, "Alien")

        let subs = try await source.gateway.externalSubtitleStreams(itemId: "m1")
        XCTAssertEqual(subs.count, 1)
        let subUrl = await source.gateway.deliveryUrl(for: subs[0])
        XCTAssertTrue(subUrl.contains("api_key=tok"))

        try await source.setFavorite(itemId: "m1", favorite: true)
        try await source.setPlayed(itemId: "m1", played: true)
        try await source.hideFromResume(itemId: "m1")
        try await source.reportStart(itemId: "m1", positionTicks: 0, playSessionId: "ps1")
        try await source.reportProgress(itemId: "m1", positionTicks: 1000, durationTicks: 5000, isPaused: false, playSessionId: "ps1")
        try await source.reportStopped(itemId: "m1", positionTicks: 2000, playSessionId: "ps1")
    }

    func testMediaSegmentsAllThreeChannelsAndLookupKeys() async throws {
        // Channel 1: Jellyfin official MediaSegments
        let officialTransport = MockHTTPTransport { req in
            if req.url.path == "/MediaSegments/ep1" {
                return jsonResponse([
                    "items": [
                        ["Type": "Intro", "StartPositionTicks": 100_000_000, "EndPositionTicks": 950_000_000],
                    ],
                ])
            }
            if req.url.path == "/Users/u1/Items/ep1" {
                return jsonResponse([
                    "ProviderIds": ["Imdb": "tt1234567", "Tmdb": "99", "Tvdb": "77"],
                    "RunTimeTicks": 27_000_000_000,
                ])
            }
            return HTTPResponse(statusCode: 404)
        }
        let gw1 = JellyfinApiGateway(baseUrl: "http://jf", sourceId: "1", transport: officialTransport)
        await gw1.setSession(JellyfinSession(accessToken: "t", userId: "u1", userName: "u"))
        let p1 = MediaSegmentsProvider(gateway: gw1)
        let seg1 = await p1.fetch(itemId: "ep1")
        XCTAssertEqual(seg1.count, 1)
        XCTAssertEqual(seg1[0].type, "Intro")
        XCTAssertEqual(seg1[0].startMs, 10_000)
        XCTAssertEqual(seg1[0].endMs, 95_000)
        let keys = await p1.lookupKeys(itemId: "ep1")
        XCTAssertEqual(keys?.imdbId, "tt1234567")
        XCTAssertEqual(keys?.tmdbId, 99)
        XCTAssertEqual(keys?.durationMs, 2_700_000)

        // Channel 2: IntroSkipper plugin
        let pluginTransport = MockHTTPTransport { req in
            if req.url.path == "/Episode/ep2/Segments" {
                return jsonResponse([
                    ["Type": "Introduction", "Start": 5.5, "End": 90.0, "Suppressed": false],
                    ["Type": "Credits", "Start": 100.0, "End": 120.0, "Suppressed": true],
                ])
            }
            return HTTPResponse(statusCode: 404)
        }
        let gw2 = JellyfinApiGateway(baseUrl: "http://jf", sourceId: "2", transport: pluginTransport)
        await gw2.setSession(JellyfinSession(accessToken: "t", userId: "u1", userName: "u"))
        let seg2 = await MediaSegmentsProvider(gateway: gw2).fetch(itemId: "ep2")
        XCTAssertEqual(seg2.count, 1)
        XCTAssertEqual(seg2[0].type, "Intro")
        XCTAssertEqual(seg2[0].startMs, 5_500)
        XCTAssertEqual(seg2[0].endMs, 90_000)

        // Channel 3: Emby chapter markers
        let chapterTransport = MockHTTPTransport { req in
            if req.url.path == "/Users/u1/Items/ep3" {
                return jsonResponse([
                    "Chapters": [
                        ["Name": "Intro", "StartPositionTicks": 10_000_000],
                        ["Name": "Intro End", "StartPositionTicks": 600_000_000],
                    ],
                ])
            }
            return HTTPResponse(statusCode: 404)
        }
        let gw3 = JellyfinApiGateway(baseUrl: "http://emby", sourceId: "3", transport: chapterTransport)
        await gw3.setSession(JellyfinSession(accessToken: "t", userId: "u1", userName: "u"))
        let seg3 = await MediaSegmentsProvider(gateway: gw3).fetch(itemId: "ep3")
        XCTAssertEqual(seg3.count, 1)
        XCTAssertEqual(seg3[0].type, "Intro")
        XCTAssertEqual(seg3[0].startMs, 1_000)
        XCTAssertEqual(seg3[0].endMs, 60_000)
    }

    func testEmbyVsJellyfinLogSubsystemIsolation() async throws {
        let (log, logDir) = try makeTempLog()
        defer { try? FileManager.default.removeItem(at: logDir) }

        let mockWS = MockWebSocketTransport()
        let embySource = JellyfinEmbySource(
            config: SourceConfig(id: "0", kind: .emby, name: "E", address: "http://emby", username: "u", password: "bad"),
            transport: MockHTTPTransport { _ in HTTPResponse(statusCode: 401) },
            log: log
        )
        let jfSource = JellyfinEmbySource(
            config: SourceConfig(id: "1", kind: .jellyfin, name: "JF", address: "http://jf", extra: ["accessToken": "t", "userId": "u"]),
            transport: MockHTTPTransport { _ in jsonResponse(["Items": []]) },
            log: log,
            webSocketConnector: { _, _ in mockWS }
        )

        XCTAssertEqual(embySource.subsystem, "lexinema.source.emby")
        XCTAssertEqual(jfSource.subsystem, "lexinema.source.jellyfin")

        _ = try? await embySource.ensureLogin()
        let ws = try await jfSource.connectWebSocket()
        XCTAssertEqual(ws.socketUrl.absoluteString, "ws://jf/socket?api_key=t&deviceId=lexinema")
        mockWS.emit("{\"MessageType\":\"ForceKeepAlive\"}")
        mockWS.emit("{\"MessageType\":\"UserDataChanged\",\"Data\":{}}")
        mockWS.emit("not valid json")

        var received: [String] = []
        var iterator = ws.messages.makeAsyncIterator()
        if let m1 = await iterator.next() { received.append(m1.type) }
        if let m2 = await iterator.next() { received.append(m2.type) }
        XCTAssertEqual(received, ["ForceKeepAlive", "UserDataChanged"])
        XCTAssertTrue(mockWS.sentMessages.contains("{\"MessageType\":\"KeepAlive\"}"))

        await jfSource.disconnectWebSocket()
        let text = readAllLogText(in: logDir)
        XCTAssertTrue(text.contains("[lexinema.source.jellyfin] source=1 WebSocket connected"))
        XCTAssertTrue(text.contains("[lexinema.source.jellyfin] source=1 WebSocket invalid JSON frame"))
    }
}
