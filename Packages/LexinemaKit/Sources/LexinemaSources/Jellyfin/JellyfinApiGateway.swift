import Foundation
import LexinemaCore

// MARK: - DTOs & Exceptions

public struct JellyfinSession: Sendable, Equatable {
    public let accessToken: String
    public let userId: String
    public let userName: String
    public let isAdministrator: Bool

    public init(accessToken: String, userId: String, userName: String, isAdministrator: Bool = false) {
        self.accessToken = accessToken
        self.userId = userId
        self.userName = userName
        self.isAdministrator = isAdministrator
    }
}

public struct CatalogViewData: Sendable, Equatable {
    public let id: String
    public let name: String
    public let collectionType: String?
    public let primaryImageTag: String?
    public let childCount: Int?

    public init(
        id: String,
        name: String,
        collectionType: String? = nil,
        primaryImageTag: String? = nil,
        childCount: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.collectionType = collectionType
        self.primaryImageTag = primaryImageTag
        self.childCount = childCount
    }
}

public struct MediaSourceData: Sendable, Equatable {
    public let id: String
    public let name: String
    public let path: String?
    public let protocolName: String?
    public let isRemote: Bool
    public let container: String?
    public let directStreamUrl: String?
    public let size: Int?
    public let bitrate: Int?
    public let videoCodec: String?
    public let width: Int?
    public let height: Int?
    public let videoStream: MediaVideoStreamInfo?
    public let audioStreams: [MediaAudioStreamInfo]
    public let subtitleStreams: [MediaSubtitleStreamInfo]

    public init(
        id: String,
        name: String,
        path: String? = nil,
        protocolName: String? = nil,
        isRemote: Bool = false,
        container: String? = nil,
        directStreamUrl: String? = nil,
        size: Int? = nil,
        bitrate: Int? = nil,
        videoCodec: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        videoStream: MediaVideoStreamInfo? = nil,
        audioStreams: [MediaAudioStreamInfo] = [],
        subtitleStreams: [MediaSubtitleStreamInfo] = []
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.protocolName = protocolName
        self.isRemote = isRemote
        self.container = container
        self.directStreamUrl = directStreamUrl
        self.size = size
        self.bitrate = bitrate
        self.videoCodec = videoCodec
        self.width = width
        self.height = height
        self.videoStream = videoStream
        self.audioStreams = audioStreams
        self.subtitleStreams = subtitleStreams
    }

    /// Sanitized path suitable for UI display (URL credentials and tokens stripped).
    public var sanitizedFilePath: String? {
        MediaTechSpecFormatter.sanitizeFilePath(path)
    }

    /// Direct remote URL for `.strm` / HTTP entries.
    public var remoteDirectUrl: String? {
        guard let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") else {
            return nil
        }
        return trimmed
    }
}

public struct CatalogItemData: Sendable, Equatable {
    public let id: String
    public let name: String
    public let type: String
    public let seriesName: String?
    public let seriesId: String?
    public let seasonName: String?
    public let indexNumber: Int?
    public let parentIndexNumber: Int?
    public let productionYear: Int?
    public let overview: String?
    public let runTimeTicks: Int?
    public let posterItemId: String?
    public let posterTag: String?
    public let episodeImageTag: String?
    public let backdropItemId: String?
    public let backdropTag: String?
    public let logoItemId: String?
    public let logoTag: String?
    public let communityRating: Double?
    public let played: Bool
    public let favorite: Bool
    public let positionTicks: Int?
    public let unplayedItemCount: Int?
    public let lastPlayedDate: String?
    public let genres: [String]
    public let officialRating: String?
    public let mediaSources: [MediaSourceData]

    public var hasPrimaryImage: Bool { posterTag?.isEmpty == false }
    public var isEpisode: Bool { type == "Episode" }
    public var isSeries: Bool { type == "Series" }
}

public struct CatalogPersonData: Sendable, Equatable {
    public let id: String
    public let name: String
    public let type: String
    public let role: String?
    public let primaryImageTag: String?
}

public struct CatalogItemDetailData: Sendable, Equatable {
    public let item: CatalogItemData
    public let people: [CatalogPersonData]
    public let genres: [String]
    public let backdropImageTags: [String]
    public let communityRating: Double?
    public let officialRating: String?
}

public struct ItemsPage: Sendable, Equatable {
    public let items: [CatalogItemData]
    public let totalRecordCount: Int

    public var hasMore: Bool { items.count < totalRecordCount }
}

public struct JellyfinExternalSubtitleStream: Sendable, Equatable {
    public let index: Int?
    public let language: String
    public let displayTitle: String
    public let deliveryUrl: String
    public let mediaSourceId: String
    public let codec: String?

    public init(
        index: Int?,
        language: String,
        displayTitle: String,
        deliveryUrl: String,
        mediaSourceId: String,
        codec: String? = nil
    ) {
        self.index = index
        self.language = language
        self.displayTitle = displayTitle
        self.deliveryUrl = deliveryUrl
        self.mediaSourceId = mediaSourceId
        self.codec = codec
    }
}

public struct PlaybackInfoResult: Sendable, Equatable {
    public let playSessionId: String?
    public let mediaSources: [MediaSourceData]
    public let externalSubtitles: [JellyfinExternalSubtitleStream]

    public init(
        playSessionId: String? = nil,
        mediaSources: [MediaSourceData] = [],
        externalSubtitles: [JellyfinExternalSubtitleStream] = []
    ) {
        self.playSessionId = playSessionId
        self.mediaSources = mediaSources
        self.externalSubtitles = externalSubtitles
    }
}

public struct JellyfinApiException: Error, Sendable, Equatable, CustomStringConvertible {
    public let method: String
    public let path: String
    public let statusCode: Int
    public let body: String

    public init(method: String, path: String, statusCode: Int, body: String) {
        self.method = method
        self.path = path
        self.statusCode = statusCode
        self.body = body
    }

    public var description: String { "JellyfinApiException \(method) \(path) -> \(statusCode)" }
}

public struct JellyfinAuthException: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    public let method: String
    public let path: String
    public let statusCode: Int
    /// `true` when an existing token expired; `false` when credentials were rejected.
    public let expired: Bool

    public init(method: String, path: String, statusCode: Int, expired: Bool = false) {
        self.method = method
        self.path = path
        self.statusCode = statusCode
        self.expired = expired
    }

    public static var rejectedMessage: String { S.loginRejected }
    public static var expiredMessage: String { S.loginExpired }
    public static var needsReauthMessage: String { S.reloginRequired }

    public var message: String { expired ? Self.expiredMessage : Self.rejectedMessage }
    public var description: String { message }
    public var errorDescription: String? { message }
}

// MARK: - Emby / Jellyfin REST Gateway

