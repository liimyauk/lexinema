import Foundation
import LexinemaCore

/// Parsed Emby/Jellyfin WebSocket message.
public struct JellyfinSocketMessage: Sendable {
    /// `MessageType` (`KeepAlive` / `ForceKeepAlive` / `LibraryChanged` / `UserDataChanged` / ...).
    public let type: String
    /// Raw JSON dictionary serialized to `Data` for `Sendable` safety under Swift 6.
    public let rawJSON: Data

    public init(type: String, rawJSON: Data) {
        self.type = type
        self.rawJSON = rawJSON
    }

    public var data: [String: Any] {
        (try? JSONSerialization.jsonObject(with: rawJSON) as? [String: Any]) ?? [:]
    }

    public static func parse(_ raw: String) -> JellyfinSocketMessage? {
        guard let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let type = (dict["MessageType"] as? String) ?? ""
        return JellyfinSocketMessage(type: type, rawJSON: data)
    }
}

/// Emby/Jellyfin WebSocket notification service with heartbeat & exponential backoff reconnect.
public actor JellyfinWebSocketService {
    public nonisolated let sourceId: String
    public nonisolated let baseUrl: String
    public nonisolated let accessToken: String
    public nonisolated let deviceId: String
    public nonisolated let subsystem: String
    public nonisolated let keepAliveTimeout: TimeInterval
    public nonisolated let maxReconnectAttempts: Int

    private let connector: WebSocketTransportFactory
    private let log: AppLog?

    private var transport: (any WebSocketTransport)?
    private var listenerTask: Task<Void, Never>?
    private var closed = false

    private var continuation: AsyncStream<JellyfinSocketMessage>.Continuation?
    public nonisolated let messages: AsyncStream<JellyfinSocketMessage>

    public init(
        sourceId: String,
        baseUrl: String,
        accessToken: String,
        deviceId: String = "lexinema",
        connector: WebSocketTransportFactory? = nil,
        log: AppLog? = nil,
        subsystem: String = "lexinema.source.jellyfin",
        keepAliveTimeout: TimeInterval = 60,
        maxReconnectAttempts: Int = 5
    ) {
        self.sourceId = sourceId
        self.baseUrl = baseUrl
        self.accessToken = accessToken
        self.deviceId = deviceId
        self.connector = connector ?? URLSessionWebSocketTransport.connect
        self.log = log
        self.subsystem = subsystem
        self.keepAliveTimeout = keepAliveTimeout
        self.maxReconnectAttempts = maxReconnectAttempts

        var captured: AsyncStream<JellyfinSocketMessage>.Continuation!
        self.messages = AsyncStream<JellyfinSocketMessage> { cont in
            captured = cont
        }
        self.continuation = captured
    }

    public var isConnected: Bool { transport != nil }

    /// `{base}/socket?api_key=…&deviceId=…` (`http→ws` / `https→wss`, preserving reverse-proxy path).
    public nonisolated var socketUrl: URL {
        guard var components = URLComponents(string: baseUrl) else {
            return URL(string: "ws://localhost/socket")!
        }
        components.scheme = (components.scheme == "https") ? "wss" : "ws"
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        components.path = "\(path)/socket"
        components.queryItems = [
            URLQueryItem(name: "api_key", value: accessToken),
            URLQueryItem(name: "deviceId", value: deviceId),
        ]
        return components.url ?? URL(string: "ws://localhost/socket")!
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
        startListening(conn)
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

    private func startListening(_ conn: any WebSocketTransport) {
        listenerTask?.cancel()
        listenerTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await raw in conn.messages {
                    await self.handleRawFrame(raw)
                }
                await self.handleDisconnect()
            } catch {
                self.log?.warn(self.subsystem, "source=\(self.sourceId) WebSocket error: \(error)")
                await self.handleDisconnect()
            }
        }
    }

    private func handleRawFrame(_ raw: String) async {
        guard let message = JellyfinSocketMessage.parse(raw) else {
            log?.warn(subsystem, "source=\(sourceId) WebSocket invalid JSON frame")
            return
        }
        if message.type == "ForceKeepAlive" {
            try? await transport?.send("{\"MessageType\":\"KeepAlive\"}")
        }
        continuation?.yield(message)
    }

    private func handleDisconnect() async {
        transport = nil
        guard !closed else { return }
        log?.warn(subsystem, "source=\(sourceId) WebSocket closed")
        // Exponential backoff reconnect loop.
        var delay: TimeInterval = 1.0
        for _ in 0..<maxReconnectAttempts {
            if closed || Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if closed || Task.isCancelled { return }
            do {
                let conn = try await connector(socketUrl, [:])
                if closed {
                    await conn.close()
                    return
                }
                transport = conn
                log?.info(subsystem, "source=\(sourceId) WebSocket connected")
                startListening(conn)
                return
            } catch {
                delay = min(delay * 2.0, 30.0)
            }
        }
    }
}
