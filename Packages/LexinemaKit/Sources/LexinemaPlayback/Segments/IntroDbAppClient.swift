import Foundation
import LexinemaSources

/// Client for `https://api.introdb.app/segments` (port of `lib/playback/segments/intro_db_app_client.dart`).
public struct IntroDbAppClient: Sendable {
    public static let baseURL = "https://api.introdb.app"

    public let transport: any HTTPTransport

    public init(transport: any HTTPTransport = URLSessionHTTPTransport()) {
        self.transport = transport
    }

    public func lookup(
        isMovie: Bool,
        season: Int?,
        episode: Int?,
        identity: MediaSegmentLookupIdentity
    ) async throws -> [MediaSegment] {
        guard let imdb = identity.imdbId, !imdb.isEmpty else { return [] }
        var components = URLComponents(string: "\(Self.baseURL)/segments")!
        var items: [URLQueryItem] = [URLQueryItem(name: "imdb_id", value: imdb)]
        if !isMovie {
            items.append(URLQueryItem(name: "season", value: "\(season ?? 0)"))
            items.append(URLQueryItem(name: "episode", value: "\(episode ?? 0)"))
        }
        items.append(URLQueryItem(name: "is_movie", value: isMovie ? "true" : "false"))
        components.queryItems = items

        let response = try await transport.get(components.url!, headers: ["Accept": "application/json"])
        guard response.statusCode == 200 else { return [] }
        guard let obj = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any] else {
            return []
        }

        var out: [MediaSegment] = []
        func collect(_ key: String, _ type: String) {
            guard let entry = obj[key] as? [String: Any],
                  let start = (entry["start_ms"] as? NSNumber)?.doubleValue,
                  let end = (entry["end_ms"] as? NSNumber)?.doubleValue,
                  end > start else {
                return
            }
            out.append(MediaSegment(
                type: type,
                startMs: Int(start.rounded()),
                endMs: Int(end.rounded()),
                origin: .introDb
            ))
        }

        collect("intro", "Intro")
        collect("recap", "Recap")
        collect("outro", "Outro")
        collect("post_credits", "Credits")
        return out
    }
}