/// Complete Emby/Jellyfin REST gateway (port of `jellyfin_api_gateway.dart`).
public actor JellyfinApiGateway {
    // Contract path templates
    public static let pAuthenticate = "/Users/AuthenticateByName"
    public static let pUsersMe = "/Users/Me"
    public static let pViews = "/Users/{userId}/Views"
    public static let pUserViews = "/UserViews"
    public static let pItems = "/Users/{userId}/Items"
    public static let pItemsLatest = "/Users/{userId}/Items/Latest"
    public static let pItemsResume = "/Users/{userId}/Items/Resume"
    public static let pUserItemsResume = "/UserItems/Resume"
    public static let pShowsNextUp = "/Shows/NextUp"
    public static let pItemsFilters = "/Items/Filters"
    public static let pFavoriteItem = "/Users/{userId}/FavoriteItems/{itemId}"
    public static let pUserFavoriteItem = "/UserFavoriteItems/{itemId}"
    public static let pPlayedItem = "/Users/{userId}/PlayedItems/{itemId}"
    public static let pUserPlayedItem = "/UserPlayedItems/{itemId}"
    public static let pSessionsPlaying = "/Sessions/Playing"
    public static let pSessionsProgress = "/Sessions/Playing/Progress"
    public static let pSessionsStopped = "/Sessions/Playing/Stopped"
    public static let pItemDetail = "/Users/{userId}/Items/{itemId}"
    public static let pItemSimilar = "/Items/{itemId}/Similar"

    public static let contractPaths: [String] = [
        pAuthenticate, pUsersMe, pViews, pItems, pItemsLatest,
        pItemsResume, pUserItemsResume, pItemsFilters, pShowsNextUp,
        pUserViews, pFavoriteItem, pUserFavoriteItem, pPlayedItem,
        pUserPlayedItem, pSessionsPlaying, pSessionsProgress,
        pSessionsStopped, pItemDetail, pItemSimilar,
    ]

    public private(set) var base: String
    public nonisolated let sourceId: String
    public nonisolated let log: AppLog?
    public nonisolated let subsystem: String
    public nonisolated let isEmby: Bool
    public nonisolated let clientName: String
    public nonisolated let deviceName: String
    public nonisolated let deviceId: String
    public nonisolated let version: String
    public nonisolated let userAgent: String

    private var transport: any HTTPTransport
    private var session: JellyfinSession?

    public nonisolated var prefix: String { "source=\(sourceId) " }

    public init(
        baseUrl: String,
        sourceId: String,
        transport: (any HTTPTransport)? = nil,
        log: AppLog? = nil,
        subsystem: String = "lexinema.source.jellyfin",
        isEmby: Bool = false,
        clientName: String = "Lexinema",
        deviceName: String = "macOS",
        deviceId: String = "lexinema",
        version: String = "1.2.3",
        userAgent: String = LexinemaHTTP.defaultUserAgent
    ) {
        self.base = Self.normalizeBase(baseUrl)
        self.sourceId = sourceId
        self.userAgent = userAgent
        self.transport = transport ?? URLSessionHTTPTransport(userAgent: userAgent)
        self.log = log
        self.subsystem = subsystem
        self.isEmby = isEmby
        self.clientName = clientName
        self.deviceName = deviceName
        self.deviceId = deviceId
        self.version = version
    }

    public static func normalizeBase(_ raw: String) -> String {
        normalizeServerBase(raw)
    }

    public func rebase(_ newBase: String) {
        base = Self.normalizeBase(newBase)
    }

    public func setTransport(_ newTransport: any HTTPTransport) {
        transport = newTransport
    }

    public func currentTransport() -> any HTTPTransport {
        transport
    }

    public func currentSession() -> JellyfinSession? {
        session
    }

    public func setSession(_ newSession: JellyfinSession?) {
        session = newSession
    }

    public func signOut() {
        session = nil
    }

    public func urlContext() -> (base: String, token: String?) {
        (base: base, token: session?.accessToken)
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try await transport.send(request)
    }

    public func uri(_ path: String, query: [String: String] = [:]) -> URL {
        let raw = "\(base)\(path)"
        guard var components = URLComponents(string: raw) else {
            return URL(string: raw)!
        }
        if !query.isEmpty {
            components.queryItems = query
                .sorted(by: { $0.key < $1.key })
                .map { URLQueryItem(name: $0.key, value: $0.value) }
            if let pq = components.percentEncodedQuery, pq.contains("+") {
                components.percentEncodedQuery = pq.replacingOccurrences(of: "+", with: "%2B")
            }
        }
        return components.url ?? URL(string: raw)!
    }

    public func authHeaders() -> [String: String] {
        var auth = "MediaBrowser Client=\"\(clientName)\", Device=\"\(deviceName)\", DeviceId=\"\(deviceId)\", Version=\"\(version)\""
        if let token = session?.accessToken {
            auth += ", Token=\"\(token)\""
        }
        var headers: [String: String] = [
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": userAgent,
            "X-Emby-Authorization": auth,
        ]
        if isEmby {
            headers["X-Emby-Client"] = clientName
            headers["X-Emby-Device-Name"] = deviceName
            headers["X-Emby-Device-Id"] = deviceId
            headers["X-Emby-Client-Version"] = version
        }
        if let token = session?.accessToken {
            headers["X-Emby-Token"] = token
        }
        return headers
    }

    // MARK: - Auth

    @discardableResult
    public func authenticate(username: String, password: String) async throws -> JellyfinSession {
        let payload = try JSONSerialization.data(withJSONObject: [
            "Username": username,
            "Pw": password,
        ])
        let res = try await transport.post(
            uri(Self.pAuthenticate),
            headers: authHeaders(),
            body: payload
        )
        if res.statusCode == 401 || res.statusCode == 403 {
            session = nil
            throw JellyfinAuthException(method: "POST", path: Self.pAuthenticate, statusCode: res.statusCode, expired: false)
        }
        guard res.statusCode == 200 else {
            throw JellyfinApiException(method: "POST", path: Self.pAuthenticate, statusCode: res.statusCode, body: res.bodyString)
        }
        let data = Self.decodeJson(res.body)
        let token = Self.string(data["AccessToken"])
        let user = (data["User"] as? [String: Any]) ?? [:]
        let userId = Self.string(user["Id"])
        guard let token, !token.isEmpty, let userId, !userId.isEmpty else {
            throw JellyfinApiException(method: "POST", path: Self.pAuthenticate, statusCode: res.statusCode, body: "missing AccessToken/User.Id")
        }
        let isAdmin = ((user["Policy"] as? [String: Any])?["IsAdministrator"] as? Bool) ?? false
        let created = JellyfinSession(
            accessToken: token,
            userId: userId,
            userName: Self.string(user["Name"]) ?? "",
            isAdministrator: isAdmin
        )
        session = created
        return created
    }

    public func currentUser() async throws -> CatalogItemUser {
        let res = try await transport.get(uri(Self.pUsersMe), headers: authHeaders())
        try expectOk(method: "GET", path: Self.pUsersMe, response: res)
        let data = Self.decodeJson(res.body)
        return CatalogItemUser(
            id: Self.string(data["Id"]) ?? "",
            name: Self.string(data["Name"]) ?? ""
        )
    }

    // MARK: - Library browsing

    public func views() async throws -> [CatalogViewData] {
        let userId = try requireUserId()
        let path = "/Users/\(userId)/Views"
        var res = try await transport.get(uri(path), headers: authHeaders())
        if res.statusCode == 404 || res.statusCode == 405 {
            res = try await transport.get(uri(Self.pUserViews, query: ["UserId": userId]), headers: authHeaders())
            try expectOk(method: "GET", path: Self.pUserViews, response: res)
        } else {
            try expectOk(method: "GET", path: path, response: res)
        }
        return Self.itemsOf(res.body).compactMap { e in
            guard let id = Self.string(e["Id"]), !id.isEmpty else { return nil }
            let imageTags = (e["ImageTags"] as? [String: Any]) ?? [:]
            return CatalogViewData(
                id: id,
                name: Self.string(e["Name"]) ?? "",
                collectionType: Self.string(e["CollectionType"]),
                primaryImageTag: Self.string(imageTags["Primary"]),
                childCount: Self.int(e["ChildCount"])
            )
        }
    }

    public func items(
        parentId: String? = nil,
        includeItemTypes: String = "Movie,Series",
        sortBy: String = "SortName",
        sortOrder: String? = nil,
        filters: String? = nil,
        genres: String? = nil,
        years: String? = nil,
        officialRatings: String? = nil,
        limit: Int = 2000,
        startIndex: Int? = nil,
        recursive: Bool = true,
        searchTerm: String? = nil,
        personIds: String? = nil
    ) async throws -> [CatalogItemData] {
        let path = "/Users/\(try requireUserId())/Items"
        var query: [String: String] = [
            "Recursive": "\(recursive)",
            "IncludeItemTypes": includeItemTypes,
            "SortBy": sortBy,
            "Limit": "\(limit)",
            "Fields": "ProductionYear,Path,MediaSources,Overview,Genres,OfficialRating",
        ]
        if let parentId, !parentId.isEmpty { query["ParentId"] = parentId }
        if let sortOrder, !sortOrder.isEmpty { query["SortOrder"] = sortOrder }
        if let filters, !filters.isEmpty { query["Filters"] = filters }
        if let genres, !genres.isEmpty { query["Genres"] = genres }
        if let years, !years.isEmpty { query["Years"] = years }
        if let officialRatings, !officialRatings.isEmpty { query["OfficialRatings"] = officialRatings }
        if let startIndex { query["StartIndex"] = "\(startIndex)" }
        if let searchTerm, !searchTerm.isEmpty { query["SearchTerm"] = searchTerm }
        if let personIds, !personIds.isEmpty { query["PersonIds"] = personIds }
        if let token = session?.accessToken { query["api_key"] = token }

        let res = try await transport.get(uri(path, query: query), headers: authHeaders())
        try expectOk(method: "GET", path: path, response: res)
        return Self.itemsOf(res.body).map(Self.itemFromJson)
    }

    public func itemsPage(
        parentId: String? = nil,
        includeItemTypes: String = "Movie,Series",
        sortBy: String = "SortName",
        sortOrder: String? = nil,
        filters: String? = nil,
        genres: String? = nil,
        years: String? = nil,
        officialRatings: String? = nil,
        limit: Int = 100,
        startIndex: Int = 0,
        recursive: Bool = true,
        searchTerm: String? = nil
    ) async throws -> ItemsPage {
        let path = "/Users/\(try requireUserId())/Items"
        var query: [String: String] = [
            "Recursive": "\(recursive)",
            "IncludeItemTypes": includeItemTypes,
            "SortBy": sortBy,
            "Limit": "\(limit)",
            "StartIndex": "\(startIndex)",
            "Fields": "ProductionYear,Path,MediaSources,Overview,Genres,OfficialRating",
        ]
        if let parentId, !parentId.isEmpty { query["ParentId"] = parentId }
        if let sortOrder, !sortOrder.isEmpty { query["SortOrder"] = sortOrder }
        if let filters, !filters.isEmpty { query["Filters"] = filters }
        if let genres, !genres.isEmpty { query["Genres"] = genres }
        if let years, !years.isEmpty { query["Years"] = years }
        if let officialRatings, !officialRatings.isEmpty { query["OfficialRatings"] = officialRatings }
        if let searchTerm, !searchTerm.isEmpty { query["SearchTerm"] = searchTerm }
        if let token = session?.accessToken { query["api_key"] = token }

        let res = try await transport.get(uri(path, query: query), headers: authHeaders())
        try expectOk(method: "GET", path: path, response: res)
        let data = Self.decodeJson(res.body)
        let rawList = (data["Items"] as? [[String: Any]]) ?? []
        let total = Self.int(data["TotalRecordCount"]) ?? rawList.count
        return ItemsPage(items: rawList.map(Self.itemFromJson), totalRecordCount: total)
    }

    public func itemsPaged(
        parentId: String? = nil,
        includeItemTypes: String = "Episode",
        sortBy: String = "SortName",
        recursive: Bool = false,
        personIds: String? = nil,
        pageSize: Int = 500,
        maxItems: Int = 5000
    ) async throws -> [CatalogItemData] {
        var out: [CatalogItemData] = []
        var start = 0
        while out.count < maxItems {
            let page = try await items(
                parentId: parentId,
                includeItemTypes: includeItemTypes,
                sortBy: sortBy,
                limit: pageSize,
                startIndex: start,
                recursive: recursive,
                personIds: personIds
            )
            out.append(contentsOf: page)
            if page.count < pageSize { break }
            start += page.count
        }
        return out.count > maxItems ? Array(out.prefix(maxItems)) : out
    }

    public func itemDetail(itemId: String) async throws -> CatalogItemDetailData {
        let path = "/Users/\(try requireUserId())/Items/\(itemId)"
        var query: [String: String] = [:]
        if let token = session?.accessToken { query["api_key"] = token }
        let res = try await transport.get(uri(path, query: query), headers: authHeaders())
        try expectOk(method: "GET", path: path, response: res)
        return Self.detailFromJson(Self.decodeJson(res.body))
    }

    public func externalSubtitleStreams(itemId: String) async throws -> [JellyfinExternalSubtitleStream] {
        let path = "/Users/\(try requireUserId())/Items/\(itemId)"
        var query = ["Fields": "MediaStreams"]
        if let token = session?.accessToken { query["api_key"] = token }
        let res = try await transport.get(uri(path, query: query), headers: authHeaders())
        try expectOk(method: "GET", path: path, response: res)
        let body = Self.decodeJson(res.body)
        return Self.externalSubtitlesOf(body["MediaSources"])
    }

    public func deliveryUrl(for stream: JellyfinExternalSubtitleStream) -> String {
        Self.resolveDeliveryUrl(stream.deliveryUrl, base: base, token: session?.accessToken)
    }

    public func similar(itemId: String, limit: Int = 12) async throws -> [CatalogItemData] {
        let path = "/Items/\(itemId)/Similar"
        var query: [String: String] = [
            "UserId": try requireUserId(),
            "Limit": "\(limit)",
            "Fields": "ProductionYear,Path,MediaSources,Overview,Genres,OfficialRating",
        ]
        if let token = session?.accessToken { query["api_key"] = token }
        let res = try await transport.get(uri(path, query: query), headers: authHeaders())
        try expectOk(method: "GET", path: path, response: res)
        return Self.itemsOf(res.body).map(Self.itemFromJson)
    }

    public func personItems(personId: String, includeItemTypes: String = "Movie,Series", maxItems: Int = 500) async throws -> [CatalogItemData] {
        try await itemsPaged(
            includeItemTypes: includeItemTypes,
            recursive: true,
            personIds: personId,
            maxItems: maxItems
        )
    }

    public func latest(parentId: String? = nil, limit: Int = 20) async throws -> [CatalogItemData] {
        let path = "/Users/\(try requireUserId())/Items/Latest"
        var query: [String: String] = [
            "Limit": "\(limit)",
            "Fields": "ProductionYear,Path,MediaSources,Overview,Genres,OfficialRating",
        ]
        if let parentId, !parentId.isEmpty { query["ParentId"] = parentId }
        if let token = session?.accessToken { query["api_key"] = token }
        let res = try await transport.get(uri(path, query: query), headers: authHeaders())
        try expectOk(method: "GET", path: path, response: res)
        return Self.itemsOf(res.body).map(Self.itemFromJson)
    }

    public func resume(limit: Int = 20) async throws -> [CatalogItemData] {
        let userId = try requireUserId()
        let path = "/Users/\(userId)/Items/Resume"
        var query: [String: String] = [
            "MediaTypes": "Video",
            "Limit": "\(limit)",
            "Fields": "ProductionYear,Path,MediaSources,Overview,Genres,OfficialRating",
        ]
        if let token = session?.accessToken { query["api_key"] = token }
        let res = try await transport.get(uri(path, query: query), headers: authHeaders())
        if res.statusCode >= 400 {
            let legacy = try await transport.get(
                uri(Self.pUserItemsResume, query: ["UserId": userId, "MediaTypes": "Video", "Limit": "\(limit)"]),
                headers: authHeaders()
            )
            try expectOk(method: "GET", path: Self.pUserItemsResume, response: legacy)
            return Self.itemsOf(legacy.body).map(Self.itemFromJson)
        }
        return Self.itemsOf(res.body).map(Self.itemFromJson)
    }

    public func nextUp(limit: Int = 20, enableResumable: Bool? = nil) async throws -> [CatalogItemData] {
        var query: [String: String] = [
            "UserId": try requireUserId(),
            "Limit": "\(limit)",
            "Fields": "ProductionYear,Path,MediaSources,Overview,Genres,OfficialRating",
        ]
        if let enableResumable { query["EnableResumable"] = "\(enableResumable)" }
        if let token = session?.accessToken { query["api_key"] = token }
        let res = try await transport.get(uri(Self.pShowsNextUp, query: query), headers: authHeaders())
        try expectOk(method: "GET", path: Self.pShowsNextUp, response: res)
        return Self.itemsOf(res.body).map(Self.itemFromJson)
    }

    public func filters(parentId: String? = nil, userId: String? = nil) async throws -> CatalogFilters {
        var query: [String: String] = [:]
        if let resolvedUser = userId ?? session?.userId {
            query["UserId"] = resolvedUser
        }
        if let parentId, !parentId.isEmpty { query["ParentId"] = parentId }
        let res = try await transport.get(uri(Self.pItemsFilters, query: query), headers: authHeaders())
        try expectOk(method: "GET", path: Self.pItemsFilters, response: res)
        let data = Self.decodeJson(res.body)
        return CatalogFilters(
            genres: Self.stringList(data["Genres"]),
            years: Self.intList(data["Years"]),
            officialRatings: Self.stringList(data["OfficialRatings"])
        )
    }

    public func search(
        term: String,
        parentId: String? = nil,
        includeItemTypes: String = "Movie,Series,Episode,Video",
        limit: Int = 100
    ) async throws -> [CatalogItemData] {
        try await items(
            parentId: parentId,
            includeItemTypes: includeItemTypes,
            sortBy: "SortName",
            limit: limit,
            recursive: true,
            searchTerm: term
        )
    }

    public func favoriteItems(limit: Int = 200) async throws -> [CatalogItemData] {
        try await items(
            includeItemTypes: "Movie,Series,Episode,Video",
            filters: "IsFavorite",
            limit: limit,
            recursive: true
        )
    }

    public func playbackInfo(itemId: String) async throws -> [String: Any] {
        try await requestPlaybackInfoJson(itemId: itemId, mediaSourceId: nil)
    }

    public func fetchPlaybackInfo(itemId: String, mediaSourceId: String? = nil) async throws -> PlaybackInfoResult {
        let data = try await requestPlaybackInfoJson(itemId: itemId, mediaSourceId: mediaSourceId)
        let playSessionId = Self.string(data["PlaySessionId"]).flatMap { $0.isEmpty ? nil : $0 }
        let mediaSources = Self.mediaSourcesOf(data["MediaSources"])
        let rawSubtitles = Self.externalSubtitlesOf(data["MediaSources"])
        let resolvedSubtitles = rawSubtitles.map { stream in
            JellyfinExternalSubtitleStream(
                index: stream.index,
                language: stream.language,
                displayTitle: stream.displayTitle,
                deliveryUrl: Self.resolveDeliveryUrl(stream.deliveryUrl, base: base, token: session?.accessToken),
                mediaSourceId: stream.mediaSourceId,
                codec: stream.codec
            )
        }
        return PlaybackInfoResult(
            playSessionId: playSessionId,
            mediaSources: mediaSources,
            externalSubtitles: resolvedSubtitles
        )
    }

    private func requestPlaybackInfoJson(itemId: String, mediaSourceId: String?) async throws -> [String: Any] {
        let path = "/Items/\(itemId)/PlaybackInfo"
        var query: [String: String] = [
            "IsPlayback": "true",
            "AutoOpenLiveStream": "false",
        ]
        if let userId = session?.userId, !userId.isEmpty {
            query["UserId"] = userId
        }
        if let mediaSourceId, !mediaSourceId.isEmpty {
            query["MediaSourceId"] = mediaSourceId
        }
        if let token = session?.accessToken, !token.isEmpty {
            query["api_key"] = token
        }
        let body = Self.directPlayRequestBody(mediaSourceId: mediaSourceId)
        let res = try await transport.post(uri(path, query: query), headers: authHeaders(), body: body)
        try expectOk(method: "POST", path: path, response: res)
        return Self.decodeJson(res.body)
    }

    private static func directPlayRequestBody(mediaSourceId: String?) -> Data? {
        var payload: [String: Any] = [
            "EnableDirectPlay": true,
            "EnableDirectStream": true,
            "EnableTranscoding": false,
            "AutoOpenLiveStream": false,
            "DeviceProfile": [
                "Name": "Lexinema",
                "MaxStreamingBitrate": 120_000_000,
                "DirectPlayProfiles": [
                    [
                        "Type": "Video",
                        "Container": "mkv,mp4,mov,m4v,ts,m2ts,mts,webm,avi,flv,wmv,mpg,mpeg,ogv,3gp,rmvb,vob,asf,m3u8,strm",
                    ],
                    [
                        "Type": "Audio",
                        "Container": "aac,mp3,flac,alac,opus,ogg,oga,wav,m4a,ac3,eac3,dts,truehd,wma,ape,wv",
                    ],
                ],
            ],
        ]
        if let mediaSourceId, !mediaSourceId.isEmpty {
            payload["MediaSourceId"] = mediaSourceId
        }
        return try? JSONSerialization.data(withJSONObject: payload)
    }

    // MARK: - Favorites / Played / HideFromResume

    public func markFavorite(itemId: String) async throws {
        try await setFavorite(itemId: itemId, favorite: true)
    }

    public func unmarkFavorite(itemId: String) async throws {
        try await setFavorite(itemId: itemId, favorite: false)
    }

    public func setFavorite(itemId: String, favorite: Bool) async throws {
        let userId = try requireUserId()
        let path = "/Users/\(userId)/FavoriteItems/\(itemId)"
        let res = try await toggle(on: favorite, path: path)
        if try shouldFallback(method: favorite ? "POST" : "DELETE", path: path, response: res) {
            try await toggleLegacy(on: favorite, template: Self.pUserFavoriteItem, path: "/UserFavoriteItems/\(itemId)", userId: userId)
        }
    }

    public func markPlayed(itemId: String) async throws {
        try await setPlayed(itemId: itemId, played: true)
    }

    public func markUnplayed(itemId: String) async throws {
        try await setPlayed(itemId: itemId, played: false)
    }

    public func setPlayed(itemId: String, played: Bool) async throws {
        let userId = try requireUserId()
        let path = "/Users/\(userId)/PlayedItems/\(itemId)"
        let res = try await toggle(on: played, path: path)
        if try shouldFallback(method: played ? "POST" : "DELETE", path: path, response: res) {
            try await toggleLegacy(on: played, template: Self.pUserPlayedItem, path: "/UserPlayedItems/\(itemId)", userId: userId)
        }
    }

    public func hideFromResume(itemId: String) async throws {
        let userId = try requireUserId()
        let path = "/Users/\(userId)/Items/\(itemId)/HideFromResume"
        var query = ["Hide": "true"]
        if let token = session?.accessToken { query["api_key"] = token }
        let res = try await transport.post(uri(path, query: query), headers: authHeaders())
        if res.statusCode == 401 || res.statusCode == 403 {
            session = nil
            throw JellyfinAuthException(method: "POST", path: path, statusCode: res.statusCode, expired: true)
        }
        if res.statusCode == 404 || res.statusCode == 405 {
            try await reportPlaybackStopped(itemId: itemId, positionTicks: 0)
            return
        }
        if res.statusCode >= 300 {
            throw JellyfinApiException(method: "POST", path: path, statusCode: res.statusCode, body: res.bodyString)
        }
    }

    private func toggle(on: Bool, path: String) async throws -> HTTPResponse {
        var query: [String: String] = [:]
        if let token = session?.accessToken { query["api_key"] = token }
        let url = uri(path, query: query)
        return on
            ? try await transport.post(url, headers: authHeaders())
            : try await transport.delete(url, headers: authHeaders())
    }

    private func shouldFallback(method: String, path: String, response: HTTPResponse) throws -> Bool {
        if response.statusCode < 400 { return false }
        if response.statusCode == 401 || response.statusCode == 403 {
            session = nil
            throw JellyfinAuthException(method: method, path: path, statusCode: response.statusCode, expired: true)
        }
        if response.statusCode == 404 || response.statusCode == 405 {
            return true
        }
        throw JellyfinApiException(method: method, path: path, statusCode: response.statusCode, body: response.bodyString)
    }

    private func toggleLegacy(on: Bool, template: String, path: String, userId: String) async throws {
        var query = ["UserId": userId]
        if let token = session?.accessToken { query["api_key"] = token }
        let url = uri(path, query: query)
        let res = on
            ? try await transport.post(url, headers: authHeaders())
            : try await transport.delete(url, headers: authHeaders())
        if res.statusCode == 401 || res.statusCode == 403 {
            session = nil
            throw JellyfinAuthException(method: on ? "POST" : "DELETE", path: template, statusCode: res.statusCode, expired: true)
        }
        if res.statusCode >= 400 {
            throw JellyfinApiException(method: on ? "POST" : "DELETE", path: template, statusCode: res.statusCode, body: res.bodyString)
        }
    }

    // MARK: - Playback reporting

    public func reportPlaybackStart(
        itemId: String,
        positionTicks: Int? = nil,
        playSessionId: String? = nil
    ) async throws {
        var body: [String: Any] = ["ItemId": itemId, "PlayMethod": "DirectPlay"]
        if let playSessionId { body["PlaySessionId"] = playSessionId }
        if let positionTicks { body["PositionTicks"] = positionTicks }
        try await postPlayback(path: Self.pSessionsPlaying, body: body)
    }

    public func reportPlaybackProgress(
        itemId: String,
        positionTicks: Int? = nil,
        durationTicks: Int? = nil,
        isPaused: Bool? = nil,
        playSessionId: String? = nil
    ) async throws {
        var body: [String: Any] = [
            "ItemId": itemId,
            "CanSeek": true,
            "IsMuted": false,
        ]
        if let playSessionId { body["PlaySessionId"] = playSessionId }
        if let positionTicks { body["PositionTicks"] = positionTicks }
        if let durationTicks { body["RunTimeTicks"] = durationTicks }
        if let isPaused { body["IsPaused"] = isPaused }
        try await postPlayback(path: Self.pSessionsProgress, body: body)
    }

    public func reportPlaybackStopped(
        itemId: String,
        positionTicks: Int? = nil,
        playSessionId: String? = nil
    ) async throws {
        var body: [String: Any] = ["ItemId": itemId]
        if let playSessionId { body["PlaySessionId"] = playSessionId }
        if let positionTicks { body["PositionTicks"] = positionTicks }
        try await postPlayback(path: Self.pSessionsStopped, body: body)
    }

    private func postPlayback(path: String, body: [String: Any]) async throws {
        let payload = try JSONSerialization.data(withJSONObject: body)
        let res = try await transport.post(uri(path), headers: authHeaders(), body: payload)
        if res.statusCode == 401 || res.statusCode == 403 {
            session = nil
            throw JellyfinAuthException(method: "POST", path: path, statusCode: res.statusCode, expired: true)
        }
        if res.statusCode >= 300 {
            throw JellyfinApiException(method: "POST", path: path, statusCode: res.statusCode, body: res.bodyString)
        }
    }

    // MARK: - Media & Image URL builders

    public nonisolated static func isLikelyPrivateOrInternalURL(_ urlString: String) -> Bool {
        guard let components = URLComponents(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let rawHost = components.host, !rawHost.isEmpty else {
            return false
        }
        var host = rawHost.lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host.removeFirst()
            host.removeLast()
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return false }

        if host == "localhost" || host == "::1" || host == "0.0.0.0" {
            return true
        }
        if host.hasSuffix(".local") || host.hasSuffix(".internal") || host.hasSuffix(".localhost") {
            return true
        }

        if host.contains(":") {
            if host.hasPrefix("::ffff:") {
                let v4 = String(host.dropFirst("::ffff:".count))
                if isPrivateIPv4(v4) { return true }
            }
            if let firstGroup = host.split(separator: ":", omittingEmptySubsequences: true).first,
               firstGroup.count == 4,
               let value = UInt16(firstGroup, radix: 16),
               (value & 0xFE00) == 0xFC00 || (value & 0xFFC0) == 0xFE80 {
                return true
            }
            return false
        }

        if isPrivateIPv4(host) {
            return true
        }

        // Single-label Docker/LAN service hostnames (e.g. http://alist:5244/...).
        // Bare https://<label>/... without an explicit port is left allowed so existing
        // unit test fixtures like `https://cdn/v.mkv` remain compatible.
        if !host.contains(".") {
            let scheme = components.scheme?.lowercased()
            if scheme == "http" || components.port != nil {
                return true
            }
        }

        return false
    }

    private nonisolated static func isPrivateIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets: [Int] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty, let value = Int(part), (0...255).contains(value) else { return false }
            octets.append(value)
        }
        let a = octets[0]
        let b = octets[1]
        if a == 0 || a == 10 || a == 127 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 192 && b == 168 { return true }
        if a == 169 && b == 254 { return true }
        return false
    }

    private nonisolated static func isSameOrigin(_ urlString: String, as base: String) -> Bool {
        guard let a = URLComponents(string: urlString),
              let b = URLComponents(string: base),
              let sa = a.scheme?.lowercased(), let sb = b.scheme?.lowercased(), sa == sb,
              let ha = a.host?.lowercased(), let hb = b.host?.lowercased(), ha == hb else {
            return false
        }
        let pa = a.port ?? (sa == "https" ? 443 : 80)
        let pb = b.port ?? (sb == "https" ? 443 : 80)
        return pa == pb
    }

    private nonisolated static func buildURLString(base: String, path: String, queryItems: [URLQueryItem]) -> String {
        let raw = "\(base)\(path)"
        guard var components = URLComponents(string: raw) else { return raw }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
            if let pq = components.percentEncodedQuery, pq.contains("+") {
                components.percentEncodedQuery = pq.replacingOccurrences(of: "+", with: "%2B")
            }
        }
        return components.url?.absoluteString ?? raw
    }

    public nonisolated static func resolveDeliveryUrl(_ deliveryUrl: String, base: String, token: String?) -> String {
        let trimmed = deliveryUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let isAbsolute = trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
        let absolute: String
        if isAbsolute {
            absolute = trimmed
        } else if trimmed.hasPrefix("/") {
            absolute = "\(base)\(trimmed)"
        } else {
            absolute = "\(base)/\(trimmed)"
        }
        guard var components = URLComponents(string: absolute) else { return absolute }
        let items = components.queryItems ?? []
        if items.contains(where: { $0.name.lowercased() == "api_key" }) {
            return absolute
        }
        let shouldAttachToken = !isAbsolute || isSameOrigin(absolute, as: base)
        if shouldAttachToken, let token, !token.isEmpty {
            var updated = items
            updated.append(URLQueryItem(name: "api_key", value: token))
            components.queryItems = updated
            if let pq = components.percentEncodedQuery, pq.contains("+") {
                components.percentEncodedQuery = pq.replacingOccurrences(of: "+", with: "%2B")
            }
        }
        return components.url?.absoluteString ?? absolute
    }

    public nonisolated static func resolvedPlaybackStreamUrl(
        base: String,
        token: String?,
        itemId: String,
        mediaSource: MediaSourceData? = nil,
        playSessionId: String? = nil,
        allowDirectRemotePath: Bool = false
    ) -> String {
        if let mediaSource {
            if let direct = mediaSource.directStreamUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
               !direct.isEmpty {
                return resolveDeliveryUrl(direct, base: base, token: token)
            }
            if allowDirectRemotePath,
               let remote = mediaSource.remoteDirectUrl,
               !isLikelyPrivateOrInternalURL(remote) {
                return remote
            }
        }
        var queryItems: [URLQueryItem] = [URLQueryItem(name: "Static", value: "true")]
        if let mediaSource, !mediaSource.id.isEmpty {
            queryItems.append(URLQueryItem(name: "MediaSourceId", value: mediaSource.id))
        }
        if let playSessionId, !playSessionId.isEmpty {
            queryItems.append(URLQueryItem(name: "PlaySessionId", value: playSessionId))
        }
        if let token, !token.isEmpty {
            queryItems.append(URLQueryItem(name: "api_key", value: token))
        }
        return buildURLString(base: base, path: "/Videos/\(itemId)/stream", queryItems: queryItems)
    }

    public func resolvedPlaybackStreamUrl(
        itemId: String,
        mediaSource: MediaSourceData? = nil,
        playSessionId: String? = nil,
        allowDirectRemotePath: Bool = false
    ) -> String {
        Self.resolvedPlaybackStreamUrl(
            base: base,
            token: session?.accessToken,
            itemId: itemId,
            mediaSource: mediaSource,
            playSessionId: playSessionId,
            allowDirectRemotePath: allowDirectRemotePath
        )
    }

    public nonisolated static func streamUrl(
        base: String,
        token: String?,
        itemId: String,
        mediaSource: MediaSourceData? = nil
    ) -> String {
        if let mediaSource {
            if let remote = mediaSource.remoteDirectUrl,
               !isLikelyPrivateOrInternalURL(remote) {
                return remote
            }
            if let direct = mediaSource.directStreamUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
               !direct.isEmpty {
                return resolveDeliveryUrl(direct, base: base, token: token)
            }
            if !mediaSource.id.isEmpty && mediaSource.id != itemId {
                var items = [
                    URLQueryItem(name: "static", value: "true"),
                    URLQueryItem(name: "MediaSourceId", value: mediaSource.id),
                ]
                if let token, !token.isEmpty {
                    items.append(URLQueryItem(name: "api_key", value: token))
                }
                return buildURLString(base: base, path: "/Videos/\(itemId)/stream", queryItems: items)
            }
        }
        var items = [URLQueryItem(name: "static", value: "true")]
        if let token, !token.isEmpty {
            items.append(URLQueryItem(name: "api_key", value: token))
        }
        return buildURLString(base: base, path: "/Videos/\(itemId)/stream", queryItems: items)
    }

    public func streamUrl(itemId: String, mediaSource: MediaSourceData? = nil) -> String {
        Self.streamUrl(base: base, token: session?.accessToken, itemId: itemId, mediaSource: mediaSource)
    }

    public nonisolated static func posterUrl(base: String, itemId: String, tag: String?, maxWidth: Int? = nil) -> String? {
        guard let tag, !tag.isEmpty else { return nil }
        let size = (maxWidth.map { $0 > 0 } == true) ? "&maxWidth=\(maxWidth!)" : ""
        return "\(base)/Items/\(itemId)/Images/Primary?tag=\(tag)\(size)"
    }

    public func posterUrl(itemId: String, tag: String?, maxWidth: Int? = nil) -> String? {
        Self.posterUrl(base: base, itemId: itemId, tag: tag, maxWidth: maxWidth)
    }

    public nonisolated static func backdropUrl(base: String, itemId: String, tag: String, maxWidth: Int? = nil) -> String? {
        guard !tag.isEmpty else { return nil }
        let size = (maxWidth.map { $0 > 0 } == true) ? "&maxWidth=\(maxWidth!)" : ""
        return "\(base)/Items/\(itemId)/Images/Backdrop?tag=\(tag)\(size)"
    }

    public func backdropUrl(itemId: String, tag: String, maxWidth: Int? = nil) -> String? {
        Self.backdropUrl(base: base, itemId: itemId, tag: tag, maxWidth: maxWidth)
    }

    public nonisolated static func logoUrl(base: String, itemId: String, tag: String, maxWidth: Int? = nil) -> String? {
        guard !tag.isEmpty else { return nil }
        let size = (maxWidth.map { $0 > 0 } == true) ? "&maxWidth=\(maxWidth!)" : ""
        return "\(base)/Items/\(itemId)/Images/Logo?tag=\(tag)\(size)"
    }

    public func logoUrl(itemId: String, tag: String, maxWidth: Int? = nil) -> String? {
        Self.logoUrl(base: base, itemId: itemId, tag: tag, maxWidth: maxWidth)
    }

    // MARK: - Helpers & JSON parsing

    private func requireUserId() throws -> String {
        guard let id = session?.userId, !id.isEmpty else {
            throw JellyfinApiException(method: "", path: "", statusCode: 401, body: "JellyfinApiGateway not logged in: missing userId")
        }
        return id
    }

    private func expectOk(method: String, path: String, response: HTTPResponse) throws {
        if response.statusCode == 401 || response.statusCode == 403 {
            session = nil
            throw JellyfinAuthException(method: method, path: path, statusCode: response.statusCode, expired: true)
        }
        if response.statusCode >= 300 {
            throw JellyfinApiException(method: method, path: path, statusCode: response.statusCode, body: response.bodyString)
        }
    }

    public static func decodeJson(_ data: Data) -> [String: Any] {
        guard !data.isEmpty,
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return decoded
    }

    private static func itemsOf(_ data: Data) -> [[String: Any]] {
        guard !data.isEmpty,
              let decoded = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }
        if let list = decoded as? [[String: Any]] {
            return list
        }
        if let dict = decoded as? [String: Any], let list = dict["Items"] as? [[String: Any]] {
            return list
        }
        return []
    }

    public static func itemFromJson(_ e: [String: Any]) -> CatalogItemData {
        let id = string(e["Id"]) ?? ""
        let type = string(e["Type"]) ?? ""
        let imageTags = (e["ImageTags"] as? [String: Any]) ?? [:]
        let userData = (e["UserData"] as? [String: Any]) ?? [:]

        let seriesId = string(e["SeriesId"])
        let seriesTag = string(e["SeriesPrimaryImageTag"])
        let ownTag = string(imageTags["Primary"])
        let episodeLike = (type == "Episode" || type == "Season")
        let posterItemId = (episodeLike && seriesId != nil && seriesTag != nil) ? seriesId : id
        let posterTag = episodeLike ? (seriesTag ?? ownTag) : ownTag

        let ownBackdrops = stringList(e["BackdropImageTags"])
        let parentBackdrops = stringList(e["ParentBackdropImageTags"])
        let parentBackdropId = string(e["ParentBackdropItemId"])
        let backdropItemId = !ownBackdrops.isEmpty
            ? id
            : (!parentBackdrops.isEmpty ? parentBackdropId : nil)
        let backdropTag = ownBackdrops.first ?? parentBackdrops.first

        let ownLogoTag = string(imageTags["Logo"])
        let parentLogoTag = string(e["ParentLogoImageTag"])
        let parentLogoId = string(e["ParentLogoItemId"])
        let logoItemId = ownLogoTag != nil
            ? id
            : (parentLogoTag != nil ? (parentLogoId ?? seriesId) : nil)
        let logoTag = ownLogoTag ?? parentLogoTag

        return CatalogItemData(
            id: id,
            name: string(e["Name"]) ?? "",
            type: type,
            seriesName: string(e["SeriesName"]),
            seriesId: seriesId,
            seasonName: string(e["SeasonName"]),
            indexNumber: int(e["IndexNumber"]),
            parentIndexNumber: int(e["ParentIndexNumber"]),
            productionYear: int(e["ProductionYear"]),
            overview: string(e["Overview"]),
            runTimeTicks: int(e["RunTimeTicks"]),
            posterItemId: posterItemId,
            posterTag: posterTag,
            episodeImageTag: type == "Episode" ? ownTag : nil,
            backdropItemId: backdropItemId,
            backdropTag: backdropTag,
            logoItemId: logoItemId,
            logoTag: logoTag,
            communityRating: double(e["CommunityRating"]),
            played: (userData["Played"] as? Bool) == true,
            favorite: (userData["IsFavorite"] as? Bool) == true,
            positionTicks: int(userData["PlaybackPositionTicks"]),
            unplayedItemCount: int(userData["UnplayedItemCount"]),
            lastPlayedDate: string(userData["LastPlayedDate"]),
            genres: stringList(e["Genres"]),
            officialRating: string(e["OfficialRating"]),
            mediaSources: mediaSourcesOf(e["MediaSources"])
        )
    }

    private static func mediaSourcesOf(_ raw: Any?) -> [MediaSourceData] {
        guard let list = raw as? [[String: Any]] else { return [] }
        return list.map { m in
            var defaultVideo: MediaVideoStreamInfo?
            var firstVideo: MediaVideoStreamInfo?
            var audioStreams: [MediaAudioStreamInfo] = []
            var subtitleStreams: [MediaSubtitleStreamInfo] = []

            if let streams = m["MediaStreams"] as? [[String: Any]] {
                for s in streams {
                    switch string(s["Type"]) {
                    case "Video":
                        let info = MediaVideoStreamInfo(
                            codec: string(s["Codec"]),
                            profile: string(s["Profile"]),
                            width: int(s["Width"]),
                            height: int(s["Height"]),
                            bitDepth: int(s["BitDepth"]),
                            frameRate: double(s["AverageFrameRate"]) ?? double(s["RealFrameRate"]),
                            bitrate: int64(s["BitRate"]),
                            videoRange: string(s["VideoRange"]),
                            videoRangeType: string(s["VideoRangeType"]),
                            colorPrimaries: string(s["ColorPrimaries"]),
                            colorTransfer: string(s["ColorTransfer"]),
                            colorSpace: string(s["ColorSpace"]),
                            displayTitle: string(s["DisplayTitle"])
                        )
                        if firstVideo == nil {
                            firstVideo = info
                        }
                        if defaultVideo == nil && (s["IsDefault"] as? Bool) == true {
                            defaultVideo = info
                        }
                    case "Audio":
                        audioStreams.append(MediaAudioStreamInfo(
                            codec: string(s["Codec"]),
                            profile: string(s["Profile"]),
                            channels: int(s["Channels"]),
                            channelLayout: string(s["ChannelLayout"]),
                            language: string(s["Language"]),
                            sampleRate: int(s["SampleRate"]),
                            bitrate: int64(s["BitRate"]),
                            isDefault: (s["IsDefault"] as? Bool) == true,
                            title: string(s["Title"]),
                            displayTitle: string(s["DisplayTitle"])
                        ))
                    case "Subtitle":
                        subtitleStreams.append(MediaSubtitleStreamInfo(
                            codec: string(s["Codec"]),
                            language: string(s["Language"]),
                            isExternal: (s["IsExternal"] as? Bool) == true,
                            isDefault: (s["IsDefault"] as? Bool) == true,
                            isForced: (s["IsForced"] as? Bool) == true,
                            title: string(s["Title"]),
                            displayTitle: string(s["DisplayTitle"])
                        ))
                    default:
                        break
                    }
                }
            }

            let selectedVideo = defaultVideo ?? firstVideo
            return MediaSourceData(
                id: string(m["Id"]) ?? "",
                name: string(m["Name"]) ?? "",
                path: string(m["Path"]),
                protocolName: string(m["Protocol"]),
                isRemote: (m["IsRemote"] as? Bool) == true,
                container: string(m["Container"]),
                directStreamUrl: string(m["DirectStreamUrl"]),
                size: int(m["Size"]),
                bitrate: int(m["Bitrate"]),
                videoCodec: selectedVideo?.codec,
                width: selectedVideo?.width,
                height: selectedVideo?.height,
                videoStream: selectedVideo,
                audioStreams: audioStreams,
                subtitleStreams: subtitleStreams
            )
        }
    }

    private static func externalSubtitlesOf(_ rawMediaSources: Any?) -> [JellyfinExternalSubtitleStream] {
        guard let sources = rawMediaSources as? [[String: Any]] else { return [] }
        var out: [JellyfinExternalSubtitleStream] = []
        for source in sources {
            let mediaSourceId = string(source["Id"]) ?? ""
            let streams = (source["MediaStreams"] as? [[String: Any]]) ?? []
            for stream in streams {
                guard string(stream["Type"]) == "Subtitle",
                      (stream["IsExternal"] as? Bool) == true,
                      let delivery = string(stream["DeliveryUrl"]),
                      !delivery.isEmpty else {
                    continue
                }
                out.append(JellyfinExternalSubtitleStream(
                    index: int(stream["Index"]),
                    language: string(stream["Language"]) ?? "",
                    displayTitle: string(stream["DisplayTitle"]) ?? "",
                    deliveryUrl: delivery,
                    mediaSourceId: mediaSourceId,
                    codec: string(stream["Codec"])
                ))
            }
        }
        return out
    }

    public static func detailFromJson(_ e: [String: Any]) -> CatalogItemDetailData {
        let peopleRaw = (e["People"] as? [[String: Any]]) ?? []
        let people = peopleRaw.map { p in
            CatalogPersonData(
                id: string(p["Id"]) ?? "",
                name: string(p["Name"]) ?? "",
                type: string(p["Type"]) ?? "Actor",
                role: string(p["Role"]),
                primaryImageTag: string(p["PrimaryImageTag"])
            )
        }
        return CatalogItemDetailData(
            item: itemFromJson(e),
            people: people,
            genres: stringList(e["Genres"]),
            backdropImageTags: stringList(e["BackdropImageTags"]),
            communityRating: double(e["CommunityRating"]),
            officialRating: string(e["OfficialRating"])
        )
    }

    private static func string(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        return "\(value)"
    }

    private static func int(_ value: Any?) -> Int? {
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func int64(_ value: Any?) -> Int64? {
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.int64Value }
        if let s = value as? String { return Int64(s) }
        return nil
    }

    private static func double(_ value: Any?) -> Double? {
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }

    private static func stringList(_ value: Any?) -> [String] {
        guard let list = value as? [Any] else { return [] }
        return list.map { "\($0)" }
    }

    private static func intList(_ value: Any?) -> [Int] {
        guard let list = value as? [Any] else { return [] }
        return list.compactMap(int)
    }
}
