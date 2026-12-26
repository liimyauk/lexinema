import Foundation
import MediaPlayer

/// Metadata pushed to macOS Control Center / Now Playing.
public struct NowPlayingMetadata: Sendable, Equatable {
    public let title: String
    public let subtitle: String
    public let duration: TimeInterval
    public let position: TimeInterval
    public let rate: Double
    public let isPlaying: Bool

    public init(
        title: String,
        subtitle: String = "",
        duration: TimeInterval = 0,
        position: TimeInterval = 0,
        rate: Double = 1.0,
        isPlaying: Bool = false
    ) {
        self.title = title
        self.subtitle = subtitle
        self.duration = max(0, duration)
        self.position = max(0, position)
        self.rate = rate
        self.isPlaying = isPlaying
    }
}

/// Remote media command callbacks wired from `MPRemoteCommandCenter`.
public struct NowPlayingHandlers: Sendable {
    public var onPlay: (@Sendable () -> Void)?
    public var onPause: (@Sendable () -> Void)?
    public var onTogglePlayPause: (@Sendable () -> Void)?
    public var onNext: (@Sendable () -> Void)?
    public var onPrevious: (@Sendable () -> Void)?
    public var onSeek: (@Sendable (TimeInterval) -> Void)?

    public init(
        onPlay: (@Sendable () -> Void)? = nil,
        onPause: (@Sendable () -> Void)? = nil,
        onTogglePlayPause: (@Sendable () -> Void)? = nil,
        onNext: (@Sendable () -> Void)? = nil,
        onPrevious: (@Sendable () -> Void)? = nil,
        onSeek: (@Sendable (TimeInterval) -> Void)? = nil
    ) {
        self.onPlay = onPlay
        self.onPause = onPause
        self.onTogglePlayPause = onTogglePlayPause
        self.onNext = onNext
        self.onPrevious = onPrevious
        self.onSeek = onSeek
    }
}

/// Abstract backend so unit tests can substitute a fake for `MPNowPlayingInfoCenter` /
/// `MPRemoteCommandCenter`.
public protocol NowPlayingBackend: Sendable {
    func installCommands(handlers: NowPlayingHandlers)
    func removeCommands()
    func update(metadata: NowPlayingMetadata)
    func clear()
}

/// Production macOS backend integrating `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`
/// (port of `MainFlutterWindow.swift`'s `installRemoteMediaCommands` / `handleNowPlaying`).
public final class SystemNowPlayingBackend: NowPlayingBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var commandTokens: [(MPRemoteCommand, Any)] = []

    public init() {}

    public func installCommands(handlers: NowPlayingHandlers) {
        removeCommands()
        let center = MPRemoteCommandCenter.shared()
        var tokens: [(MPRemoteCommand, Any)] = []

        center.playCommand.isEnabled = true
        tokens.append((center.playCommand, center.playCommand.addTarget { _ in
            handlers.onPlay?()
            return .success
        }))

        center.pauseCommand.isEnabled = true
        tokens.append((center.pauseCommand, center.pauseCommand.addTarget { _ in
            handlers.onPause?()
            return .success
        }))

        center.togglePlayPauseCommand.isEnabled = true
        tokens.append((center.togglePlayPauseCommand, center.togglePlayPauseCommand.addTarget { _ in
            handlers.onTogglePlayPause?()
            return .success
        }))

        center.nextTrackCommand.isEnabled = true
        tokens.append((center.nextTrackCommand, center.nextTrackCommand.addTarget { _ in
            handlers.onNext?()
            return .success
        }))

        center.previousTrackCommand.isEnabled = true
        tokens.append((center.previousTrackCommand, center.previousTrackCommand.addTarget { _ in
            handlers.onPrevious?()
            return .success
        }))

        center.changePlaybackPositionCommand.isEnabled = true
        tokens.append((center.changePlaybackPositionCommand, center.changePlaybackPositionCommand.addTarget { event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            if posEvent.positionTime.isFinite && posEvent.positionTime >= 0 {
                handlers.onSeek?(posEvent.positionTime)
            }
            return .success
        }))

        lock.withLock { commandTokens = tokens }
    }

    public func removeCommands() {
        let tokens = lock.withLock { () -> [(MPRemoteCommand, Any)] in
            let current = commandTokens
            commandTokens.removeAll()
            return current
        }
        for (command, token) in tokens {
            command.removeTarget(token)
        }
    }

    public func update(metadata: NowPlayingMetadata) {
        let infoCenter = MPNowPlayingInfoCenter.default()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: metadata.title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, metadata.position),
            MPNowPlayingInfoPropertyPlaybackRate: metadata.isPlaying ? metadata.rate : 0.0,
        ]
        if !metadata.subtitle.isEmpty {
            info[MPMediaItemPropertyArtist] = metadata.subtitle
        }
        if metadata.duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = metadata.duration
        }
        infoCenter.nowPlayingInfo = info
        infoCenter.playbackState = metadata.isPlaying ? .playing : .paused
    }

    public func clear() {
        let infoCenter = MPNowPlayingInfoCenter.default()
        infoCenter.nowPlayingInfo = nil
        infoCenter.playbackState = .stopped
    }
}

/// Service managing Now Playing info updates and system media-key callbacks.
/// Deduplicates identical metadata snapshots to avoid redundant XPC writes.
public final class NowPlayingService: @unchecked Sendable {
    private let backend: any NowPlayingBackend
    private let lock = NSLock()
    private var attached = false
    private var lastMetadata: NowPlayingMetadata?

    public init(backend: any NowPlayingBackend = SystemNowPlayingBackend()) {
        self.backend = backend
    }

    public func attach(handlers: NowPlayingHandlers) {
        lock.withLock {
            attached = true
            lastMetadata = nil
        }
        backend.installCommands(handlers: handlers)
    }

    public func detach() {
        let wasAttached = lock.withLock { () -> Bool in
            let prev = attached
            attached = false
            lastMetadata = nil
            return prev
        }
        if wasAttached {
            backend.removeCommands()
        }
        backend.clear()
    }

    public func update(_ metadata: NowPlayingMetadata) {
        let shouldSend = lock.withLock { () -> Bool in
            guard lastMetadata != metadata else { return false }
            lastMetadata = metadata
            return true
        }
        guard shouldSend else { return }
        backend.update(metadata: metadata)
    }

    public func clear() {
        lock.withLock { lastMetadata = nil }
        backend.clear()
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
