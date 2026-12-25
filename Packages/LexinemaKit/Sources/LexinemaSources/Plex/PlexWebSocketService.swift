import Foundation
import LexinemaCore

/// Parsed Plex WebSocket notification (`playing` / `timeline` / `activity` / `library.update` / ...).
public struct PlexNotification: Sendable {
    public let type: String
    public let rawJSON: Data

    public init(type: String, rawJSON: Data) {
        self.type = type
        self.rawJSON = rawJSON
    }

    public var data: [String: Any] {
        (try? JSONSerialization.jsonObject(with: rawJSON) as? [String: Any]) ?? [:]
    }

    public static func parse(_ raw: String) -> PlexNotification? {
        guard let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let type = (dict["type"] as? String) ?? ""
        return PlexNotification(type: type, rawJSON: data)
    }
}

/// Plex WebSocket notification client (`wss://.../:/websockets/notifications`).
public actor PlexWebSocketService {
    public nonisolated let sourceId: String
    public nonisolated let serverBase: String
    public nonisolated let token: String
    public nonisolated let clientIdentifier: String
    public nonisolated let subsystem: String

    private let connector: WebSocketTransportFactory
    private let log: AppLog?

    private var transport: (any WebSocketTransport)?
    private var listenerTask: Task<Void, Never>?
    private var closed = false
    private var continuation: AsyncStream<PlexNotification>.Continuation?
    public nonisolated let notifications: AsyncStream<PlexNotification>

    public init(
        sourceId: String,
        serverBase: String,
        token: String,
        clientIdentifier: String = "lexinema-plex",
        connector: WebSocketTransportFactory? = nil,
        log: AppLog? = nil,
        subsystem: String = "lexinema.source.plex"
    ) {
        self.sourceId = sourceId
        self.serverBase = serverBase
        self.token = token
        self.clientIdentifier = clientIdentifier
        self.connector = connector ?? URLSessionWebSocketTransport.connect
        self.log = log
        self.subsystem = subsystem

        var captured: AsyncStream<PlexNotification>.Continuation!
        self.notifications = AsyncStream<PlexNotification> { cont in
            captured = cont
        }
        self.continuation = captured
    }

    public var isConnected: Bool { transport != nil }

    public nonisolated var socketUrl: URL {
        guard var components = URLComponents(string: serverBase) else {
            return URL(string: "ws://localhost/:/websockets/notifications")!
        }
        components.scheme = (components.scheme == "https") ? "wss" : "ws"
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        components.path = "\(path)/:/websockets/notifications"
        components.queryItems = [
            URLQueryItem(name: "X-Plex-Token", value: token),
            URLQueryItem(name: "X-Plex-Client-Identifier", value: clientIdentifier),
        ]
        return components.url ?? URL(string: "ws://localhost/:/websockets/notifications")!
    }

    public func start() async throws {
        guard transport == nil else { return }
        closed = false
        let conn = try await connector(socketUrl, [:])
        if closed {
            await conn.close()
            return
        }
        transport = conn
        log?.info(subsystem, "source=\(sourceId) WebSocket connected")
        listenerTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await raw in conn.messages {
                    await self.handleRaw(raw)
                }
                await self.handleClosed()
            } catch {
                self.log?.warn(self.subsystem, "source=\(self.sourceId) WebSocket error: \(error)")
                await self.handleClosed()
            }
        }
    }

    public func stop() async {
        closed = true
        listenerTask?.cancel()
        listenerTask = nil
        let existing = transport
        transport = nil
        await existing?.close()
        continuation?.finish()
        continuation = nil
    }

    private func handleRaw(_ raw: String) {
        guard let notification = PlexNotification.parse(raw) else {
            log?.warn(subsystem, "source=\(sourceId) WebSocket invalid JSON frame")
            return
        }
        continuation?.yield(notification)
    }

    private func handleClosed() {
        transport = nil
        if !closed {
            log?.warn(subsystem, "source=\(sourceId) WebSocket closed")
        }
    }
}
