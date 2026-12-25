import Foundation
import LexinemaCore

/// Simplified user record returned by `/Users/Me`.
public struct CatalogItemUser: Sendable, Equatable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// Unified Emby / Jellyfin `MediaSource` (port of `jellyfin_emby_source.dart`).
///
/// Logs use separate subsystems by kind:
/// - `SourceKind.emby` → `lexinema.source.emby`
/// - `SourceKind.jellyfin` → `lexinema.source.jellyfin`
public actor JellyfinEmbySource: MediaSource, MediaServerAuth {
    public nonisolated let config: SourceConfig
    public nonisolated let log: AppLog?
    public nonisolated let subsystem: String
    public nonisolated let gateway: JellyfinApiGateway
    private let webSocketConnector: WebSocketTransportFactory?
    private let segmentsProvider: MediaSegmentsProvider

    private var socket: JellyfinWebSocketService?
    private var _needsReauth = false
    private var signedOut = false

    public init(
        config: SourceConfig,
        transport: (any HTTPTransport)? = nil,
        log: AppLog? = nil,
        webSocketConnector: WebSocketTransportFactory? = nil
    ) {
        self.config = config
        self.log = log
        self.webSocketConnector = webSocketConnector
        let subsystem = AppLog.source(config.kind == .jellyfin ? "jellyfin" : "emby")
        self.subsystem = subsystem
        let gw = JellyfinApiGateway(
            baseUrl: config.address,
            sourceId: config.id,
            transport: transport,
            log: log,
            subsystem: subsystem,
            isEmby: config.kind == .emby
        )
        self.gateway = gw
        self.segmentsProvider = MediaSegmentsProvider(gateway: gw)
    }

    public nonisolated var prefix: String { gateway.prefix }

    public var needsReauth: Bool { _needsReauth }

    public var isLoggedIn: Bool {
        get async {
            if await gateway.currentSession() != nil {
                return true
            }
            guard !_needsReauth && !signedOut else { return false }
            let token = config.extra["accessToken"] ?? ""
            let userId = config.extra["userId"] ?? ""
            if !token.isEmpty && !userId.isEmpty {
                await gateway.setSession(JellyfinSession(
                    accessToken: token,
                    userId: userId,
                    userName: config.extra["userName"] ?? "",
                    isAdministrator: config.extra["isAdministrator"] == "true"
                ))
                return true
            }
            return false
        }
    }

    public func currentSession() async -> JellyfinSession? {
        await gateway.currentSession()
    }

    public func sessionExtra() async -> [String: String] {
        guard let s = await gateway.currentSession() else { return [:] }
        return [
            "accessToken": s.accessToken,
            "userId": s.userId,
            "userName": s.userName,
            "isAdministrator": s.isAdministrator ? "true" : "false",
        ]
    }

    public func signOut() async {
        await gateway.signOut()
        _needsReauth = false
        signedOut = true
    }

    /// Probes multi-address candidates via `/System/Info/Public` and rebases the gateway.
    public func resolveAddress() async throws {
        let plan = decodePlexConnections(config.extra["connectionsJson"])
        let manual = config.address.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidates: [String] = []
        if !manual.isEmpty { candidates.append(manual) }
        for c in plan.ordered where !candidates.contains(c) {
            candidates.append(c)
        }
        guard candidates.count > 1 || plan.preferred != nil else { return }
        let transport = await gateway.currentTransport()
        if let alive = await probeServerAddresses(candidates, transport: transport) {
            await gateway.rebase(alive)
            return
        }
        throw SourceUnreachableError(detail: S.serverUnreachableAll)
    }

    public func ensureLogin(force: Bool = false) async throws {
        if !force, await gateway.currentSession() != nil {
            return
        }
        // Restore lazily if init Task hasn't executed yet.
        if !force && !_needsReauth && !signedOut {
            let token = config.extra["accessToken"] ?? ""
            let userId = config.extra["userId"] ?? ""
            if !token.isEmpty && !userId.isEmpty {
                await gateway.setSession(JellyfinSession(
                    accessToken: token,
                    userId: userId,
                    userName: config.extra["userName"] ?? "",
                    isAdministrator: config.extra["isAdministrator"] == "true"
                ))
                return
            }
        }
        if !force && _needsReauth {
            throw JellyfinAuthException(method: "POST", path: JellyfinApiGateway.pAuthenticate, statusCode: 401, expired: false)
        }
        do {
            let session = try await gateway.authenticate(username: config.username, password: config.password)
            _needsReauth = false
            signedOut = false
            log?.info(subsystem, "\(gateway.prefix)Authenticated as \(session.userName)")
        } catch let authErr as JellyfinAuthException {
            _needsReauth = true
            throw authErr
        } catch {
            throw await translateNetwork(error)
        }
    }

    private func authed<T: Sendable>(_ action: @Sendable () async throws -> T) async throws -> T {
        try await ensureLogin()
        do {
            return try await action()
        } catch let e as JellyfinAuthException {
            guard e.expired, !config.password.isEmpty else {
                _needsReauth = true
                throw e
            }
            try await ensureLogin(force: true)
            do {
                return try await action()
            } catch let retryAuth as JellyfinAuthException {
                _needsReauth = true
                throw retryAuth
            } catch {
                throw await translateNetwork(error)
            }
        } catch {
            throw await translateNetwork(error)
        }
    }

    private func translateNetwork(_ error: Error) async -> Error {
        if error is JellyfinAuthException || error is JellyfinApiException {
            return error
        }
        if let urlError = error as? URLError {
            let base = await gateway.base
            return SourceUnreachableError(detail: urlError.localizedDescription, uri: base)
        }
        return error
    }

    // MARK: - MediaSource

    public func list(_ path: String) async throws -> [RemoteEntry] { [] }

    public func openEntry(_ entry: RemoteEntry) async throws -> StreamTarget {
        StreamTarget(url: entry.path)
    }

    public func catalogViews() async throws -> [CatalogView] {
        let raw = try await authed { try await self.gateway.views() }
        return raw.map {
            CatalogView(
                id: $0.id,
                name: $0.name,
                collectionType: $0.collectionType,
                primaryImageTag: $0.primaryImageTag,
                childCount: $0.childCount
            )
        }
    }

    public func catalogItems(viewId: String) async throws -> [CatalogItem] {
        let raw = try await authed { try await self.gateway.items(parentId: viewId) }
        return await mapItems(raw)
    }

    public func latestItems(parentId: String? = nil, limit: Int = 20) async throws -> [CatalogItem] {
        let raw = try await authed { try await self.gateway.latest(parentId: parentId, limit: limit) }
        return await mapItems(raw)
    }

    public func randomItems(limit: Int = 16) async throws -> [CatalogItem] {
        let raw = try await authed {
            try await self.gateway.items(includeItemTypes: "Movie,Series", sortBy: "Random", limit: limit)
        }
        return await mapItems(raw)
    }

    public func collectionItems(limit: Int = 20) async throws -> [CatalogItem] {
        let raw = try await authed {
            try await self.gateway.items(includeItemTypes: "BoxSet", sortBy: "SortName", limit: limit)
        }
        return await mapItems(raw)
    }

    public func topRatedUnwatchedItems(limit: Int = 16) async throws -> [CatalogItem] {
        let raw = try await authed {
            try await self.gateway.items(
                includeItemTypes: "Movie,Series",
                sortBy: "CommunityRating",
                sortOrder: "Descending",
                filters: "IsUnplayed",
                limit: limit
            )
        }
        return await mapItems(raw)
    }

    public func recentlyPlayedItems(limit: Int = 6) async throws -> [CatalogItem] {
        let raw = try await authed {
            try await self.gateway.items(
                includeItemTypes: "Movie,Series",
                sortBy: "DatePlayed",
                sortOrder: "Descending",
                filters: "IsPlayed",
                limit: limit
            )
        }
        return await mapItems(raw)
    }

    public func resumeItems(limit: Int = 20) async throws -> [CatalogItem] {
        let raw = try await authed { try await self.gateway.resume(limit: limit) }
        return await mapItems(raw)
    }

    public func favoriteItems(limit: Int = 200) async throws -> [CatalogItem] {
        let raw = try await authed { try await self.gateway.favoriteItems(limit: limit) }
        return await mapItems(raw)
    }

    public func nextUpItems(limit: Int = 20) async throws -> [CatalogItem] {
        let isEmby = config.kind == .emby
        let raw = try await authed {
            try await self.gateway.nextUp(limit: limit, enableResumable: isEmby ? false : nil)
        }
        return await mapItems(raw)
    }

    /// Deduplicates `nextUp` against `resume` (matching Emby 4.6+ behavior).
    public static func deduplicateNextUp(resume: [CatalogItem], nextUp: [CatalogItem]) -> [CatalogItem] {
        guard !resume.isEmpty && !nextUp.isEmpty else { return nextUp }
        let resumeIds = Set(resume.map(\.id))
        let resumeSeries = Set(resume.compactMap { ($0.seriesId?.isEmpty == false) ? $0.seriesId : nil })
        return nextUp.filter { item in
            if resumeIds.contains(item.id) { return false }
            if let sid = item.seriesId, !sid.isEmpty, resumeSeries.contains(sid) { return false }
            return true
        }
    }

    public func catalogPage(
        parentId: String,
        query: CatalogQuery,
        startIndex: Int = 0,
        limit: Int = 100,
        recursive: Bool = true,
        includeItemTypes: String = "Movie,Series"
    ) async throws -> CatalogPage? {
        let page = try await authed {
            try await self.gateway.itemsPage(
                parentId: parentId,
                includeItemTypes: includeItemTypes,
                sortBy: query.sortBy,
                sortOrder: query.sortOrderWire,
                filters: query.filtersWire.isEmpty ? nil : query.filtersWire,
                genres: query.genres.isEmpty ? nil : query.genres.joined(separator: ","),
                years: query.years.isEmpty ? nil : query.years.map(String.init).joined(separator: ","),
                officialRatings: query.officialRatings.isEmpty ? nil : query.officialRatings.joined(separator: ","),
                limit: limit,
                startIndex: startIndex,
                recursive: recursive
            )
        }
        return CatalogPage(items: await mapItems(page.items), totalRecordCount: page.totalRecordCount)
    }

    public func catalogEpisodes(parentId: String, recursive: Bool = false) async throws -> [CatalogItem] {
        let raw = try await authed {
            try await self.gateway.itemsPaged(
                parentId: parentId,
                includeItemTypes: "Episode",
                sortBy: "ParentIndexNumber,IndexNumber,SortName",
                recursive: recursive
            )
        }
        var mapped = await mapItems(raw)
        mapped.sort { a, b in
            let sa = a.seasonNumber ?? Int.max
            let sb = b.seasonNumber ?? Int.max
            if sa != sb { return sa < sb }
            let ea = a.episodeNumber ?? Int.max
            let eb = b.episodeNumber ?? Int.max
            if ea != eb { return ea < eb }
            return a.title < b.title
        }
        return mapped
    }

    public func itemDetail(itemId: String) async throws -> CatalogItemDetail? {
        let data = try await authed { try await self.gateway.itemDetail(itemId: itemId) }
        let mappedItem = await mapItem(data.item)
        var people: [CatalogPerson] = []
        for p in data.people where !p.id.isEmpty {
            let imageUrl = await gateway.posterUrl(itemId: p.id, tag: p.primaryImageTag)
            people.append(CatalogPerson(id: p.id, name: p.name, type: p.type, role: p.role, imageUrl: imageUrl))
        }
        var backdrops: [String] = []
        for tag in data.backdropImageTags {
            if let url = await gateway.backdropUrl(itemId: itemId, tag: tag) {
                backdrops.append(url)
            }
        }
        return CatalogItemDetail(
            item: mappedItem,
            people: people,
            genres: data.genres,
            backdropUrls: backdrops,
            communityRating: data.communityRating,
            officialRating: data.officialRating
        )
    }

    public func similarItems(itemId: String) async throws -> [CatalogItem] {
        let raw = try await authed { try await self.gateway.similar(itemId: itemId) }
        return await mapItems(raw)
    }

    public func personItems(personId: String) async throws -> [CatalogItem] {
        let raw = try await authed { try await self.gateway.personItems(personId: personId) }
        return await mapItems(raw)
    }

    public func searchItems(term: String, parentId: String? = nil, limit: Int = 100) async throws -> [CatalogItem] {
        let raw = try await authed {
            try await self.gateway.search(term: term, parentId: parentId, limit: limit)
        }
        return await mapItems(raw)
    }

    public func filters(parentId: String? = nil) async throws -> CatalogFilters {
        try await authed { try await self.gateway.filters(parentId: parentId) }
    }

    public func filtersWithFallback(parentId: String? = nil) async throws -> CatalogFilters {
        do {
            return try await filters(parentId: parentId)
        } catch let apiErr as JellyfinApiException where apiErr.statusCode == 404 {
            let all = try await authed { try await self.gateway.items(parentId: parentId, limit: 2000) }
            var genres = Set<String>()
            var ratings = Set<String>()
            var years = Set<Int>()
            for item in all {
                genres.formUnion(item.genres)
                if let r = item.officialRating, !r.isEmpty { ratings.insert(r) }
                if let y = item.productionYear { years.insert(y) }
            }
            return CatalogFilters(
                genres: genres.sorted(),
                years: years.sorted(by: >),
                officialRatings: ratings.sorted()
            )
        }
    }

    public func currentUser() async throws -> CatalogItemUser {
        try await authed { try await self.gateway.currentUser() }
    }

    public func mediaSegments(itemId: String) async throws -> [ServerMediaSegment] {
        try await ensureLogin()
        return await segmentsProvider.fetch(itemId: itemId)
    }

    // MARK: - User state & playback reporting

    @discardableResult
    public func setFavorite(itemId: String, favorite: Bool) async throws -> Bool {
        try await authed { try await self.gateway.setFavorite(itemId: itemId, favorite: favorite) }
        return favorite
    }

    @discardableResult
    public func setPlayed(itemId: String, played: Bool) async throws -> Bool {
        try await authed { try await self.gateway.setPlayed(itemId: itemId, played: played) }
        return played
    }

    public func hideFromResume(itemId: String) async throws {
        try await authed { try await self.gateway.hideFromResume(itemId: itemId) }
    }

    public func reportStart(itemId: String, positionTicks: Int? = nil, playSessionId: String? = nil) async throws {
        try await authed {
            try await self.gateway.reportPlaybackStart(itemId: itemId, positionTicks: positionTicks, playSessionId: playSessionId)
        }
    }

    public func reportProgress(
        itemId: String,
        positionTicks: Int? = nil,
        durationTicks: Int? = nil,
        isPaused: Bool? = nil,
        playSessionId: String? = nil
    ) async throws {
        try await authed {
            try await self.gateway.reportPlaybackProgress(
                itemId: itemId,
                positionTicks: positionTicks,
                durationTicks: durationTicks,
                isPaused: isPaused,
                playSessionId: playSessionId
            )
        }
    }

    public func reportStopped(itemId: String, positionTicks: Int? = nil, playSessionId: String? = nil) async throws {
        try await authed {
            try await self.gateway.reportPlaybackStopped(itemId: itemId, positionTicks: positionTicks, playSessionId: playSessionId)
        }
    }

    // MARK: - WebSocket

    public func connectWebSocket() async throws -> JellyfinWebSocketService {
        try await ensureLogin()
        if let existing = socket, await existing.isConnected {
            return existing
        }
        if let existing = socket {
            await existing.stop()
        }
        let session = await gateway.currentSession()!
        let base = await gateway.base
        let service = JellyfinWebSocketService(
            sourceId: config.id,
            baseUrl: base,
            accessToken: session.accessToken,
            deviceId: gateway.deviceId,
            connector: webSocketConnector,
            log: log,
            subsystem: subsystem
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

    // MARK: - Mapping

    private func mapItems(_ list: [CatalogItemData]) async -> [CatalogItem] {
        var out: [CatalogItem] = []
        out.reserveCapacity(list.count)
        for item in list {
            out.append(await mapItem(item))
        }
        return out
    }

    private func mapItem(_ d: CatalogItemData) async -> CatalogItem {
        let token = await gateway.currentSession()?.accessToken
        let serverHeaders: [String: String] = token.map { ["X-Emby-Token": $0] } ?? [:]

        var versions: [MediaVersion] = []
        for ms in d.mediaSources {
            let ref = await gateway.streamUrl(itemId: d.id, mediaSource: ms)
            let isRemote = ms.remoteDirectUrl != nil
            versions.append(MediaVersion(
                id: ms.id.isEmpty ? d.id : ms.id,
                name: ms.name,
                streamRef: ref,
                container: ms.container,
                videoCodec: ms.videoCodec,
                width: ms.width,
                height: ms.height,
                bitrate: ms.bitrate,
                sizeBytes: ms.size,
                isRemote: isRemote,
                headers: isRemote ? [:] : serverHeaders
            ))
        }

        let primaryMs = d.mediaSources.first
        let primaryStreamRef = await gateway.streamUrl(itemId: d.id, mediaSource: primaryMs)
        let isPrimaryRemote = primaryMs?.remoteDirectUrl != nil
        let posterUrl = await gateway.posterUrl(itemId: d.posterItemId ?? d.id, tag: d.posterTag)
        let stillUrl: String?
        if d.isEpisode, let tag = d.episodeImageTag {
            stillUrl = await gateway.posterUrl(itemId: d.id, tag: tag)
        } else {
            stillUrl = nil
        }
        let backdropUrl: String?
        if let bid = d.backdropItemId, let btag = d.backdropTag {
            backdropUrl = await gateway.backdropUrl(itemId: bid, tag: btag)
        } else {
            backdropUrl = nil
        }
        let logoUrl: String?
        if let lid = d.logoItemId, let ltag = d.logoTag {
            logoUrl = await gateway.logoUrl(itemId: lid, tag: ltag, maxWidth: 640)
        } else {
            logoUrl = nil
        }

        return CatalogItem(
            id: d.id,
            title: d.name,
            streamRef: primaryStreamRef,
            posterUrl: posterUrl,
            stillUrl: stillUrl,
            backdropUrl: backdropUrl,
            logoUrl: logoUrl,
            communityRating: d.communityRating,
            officialRating: d.officialRating,
            genres: d.genres,
            year: d.productionYear,
            headers: isPrimaryRemote ? [:] : serverHeaders,
            played: d.played,
            favorite: d.favorite,
            positionTicks: d.positionTicks,
            runTimeTicks: d.runTimeTicks,
            unplayedItemCount: d.unplayedItemCount,
            lastPlayedDate: d.lastPlayedDate,
            type: d.type.isEmpty ? "Video" : d.type,
            seriesId: d.seriesId,
            seriesName: d.seriesName,
            seasonNumber: d.parentIndexNumber,
            episodeNumber: d.indexNumber,
            overview: d.overview,
            mediaVersions: versions
        )
    }
}

/// Alias preserving the Dart `EmbySource` name.
public typealias EmbySource = JellyfinEmbySource
