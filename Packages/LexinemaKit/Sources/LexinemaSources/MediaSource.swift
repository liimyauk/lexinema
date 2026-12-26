import Foundation
import LexinemaCore

// MARK: - Catalog models (port of lib/sources/media_source.dart)

/// A media server library view (`CollectionFolder`).
public struct CatalogView: Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// Library type (`movies` / `tvshows` / `music` / ...).
    public var collectionType: String?
    /// Primary image tag for cache busting (`ImageTags.Primary`).
    public var primaryImageTag: String?
    /// Number of items inside this view, when reported by the server.
    public var childCount: Int?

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

/// One playable video version attached to a catalog item (e.g. 4K HDR / 1080p / `.strm`).
public struct MediaVersion: Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var streamRef: String
    public var container: String?
    public var videoCodec: String?
    public var width: Int?
    public var height: Int?
    public var bitrate: Int?
    public var sizeBytes: Int?
    public var isRemote: Bool
    public var headers: [String: String]
    public var filePath: String?
    public var videoStream: MediaVideoStreamInfo?
    public var audioStreams: [MediaAudioStreamInfo]
    public var subtitleStreams: [MediaSubtitleStreamInfo]

    public init(
        id: String,
        name: String,
        streamRef: String,
        container: String? = nil,
        videoCodec: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        bitrate: Int? = nil,
        sizeBytes: Int? = nil,
        isRemote: Bool = false,
        headers: [String: String] = [:],
        filePath: String? = nil,
        videoStream: MediaVideoStreamInfo? = nil,
        audioStreams: [MediaAudioStreamInfo] = [],
        subtitleStreams: [MediaSubtitleStreamInfo] = []
    ) {
        self.id = id
        self.name = name
        self.streamRef = streamRef
        self.container = container
        self.videoCodec = videoCodec
        self.width = width
        self.height = height
        self.bitrate = bitrate
        self.sizeBytes = sizeBytes
        self.isRemote = isRemote
        self.headers = headers
        self.filePath = filePath
        self.videoStream = videoStream
        self.audioStreams = audioStreams
        self.subtitleStreams = subtitleStreams
    }

    /// Converts this version's metadata and parsed streams into `MediaTechSpecs`.
    public func toTechSpecs() -> MediaTechSpecs {
        let fallbackVideo = MediaVideoStreamInfo(
            codec: videoCodec,
            width: width,
            height: height
        )
        let mergedVideo: MediaVideoStreamInfo?
        if let videoStream {
            let combined = videoStream.merged(fallback: fallbackVideo)
            mergedVideo = combined.isEmpty ? nil : combined
        } else {
            mergedVideo = fallbackVideo.isEmpty ? nil : fallbackVideo
        }
        return MediaTechSpecs(
            container: container,
            sizeBytes: sizeBytes.map(Int64.init),
            bitrate: bitrate.map(Int64.init),
            filePath: MediaTechSpecFormatter.sanitizeFilePath(filePath),
            video: mergedVideo,
            audioStreams: audioStreams,
            subtitleStreams: subtitleStreams,
            sourceLabel: name.isEmpty ? nil : name
        )
    }

    /// Short spec summary such as `4K · HEVC · MKV`.
    public var specLabel: String {
        var parts: [String] = []
        if let height, height > 0 {
            if height >= 2100 {
                parts.append("4K")
            } else if height >= 1000 {
                parts.append("1080p")
            } else if height >= 700 {
                parts.append("720p")
            } else {
                parts.append("\(height)p")
            }
        }
        if let videoCodec, !videoCodec.isEmpty {
            parts.append(videoCodec.uppercased())
        }
        if let container, !container.isEmpty {
            parts.append(container.uppercased())
        }
        return parts.joined(separator: " · ")
    }

    /// User-facing picker label combining name and spec.
    public var displayLabel: String {
        let spec = specLabel
        if !name.isEmpty && !spec.isEmpty && !name.contains(spec) {
            return "\(name) (\(spec))"
        }
        if !name.isEmpty { return name }
        return spec.isEmpty ? id : spec
    }
}

