import Foundation
import LexinemaCore

/// Origin of a media segment (server API / plugin / chapters).
public enum ServerMediaSegmentOrigin: String, Sendable, Equatable, Hashable {
    case server
    case external
    case local
}

/// A media segment (Intro / Credits / Outro / Recap / Preview / Commercial / ...).
/// Exposed by `LexinemaSources` so Phase 3 `MediaSegmentLookup` can consume it directly.
public struct ServerMediaSegment: Sendable, Equatable, Hashable {
    public var type: String
    public var startMs: Int
    public var endMs: Int
    public var origin: ServerMediaSegmentOrigin

    public init(
        type: String,
        startMs: Int,
        endMs: Int,
        origin: ServerMediaSegmentOrigin = .server
    ) {
        self.type = type
        self.startMs = startMs
        self.endMs = endMs
        self.origin = origin
    }

    public var durationMs: Int { max(0, endMs - startMs) }
    public var isIntro: Bool { type == "Intro" || type == "Introduction" }
    public var isCredits: Bool { type == "Credits" || type == "Outro" }
}

/// External lookup keys (`ProviderIds` + `RunTimeTicks`).
public struct MediaSegmentLookupKeys: Sendable, Equatable, Hashable {
    public var imdbId: String?
    public var tmdbId: Int?
    public var tvdbId: Int?
    public var durationMs: Int?

    public init(
        imdbId: String? = nil,
        tmdbId: Int? = nil,
        tvdbId: Int? = nil,
        durationMs: Int? = nil
    ) {
        self.imdbId = imdbId
        self.tmdbId = tmdbId
        self.tvdbId = tvdbId
        self.durationMs = durationMs
    }

    public var hasAnyId: Bool {
        (imdbId?.isEmpty == false)
            || ((tmdbId ?? 0) > 0)
            || ((tvdbId ?? 0) > 0)
    }
}

/// Segment query parameter covering all Jellyfin official segment types.
public let mediaSegmentTypesAll =
    "Intro,Credits,Outro,Recap,Preview,Commercial,BehindTheScenes,Unknown"

/// Resolves server-side media segments across three channels:
/// 1. Jellyfin official `/MediaSegments/{itemId}`
/// 2. IntroSkipper plugin `/Episode/{itemId}/Segments`
/// 3. Emby chapter markers (`Intro`/`Intro End`/`Credits`/`Credits End`)
public struct MediaSegmentsProvider: Sendable {
    private let gateway: JellyfinApiGateway

    private static let markerNames: [String: String] = [
        "intro": "Intro",
        "intro end": "Intro",
        "credits": "Credits",
        "credits end": "Credits",
        "recap": "Recap",
        "recap end": "Recap",
        "outro": "Outro",
    ]

    public init(gateway: JellyfinApiGateway) {
        self.gateway = gateway
    }

    public func fetch(itemId: String) async -> [ServerMediaSegment] {
        do {
            let official = try await jellyfinOfficialSegments(itemId: itemId)
            if !official.isEmpty { return official }
        } catch {
            gateway.log?.warn(gateway.subsystem, "\(gateway.prefix)Failed to load server media segments")
        }

        do {
            let plugin = try await introSkipperSegments(itemId: itemId)
            if !plugin.isEmpty { return plugin }
        } catch {
            gateway.log?.warn(gateway.subsystem, "\(gateway.prefix)Failed to load server media segments")
        }

        return await embyMarkerSegments(itemId: itemId)
    }

