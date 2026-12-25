import Foundation
import LexinemaCore
import LexinemaSources

/// Narrow server-side segment fetcher interface so `MediaSegmentLookup` is easy to test.
public protocol ServerSegmentsFetcher: Sendable {
    func fetch(sourceId: String, itemId: String) async throws -> [MediaSegment]
    func identity(sourceId: String, itemId: String) async throws -> MediaSegmentLookupIdentity?
}

/// Adapter backed by `LexinemaSources.MediaSegmentsProvider`.
public struct GatewayServerSegmentsFetcher: ServerSegmentsFetcher {
    private let provider: MediaSegmentsProvider

    public init(provider: MediaSegmentsProvider) {
        self.provider = provider
    }

    public func fetch(sourceId: String, itemId: String) async throws -> [MediaSegment] {
        let serverSegments = await provider.fetch(itemId: itemId)
        return serverSegments.map(MediaSegment.init(serverSegment:))
    }

    public func identity(sourceId: String, itemId: String) async throws -> MediaSegmentLookupIdentity? {
        guard let keys = await provider.lookupKeys(itemId: itemId), keys.hasAnyId else {
            return nil
        }
        return MediaSegmentLookupIdentity(keys: keys)
    }
}

/// Coordinates server segment lookup -> TheIntroDB -> IntroDB with per-signature
/// single-flight deduplication and caching (port of `lib/playback/segments/media_segment_lookup.dart`).
public actor MediaSegmentLookup {
    public static let subsystem = "lexinema.playback.segments"

    public let server: any ServerSegmentsFetcher
    public let theIntroDb: TheIntroDbClient
    public let introDb: IntroDbAppClient
    public let query: SegmentQuery
    private let log: AppLog?

    private var inFlight: [String: Task<SegmentQueryResult, Never>] = [:]

    public init(
        server: any ServerSegmentsFetcher,
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        theIntroDbApiKey: String? = nil,
        log: AppLog? = nil,
        query: SegmentQuery = SegmentQuery()
    ) {
        self.server = server
        self.theIntroDb = TheIntroDbClient(transport: transport, apiKey: theIntroDbApiKey)
        self.introDb = IntroDbAppClient(transport: transport)
        self.log = log
        self.query = query
    }

    /// Looks up and caches media segments for `signature`.
    /// Concurrent requests for the same signature coalesce into a single execution.
    public func lookup(
        signature: String,
        sourceId: String,
        remoteItemId: String,
        isMovie: Bool,
        season: Int? = nil,
        episode: Int? = nil,
        allowExternal: Bool = true
    ) async -> SegmentQueryResult {
        if let cached = query.result(for: signature) {
            return cached
        }
        if let existing = inFlight[signature] {
            return await existing.value
        }

        let task = Task<SegmentQueryResult, Never> {
            await self.performLookup(
                signature: signature,
                sourceId: sourceId,
                remoteItemId: remoteItemId,
                isMovie: isMovie,
                season: season,
                episode: episode,
                allowExternal: allowExternal
            )
        }
        inFlight[signature] = task
        let result = await task.value
        inFlight.removeValue(forKey: signature)
        return result
    }

    public func forget(_ signature: String) {
        query.forget(signature)
    }

    private func performLookup(
        signature: String,
        sourceId: String,
        remoteItemId: String,
        isMovie: Bool,
        season: Int?,
        episode: Int?,
        allowExternal: Bool
    ) async -> SegmentQueryResult {
        var segments: [MediaSegment] = []
        var externalLookedUp = false

        do {
            segments = try await server.fetch(sourceId: sourceId, itemId: remoteItemId)
        } catch {
            logWarn("Failed to load server media segments")
        }

        if allowExternal && !segments.contains(where: \.isSkippable) {
            externalLookedUp = true
            do {
                if let identity = try await server.identity(sourceId: sourceId, itemId: remoteItemId),
                   identity.hasAnyId {
                    var found = try await theIntroDb.lookup(
                        isMovie: isMovie,
                        season: season,
                        episode: episode,
                        durationMs: identity.durationMs,
                        identity: identity
                    )
                    if found.isEmpty {
                        found = try await introDb.lookup(
                            isMovie: isMovie,
                            season: season,
                            episode: episode,
                            identity: identity
                        )
                    }
                    segments.append(contentsOf: found)
                }
            } catch {
                logWarn("Failed to look up external media segments")
            }
        }

        let result = SegmentQueryResult(segments: segments, externalLookedUp: externalLookedUp)
        query.put(result, for: signature)
        return result
    }

    private func logWarn(_ message: String) {
        if let log {
            log.warn(Self.subsystem, message)
        } else {
            AppLog.w(Self.subsystem, message)
        }
    }
}
