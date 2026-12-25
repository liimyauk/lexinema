import Foundation
import LexinemaCore

/// Locates adjacent episodes within the same series in a playback queue
/// (port of `lib/playback/episode_neighbour.dart`).
public enum EpisodeNeighbour {
    public static func index(in queue: [QueueItem], from currentIndex: Int, delta: Int) -> Int? {
        guard !queue.isEmpty, delta != 0, currentIndex >= 0, currentIndex < queue.count else {
            return nil
        }
        let item = queue[currentIndex]
        guard let seriesId = item.seriesId, !seriesId.isEmpty, let episode = item.episodeNumber else {
            let next = currentIndex + delta
            return (next >= 0 && next < queue.count) ? next : nil
        }
        let target = episode + delta
        return queue.firstIndex { $0.seriesId == seriesId && $0.episodeNumber == target }
    }

    public static func previousIndex(in queue: [QueueItem], from currentIndex: Int) -> Int? {
        index(in: queue, from: currentIndex, delta: -1)
    }

    public static func nextIndex(in queue: [QueueItem], from currentIndex: Int) -> Int? {
        index(in: queue, from: currentIndex, delta: 1)
    }
}
