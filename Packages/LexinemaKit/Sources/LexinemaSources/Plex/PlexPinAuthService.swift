import Foundation

/// Result of `PlexPinAuthService.begin()`.
public struct PlexAuthChallenge: Sendable, Equatable {
    public let pin: PlexPin
    public let authorizationUrl: String

    public init(pin: PlexPin, authorizationUrl: String) {
        self.pin = pin
        self.authorizationUrl = authorizationUrl
    }
}

/// Plex PIN OAuth flow orchestrator (port of `plex_pin_auth_service.dart`).
public actor PlexPinAuthService {
    public let client: PlexApiClient
    public let pollInterval: TimeInterval
    public let slowPollInterval: TimeInterval
    public let slowAfter: TimeInterval
    public let timeout: TimeInterval

    private(set) public var currentPin: PlexPin?

    public init(
        client: PlexApiClient,
        pollInterval: TimeInterval = 1.0,
        slowPollInterval: TimeInterval = 2.0,
        slowAfter: TimeInterval = 60.0,
        timeout: TimeInterval = 300.0
    ) {
        self.client = client
        self.pollInterval = pollInterval
        self.slowPollInterval = slowPollInterval
        self.slowAfter = slowAfter
        self.timeout = timeout
    }

    /// Requests a new PIN and returns it alongside the browser authorization URL.
    public func begin() async throws -> PlexAuthChallenge {
        let pin = try await client.createPin()
        currentPin = pin
        return PlexAuthChallenge(
            pin: pin,
            authorizationUrl: client.authorizationUrl(code: pin.code)
        )
    }

    /// Polls `GET /pins/{id}` until an `authToken` is returned or `timeout` elapses.
    public func waitForToken(onPoll: (@Sendable (PlexPin) -> Void)? = nil) async throws -> PlexPin {
        guard let pin = currentPin else {
            throw PlexApiException(method: "GET", path: "/pins/{id}", statusCode: 0, body: "call begin() first")
        }
        if pin.authorized { return pin }

        let started = Date()
        while true {
            let elapsed = Date().timeIntervalSince(started)
            if elapsed > timeout {
                throw URLError(.timedOut)
            }
            let interval = elapsed > slowAfter ? slowPollInterval : pollInterval
            if interval > 0 {
                try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
            let checked = try await client.checkPin(id: pin.id)
            currentPin = checked
            onPoll?(checked)
            if checked.authorized {
                return checked
            }
        }
    }

    /// Convenience helper listing the authorized user's server resources.
    public func resources(token: String) async throws -> [PlexResource] {
        try await client.resources(token: token)
    }
}
