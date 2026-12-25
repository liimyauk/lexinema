import Foundation
import LexinemaSources

/// Narrow gateway protocol for reporting playback lifecycle to Emby / Jellyfin / Plex.
public protocol PlaybackReportingGateway: Sendable {
    func reportStart(itemId: String, positionTicks: Int?, playSessionId: String?) async throws
    func reportProgress(
        itemId: String,
        positionTicks: Int?,
        durationTicks: Int?,
        isPaused: Bool,
        playSessionId: String?
    ) async throws
    func reportStopped(itemId: String, positionTicks: Int?, playSessionId: String?) async throws
}

/// Conforms `LexinemaSources.JellyfinEmbySource` directly to `PlaybackReportingGateway`.
extension JellyfinEmbySource: PlaybackReportingGateway {
    public func reportProgress(
        itemId: String,
        positionTicks: Int?,
        durationTicks: Int?,
        isPaused: Bool,
        playSessionId: String?
    ) async throws {
        try await reportProgress(
            itemId: itemId,
            positionTicks: positionTicks,
            durationTicks: durationTicks,
            isPaused: Optional(isPaused),
            playSessionId: playSessionId
        )
    }
}

/// Reports playback Start / Progress (throttled to 10s, immediate on pause toggle) / Stopped.
/// All network errors are swallowed so reporting never interrupts playback
/// (port of `lib/playback/playback_reporter.dart`).
public actor PlaybackReporter {
    public static let progressIntervalMs = 10_000

    public let itemId: String
    public let playSessionId: String
    private let gateway: any PlaybackReportingGateway
    private let nowMs: @Sendable () -> Int64

    private var lastSentMs: Int64?
    private var lastPaused: Bool?
    private var lastSeekPositionMs: Int?
    private var position: TimeInterval = 0
    private var duration: TimeInterval?
    private var pendingFlush: Task<Void, Never>?

    public init(
        gateway: any PlaybackReportingGateway,
        itemId: String,
        playSessionId: String = PlaybackReporter.makePlaySessionId(),
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.gateway = gateway
        self.itemId = itemId
        self.playSessionId = playSessionId
        self.nowMs = nowMs
    }

    public static func tryCreate(
        gateway: (any PlaybackReportingGateway)?,
        remoteItemId: String?
    ) -> PlaybackReporter? {
        guard let gateway, let remoteItemId, !remoteItemId.isEmpty else { return nil }
        return PlaybackReporter(gateway: gateway, itemId: remoteItemId)
    }

    /// Converts seconds to Emby/Jellyfin 100-nanosecond ticks (`ms * 10_000`).
    public static func ticks(of seconds: TimeInterval?) -> Int? {
        guard let seconds, seconds.isFinite else { return nil }
        return Int((seconds * 1000.0).rounded()) * 10_000
    }

    public static func makePlaySessionId() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// Waits for any in-flight throttled progress report to finish.
    public func waitForIdle() async {
        await pendingFlush?.value
    }

    public func start(resumeAt seconds: TimeInterval? = nil) async {
        lastSentMs = nil
        lastPaused = nil
        lastSeekPositionMs = nil
        do {
            try await gateway.reportStart(
                itemId: itemId,
                positionTicks: Self.ticks(of: seconds),
                playSessionId: playSessionId
            )
        } catch {
            // Fire-and-forget reporting must not disrupt playback.
        }
    }

    /// Reports progress every 10s, immediately on pause/resume toggle, or immediately on seek jump.
    public func tick(position: TimeInterval, duration: TimeInterval?, paused: Bool, isSeek: Bool = false) {
        let pauseChanged = (lastPaused != nil && lastPaused != paused)
        let posMs = Int((position * 1000.0).rounded())
        let seekChanged = isSeek && (lastSeekPositionMs != posMs)
        lastPaused = paused
        self.position = position
        self.duration = duration

        let now = nowMs()
        let due = (lastSentMs == nil) || (now - lastSentMs! >= Int64(Self.progressIntervalMs))
        guard due || pauseChanged || seekChanged else { return }

        lastSentMs = now
        if seekChanged { lastSeekPositionMs = posMs }
        let snapshotPos = position
        let snapshotDur = duration
        let snapshotPaused = paused
        let gw = gateway
        let id = itemId
        let sid = playSessionId
        pendingFlush = Task {
            do {
                try await gw.reportProgress(
                    itemId: id,
                    positionTicks: Self.ticks(of: snapshotPos),
                    durationTicks: Self.ticks(of: snapshotDur),
                    isPaused: snapshotPaused,
                    playSessionId: sid
                )
            } catch {
                // Silent fire-and-forget.
            }
        }
    }

    public func stop(position: TimeInterval) async {
        do {
            try await gateway.reportStopped(
                itemId: itemId,
                positionTicks: Self.ticks(of: position),
                playSessionId: playSessionId
            )
        } catch {
            // Silent fire-and-forget.
        }
    }
}
