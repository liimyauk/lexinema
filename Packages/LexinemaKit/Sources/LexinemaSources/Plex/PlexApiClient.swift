import Foundation
import LexinemaCore

// MARK: - Plex models & exceptions

public struct PlexPin: Sendable, Equatable {
    public let id: String
    public let code: String
    public let authToken: String?

    public init(id: String, code: String, authToken: String? = nil) {
        self.id = id
        self.code = code
        self.authToken = (authToken?.isEmpty == true) ? nil : authToken
    }

    public var authorized: Bool { authToken?.isEmpty == false }
}

public struct PlexConnection: Sendable, Equatable {
    public let uri: String
    public let local: Bool
    public let relay: Bool
    public let protocolName: String?

    public init(uri: String, local: Bool = false, relay: Bool = false, protocolName: String? = nil) {
        self.uri = uri
        self.local = local
        self.relay = relay
        self.protocolName = protocolName
    }

    public static func fromJson(_ j: [String: Any]) -> PlexConnection {
        PlexConnection(
            uri: (j["uri"] as? String) ?? "",
            local: (j["local"] as? Bool) == true,
            relay: (j["relay"] as? Bool) == true,
            protocolName: j["protocol"] as? String
        )
    }
}

public struct PlexResource: Sendable, Equatable {
    public let name: String
    public let clientIdentifier: String
    public let provides: String
    public let accessToken: String?
    public let connections: [PlexConnection]

    public init(
        name: String,
        clientIdentifier: String,
        provides: String,
        accessToken: String? = nil,
        connections: [PlexConnection] = []
    ) {
        self.name = name
        self.clientIdentifier = clientIdentifier
        self.provides = provides
        self.accessToken = (accessToken?.isEmpty == true) ? nil : accessToken
        self.connections = connections
    }

    public var isServer: Bool { provides.contains("server") }

    public var bestConnection: PlexConnection? {
        if let https = connections.first(where: { $0.uri.hasPrefix("https://") }) {
            return https
        }
        return connections.first
    }

    public static func fromJson(_ j: [String: Any]) -> PlexResource {
        let conns = (j["connections"] as? [[String: Any]] ?? []).map(PlexConnection.fromJson)
        return PlexResource(
            name: (j["name"] as? String) ?? "",
            clientIdentifier: (j["clientIdentifier"] as? String) ?? "",
            provides: (j["provides"] as? String) ?? "",
            accessToken: j["accessToken"] as? String,
            connections: conns
        )
    }
}

public struct PlexSection: Sendable, Equatable {
    public let key: String
    public let title: String
    public let type: String
    public let thumb: String?

    public init(key: String, title: String, type: String, thumb: String? = nil) {
        self.key = key
        self.title = title
        self.type = type
        self.thumb = thumb
    }

    public static func fromJson(_ j: [String: Any]) -> PlexSection {
        PlexSection(
            key: (j["key"] as? String) ?? (j["key"].map { "\($0)" } ?? ""),
            title: (j["title"] as? String) ?? "",
            type: (j["type"] as? String) ?? "",
            thumb: j["thumb"] as? String
        )
    }
}

public struct PlexMarker: Sendable, Equatable {
    public let type: String
    public let startMs: Int
    public let endMs: Int

    public init(type: String, startMs: Int, endMs: Int) {
        self.type = type
        self.startMs = startMs
        self.endMs = endMs
    }

    public var serverSegment: ServerMediaSegment {
        let normalizedType = type.lowercased() == "intro" ? "Intro" : (type.lowercased() == "credits" ? "Credits" : type)
        return ServerMediaSegment(type: normalizedType, startMs: startMs, endMs: endMs, origin: .server)
    }
}

public struct PlexRole: Sendable, Equatable {
    public let id: String
    public let tag: String
    public let role: String?
    public let thumb: String?
}

public struct PlexMediaVersion: Sendable, Equatable {
    public let id: String
    public let partKey: String?
    public let container: String?
    public let sizeBytes: Int64?
    public let bitrate: Int64?
    public let width: Int?
    public let height: Int?
    public let videoCodec: String?
    public let filePath: String?
    public let videoStream: MediaVideoStreamInfo?
    public let audioStreams: [MediaAudioStreamInfo]
    public let subtitleStreams: [MediaSubtitleStreamInfo]

