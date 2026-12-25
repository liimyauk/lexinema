import XCTest
import LexinemaCore
import LexinemaDatabase
@testable import LexinemaSources

final class PlexAndServicesTests: XCTestCase {
    // MARK: - Plex Connections

    func testPlexConnectionPlanCodecAndOrdering() {
        let plan = planFromResources(
            ["http://192.168.1.5:32400", "https://relay.plex.tv", "http://192.168.1.5:32400"],
            preferred: "https://relay.plex.tv"
        )
        XCTAssertEqual(plan.candidates, ["http://192.168.1.5:32400", "https://relay.plex.tv"])
        XCTAssertEqual(plan.ordered, ["https://relay.plex.tv", "http://192.168.1.5:32400"])

        let encoded = encodePlexConnections(plan)
        let decoded = decodePlexConnections(encoded)
        XCTAssertEqual(decoded, plan)

        XCTAssertTrue(decodePlexConnections("invalid{").isEmpty)
        XCTAssertTrue(decodePlexConnections(nil).isEmpty)
        XCTAssertEqual(normalizePlexBase("plex.local:32400/"), "http://plex.local:32400")
    }

    // MARK: - Plex PIN Auth & API Client & Source

    func testPlexPinAuthFlowAndResources() async throws {
        let pollCounter = PollCounter()
        let transport = MockHTTPTransport { req in
            switch (req.method, req.url.path) {
            case ("POST", "/api/v2/pins"):
                XCTAssertEqual(req.headers["X-Plex-Product"], "Lexinema")
                return jsonResponse(["id": 77, "code": "ABCD", "authToken": NSNull()])
            case ("GET", "/api/v2/pins/77"):
                let count = await pollCounter.next()
                if count < 2 {
                    return jsonResponse(["id": 77, "code": "ABCD", "authToken": NSNull()])
                }
                return jsonResponse(["id": 77, "code": "ABCD", "authToken": "plex-tok-99"])
            case ("GET", "/api/v2/resources"):
                XCTAssertEqual(req.headers["X-Plex-Token"], "plex-tok-99")
                return jsonResponse([
                    [
                        "name": "Home Plex",
                        "clientIdentifier": "srv-1",
                        "provides": "server",
                        "accessToken": "srv-tok",
                        "connections": [
                            ["uri": "http://10.0.0.50:32400", "local": true, "relay": false, "protocol": "http"],
                            ["uri": "https://home.plex.direct:32400", "local": false, "relay": false, "protocol": "https"],
                        ],
                    ],
                ])
            default:
                return HTTPResponse(statusCode: 404)
            }
        }

        let api = PlexApiClient(transport: transport)
        let pinService = PlexPinAuthService(client: api, pollInterval: 0.001, timeout: 2.0)
        let challenge = try await pinService.begin()
        XCTAssertEqual(challenge.pin.code, "ABCD")
        XCTAssertTrue(challenge.authorizationUrl.contains("https://app.plex.tv/auth#?"))
        XCTAssertTrue(challenge.authorizationUrl.contains("code=ABCD"))

        let authorized = try await pinService.waitForToken()
        XCTAssertTrue(authorized.authorized)
        XCTAssertEqual(authorized.authToken, "plex-tok-99")

        let resources = try await pinService.resources(token: authorized.authToken!)
        XCTAssertEqual(resources.count, 1)
        XCTAssertTrue(resources[0].isServer)
        XCTAssertEqual(resources[0].bestConnection?.uri, "https://home.plex.direct:32400")
    }

