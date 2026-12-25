import Foundation

/// Transport abstraction for WebSocket connections (injectable for offline tests).
public protocol WebSocketTransport: Sendable {
    /// Incoming text messages stream.
    var messages: AsyncThrowingStream<String, Error> { get }
    /// Send a UTF-8 text frame.
    func send(_ text: String) async throws
    /// Gracefully close the connection.
    func close(code: Int, reason: String?) async
}

public extension WebSocketTransport {
    func close() async {
        await close(code: 1000, reason: nil)
    }
}

/// Factory closure for creating a connected `WebSocketTransport`.
public typealias WebSocketTransportFactory = @Sendable (
    _ url: URL,
    _ headers: [String: String]
) async throws -> any WebSocketTransport

/// Production `WebSocketTransport` backed by `URLSessionWebSocketTask`.
public final class URLSessionWebSocketTransport: WebSocketTransport, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let session: URLSession
    private let ownsSession: Bool
    private let continuation: AsyncThrowingStream<String, Error>.Continuation
    public let messages: AsyncThrowingStream<String, Error>
    private var receiveLoopTask: Task<Void, Never>?
    private let lock = NSLock()
    private var closed = false

    public init(task: URLSessionWebSocketTask, session: URLSession = .shared, ownsSession: Bool = false) {
        self.task = task
        self.session = session
        self.ownsSession = ownsSession
        var captured: AsyncThrowingStream<String, Error>.Continuation!
        self.messages = AsyncThrowingStream<String, Error> { continuation in
            captured = continuation
        }
        self.continuation = captured
        task.resume()
        startReceiving()
    }

    public static func connect(
        url: URL,
        headers: [String: String] = [:]
    ) async throws -> any WebSocketTransport {
        let session = URLSession(configuration: .default)
        var request = URLRequest(url: url)
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        let task = session.webSocketTask(with: request)
        return URLSessionWebSocketTransport(task: task, session: session, ownsSession: true)
    }

    public func send(_ text: String) async throws {
        try await task.send(.string(text))
    }

    public func close(code: Int = 1000, reason: String? = nil) async {
        let shouldClose: Bool = lock.withLock {
            if closed { return false }
            closed = true
            return true
        }
        guard shouldClose else { return }
        receiveLoopTask?.cancel()
        receiveLoopTask = nil
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
        task.cancel(with: closeCode, reason: reason?.data(using: .utf8))
        continuation.finish()
        if ownsSession {
            session.invalidateAndCancel()
        }
    }

    private func startReceiving() {
        let task = self.task
        let continuation = self.continuation
        receiveLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    switch message {
                    case .string(let text):
                        continuation.yield(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            continuation.yield(text)
                        }
                    @unknown default:
                        break
                    }
                } catch {
                    let wasClosed = self?.isClosed ?? true
                    if !wasClosed {
                        continuation.finish(throwing: error)
                    } else {
                        continuation.finish()
                    }
                    return
                }
            }
            continuation.finish()
        }
    }

    private var isClosed: Bool {
        lock.withLock { closed }
    }
}
