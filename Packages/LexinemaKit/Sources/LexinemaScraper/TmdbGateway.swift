import Foundation
import LexinemaSources

/// Configuration error thrown when TMDB API key is missing.
public struct TmdbConfigurationError: Error, Sendable, Equatable, CustomStringConvertible {
    public static let missingApiKey = "A TMDB API key is required."
    public let message: String

    public init(_ message: String = TmdbConfigurationError.missingApiKey) {
        self.message = message
    }

    public var description: String { message }
}

/// Error thrown on TMDB HTTP or JSON decoding failure.
public struct TmdbError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// Cast or crew member returned by TMDB `credits`.
public struct TmdbPerson: Codable, Sendable, Equatable, Hashable {
    public let name: String
    public let role: String?
    public let character: String?
    public let profilePath: String?

    public init(name: String, role: String? = nil, character: String? = nil, profilePath: String? = nil) {
        self.name = name
        self.role = role
        self.character = character
        self.profilePath = profilePath
    }
}

/// Movie or TV series metadata returned by TMDB.
public struct TmdbDetail: Sendable, Equatable {
    public let tmdbId: String
    public let title: String
    public let originalTitle: String?
    public let year: Int?
    public let overview: String?
    public let rating: Double?
    public let posterPath: String?
    public let backdropPath: String?
    public let imdbId: String?
    public let runtimeMinutes: Int?
    public let isSeries: Bool
    public let people: [TmdbPerson]

    public init(
        tmdbId: String,
        title: String,
        originalTitle: String? = nil,
        year: Int? = nil,
        overview: String? = nil,
        rating: Double? = nil,
        posterPath: String? = nil,
        backdropPath: String? = nil,
        imdbId: String? = nil,
        runtimeMinutes: Int? = nil,
        isSeries: Bool = false,
        people: [TmdbPerson] = []
    ) {
        self.tmdbId = tmdbId
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.overview = overview
        self.rating = rating
        self.posterPath = posterPath
        self.backdropPath = backdropPath
        self.imdbId = imdbId
        self.runtimeMinutes = runtimeMinutes
        self.isSeries = isSeries
        self.people = people
    }
}

/// Episode metadata returned by TMDB.
public struct TmdbEpisodeDetail: Sendable, Equatable {
    public let name: String
    public let overview: String?
    public let airDate: Date?
    public let stillPath: String?
    public let rating: Double?
    public let runtimeMinutes: Int?

    public init(
        name: String,
        overview: String? = nil,
        airDate: Date? = nil,
        stillPath: String? = nil,
        rating: Double? = nil,
        runtimeMinutes: Int? = nil
    ) {
        self.name = name
        self.overview = overview
        self.airDate = airDate
        self.stillPath = stillPath
        self.rating = rating
        self.runtimeMinutes = runtimeMinutes
    }
}

/// Builds a TMDB image URL (`https://image.tmdb.org/t/p/<size><path>`).
public func tmdbImageUrl(_ path: String?, size: String = "w500") -> String {
    guard let path, !path.isEmpty else { return "" }
    return "https://image.tmdb.org/t/p/\(size)\(path)"
}

/// Abstract TMDB gateway (injectable for offline testing).
public protocol TmdbGateway: Sendable {
    func searchMovie(query: String, year: Int?) async throws -> TmdbDetail?
    func movieDetail(tmdbId: String) async throws -> TmdbDetail
    func searchTv(query: String, year: Int?) async throws -> TmdbDetail?
    func tvDetail(tmdbId: String) async throws -> TmdbDetail
    func episodeDetail(tmdbId: String, season: Int, episode: Int) async throws -> TmdbEpisodeDetail?
}