    func testPlexSourceCatalogMarkersTimelineAndWebSocket() async throws {
        let transport = MockHTTPTransport { req in
            switch req.url.path {
            case "/identity":
                return jsonResponse(["MediaContainer": ["claimed": true]])
            case "/library/sections":
                return jsonResponse(["MediaContainer": ["Directory": [["key": "1", "title": "Movies", "type": "movie"]]]])
            case "/library/sections/1/all":
                return jsonResponse(["MediaContainer": ["totalSize": 1, "Metadata": [[
                    "ratingKey": "101",
                    "title": "Inception",
                    "type": "movie",
                    "year": 2010,
                    "thumb": "/library/metadata/101/thumb/1",
                    "duration": 8880000,
                    "viewOffset": 60000,
                    "Media": [["Part": [["key": "/library/parts/101/file.mkv"]]]],
                ]]]])
            case "/library/metadata/101":
                return jsonResponse(["MediaContainer": ["Metadata": [[
                    "ratingKey": "101",
                    "title": "Inception",
                    "type": "movie",
                    "Genre": [["tag": "Sci-Fi"]],
                    "Role": [["id": "r1", "tag": "Leonardo", "role": "Cobb"]],
                    "Marker": [["type": "intro", "startTimeOffset": 5000, "endTimeOffset": 65000]],
                ]]]])
            case "/library/metadata/101/children":
                return jsonResponse(["MediaContainer": ["Metadata": [["ratingKey": "201", "title": "S1", "type": "season"]]]])
            case "/library/onDeck":
                return jsonResponse(["MediaContainer": ["Metadata": [["ratingKey": "301", "title": "Ep1", "type": "episode"]]]])
            case "/:/timeline", "/:/scrobble", "/:/unscrobble":
                return HTTPResponse(statusCode: 200)
            default:
                return HTTPResponse(statusCode: 404)
            }
        }

        let mockWS = MockWebSocketTransport()
        let source = PlexSource(
            config: SourceConfig(id: "plex1", kind: .plex, name: "Plex", address: "http://plex.local:32400", extra: ["token": "ptok"]),
            transport: transport,
            webSocketConnector: { _, _ in mockWS }
        )

        let views = try await source.catalogViews()
        XCTAssertEqual(views.first?.name, "Movies")

        let items = try await source.catalogItems(viewId: "1")
        XCTAssertEqual(items.first?.title, "Inception (2010)")
        XCTAssertEqual(items.first?.streamRef, "http://plex.local:32400/library/parts/101/file.mkv?X-Plex-Token=ptok")
        XCTAssertTrue(items.first?.hasResume == true)

        let detail = try await source.itemDetail(itemId: "101")
        XCTAssertEqual(detail?.genres, ["Sci-Fi"])
        XCTAssertEqual(detail?.people.first?.name, "Leonardo")

        let markers = try await source.mediaSegments(itemId: "101")
        XCTAssertEqual(markers.count, 1)
        XCTAssertEqual(markers[0].type, "Intro")
        XCTAssertEqual(markers[0].startMs, 5000)
        XCTAssertEqual(markers[0].endMs, 65000)

        let eps = try await source.catalogEpisodes(parentId: "101")
        XCTAssertEqual(eps.count, 1)
        let onDeck = try await source.nextUpItems()
        XCTAssertEqual(onDeck.first?.id, "301")

        try await source.reportTimeline(itemId: "101", state: "playing", timeMs: 30000, durationMs: 8880000)
        try await source.setPlayed(itemId: "101", played: true)
        try await source.setPlayed(itemId: "101", played: false)

        let maybeWS = try await source.connectWebSocket()
        let ws = try XCTUnwrap(maybeWS)
        XCTAssertEqual(ws.socketUrl.scheme, "ws")
        XCTAssertTrue(ws.socketUrl.path.hasSuffix("/:/websockets/notifications"))
        mockWS.emit("{\"type\":\"playing\"}")
        var iter = ws.notifications.makeAsyncIterator()
        let note = await iter.next()
        XCTAssertEqual(note?.type, "playing")
        await source.close()
    }

    // MARK: - ServerAddressProbe & StaleConnectionRetryHTTPClient

