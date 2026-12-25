import Foundation
import LexinemaSources

/// Client for `https://api.theintrodb.org/v3/media` (port of `lib/playback/segments/the_intro_db_client.dart`).
public struct TheIntroDbClient: Sendable {
    public static let baseURL = "https://api.theintrodb.org/v3"

    public let transport: any HTTPTransport
    public let apiKey: String?

    public init(transport: any HTTPTransport = URLSessionHTTPTransport(), apiKey: String? = nil) {
        self.transport = transport
        self.apiKey = apiKey
    }

    public func lookup(
        isMovie: Bool,
        season: Int?,
        episode: Int?,
        durationMs: Int?,
        identity: MediaSegmentLookupIdentity
    ) async throws -> [MediaSegment] {
        guard identity.hasAnyId else { return [] }

        var components = URLComponents(string: "\(Self.baseURL)/media")!
        var items: [URLQueryItem] = []

        // Priority matches the official plugin: tvdb_id > tmdb_id > imdb_id.
        if let tvdb = identity.tvdbId, tvdb > 0 {
            items.append(URLQueryItem(name: "tvdb_id", value: "\(tvdb)"))
        } else if let tmdb = identity.tmdbId, tmdb > 0 {
            items.append(URLQueryItem(name: "tmdb_id", value: "\(tmdb)"))
        } else if let imdb = identity.imdbId, !imdb.isEmpty {
            items.append(URLQueryItem(name: "imdb_id", value: imdb))
        }

        if !isMovie {
            items.append(URLQueryItem(name: "season", value: "\(season ?? 0)"))
            items.append(URLQueryItem(name: "episode", value: "\(episode ?? 0)"))
        }
        if let durationMs, durationMs > 0 {
            items.append(URLQueryItem(name: "duration_ms", value: "\(durationMs)"))
        }
        components.queryItems = items

        var headers = ["Accept": "application/json"]
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            headers["Authorization"] = "Bearer \(key)"
        }

        let response = try await transport.get(components.url!, headers: headers)
        guard response.statusCode == 200 else { return [] }
        guard let obj = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any] else {
            return []
        }

        var out: [MediaSegment] = []
        func collect(_ key: String, _ type: String) {
            guard let list = obj[key] as? [[String: Any]] else { return }
            for entry in list {
                guard let start = (entry["start_ms"] as? NSNumber)?.doubleValue,
                      let end = (entry["end_ms"] as? NSNumber)?.doubleValue,
                      end > start else {
                    continue
                }
                out.append(MediaSegment(
                    type: type,
                    startMs: Int(start.rounded()),
                    endMs: Int(end.rounded()),
                    origin: .theIntroDb
                ))
            }
        }

        collect("intro", "Intro")
        collect("credits", "Credits")
        collect("recap", "Recap")
        collect("preview", "Preview")
        return out
    }
}