    public func lookupKeys(itemId: String) async -> MediaSegmentLookupKeys? {
        guard let session = await gateway.currentSession() else { return nil }
        do {
            var query: [String: String] = [
                "Fields": "ProviderIds,RunTimeTicks",
                "api_key": session.accessToken,
            ]
            let url = await gateway.uri("/Users/\(session.userId)/Items/\(itemId)", query: query)
            let headers = await gateway.authHeaders()
            let res = try await gateway.send(HTTPRequest(method: "GET", url: url, headers: headers))
            guard res.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: res.body) as? [String: Any] else {
                return nil
            }
            let providers = (obj["ProviderIds"] as? [String: Any]) ?? [:]
            query.removeAll()
            let ticks = (obj["RunTimeTicks"] as? NSNumber)?.int64Value
            return MediaSegmentLookupKeys(
                imdbId: providers["Imdb"].map { "\($0)" },
                tmdbId: providers["Tmdb"].flatMap { Int("\($0)") },
                tvdbId: providers["Tvdb"].flatMap { Int("\($0)") },
                durationMs: ticks.map { Int($0 / 10_000) }
            )
        } catch {
            return nil
        }
    }

    // MARK: - Channel 1: Jellyfin Official MediaSegments API

    private func jellyfinOfficialSegments(itemId: String) async throws -> [ServerMediaSegment] {
        let session = await gateway.currentSession()
        var query = ["includeSegmentTypes": mediaSegmentTypesAll]
        if let token = session?.accessToken {
            query["api_key"] = token
        }
        let url = await gateway.uri("/MediaSegments/\(itemId)", query: query)
        let headers = await gateway.authHeaders()
        let res = try await gateway.send(HTTPRequest(method: "GET", url: url, headers: headers))
        guard res.statusCode == 200 else {
            throw JellyfinApiException(method: "GET", path: "/MediaSegments/\(itemId)", statusCode: res.statusCode, body: res.bodyString)
        }
        let decoded = try JSONSerialization.jsonObject(with: res.body)
        let rawItems: [[String: Any]]
        if let map = decoded as? [String: Any] {
            if let list = map["items"] as? [[String: Any]] {
                rawItems = list
            } else if let list = map["Items"] as? [[String: Any]] {
                rawItems = list
            } else {
                rawItems = []
            }
        } else if let list = decoded as? [[String: Any]] {
            rawItems = list
        } else {
            rawItems = []
        }
        return rawItems.compactMap { dto in
            let type = (dto["Type"] as? String) ?? "Unknown"
            guard let start = ticksToMs(dto["StartPositionTicks"] ?? dto["StartTicks"]),
                  let end = ticksToMs(dto["EndPositionTicks"] ?? dto["EndTicks"]),
                  end > start else { return nil }
            return ServerMediaSegment(type: type, startMs: start, endMs: end, origin: .server)
        }
    }

    // MARK: - Channel 2: IntroSkipper Plugin API

    private func introSkipperSegments(itemId: String) async throws -> [ServerMediaSegment] {
        let session = await gateway.currentSession()
        var query: [String: String] = [:]
        if let token = session?.accessToken {
            query["api_key"] = token
        }
        let url = await gateway.uri("/Episode/\(itemId)/Segments", query: query)
        let headers = await gateway.authHeaders()
        let res = try await gateway.send(HTTPRequest(method: "GET", url: url, headers: headers))
        guard res.statusCode == 200 else {
            throw JellyfinApiException(method: "GET", path: "/Episode/\(itemId)/Segments", statusCode: res.statusCode, body: res.bodyString)
        }
        let decoded = try JSONSerialization.jsonObject(with: res.body)
        guard let list = decoded as? [[String: Any]] else { return [] }
        return list.compactMap { dto in
            if (dto["Suppressed"] as? Bool) == true { return nil }
            let rawType = (dto["Type"] as? String) ?? ""
            let type = rawType == "Introduction" ? "Intro" : rawType
            guard let start = secondsToMs(dto["Start"]),
                  let end = secondsToMs(dto["End"]),
                  end > start else { return nil }
            return ServerMediaSegment(type: type, startMs: start, endMs: end, origin: .server)
        }
    }

    // MARK: - Channel 3: Emby Chapter Markers

    private func embyMarkerSegments(itemId: String) async -> [ServerMediaSegment] {
        let chapters = await chaptersOf(itemId: itemId)
        var segments: [ServerMediaSegment] = []
        for kind in ["Intro", "Credits"] {
            let lower = kind.lowercased()
            let starts = chapters.filter { $0.0 == lower }.map(\.1).sorted()
            let ends = chapters.filter { $0.0 == "\(lower) end" }.map(\.1).sorted()
            for (index, start) in starts.enumerated() {
                let end = index < ends.count ? ends.first(where: { $0 > start }) : nil
                guard let end else { continue }
                segments.append(ServerMediaSegment(type: kind, startMs: start, endMs: end, origin: .server))
            }
        }
        segments.sort { $0.startMs < $1.startMs }
        return segments
    }

    private func chaptersOf(itemId: String) async -> [(String, Int)] {
        guard let session = await gateway.currentSession() else { return [] }
        let url = await gateway.uri("/Users/\(session.userId)/Items/\(itemId)", query: [
            "Fields": "Chapters",
            "api_key": session.accessToken,
        ])
        let headers = await gateway.authHeaders()
        guard let res = try? await gateway.send(HTTPRequest(method: "GET", url: url, headers: headers)),
              res.statusCode == 200,
              let body = try? JSONSerialization.jsonObject(with: res.body) as? [String: Any],
              let list = body["Chapters"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { chapter in
            let name = ((chapter["Name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !name.isEmpty,
                  Self.markerNames[name] != nil,
                  let ms = ticksToMs(chapter["StartPositionTicks"]) else {
                return nil
            }
            return (name, ms)
        }
    }

    private func ticksToMs(_ raw: Any?) -> Int? {
        guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let v = n.int64Value
        return v > 0 ? Int(v / 10_000) : nil
    }

    private func secondsToMs(_ raw: Any?) -> Int? {
        guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let v = n.doubleValue
        return v >= 0 ? Int((v * 1000).rounded()) : nil
    }
}