    func testServerAddressProbeAndStaleConnectionRetry() async throws {
        let probeTransport = MockHTTPTransport { req in
            if req.url.host == "dead.local" { throw URLError(.cannotConnectToHost) }
            if req.url.host == "slow.local" { return HTTPResponse(statusCode: 503) }
            return jsonResponse(["ServerName": "OK"])
        }
        let chosen = await probeServerAddresses(
            ["dead.local:8096", "http://slow.local:8096/", "https://alive.local:8920/"],
            transport: probeTransport
        )
        XCTAssertEqual(chosen, "https://alive.local:8920")

        let concurrentChosen = await probeServerAddressesConcurrently(
            ["http://dead.local:8096", "https://alive.local:8920"],
            transport: probeTransport
        )
        XCTAssertEqual(concurrentChosen, "https://alive.local:8920")

        // Stale connection retry rebuilds client and succeeds on second attempt.
        let counter = PollCounter()
        let retry = StaleConnectionRetryHTTPClient(transportFactory: {
            MockHTTPTransport { _ in
                let attempt = await counter.next()
                if attempt == 1 {
                    throw SourceUnreachableError(detail: "Connection reset by peer")
                }
                return HTTPResponse(statusCode: 200, body: Data("ok".utf8))
            }
        }, maxAttempts: 3)
        let res = try await retry.get(URL(string: "http://srv/test")!)
        XCTAssertEqual(res.statusCode, 200)
        let retries = await retry.retryCount
        XCTAssertEqual(retries, 1)

        // MediaServerClients wraps chain with logger.
        let (log, logDir) = try makeTempLog()
        defer { try? FileManager.default.removeItem(at: logDir) }
        let clients = MediaServerClients(log: log)
        let chained = clients.create(
            subsystem: "lexinema.source.jellyfin",
            prefix: "source=7 ",
            transportFactory: { MockHTTPTransport { _ in HTTPResponse(statusCode: 200) } }
        )
        let chainedRes = try await chained.get(URL(string: "http://jf/Users/u1/Views")!)
        XCTAssertEqual(chainedRes.statusCode, 200)
        let logText = readAllLogText(in: logDir)
        XCTAssertTrue(logText.contains("[lexinema.source.jellyfin] source=7 GET Users/u1/Views 200"))
    }

    // MARK: - Registry, Catalog Cache, Favorite, Played, MediaItemActions

    func testRegistryCatalogCacheFavoritePlayedAndActions() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_svc_db_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = try LexinemaDatabase.open(dir.appendingPathComponent("test.sqlite").path)
        defer {
            db.close()
            try? FileManager.default.removeItem(at: dir)
        }

        let sourcesRepo = SourcesRepository(db)
        let sourceRowId = sourcesRepo.insert(SourceRow(type: "emby", name: "Emby"))
        let favRepo = RemoteFavoritesRepository(db)
        let mediaRepo = MediaRepository(db)
        let entryId = mediaRepo.insertEntry(EntryRow(kind: "movie", title: "Matrix"))

        let callState = CallState()
        let transport = MockHTTPTransport { req in
            await callState.increment()
            if req.url.path == "/Users/u1/Views" {
                return jsonResponse(["Items": [["Id": "v1", "Name": "Movies"]]])
            }
            if req.url.path == "/Users/u1/Items" && (req.url.query ?? "").contains("IsFavorite") {
                return jsonResponse(["Items": [["Id": "item-1", "Name": "M1", "Type": "Movie"]]])
            }
            if req.url.path == "/Users/u1/FavoriteItems/item-2" {
                let shouldFail = await callState.failNextFavorite
                return HTTPResponse(statusCode: shouldFail ? 500 : 204)
            }
            if req.url.path == "/Users/u1/PlayedItems/item-1" {
                return HTTPResponse(statusCode: 204)
            }
            if req.url.path == "/Users/u1/Items/item-1/HideFromResume" {
                return HTTPResponse(statusCode: 204)
            }
            return HTTPResponse(statusCode: 404)
        }