    public init(
        id: String,
        partKey: String? = nil,
        container: String? = nil,
        sizeBytes: Int64? = nil,
        bitrate: Int64? = nil,
        width: Int? = nil,
        height: Int? = nil,
        videoCodec: String? = nil,
        filePath: String? = nil,
        videoStream: MediaVideoStreamInfo? = nil,
        audioStreams: [MediaAudioStreamInfo] = [],
        subtitleStreams: [MediaSubtitleStreamInfo] = []
    ) {
        self.id = id
        self.partKey = partKey
        self.container = container
        self.sizeBytes = sizeBytes
        self.bitrate = bitrate
        self.width = width
        self.height = height
        self.videoCodec = videoCodec
        self.filePath = filePath
        self.videoStream = videoStream
        self.audioStreams = audioStreams
        self.subtitleStreams = subtitleStreams
    }
}

public struct PlexItem: Sendable, Equatable {
    public let ratingKey: String
    public let title: String
    public let type: String?
    public let year: Int?
    public let summary: String?
    public let thumb: String?
    public let art: String?
    public let rating: Double?
    public let contentRating: String?
    public let partKey: String?
    public let durationMs: Int?
    public let viewOffsetMs: Int?
    public let viewCount: Int?
    public let parentRatingKey: String?
    public let grandparentRatingKey: String?
    public let grandparentTitle: String?
    public let parentIndex: Int?
    public let index: Int?
    public let genres: [String]
    public let roles: [PlexRole]
    public let markers: [PlexMarker]
    public let mediaVersions: [PlexMediaVersion]

    public init(
        ratingKey: String,
        title: String,
        type: String? = nil,
        year: Int? = nil,
        summary: String? = nil,
        thumb: String? = nil,
        art: String? = nil,
        rating: Double? = nil,
        contentRating: String? = nil,
        partKey: String? = nil,
        durationMs: Int? = nil,
        viewOffsetMs: Int? = nil,
        viewCount: Int? = nil,
        parentRatingKey: String? = nil,
        grandparentRatingKey: String? = nil,
        grandparentTitle: String? = nil,
        parentIndex: Int? = nil,
        index: Int? = nil,
        genres: [String] = [],
        roles: [PlexRole] = [],
        markers: [PlexMarker] = [],
        mediaVersions: [PlexMediaVersion] = []
    ) {
        self.ratingKey = ratingKey
        self.title = title
        self.type = type
        self.year = year
        self.summary = summary
        self.thumb = thumb
        self.art = art
        self.rating = rating
        self.contentRating = contentRating
        self.partKey = partKey
        self.durationMs = durationMs
        self.viewOffsetMs = viewOffsetMs
        self.viewCount = viewCount
        self.parentRatingKey = parentRatingKey
        self.grandparentRatingKey = grandparentRatingKey
        self.grandparentTitle = grandparentTitle
        self.parentIndex = parentIndex
        self.index = index
        self.genres = genres
        self.roles = roles
        self.markers = markers
        self.mediaVersions = mediaVersions
    }

    public var hasResume: Bool { (viewOffsetMs ?? 0) > 0 }
    public var isPlayed: Bool { (viewCount ?? 0) > 0 }

    public static func fromJson(_ j: [String: Any]) -> PlexItem {
        let ratingKey = j["ratingKey"].map { "\($0)" } ?? ""
        let mediaList = j["Media"] as? [[String: Any]] ?? []
        let mediaVersions = parseMediaVersions(mediaList, fallbackIdPrefix: ratingKey)
        let partKey = mediaVersions.first?.partKey

        let genres = (j["Genre"] as? [[String: Any]] ?? []).compactMap { $0["tag"] as? String }
        let roles = (j["Role"] as? [[String: Any]] ?? []).compactMap { r -> PlexRole? in
            guard let tag = r["tag"] as? String else { return nil }
            let id = r["id"].map { "\($0)" } ?? tag
            return PlexRole(id: id, tag: tag, role: r["role"] as? String, thumb: r["thumb"] as? String)
        }
        let markers = (j["Marker"] as? [[String: Any]] ?? []).compactMap { m -> PlexMarker? in
            guard let type = m["type"] as? String,
                  let start = parseInt(m["startTimeOffset"]),
                  let end = parseInt(m["endTimeOffset"]),
                  end > start else { return nil }
            return PlexMarker(type: type, startMs: start, endMs: end)
        }
        return PlexItem(
            ratingKey: ratingKey,
            title: (j["title"] as? String) ?? "",
            type: j["type"] as? String,
            year: parseInt(j["year"]),
            summary: j["summary"] as? String,
            thumb: j["thumb"] as? String,
            art: j["art"] as? String,
            rating: parseDouble(j["rating"]),
            contentRating: j["contentRating"] as? String,
            partKey: partKey,
            durationMs: parseInt(j["duration"]),
            viewOffsetMs: parseInt(j["viewOffset"]),
            viewCount: parseInt(j["viewCount"]),
            parentRatingKey: j["parentRatingKey"].map { "\($0)" },
            grandparentRatingKey: j["grandparentRatingKey"].map { "\($0)" },
            grandparentTitle: j["grandparentTitle"] as? String,
            parentIndex: parseInt(j["parentIndex"]),
            index: parseInt(j["index"]),
            genres: genres,
            roles: roles,
            markers: markers,
            mediaVersions: mediaVersions
        )
    }

