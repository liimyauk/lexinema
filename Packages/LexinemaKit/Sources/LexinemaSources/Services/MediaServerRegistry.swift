import Foundation

/// Authentication capability implemented by server-type media sources (Emby / Jellyfin).
public protocol MediaServerAuth: AnyObject, Sendable {
    var isLoggedIn: Bool { get async }
    var needsReauth: Bool { get async }
    func ensureLogin(force: Bool) async throws
    func signOut() async
    func sessionExtra() async -> [String: String]
}

public extension MediaServerAuth {
    func ensureLogin() async throws {
        try await ensureLogin(force: false)
    }
}

/// Registry mapping `sourceId` to instantiated `MediaSource` objects and auth sessions.
public actor MediaServerRegistry {
    private var byId: [String: any MediaSource] = [:]

    public init() {}

    public func register(sourceId: String, source: any MediaSource) {
        byId[sourceId] = source
    }

    public func remove(sourceId: String) {
        byId.removeValue(forKey: sourceId)
    }

    public func clear() {
        byId.removeAll()
    }

    public func source(for sourceId: String) -> (any MediaSource)? {
        byId[sourceId]
    }

    public func auth(for sourceId: String) -> (any MediaServerAuth)? {
        byId[sourceId] as? (any MediaServerAuth)
    }

    public func isLoggedIn(sourceId: String) async -> Bool {
        guard let auth = auth(for: sourceId) else { return false }
        return await auth.isLoggedIn
    }

    public func needsReauth(sourceId: String) async -> Bool {
        guard let auth = auth(for: sourceId) else { return false }
        return await auth.needsReauth
    }

    public var sourceIds: [String] {
        Array(byId.keys)
    }
}