/// A catalog entry from a media server (Movie / Series / Season / Episode / Video).
public struct CatalogItem: Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var streamRef: String
    public var posterUrl: String?
    /// Landscape still image URL for episodes.
    public var stillUrl: String?
    /// 16:9 backdrop URL for hero banners.
    public var backdropUrl: String?
    /// Transparent logo image URL.
    public var logoUrl: String?
    public var communityRating: Double?
    public var officialRating: String?
    public var genres: [String]
    public var year: Int?
    public var headers: [String: String]
    public var played: Bool
    public var favorite: Bool
    public var positionTicks: Int?
    public var runTimeTicks: Int?
    public var unplayedItemCount: Int?
    public var lastPlayedDate: String?
    public var type: String
    public var seriesId: String?
    public var seriesName: String?
    public var seasonNumber: Int?
    public var episodeNumber: Int?
    public var overview: String?
    public var mediaVersions: [MediaVersion]

    public init(
        id: String,
        title: String,
        streamRef: String,
        posterUrl: String? = nil,
        stillUrl: String? = nil,
        backdropUrl: String? = nil,
        logoUrl: String? = nil,
        communityRating: Double? = nil,
        officialRating: String? = nil,
        genres: [String] = [],
        year: Int? = nil,
        headers: [String: String] = [:],
        played: Bool = false,
        favorite: Bool = false,
        positionTicks: Int? = nil,
        runTimeTicks: Int? = nil,
        unplayedItemCount: Int? = nil,
        lastPlayedDate: String? = nil,
        type: String = "Video",
        seriesId: String? = nil,
        seriesName: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        overview: String? = nil,
        mediaVersions: [MediaVersion] = []
    ) {
        self.id = id
        self.title = title
        self.streamRef = streamRef
        self.posterUrl = posterUrl
        self.stillUrl = stillUrl
        self.backdropUrl = backdropUrl
        self.logoUrl = logoUrl
        self.communityRating = communityRating
        self.officialRating = officialRating
        self.genres = genres
        self.year = year
        self.headers = headers
        self.played = played
        self.favorite = favorite
        self.positionTicks = positionTicks
        self.runTimeTicks = runTimeTicks
        self.unplayedItemCount = unplayedItemCount
        self.lastPlayedDate = lastPlayedDate
        self.type = type
        self.seriesId = seriesId
        self.seriesName = seriesName
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.overview = overview
        self.mediaVersions = mediaVersions
    }

    public var isSeries: Bool { type == "Series" }
    public var isSeason: Bool { type == "Season" }
    public var isEpisode: Bool { type == "Episode" }
    public var isFolder: Bool { isSeries || isSeason }
    public var hasResume: Bool { (positionTicks ?? 0) > 0 }

    /// Quality badge derived from the first media version (`4K` / `1080p` / `720p`).
    public var primaryQualityBadge: String? {
        guard let h = mediaVersions.first?.height, h > 0 else { return nil }
        if h >= 2100 { return "4K" }
        if h >= 1000 { return "1080p" }
        if h >= 700 { return "720p" }
        return nil
    }
}

/// Play-state filter dimension.
public enum CatalogPlayState: String, Sendable, Equatable, Hashable, CaseIterable {
    case any
    case played
    case unplayed
}

/// Server-side catalog sorting / filtering query.
public struct CatalogQuery: Sendable, Equatable, Hashable {
    public var sortBy: String
    public var ascending: Bool
    public var genres: [String]
    public var years: [Int]
    public var officialRatings: [String]
    public var playState: CatalogPlayState
    public var favoriteOnly: Bool

    public init(
        sortBy: String = "SortName",
        ascending: Bool = true,
        genres: [String] = [],
        years: [Int] = [],
        officialRatings: [String] = [],
        playState: CatalogPlayState = .any,
        favoriteOnly: Bool = false
    ) {
        self.sortBy = sortBy
        self.ascending = ascending
        self.genres = genres
        self.years = years
        self.officialRatings = officialRatings
        self.playState = playState
        self.favoriteOnly = favoriteOnly
    }

    /// Wire value for `Filters` query parameter (`IsPlayed,IsFavorite` etc.).
    public var filtersWire: String {
        var parts: [String] = []
        if playState == .played { parts.append("IsPlayed") }
        if playState == .unplayed { parts.append("IsUnplayed") }
        if favoriteOnly { parts.append("IsFavorite") }
        return parts.joined(separator: ",")
    }

    /// Wire value for `SortOrder`.
    public var sortOrderWire: String {
        ascending ? "Ascending" : "Descending"
    }

    /// Whether any filter dimension differs from the unfiltered default.
    public var isActive: Bool {
        !genres.isEmpty
            || !years.isEmpty
            || !officialRatings.isEmpty
            || playState != .any
            || favoriteOnly
    }
}

