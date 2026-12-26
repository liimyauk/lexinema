import Foundation
import LexinemaCore
import Observation

/// Observable playback queue driving the Player window.
///
/// Every item change increments `playToken` so an already-open Player window
/// seamlessly switches streams without reopening.
@Observable
@MainActor
public final class PlaybackQueueState {
    public private(set) var queue: [QueueItem] = []
    public private(set) var currentIndex: Int = -1
    public private(set) var playToken: Int = 0
    /// Updated by `PlayerViewModel` so shell chrome (e.g. waveform glyph) pauses when idle.
    public var isActivelyPlaying: Bool = false

    /// Hook installed by the Phase 6 Player window to flush playback progress
    /// before app termination.
    @ObservationIgnored public var activePlaybackFlusher: (@MainActor @Sendable () async -> Void)?

    @ObservationIgnored private let windowHost: any WindowHost

    public init(windowHost: any WindowHost) {
        self.windowHost = windowHost
    }

    public var currentItem: QueueItem? {
        guard queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    public var hasNext: Bool {
        currentIndex >= 0 && currentIndex + 1 < queue.count
    }

    public var hasPrevious: Bool {
        currentIndex > 0 && currentIndex < queue.count
    }

    /// Replace the queue, select `startIndex`, bump `playToken`, and optionally open the Player window.
    public func play(items: [QueueItem], startIndex: Int = 0, openWindow: Bool = true) {
        guard !items.isEmpty else { return }
        let clamped = min(max(startIndex, 0), items.count - 1)
        queue = items
        currentIndex = clamped
        playToken += 1
        if openWindow {
            Task { @MainActor [windowHost] in
                await windowHost.openPlayer()
            }
        }
    }

    /// Play a single item immediately.
    public func playSingle(_ item: QueueItem, openWindow: Bool = true) {
        play(items: [item], startIndex: 0, openWindow: openWindow)
    }

    /// Build `QueueItem`s for local filesystem paths and begin playback.
    public func playLocalFiles(_ paths: [String], openWindow: Bool = true) {
        let items = paths.compactMap { path -> QueueItem? in
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let url = URL(fileURLWithPath: trimmed)
            let name = url.deletingPathExtension().lastPathComponent
            return QueueItem(
                key: "local:\(trimmed)",
                title: name.isEmpty ? url.lastPathComponent : name,
                target: StreamTarget(localPath: trimmed),
                entryKind: "video",
                sourceType: SourceKind.local.wire
            )
        }
        play(items: items, startIndex: 0, openWindow: openWindow)
    }

    /// Advance to the next item if available. Returns the new item or `nil`.
    @discardableResult
    public func next() -> QueueItem? {
        guard hasNext else { return nil }
        currentIndex += 1
        playToken += 1
        return currentItem
    }

    /// Move to the previous item if available. Returns the new item or `nil`.
    @discardableResult
    public func previous() -> QueueItem? {
        guard hasPrevious else { return nil }
        currentIndex -= 1
        playToken += 1
        return currentItem
    }

    /// Jump directly to a queue index. Returns the new item or `nil` when out of bounds.
    @discardableResult
    public func jumpTo(index: Int) -> QueueItem? {
        guard queue.indices.contains(index) else { return nil }
        currentIndex = index
        playToken += 1
        return currentItem
    }

    /// Append an item to the end of the queue.
    public func append(_ item: QueueItem) {
        queue.append(item)
        if currentIndex < 0 {
            currentIndex = 0
        }
    }

    /// Remove an item at `index`, keeping `currentIndex` valid.
    public func remove(at index: Int) {
        guard queue.indices.contains(index) else { return }
        queue.remove(at: index)
        if queue.isEmpty {
            currentIndex = -1
        } else if index < currentIndex {
            currentIndex -= 1
        } else if currentIndex >= queue.count {
            currentIndex = queue.count - 1
        }
    }

    /// Empty the queue and reset `currentIndex`.
    public func clear() {
        queue.removeAll()
        currentIndex = -1
    }

    /// Silently replaces the queue with a full season episode list while keeping the
    /// currently playing item selected — never bumps `playToken`, zero playback interruption.
    public func mergeSeasonEpisodesSilently(_ episodes: [QueueItem], keepingCurrentKey currentKey: String) {
        guard currentItem?.key == currentKey,
              !episodes.isEmpty,
              let newIndex = episodes.firstIndex(where: { $0.key == currentKey }) else {
            return
        }
        queue = episodes
        currentIndex = newIndex
    }
}