/// HTTP implementation of `TmdbGateway` targeting TMDB API v3
/// (port of `lib/scraper/tmdb_gateway.dart`).
public actor HttpTmdbGateway: TmdbGateway {
    public static let host = "https://api.themoviedb.org/3/"
    public static let imageHost = "https://image.tmdb.org/t/p/"
    public static let tvCachePrefix = "scrape:tmdb:tv:"

    public let apiKey: String
    public let language: String
    private let transport: any HTTPTransport
    private let timeout: TimeInterval
    private var tvCache: [String: TmdbDetail] = [:]

    public init(
        apiKey: String,
        transport: (any HTTPTransport)? = nil,
        language: String = "zh-CN",
        timeout: TimeInterval = 10
    ) throws {
        guard !apiKey.isEmpty else {
            throw TmdbConfigurationError()
        }
        self.apiKey = apiKey
        self.transport = transport ?? URLSessionHTTPTransport(timeout: timeout)
        self.language = language
        self.timeout = timeout
    }

    public func searchMovie(query: String, year: Int? = nil) async throws -> TmdbDetail? {
        var params = ["query": query]
        if let year { params["primary_release_year"] = "\(year)" }
        let data = try await getJSON("search/movie", query: params)
        guard let results = data["results"] as? [[String: Any]], let row = results.first else {
            return nil
        }
        return TmdbDetail(
            tmdbId: stringValue(row["id"]),
            title: (row["title"] as? String) ?? (row["name"] as? String) ?? query,
            year: Self.yearOf(row["release_date"]),
            posterPath: row["poster_path"] as? String,
            isSeries: false
        )
    }

    public func movieDetail(tmdbId: String) async throws -> TmdbDetail {
        let data = try await getJSON(
            "movie/\(tmdbId)",
            query: ["append_to_response": "credits,images,external_ids"]
        )
        return parseDetail(data, isSeries: false)
    }

    public func searchTv(query: String, year: Int? = nil) async throws -> TmdbDetail? {
        var params = ["query": query]
        if let year { params["first_air_date_year"] = "\(year)" }
        let data = try await getJSON("search/tv", query: params)
        guard let results = data["results"] as? [[String: Any]], let row = results.first else {
            return nil
        }
        return TmdbDetail(
            tmdbId: stringValue(row["id"]),
            title: (row["name"] as? String) ?? query,
            year: Self.yearOf(row["first_air_date"]),
            posterPath: row["poster_path"] as? String,
            isSeries: true
        )
    }

    public func tvDetail(tmdbId: String) async throws -> TmdbDetail {
        let cacheKey = "\(Self.tvCachePrefix)\(tmdbId)"
        if let cached = tvCache[cacheKey] {
            return cached
        }
        let data = try await getJSON(
            "tv/\(tmdbId)",
            query: ["append_to_response": "credits,images,external_ids"]
        )
        let detail = parseDetail(data, isSeries: true)
        tvCache[cacheKey] = detail
        return detail
    }

    public func episodeDetail(tmdbId: String, season: Int, episode: Int) async throws -> TmdbEpisodeDetail? {
        do {
            let data = try await getJSON("tv/\(tmdbId)/season/\(season)/episode/\(episode)")
            let airDateStr = (data["air_date"] as? String) ?? ""
            let airDate = Self.parseAirDate(airDateStr)
            return TmdbEpisodeDetail(
                name: (data["name"] as? String) ?? "",
                overview: data["overview"] as? String,
                airDate: airDate,
                stillPath: data["still_path"] as? String,
                rating: (data["vote_average"] as? NSNumber)?.doubleValue,
                runtimeMinutes: (data["runtime"] as? NSNumber)?.intValue
            )
        } catch is TmdbError {
            return nil
        }
    }

    // MARK: - Helpers

    private func getJSON(_ path: String, query: [String: String] = [:]) async throws -> [String: Any] {
        guard let base = URL(string: Self.host),
              let resolved = URL(string: path, relativeTo: base)?.absoluteURL,
              var components = URLComponents(url: resolved, resolvingAgainstBaseURL: false) else {
            throw TmdbError("TMDB request failed (invalid URL).")
        }
        var items = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: language),
        ]
        for (k, v) in query.sorted(by: { $0.key < $1.key }) {
            items.append(URLQueryItem(name: k, value: v))
        }
        components.queryItems = items
        guard let url = components.url else {
            throw TmdbError("TMDB request failed (invalid URL).")
        }

        let response = try await transport.get(url, timeout: timeout)
        guard response.statusCode == 200 else {
            throw TmdbError("TMDB request failed (\(response.statusCode)).")
        }
        guard let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any] else {
            throw TmdbError("TMDB returned invalid JSON.")
        }
        return object
    }

    private func parseDetail(_ data: [String: Any], isSeries: Bool) -> TmdbDetail {
        let credits = (data["credits"] as? [String: Any]) ?? [:]
        let externalIds = (data["external_ids"] as? [String: Any]) ?? [:]

        var people: [TmdbPerson] = []
        if let castList = credits["cast"] as? [[String: Any]] {
            for cast in castList.prefix(20) {
                people.append(TmdbPerson(
                    name: (cast["name"] as? String) ?? "",
                    character: cast["character"] as? String,
                    profilePath: cast["profile_path"] as? String
                ))
            }
        }
        if let crewList = credits["crew"] as? [[String: Any]] {
            for crew in crewList {
                let job = (crew["job"] as? String) ?? ""
                let dept = (crew["department"] as? String) ?? ""
                if job == "Director" || dept == "Directing" {
                    people.append(TmdbPerson(
                        name: (crew["name"] as? String) ?? "",
                        role: "Director",
                        profilePath: crew["profile_path"] as? String
                    ))
                }
            }
        }

        let runtime: Int?
        if let explicit = (data["runtime"] as? NSNumber)?.intValue {
            runtime = explicit
        } else if let list = data["episode_run_time"] as? [Any], let first = list.first {
            if let num = first as? NSNumber {
                runtime = num.intValue
            } else if let str = first as? String {
                runtime = Int(str)
            } else {
                runtime = nil
            }
        } else {
            runtime = nil
        }

        let title = isSeries
            ? ((data["name"] as? String) ?? "")
            : ((data["title"] as? String) ?? (data["name"] as? String) ?? "")
        let originalTitle = isSeries
            ? (data["original_name"] as? String)
            : (data["original_title"] as? String)
        let dateField = isSeries ? data["first_air_date"] : data["release_date"]

        return TmdbDetail(
            tmdbId: stringValue(data["id"]),
            title: title,
            originalTitle: originalTitle,
            year: Self.yearOf(dateField),
            overview: data["overview"] as? String,
            rating: (data["vote_average"] as? NSNumber)?.doubleValue,
            posterPath: data["poster_path"] as? String,
            backdropPath: data["backdrop_path"] as? String,
            imdbId: externalIds["imdb_id"] as? String,
            runtimeMinutes: runtime,
            isSeries: isSeries,
            people: people
        )
    }

    private func stringValue(_ raw: Any?) -> String {
        if let str = raw as? String { return str }
        if let num = raw as? NSNumber { return num.stringValue }
        return ""
    }

    private static func yearOf(_ raw: Any?) -> Int? {
        guard let text = raw as? String, !text.isEmpty else { return nil }
        return text.split(separator: "-").first.flatMap { Int($0) }
    }

    private static func parseAirDate(_ raw: String) -> Date? {
        guard !raw.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: raw)
    }
}