        let emby = JellyfinEmbySource(
            config: SourceConfig(id: "e1", kind: .emby, name: "E1", address: "http://e1", extra: ["accessToken": "t", "userId": "u1"]),
            transport: transport
        )

        // Registry
        let registry = MediaServerRegistry()
        await registry.register(sourceId: "e1", source: emby)
        let isLoggedIn = await registry.isLoggedIn(sourceId: "e1")
        XCTAssertTrue(isLoggedIn)
        let hasAuth = await registry.auth(for: "e1") != nil
        XCTAssertTrue(hasAuth)
        await registry.remove(sourceId: "e1")
        let removedIds = await registry.sourceIds
        XCTAssertTrue(removedIds.isEmpty)

        // Catalog cache TTL + invalidate
        let fakeClock = FakeClock(Date(timeIntervalSince1970: 1_000))
        let catalog = RemoteMediaCatalogService(freshness: 300, clock: { fakeClock.now })
        _ = try await catalog.views(for: emby)
        let afterFirst = await callState.count
        _ = try await catalog.views(for: emby) // cache hit
        let afterSecond = await callState.count
        XCTAssertEqual(afterSecond, afterFirst)

        fakeClock.advance(301) // expired
        _ = try await catalog.views(for: emby)
        let afterExpire = await callState.count
        XCTAssertEqual(afterExpire, afterFirst + 1)

        await catalog.invalidate("e1")
        _ = try await catalog.views(for: emby)
        let afterInvalidate = await callState.count
        XCTAssertEqual(afterInvalidate, afterExpire + 1)

        // FavoriteService reconcile
        let favService = FavoriteService(repository: favRepo)
        let favItems = try await favService.refresh(source: emby, sourceRowId: sourceRowId)
        XCTAssertEqual(favItems.map(\.id), ["item-1"])
        XCTAssertTrue(favService.isFavorite(sourceRowId: sourceRowId, itemId: "item-1"))

        // PlayedService forward-only merge
        let playedService = PlayedService(media: mediaRepo)
        playedService.mergeProgress(entryId: entryId, positionMs: 5000)
        playedService.mergeProgress(entryId: entryId, positionMs: 3000) // must not go backwards
        XCTAssertEqual(playedService.resumePositionMs(entryId: entryId), 5000)
        try await playedService.setPlayed(source: emby, itemId: "item-1", played: true, entryId: entryId)
        XCTAssertTrue(playedService.isPlayed(entryId: entryId))

        // MediaItemActions: server failure must NOT mutate local DB.
        let actions = MediaItemActions(favorites: favRepo, media: mediaRepo)
        await callState.setFailNextFavorite(true)
        do {
            try await actions.toggleFavorite(source: emby, sourceRowId: sourceRowId, itemId: "item-2", favorite: true)
            XCTFail("Expected server failure")
        } catch {}
        XCTAssertFalse(favRepo.contains(sourceRowId, "item-2"))

        await callState.setFailNextFavorite(false)
        try await actions.toggleFavorite(source: emby, sourceRowId: sourceRowId, itemId: "item-2", favorite: true)
        XCTAssertTrue(favRepo.contains(sourceRowId, "item-2"))

        mediaRepo.recordPosition(entryId, 12_000)
        try await actions.removeFromContinueWatching(source: emby, itemId: "item-1", entryId: entryId)
        XCTAssertEqual(mediaRepo.userData(entryId).positionMs, 0)
    }
}

private actor PollCounter {
    private var value = 0
    func next() -> Int {
        value += 1
        return value
    }
}

private actor CallState {
    private(set) var count = 0
    private(set) var failNextFavorite = false
    func increment() { count += 1 }
    func setFailNextFavorite(_ fail: Bool) { failNextFavorite = fail }
}

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date
    init(_ now: Date) { self._now = now }
    var now: Date { lock.withLock { _now } }
    func advance(_ seconds: TimeInterval) { lock.withLock { _now = _now.addingTimeInterval(seconds) } }
}
