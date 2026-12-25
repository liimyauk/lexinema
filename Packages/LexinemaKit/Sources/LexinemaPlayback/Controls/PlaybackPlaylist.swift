import Foundation
import LexinemaCore

/// Queue advancement behavior matching `PlaybackMode` (port of `lib/playback/playback_playlist.dart`).
public enum PlaylistLoopMode: String, Sendable, Equatable {
    case none
    case loop
    case single
}

public enum PlaybackPlaylist {
    public static func loopMode(for mode: PlaybackMode) -> PlaylistLoopMode {
        switch mode {
        case .sequential, .singleOnce: return .none
        case .listLoop: return .loop
        case .singleLoop: return .single
        }
    }

    /// Returns the queue indices exposed to the player under `mode`.
    /// `.singleOnce` slices the playlist to `[current]`.
    public static func playlistIndices(length: Int, index: Int, mode: PlaybackMode) -> [Int] {
        guard length > 0 else { return [] }
        let current = min(max(0, index), length - 1)
        if mode == .singleOnce { return [current] }
        return Array(0..<length)
    }

    /// Returns the starting index inside the sliced playlist.
    public static func playlistStartIndex(index: Int, mode: PlaybackMode) -> Int {
        mode == .singleOnce ? 0 : index
    }

    /// Maps an index in the sliced playlist back to the original queue index.
    public static func queueIndex(for playlistIndex: Int, in queueIndices: [Int], fallback: Int) -> Int {
        guard playlistIndex >= 0, playlistIndex < queueIndices.count else { return fallback }
        return queueIndices[playlistIndex]
    }

    /// Returns the next queue index when playback reaches EOF under `mode`, or nil to stop.
    public static func nextIndexOnCompletion(length: Int, currentIndex: Int, mode: PlaybackMode) -> Int? {
        guard length > 0, currentIndex >= 0, currentIndex < length else { return nil }
        switch mode {
        case .singleOnce:
            return nil
        case .singleLoop:
            return currentIndex
        case .sequential:
            return (currentIndex + 1 < length) ? (currentIndex + 1) : nil
        case .listLoop:
            return (currentIndex + 1) % length
        }
    }
}