    private static func parseMediaVersions(_ mediaList: [[String: Any]], fallbackIdPrefix: String) -> [PlexMediaVersion] {
        var versions: [PlexMediaVersion] = []
        versions.reserveCapacity(mediaList.count)
        for (idx, media) in mediaList.enumerated() {
            let parts = media["Part"] as? [[String: Any]] ?? []
            let firstPart = parts.first
            let rawPartKey = (firstPart?["key"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let container = parseString(media["container"]) ?? parseString(firstPart?["container"])
            let sizeBytes = parseInt64(firstPart?["size"])
            // Plex reports Media.bitrate and Stream.bitrate in kbps.
            let mediaBitrateBps = parseInt64(media["bitrate"]).map { $0 * 1000 }
            let mediaWidth = parseInt(media["width"])
            let mediaHeight = parseInt(media["height"])
            let mediaVideoCodec = parseString(media["videoCodec"])
            let mediaVideoProfile = parseString(media["videoProfile"])
            let mediaFrameRate = parseDouble(media["videoFrameRate"])
            let filePath = MediaTechSpecFormatter.sanitizeFilePath(parseString(firstPart?["file"]))

            var defaultVideo: MediaVideoStreamInfo?
            var firstVideo: MediaVideoStreamInfo?
            var audioStreams: [MediaAudioStreamInfo] = []
            var subtitleStreams: [MediaSubtitleStreamInfo] = []

            for part in parts {
                guard let streams = part["Stream"] as? [[String: Any]] else { continue }
                for s in streams {
                    guard let streamType = parseInt(s["streamType"]) else { continue }
                    switch streamType {
                    case 1:
                        let colorTrc = parseString(s["colorTrc"])
                        let doviPresent = (s["DOVIPresent"] as? Bool) == true
                            || parseInt(s["DOVIPresent"]) == 1
                            || s["DOVIProfile"] != nil
                        let trcLower = colorTrc?.lowercased()
                        let videoRange: String?
                        let videoRangeType: String?
                        if doviPresent {
                            videoRange = "HDR"
                            if trcLower == "smpte2084" || trcLower == "pq" {
                                videoRangeType = "DOVIWithHDR10"
                            } else if trcLower == "arib-std-b67" || trcLower == "hlg" {
                                videoRangeType = "DOVIWithHLG"
                            } else {
                                videoRangeType = "DOVI"
                            }
                        } else if trcLower == "smpte2084" || trcLower == "pq" {
                            videoRange = "HDR"
                            videoRangeType = "HDR10"
                        } else if trcLower == "arib-std-b67" || trcLower == "hlg" {
                            videoRange = "HDR"
                            videoRangeType = "HLG"
                        } else {
                            videoRange = parseString(s["videoRange"])
                            videoRangeType = nil
                        }
                        let info = MediaVideoStreamInfo(
                            codec: parseString(s["codec"]),
                            profile: parseString(s["profile"]),
                            width: parseInt(s["width"]),
                            height: parseInt(s["height"]),
                            bitDepth: parseInt(s["bitDepth"]),
                            frameRate: parseDouble(s["frameRate"]),
                            bitrate: parseInt64(s["bitrate"]).map { $0 * 1000 },
                            videoRange: videoRange,
                            videoRangeType: videoRangeType,
                            colorPrimaries: parseString(s["colorPrimaries"]),
                            colorTransfer: colorTrc,
                            colorSpace: parseString(s["colorSpace"]),
                            displayTitle: parseString(s["extendedDisplayTitle"]) ?? parseString(s["displayTitle"])
                        )
                        if firstVideo == nil { firstVideo = info }
                        if defaultVideo == nil && (isTruthyFlag(s["selected"]) || isTruthyFlag(s["default"])) {
                            defaultVideo = info
                        }
                    case 2:
                        audioStreams.append(MediaAudioStreamInfo(
                            codec: parseString(s["codec"]),
                            profile: parseString(s["profile"]),
                            channels: parseInt(s["channels"]),
                            channelLayout: parseString(s["audioChannelLayout"]),
                            language: parseString(s["languageCode"]) ?? parseString(s["language"]),
                            sampleRate: parseInt(s["samplingRate"]),
                            bitrate: parseInt64(s["bitrate"]).map { $0 * 1000 },
                            isDefault: isTruthyFlag(s["selected"]) || isTruthyFlag(s["default"]),
                            title: parseString(s["title"]),
                            displayTitle: parseString(s["extendedDisplayTitle"]) ?? parseString(s["displayTitle"])
                        ))
                    case 3:
                        let externalKey = parseString(s["key"])
                        subtitleStreams.append(MediaSubtitleStreamInfo(
                            codec: parseString(s["codec"]),
                            language: parseString(s["languageCode"]) ?? parseString(s["language"]),
                            isExternal: (externalKey != nil) || isTruthyFlag(s["external"]),
                            isDefault: isTruthyFlag(s["selected"]) || isTruthyFlag(s["default"]),
                            isForced: isTruthyFlag(s["forced"]),
                            title: parseString(s["title"]),
                            displayTitle: parseString(s["extendedDisplayTitle"]) ?? parseString(s["displayTitle"])
                        ))
                    default:
                        break
                    }
                }
            }

            let mediaLevelVideo = MediaVideoStreamInfo(
                codec: mediaVideoCodec,
                profile: mediaVideoProfile,
                width: mediaWidth,
                height: mediaHeight,
                frameRate: mediaFrameRate
            )
            let chosenVideo = (defaultVideo ?? firstVideo).map { $0.merged(fallback: mediaLevelVideo) }
                ?? (mediaLevelVideo.isEmpty ? nil : mediaLevelVideo)

            let mediaId = parseString(media["id"])
                ?? parseString(firstPart?["id"])
                ?? "\(fallbackIdPrefix)-\(idx)"

            versions.append(PlexMediaVersion(
                id: mediaId,
                partKey: rawPartKey,
                container: container,
                sizeBytes: sizeBytes,
                bitrate: mediaBitrateBps,
                width: chosenVideo?.width ?? mediaWidth,
                height: chosenVideo?.height ?? mediaHeight,
                videoCodec: chosenVideo?.codec ?? mediaVideoCodec,
                filePath: filePath,
                videoStream: chosenVideo,
                audioStreams: audioStreams,
                subtitleStreams: subtitleStreams
            ))
        }
        return versions
    }

    private static func isTruthyFlag(_ raw: Any?) -> Bool {
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.intValue != 0 }
        if let s = raw as? String {
            let lower = s.lowercased()
            return lower == "1" || lower == "true"
        }
        return false
    }

    private static func parseString(_ raw: Any?) -> String? {
        guard let raw, !(raw is NSNull) else { return nil }
        let s = "\(raw)".trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    private static func parseInt(_ raw: Any?) -> Int? {
        if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.intValue }
        if let s = raw as? String { return Int(s) }
        return nil
    }

    private static func parseInt64(_ raw: Any?) -> Int64? {
        if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.int64Value }
        if let s = raw as? String { return Int64(s) }
        return nil
    }