/// One page of catalog items paired with the server's total record count.
public struct CatalogPage: Sendable, Equatable {
    public var items: [CatalogItem]
    public var totalRecordCount: Int

    public init(items: [CatalogItem], totalRecordCount: Int) {
        self.items = items
        self.totalRecordCount = totalRecordCount
    }

    public var hasMore: Bool { items.count < totalRecordCount }
}

/// Cast / crew member attached to a `CatalogItemDetail`.
public struct CatalogPerson: Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var type: String
    public var role: String?
    public var imageUrl: String?

    public init(
        id: String,
        name: String,
        type: String,
        role: String? = nil,
        imageUrl: String? = nil
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.role = role
        self.imageUrl = imageUrl
    }

    /// Localized role label matching contract strings.
    public var typeLabel: String {
        switch type {
        case "Director": return S.directorLabel
        case "Writer": return S.writerLabel
        case "Producer": return S.producerLabel
        case "GuestActor": return S.guestActorLabel
        default: return S.actorLabel
        }
    }
}

/// Extended item detail with cast, genres, backdrop URLs, and ratings.
public struct CatalogItemDetail: Sendable, Equatable {
    public var item: CatalogItem
    public var people: [CatalogPerson]
    public var genres: [String]
    public var backdropUrls: [String]
    public var communityRating: Double?
    public var officialRating: String?

    public init(
        item: CatalogItem,
        people: [CatalogPerson] = [],
        genres: [String] = [],
        backdropUrls: [String] = [],
        communityRating: Double? = nil,
        officialRating: String? = nil
    ) {
        self.item = item
        self.people = people
        self.genres = genres
        self.backdropUrls = backdropUrls
        self.communityRating = communityRating
        self.officialRating = officialRating
    }
}

/// Available filter facets returned by `/Items/Filters`.
public struct CatalogFilters: Sendable, Equatable {
    public var genres: [String]
    public var years: [Int]
    public var officialRatings: [String]

    public init(
        genres: [String] = [],
        years: [Int] = [],
        officialRatings: [String] = []
    ) {
        self.genres = genres
        self.years = years
        self.officialRatings = officialRatings
    }
}

public var playableExtNote: String { S.playableExtNote }

// MARK: - MediaSource protocol

/// Unified media source abstraction across local, file-protocol, and server sources.
public protocol MediaSource: AnyObject, Sendable {
    var config: SourceConfig { get }

    func list(_ path: String) async throws -> [RemoteEntry]
    func openEntry(_ entry: RemoteEntry) async throws -> StreamTarget

    func catalogViews() async throws -> [CatalogView]
    func catalogItems(viewId: String) async throws -> [CatalogItem]
    func catalogEpisodes(parentId: String, recursive: Bool) async throws -> [CatalogItem]
    func itemDetail(itemId: String) async throws -> CatalogItemDetail?
    func similarItems(itemId: String) async throws -> [CatalogItem]
    func personItems(personId: String) async throws -> [CatalogItem]
    func nextUpItems(limit: Int) async throws -> [CatalogItem]
    func catalogPage(
        parentId: String,
        query: CatalogQuery,
        startIndex: Int,
        limit: Int,
        recursive: Bool,
        includeItemTypes: String
    ) async throws -> CatalogPage?
    func mediaSegments(itemId: String) async throws -> [ServerMediaSegment]
    func close() async
}

public extension MediaSource {
    var kind: SourceKind { config.kind }
    var id: String { config.id }
    var displayName: String { config.name }

    func catalogViews() async throws -> [CatalogView] { [] }
    func catalogItems(viewId: String) async throws -> [CatalogItem] { [] }
    func catalogEpisodes(parentId: String, recursive: Bool = false) async throws -> [CatalogItem] { [] }
    func itemDetail(itemId: String) async throws -> CatalogItemDetail? { nil }
    func similarItems(itemId: String) async throws -> [CatalogItem] { [] }
    func personItems(personId: String) async throws -> [CatalogItem] { [] }
    func nextUpItems(limit: Int = 20) async throws -> [CatalogItem] { [] }
    func catalogPage(
        parentId: String,
        query: CatalogQuery,
        startIndex: Int = 0,
        limit: Int = 100,
        recursive: Bool = true,
        includeItemTypes: String = "Movie,Series"
    ) async throws -> CatalogPage? { nil }
    func mediaSegments(itemId: String) async throws -> [ServerMediaSegment] { [] }
    func close() async {}
}
