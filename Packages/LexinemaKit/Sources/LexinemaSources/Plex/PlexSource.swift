import Foundation
import LexinemaCore

/// Plex `MediaSource` supporting multi-connection probing, PIN auth, media markers,
/// library browsing, timeline reporting, and WebSocket notifications.
public actor PlexSource: MediaSource {
    public nonisolated let config: SourceConfig
    public nonisolated let log: AppLog?
    public nonisolated let api: PlexApiClient
    private let webSocketConnector: WebSocketTransportFactory?

    private var token: String
    private var resolvedServerBase: String?
    private var connectionsJson: String?
    private var socket: PlexWebSocketService?

    public init(
        config: SourceConfig,
        transport: (any HTTPTransport)? = nil,
        log: AppLog? = nil,
        webSocketConnector: WebSocketTransportFactory? = nil,
        tokenOverride: String? = nil,
        accountTokenResolver: ((String) -> String?)? = nil
    ) {
        self.config = config
        self.log = log
        self.webSocketConnector = webSocketConnector
        self.api = PlexApiClient(transport: transport, log: log, sourceId: config.id)
        self.connectionsJson = config.extra["connectionsJson"]

        var resolvedToken = tokenOverride
            ?? ((config.extra["token"]?.isEmpty == false) ? config.extra["token"]! : config.password)
        if resolvedToken.isEmpty, let accountRef = config.extra["accountRef"], !accountRef.isEmpty {
            resolvedToken = accountTokenResolver?(accountRef) ?? ""
        }
        self.token = resolvedToken
    }

    public var currentToken: String { token }
    public var hasToken: Bool { !token.isEmpty }
    public var latestConnectionsJson: String? { connectionsJson }

    public func applyToken(_ value: String) {
        token = value
        resolvedServerBase = nil
    }

    public func pinAuth() -> PlexPinAuthService {
        PlexPinAuthService(client: api)
    }

    /// Resolves a reachable server URL following priority:
    /// preferred → manual address → stored candidates → `/resources` discovery.
    public func serverBase() async throws -> String? {
        if let resolvedServerBase { return resolvedServerBase }
        guard !token.isEmpty else { return nil }

        let plan = decodePlexConnections(connectionsJson)
        let manual = config.address.trimmingCharacters(in: .whitespacesAndNewlines)
        var stored: [String] = []
        if !manual.isEmpty { stored.append(manual) }
        for candidate in plan.ordered where !stored.contains(candidate) {
            stored.append(candidate)
        }
        let transport = await api.currentTransport()
        if !stored.isEmpty {
            if let alive = await probePlexAddressesConcurrently(stored, transport: transport, token: token) {
                resolvedServerBase = alive
                return alive
            }
            throw SourceUnreachableError(detail: S.serverUnreachableAll)
        }

        let resources = try await api.resources(token: token)
        for server in resources where server.isServer {
            let fresh = planFromResources(server.connections.map(\.uri), preferred: plan.preferred)
            if fresh.candidates.isEmpty { continue }
            if let alive = await probePlexAddressesConcurrently(fresh.ordered, transport: transport, token: token) {
                if let serverToken = server.accessToken, !serverToken.isEmpty {
                    token = serverToken
                }
                connectionsJson = encodePlexConnections(fresh)
                resolvedServerBase = alive
                return alive
            }
        }
        return nil
    }

    // MARK: - MediaSource

    public func list(_ path: String) async throws -> [RemoteEntry] { [] }

    public func openEntry(_ entry: RemoteEntry) async throws -> StreamTarget {
        StreamTarget(url: entry.path)
    }

    public func catalogViews() async throws -> [CatalogView] {
        guard let server = try await serverBase() else {
            throw PlexApiException(method: "GET", path: "/library/sections", statusCode: 0, body: "Missing Plex server base or token")
        }
        let sections = try await api.librarySections(serverBase: server, token: token)
        return sections.map { CatalogView(id: $0.key, name: $0.title, collectionType: $0.type) }
    }

    public func catalogItems(viewId: String) async throws -> [CatalogItem] {
        guard let server = try await serverBase() else {
            throw PlexApiException(method: "GET", path: "/library/sections/\(viewId)/all", statusCode: 0, body: "Missing Plex server base or token")
        }
        let (items, _) = try await api.sectionItems(serverBase: server, token: token, key: viewId)
        return items.map { mapItem($0, server: server) }
    }

    public func catalogEpisodes(parentId: String, recursive: Bool = false) async throws -> [CatalogItem] {
        guard let server = try await serverBase() else { return [] }
        let items = recursive
            ? try await api.allLeaves(serverBase: server, token: token, ratingKey: parentId)
            : try await api.children(serverBase: server, token: token, ratingKey: parentId)
        return items.map { mapItem($0, server: server) }
    }

    public func itemDetail(itemId: String) async throws -> CatalogItemDetail? {
        guard let server = try await serverBase(),
              let item = try await api.itemMetadata(serverBase: server, token: token, ratingKey: itemId, includeMarkers: true) else {
            return nil
        }
        let people = item.roles.map { role in
            CatalogPerson(
                id: role.id,
                name: role.tag,
                type: "Actor",
                role: role.role,
                imageUrl: api.imageUrl(serverBase: server, path: role.thumb, token: token)
            )
        }
        return CatalogItemDetail(
            item: mapItem(item, server: server),
            people: people,
            genres: item.genres,
            backdropUrls: api.imageUrl(serverBase: server, path: item.art, token: token).map { [$0] } ?? [],
            communityRating: item.rating,
            officialRating: item.contentRating
        )
    }

    public func similarItems(itemId: String) async throws -> [CatalogItem] {
        guard let server = try await serverBase() else { return [] }
        let items = try await api.similar(serverBase: server, token: token, ratingKey: itemId)
        return items.map { mapItem($0, server: server) }
    }

    public func nextUpItems(limit: Int = 20) async throws -> [CatalogItem] {
        guard let server = try await serverBase() else { return [] }
        let items = try await api.onDeck(serverBase: server, token: token, size: limit)
        return items.map { mapItem($0, server: server) }
    }

    public func catalogResume(limit: Int = 20) async throws -> [CatalogItem] {
        guard let server = try await serverBase() else { return [] }
        let items = try await api.continueWatching(serverBase: server, token: token, size: limit)
        return items.map { mapItem($0, server: server) }
    }

    public func catalogLatest(limit: Int = 20) async throws -> [CatalogItem] {
        guard let server = try await serverBase() else { return [] }
        let items = try await api.recentlyAdded(serverBase: server, token: token, size: limit)
        return items.map { mapItem($0, server: server) }
    }

    public func catalogLatestForView(viewId: String, limit: Int = 16) async throws -> [CatalogItem] {
        guard let server = try await serverBase() else { return [] }
        let (items, _) = try await api.sectionItems(
            serverBase: server,
            token: token,
            key: viewId,
            start: 0,
            size: limit,
            sort: "addedAt:desc"
        )
        return items.map { mapItem($0, server: server) }
    }

    public func catalogSearch(term: String, limit: Int = 50) async throws -> [CatalogItem] {
        guard let server = try await serverBase() else { return [] }
        let items = try await api.search(serverBase: server, token: token, queryText: term, limit: limit)
        return items.map { mapItem($0, server: server) }
    }

    public func catalogPage(
        parentId: String,
        query: CatalogQuery,
        startIndex: Int = 0,
        limit: Int = 100,
        recursive: Bool = true,
        includeItemTypes: String = "Movie,Series"
    ) async throws -> CatalogPage? {
        guard let server = try await serverBase() else {
            throw PlexApiException(method: "GET", path: "/library/sections/\(parentId)/all", statusCode: 0, body: "Missing Plex server base or token")
        }
        if !recursive {
            let children = try await api.children(serverBase: server, token: token, ratingKey: parentId)
            return CatalogPage(items: children.map { mapItem($0, server: server) }, totalRecordCount: children.count)
        }
        let dir = query.ascending ? "asc" : "desc"
        let sortField: String
        switch query.sortBy {
        case "DateCreated", "DateLastContentAdded": sortField = "addedAt"
        case "PremiereDate": sortField = "originallyAvailableAt"
        case "ProductionYear": sortField = "year"
        case "CommunityRating", "CriticRating": sortField = "rating"
        case "Runtime": sortField = "duration"
        case "Random": sortField = "random"
        default: sortField = "titleSort"
        }
        var filters: [String: String] = [:]
        if query.playState == .unplayed {
            filters["unwatched"] = "1"
        } else if query.playState == .played {
            filters["viewCount>"] = "0"
        }
        let (items, total) = try await api.sectionItems(
            serverBase: server,
            token: token,
            key: parentId,
            start: startIndex,
            size: limit,
            sort: "\(sortField):\(dir)",
            filters: filters
        )
        return CatalogPage(items: items.map { mapItem($0, server: server) }, totalRecordCount: total)
    }

    public func mediaSegments(itemId: String) async throws -> [ServerMediaSegment] {
        guard let server = try await serverBase(),
              let item = try await api.itemMetadata(serverBase: server, token: token, ratingKey: itemId, includeMarkers: true) else {
            return []
        }
        return item.markers.map(\.serverSegment)
    }

    public func reportTimeline(itemId: String, state: String, timeMs: Int, durationMs: Int) async throws {
        guard let server = try await serverBase() else { return }
        try await api.reportTimeline(
            serverBase: server,
            token: token,
            ratingKey: itemId,
            state: state,
            timeMs: timeMs,
            durationMs: durationMs
        )
    }

    public func setPlayed(itemId: String, played: Bool) async throws {
        guard let server = try await serverBase() else { return }
        if played {
            try await api.scrobble(serverBase: server, token: token, ratingKey: itemId)
        } else {
            try await api.unscrobble(serverBase: server, token: token, ratingKey: itemId)
        }
    }

    public func connectWebSocket() async throws -> PlexWebSocketService? {
        guard let server = try await serverBase(), !token.isEmpty else { return nil }
        if let existing = socket, await existing.isConnected {
            return existing
        }
        if let existing = socket {
            await existing.stop()
        }
        let service = PlexWebSocketService(
            sourceId: config.id,
            serverBase: server,
            token: token,
            clientIdentifier: api.clientIdentifier,
            connector: webSocketConnector,
            log: log
        )
        socket = service
        try await service.start()
        return service
    }

    public func disconnectWebSocket() async {
        await socket?.stop()
        socket = nil
    }

    public func close() async {
        await disconnectWebSocket()
    }

    private func mapItem(_ it: PlexItem, server: String) -> CatalogItem {
        let ref: String
        if let partKey = it.partKey {
            ref = api.partUrl(serverBase: server, partKey: partKey, token: token)
        } else {
            ref = "\(normalizePlexBase(server))/library/metadata/\(it.ratingKey)?X-Plex-Token=\(token)"
        }
        let title = it.year.map { "\(it.title) (\($0))" } ?? it.title
        let normalizedType: String
        switch it.type?.lowercased() {
        case "movie": normalizedType = "Movie"
        case "show": normalizedType = "Series"
        case "season": normalizedType = "Season"
        case "episode": normalizedType = "Episode"
        default: normalizedType = it.type ?? "Video"
        }
        let versions: [MediaVersion] = it.mediaVersions.enumerated().map { idx, mv in
            let versionRef: String
            if let key = mv.partKey, !key.isEmpty {
                versionRef = api.partUrl(serverBase: server, partKey: key, token: token)
            } else {
                versionRef = ref
            }
            let versionName = MediaTechSpecFormatter.formatResolutionBadge(width: mv.width, height: mv.height)
                ?? mv.container?.uppercased()
                ?? ""
            return MediaVersion(
                id: mv.id.isEmpty ? "\(it.ratingKey)-\(idx)" : mv.id,
                name: versionName,
                streamRef: versionRef,
                container: mv.container,
                videoCodec: mv.videoCodec,
                width: mv.width,
                height: mv.height,
                bitrate: mv.bitrate.flatMap(Int.init(exactly:)),
                sizeBytes: mv.sizeBytes.flatMap(Int.init(exactly:)),
                isRemote: false,
                headers: ["X-Plex-Token": token],
                filePath: mv.filePath,
                videoStream: mv.videoStream,
                audioStreams: mv.audioStreams,
                subtitleStreams: mv.subtitleStreams
            )
        }
        return CatalogItem(
            id: it.ratingKey,
            title: title,
            streamRef: ref,
            posterUrl: api.imageUrl(serverBase: server, path: it.thumb, token: token),
            backdropUrl: api.imageUrl(serverBase: server, path: it.art, token: token),
            communityRating: it.rating,
            officialRating: it.contentRating,
            genres: it.genres,
            year: it.year,
            headers: ["X-Plex-Token": token],
            played: it.isPlayed,
            positionTicks: it.viewOffsetMs.map { $0 * 10_000 },
            runTimeTicks: it.durationMs.map { $0 * 10_000 },
            type: normalizedType,
            seriesId: it.grandparentRatingKey,
            seriesName: it.grandparentTitle,
            seasonNumber: it.parentIndex,
            episodeNumber: it.index,
            overview: it.summary,
            mediaVersions: versions
        )
    }
}
