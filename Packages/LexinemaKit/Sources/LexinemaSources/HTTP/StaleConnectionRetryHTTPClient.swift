import Foundation
import LexinemaCore

/// Retries requests that fail due to stale keep-alive connections
/// (port of `lib/services/stale_connection_retry_client.dart`).
///
/// Only retries when `isStaleConnectionError` matches (or `URLError.networkConnectionLost`).
/// Rebuilds the inner transport on each retry so a fresh connection pool is used.
public actor StaleConnectionRetryHTTPClient: HTTPTransport {
    private let transportFactory: @Sendable () -> any HTTPTransport
    public let maxAttempts: Int
    public let retryDelay: TimeInterval
    private var inner: (any HTTPTransport)?
    private var generation: UInt64 = 0
    private(set) public var retryCount: Int = 0

    public init(
        transportFactory: @escaping @Sendable () -> any HTTPTransport,
        maxAttempts: Int = 3,
        retryDelay: TimeInterval = 0
    ) {
        precondition(maxAttempts >= 1, "maxAttempts must be >= 1")
        self.transportFactory = transportFactory
        self.maxAttempts = maxAttempts
        self.retryDelay = retryDelay
        self.inner = transportFactory()
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var attempt = 1
        while true {
            let (client, clientGeneration) = currentTransport()
            do {
                return try await client.send(request)
            } catch {
                let stale = isStaleConnectionError(error) || isConnectionLostURLError(error)
                guard attempt < maxAttempts && stale else {
                    throw error
                }
                retryCount += 1
                // Only rebuild once when multiple concurrent requests fail on the same generation.
                if generation == clientGeneration {
                    inner = nil
                    generation &+= 1
                }
                if retryDelay > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(retryDelay * 1_000_000_000))
                }
                attempt += 1
            }
        }
    }

    public func close() {
        inner = nil
        generation &+= 1
    }

    private func currentTransport() -> (any HTTPTransport, UInt64) {
        if let inner { return (inner, generation) }
        let created = transportFactory()
        inner = created
        return (created, generation)
    }

    private func isConnectionLostURLError(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            return urlError.code == .networkConnectionLost
        }
        return false
    }
}

/// Normalizes a socket/network failure into the contract error sentence.
public func describeNetworkError(_ error: Error) -> String {
    if error is SourceUnreachableError {
        return SourceUnreachableError.message
    }
    if error is URLError {
        return SourceUnreachableError.message
    }
    return "\(error)"
}