    private static func parseDouble(_ raw: Any?) -> Double? {
        if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.doubleValue }
        if let s = raw as? String { return Double(s) }
        return nil
    }
}

public struct PlexApiException: Error, Sendable, Equatable, CustomStringConvertible {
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

    public var description: String { "PlexApiException \(method) \(path) -> \(statusCode)" }
}

// MARK: - Plex API Client

/// Full Plex REST client (plex.tv PIN auth/resources + Plex Media Server library/markers/timeline).
public actor PlexApiClient {
    public static let plexTvBase = "https://plex.tv/api/v2/"
    public static let authPage = "https://app.plex.tv/auth"
    public static let discoverBase = "https://discover.provider.plex.tv"

    public static let contractPaths: [String] = [
        "/pins",
        "/pins/{id}",
        "/resources",
        "/library/sections",
        "/library/sections/{key}/all",
    ]

    public nonisolated let base: String
    public nonisolated let sourceId: String
    public nonisolated let clientIdentifier: String
    public nonisolated let product: String
    public nonisolated let version: String
    public nonisolated let platform: String
    public nonisolated let device: String
    public nonisolated let subsystem: String
    public nonisolated let userAgent: String
    public nonisolated let log: AppLog?

    private var transport: any HTTPTransport

    public init(
        transport: (any HTTPTransport)? = nil,
        log: AppLog? = nil,
        sourceId: String = "",
        clientIdentifier: String = "lexinema-plex",
        product: String = "Lexinema",
        version: String = "1.0.0",
        platform: String = "macOS",
        device: String = "Mac",
        baseUrl: String = plexTvBase,
        subsystem: String = "lexinema.source.plex",
        userAgent: String = LexinemaHTTP.defaultUserAgent
    ) {
        self.userAgent = userAgent
        self.transport = transport ?? URLSessionHTTPTransport(userAgent: userAgent)
        self.log = log
        self.sourceId = sourceId
        self.clientIdentifier = clientIdentifier
        self.product = product
        self.version = version
        self.platform = platform
        self.device = device
        self.base = Self.normalize(baseUrl)
        self.subsystem = subsystem
    }

    public func setTransport(_ newTransport: any HTTPTransport) {
        transport = newTransport
    }

    public func currentTransport() -> any HTTPTransport {
        transport
    }

    public nonisolated var prefix: String { sourceId.isEmpty ? "" : "source=\(sourceId) " }

    public nonisolated var headers: [String: String] {
        [
            "Accept": "application/json",
            "User-Agent": userAgent,
            "X-Plex-Client-Identifier": clientIdentifier,
            "X-Plex-Product": product,
            "X-Plex-Version": version,
            "X-Plex-Platform": platform,
            "X-Plex-Device": device,
        ]
    }

    public nonisolated func uri(_ path: String, query: [String: String] = [:]) -> URL {
        let clean = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let raw = "\(base)/\(clean)"
        guard var components = URLComponents(string: raw) else {
            return URL(string: raw)!
        }
        if !query.isEmpty {
            components.queryItems = query
                .sorted(by: { $0.key < $1.key })
                .map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return components.url ?? URL(string: raw)!
    }

    private func serverURL(_ serverBase: String, path: String, query: [String: String] = [:]) -> URL {
        let cleanPath = path.hasPrefix("/") ? path : "/\(path)"
        let raw = "\(Self.normalize(serverBase))\(cleanPath)"
        guard var components = URLComponents(string: raw) else {
            return URL(string: raw)!
        }
        if !query.isEmpty {
            components.queryItems = query
                .sorted(by: { $0.key < $1.key })
                .map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return components.url ?? URL(string: raw)!
    }

    // MARK: - PIN Auth

    public func createPin() async throws -> PlexPin {
        let res = try await transport.post(uri("pins", query: ["strong": "true"]), headers: headers)
        try expectOk(method: "POST", path: "/pins", response: res)
        let data = Self.jsonDict(res.body)
        return PlexPin(
            id: data["id"].map { "\($0)" } ?? "",
            code: (data["code"] as? String) ?? "",
            authToken: data["authToken"] as? String
        )
    }

    public func checkPin(id: String) async throws -> PlexPin {
        let res = try await transport.get(uri("pins/\(id)"), headers: headers)
        try expectOk(method: "GET", path: "/pins/{id}", response: res)
        let data = Self.jsonDict(res.body)
        return PlexPin(
            id: data["id"].map { "\($0)" } ?? id,
            code: (data["code"] as? String) ?? "",
            authToken: data["authToken"] as? String
        )
    }

    public nonisolated func authorizationUrl(code: String) -> String {
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "clientID", value: clientIdentifier),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "context[device][product]", value: product),
        ]
        let query = components.percentEncodedQuery ?? ""
        return "\(Self.authPage)#?\(query)"
    }

    // MARK: - Resources

    public func resources(token: String) async throws -> [PlexResource] {
        var reqHeaders = headers
        reqHeaders["X-Plex-Token"] = token
        let res = try await transport.get(
            uri("/resources", query: ["includeHttps": "1", "includeRelay": "1"]),
            headers: reqHeaders
        )
        try expectOk(method: "GET", path: "/resources", response: res)
        return Self.jsonList(res.body).map(PlexResource.fromJson)
    }

    // MARK: - Library browsing

    public func librarySections(serverBase: String, token: String) async throws -> [PlexSection] {
        let url = serverURL(serverBase, path: "/library/sections", query: ["X-Plex-Token": token])
        let res = try await transport.get(url, headers: headers)
        try expectOk(method: "GET", path: "/library/sections", response: res)
        return Self.containerItems(Self.jsonDict(res.body)).map(PlexSection.fromJson)
    }

    public func sectionItems(
        serverBase: String,
        token: String,
        key: String,
        start: Int? = nil,
        size: Int? = nil,
        sort: String? = nil,
        filters: [String: String] = [:]
    ) async throws -> (items: [PlexItem], totalSize: Int) {
        var query = filters
        query["X-Plex-Token"] = token
        if let start { query["X-Plex-Container-Start"] = "\(start)" }
        if let size { query["X-Plex-Container-Size"] = "\(size)" }
        if let sort, !sort.isEmpty { query["sort"] = sort }

        let url = serverURL(serverBase, path: "/library/sections/\(key)/all", query: query)
        let res = try await transport.get(url, headers: headers)
        try expectOk(method: "GET", path: "/library/sections/{key}/all", response: res)
        let dict = Self.jsonDict(res.body)
        let items = Self.containerItems(dict).map(PlexItem.fromJson)
        let container = dict["MediaContainer"] as? [String: Any]
        let total = (container?["totalSize"] as? NSNumber)?.intValue ?? items.count
        return (items, total)
    }

    public func continueWatching(serverBase: String, token: String, size: Int = 20) async throws -> [PlexItem] {
        let url = serverURL(serverBase, path: "/hubs/continueWatching", query: [
            "X-Plex-Token": token,
            "X-Plex-Container-Size": "\(size)",
        ])
        let res = try await transport.get(url, headers: headers)
        try expectOk(method: "GET", path: "/hubs/continueWatching", response: res)
        return Self.containerItems(Self.jsonDict(res.body)).map(PlexItem.fromJson)
    }

    public func onDeck(serverBase: String, token: String, size: Int = 20) async throws -> [PlexItem] {
        let url = serverURL(serverBase, path: "/library/onDeck", query: [
            "X-Plex-Token": token,
            "X-Plex-Container-Size": "\(size)",
        ])
        let res = try await transport.get(url, headers: headers)
        try expectOk(method: "GET", path: "/library/onDeck", response: res)
        return Self.containerItems(Self.jsonDict(res.body)).map(PlexItem.fromJson)
    }

    public func recentlyAdded(serverBase: String, token: String, size: Int = 20) async throws -> [PlexItem] {
        let url = serverURL(serverBase, path: "/library/recentlyAdded", query: [
            "X-Plex-Token": token,
            "X-Plex-Container-Size": "\(size)",
        ])
        let res = try await transport.get(url, headers: headers)
        try expectOk(method: "GET", path: "/library/recentlyAdded", response: res)
        return Self.containerItems(Self.jsonDict(res.body)).map(PlexItem.fromJson)
    }

    public func itemMetadata(
        serverBase: String,
        token: String,
        ratingKey: String,
        includeMarkers: Bool = true
    ) async throws -> PlexItem? {
        var query = ["X-Plex-Token": token]
        if includeMarkers { query["includeMarkers"] = "1" }
        let url = serverURL(serverBase, path: "/library/metadata/\(ratingKey)", query: query)
        let res = try await transport.get(url, headers: headers)
        try expectOk(method: "GET", path: "/library/metadata/{id}", response: res)
        return Self.containerItems(Self.jsonDict(res.body)).first.map(PlexItem.fromJson)
    }

    public func children(serverBase: String, token: String, ratingKey: String) async throws -> [PlexItem] {
        let url = serverURL(serverBase, path: "/library/metadata/\(ratingKey)/children", query: ["X-Plex-Token": token])
        let res = try await transport.get(url, headers: headers)
        try expectOk(method: "GET", path: "/library/metadata/{id}/children", response: res)
        return Self.containerItems(Self.jsonDict(res.body)).map(PlexItem.fromJson)
    }

    public func allLeaves(serverBase: String, token: String, ratingKey: String) async throws -> [PlexItem] {
        let url = serverURL(serverBase, path: "/library/metadata/\(ratingKey)/allLeaves", query: ["X-Plex-Token": token])
        let res = try await transport.get(url, headers: headers)
        try expectOk(method: "GET", path: "/library/metadata/{id}/allLeaves", response: res)
        return Self.containerItems(Self.jsonDict(res.body)).map(PlexItem.fromJson)
    }

    public func similar(serverBase: String, token: String, ratingKey: String) async throws -> [PlexItem] {
        let url = serverURL(serverBase, path: "/library/metadata/\(ratingKey)/similar", query: ["X-Plex-Token": token])
        let res = try await transport.get(url, headers: headers)
        try expectOk(method: "GET", path: "/library/metadata/{id}/similar", response: res)
        return Self.containerItems(Self.jsonDict(res.body)).map(PlexItem.fromJson)
    }

    public func search(serverBase: String, token: String, queryText: String, limit: Int = 50) async throws -> [PlexItem] {
        let url = serverURL(serverBase, path: "/search", query: [
            "query": queryText,
            "limit": "\(limit)",
            "X-Plex-Token": token,
        ])
        let res = try await transport.get(url, headers: headers)
        try expectOk(method: "GET", path: "/search", response: res)
        return Self.containerItems(Self.jsonDict(res.body)).map(PlexItem.fromJson)
    }

    // MARK: - Playback & state reporting

    public func reportTimeline(
        serverBase: String,
        token: String,
        ratingKey: String,
        state: String,
        timeMs: Int,
        durationMs: Int
    ) async throws {
        let url = serverURL(serverBase, path: "/:/timeline", query: [
            "ratingKey": ratingKey,
            "key": "/library/metadata/\(ratingKey)",
            "state": state,
            "time": "\(timeMs)",
            "duration": "\(durationMs)",
            "X-Plex-Token": token,
        ])
        let res = try await transport.get(url, headers: headers)
        try expectOk(method: "GET", path: "/:/timeline", response: res)
    }

    public func scrobble(serverBase: String, token: String, ratingKey: String) async throws {
        let url = serverURL(serverBase, path: "/:/scrobble", query: [
            "key": ratingKey,
            "identifier": "com.plexapp.plugins.library",
            "X-Plex-Token": token,
        ])
        let res = try await transport.get(url, headers: headers)
        try expectOk(method: "GET", path: "/:/scrobble", response: res)
    }

    public func unscrobble(serverBase: String, token: String, ratingKey: String) async throws {
        let url = serverURL(serverBase, path: "/:/unscrobble", query: [
            "key": ratingKey,
            "identifier": "com.plexapp.plugins.library",
            "X-Plex-Token": token,
        ])
        let res = try await transport.get(url, headers: headers)
        try expectOk(method: "GET", path: "/:/unscrobble", response: res)
    }

    // MARK: - URL builders

    public nonisolated func partUrl(serverBase: String, partKey: String, token: String) -> String {
        "\(Self.normalize(serverBase))\(partKey)?X-Plex-Token=\(token)"
    }

    public nonisolated func imageUrl(serverBase: String, path: String?, token: String) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let sep = path.contains("?") ? "&" : "?"
        return "\(Self.normalize(serverBase))\(path)\(sep)X-Plex-Token=\(token)"
    }

    // MARK: - Helpers

    private static func normalize(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return value }
        if !value.hasPrefix("http://") && !value.hasPrefix("https://") {
            value = "https://\(value)"
        }
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    private static func jsonDict(_ data: Data) -> [String: Any] {
        guard !data.isEmpty,
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return decoded
    }

    private static func jsonList(_ data: Data) -> [[String: Any]] {
        guard !data.isEmpty,
              let decoded = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }
        if let list = decoded as? [[String: Any]] {
            return list
        }
        if let dict = decoded as? [String: Any] {
            return containerItems(dict)
        }
        return []
    }

    private static func containerItems(_ dict: [String: Any]) -> [[String: Any]] {
        guard let container = dict["MediaContainer"] as? [String: Any] else { return [] }
        if let directory = container["Directory"] as? [[String: Any]] { return directory }
        if let metadata = container["Metadata"] as? [[String: Any]] { return metadata }
        if let hubs = container["Hub"] as? [[String: Any]] {
            return hubs.flatMap { ($0["Metadata"] as? [[String: Any]]) ?? [] }
        }
        return []
    }

    private func expectOk(method: String, path: String, response: HTTPResponse) throws {
        if response.statusCode >= 300 {
            throw PlexApiException(method: method, path: path, statusCode: response.statusCode, body: response.bodyString)
        }
    }
}
