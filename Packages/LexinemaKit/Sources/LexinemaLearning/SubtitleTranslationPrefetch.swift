import Foundation

/// Lookahead subtitle translation prefetcher (port of `lib/learning/subtitle_translation_prefetch.dart`).
///
/// Queues up to `lookahead` upcoming lines, deduplicates across in-flight, queued, and
/// completed lines, and enforces a bounded `concurrency`.
public actor SubtitleTranslationPrefetch {
    public static let defaultMaxDoneKeys = 4_096

    public let translator: SubtitleTranslator
    public let lookahead: Int
    public let concurrency: Int
    public let maxDoneKeys: Int

    private var pending: [(text: String, to: String, key: String)] = []
    private var queuedKeys: Set<String> = []
    private var inFlightTasks: [String: (id: UInt64, task: Task<Void, Never>)] = [:]
    private var nextTaskId: UInt64 = 0
    private var doneKeys: Set<String> = []
    private var doneOrder: [String] = []
    private var doneHead = 0
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        translator: SubtitleTranslator,
        lookahead: Int = 5,
        concurrency: Int = 2,
        maxDoneKeys: Int = SubtitleTranslationPrefetch.defaultMaxDoneKeys
    ) {
        self.translator = translator
        self.lookahead = max(0, lookahead)
        self.concurrency = max(1, concurrency)
        self.maxDoneKeys = max(0, maxDoneKeys)
    }

    /// Enqueues upcoming lines starting from the current cue slice.
    public func prefetch(_ texts: [String], to: String = "zh-CN") {
        var added = 0
        for raw in texts {
            if added >= lookahead { break }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let key = SubtitleTranslator.cacheKey(text: text, to: to)
            if inFlightTasks[key] != nil || queuedKeys.contains(key) || doneKeys.contains(key) {
                continue
            }
            queuedKeys.insert(key)
            pending.append((text: text, to: to, key: key))
            added += 1
        }
        drain()
    }

    /// Replaces the prefetch window after a large seek: cancels queued and in-flight
    /// tasks outside the new lookahead window while keeping any overlapping work.
    public func replaceWindow(_ texts: [String], to: String = "zh-CN") {
        var window: [(text: String, to: String, key: String)] = []
        var windowKeys: Set<String> = []
        window.reserveCapacity(lookahead)
        for raw in texts {
            if window.count >= lookahead { break }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let key = SubtitleTranslator.cacheKey(text: text, to: to)
            if windowKeys.insert(key).inserted {
                window.append((text: text, to: to, key: key))
            }
        }

        // Drop pending items outside the new window.
        pending.removeAll { item in
            if windowKeys.contains(item.key) { return false }
            queuedKeys.remove(item.key)
            return true
        }

        // Cancel in-flight items that are no longer near the new playback position.
        var staleKeys: [String] = []
        for key in inFlightTasks.keys where !windowKeys.contains(key) {
            staleKeys.append(key)
        }
        for key in staleKeys {
            if let entry = inFlightTasks.removeValue(forKey: key) {
                entry.task.cancel()
            }
        }

        for item in window {
            if inFlightTasks[item.key] != nil || queuedKeys.contains(item.key) || doneKeys.contains(item.key) {
                continue
            }
            queuedKeys.insert(item.key)
            pending.append(item)
        }
        drain()
    }

    /// Cancels all queued and in-flight prefetch work without clearing completed keys.
    public func cancel() {
        pending.removeAll()
        queuedKeys.removeAll()
        let entries = inFlightTasks.values
        inFlightTasks.removeAll()
        for entry in entries {
            entry.task.cancel()
        }
        notifyIdleIfNeeded()
    }

    /// Alias of `cancel()` for explicit episode/subtitle-switch cancellation.
    public func cancelAll() {
        cancel()
    }

    /// Resets queued, in-flight, and completed history (call when switching media or subtitle tracks).
    public func reset() {
        cancelAll()
        doneKeys.removeAll()
        doneOrder.removeAll()
        doneHead = 0
    }

    /// Suspends until all currently queued and in-flight prefetch tasks finish.
    public func waitUntilIdle() async {
        if pending.isEmpty && inFlightTasks.isEmpty { return }
        await withCheckedContinuation { continuation in
            idleWaiters.append(continuation)
        }
    }

    private func drain() {
        while inFlightTasks.count < concurrency && !pending.isEmpty {
            let item = pending.removeFirst()
            let key = item.key
            queuedKeys.remove(key)
            nextTaskId &+= 1
            let taskId = nextTaskId
            let translator = self.translator
            let task = Task { [weak self] in
                if !Task.isCancelled {
                    _ = await translator.translate(item.text, to: item.to)
                }
                await self?.finishItem(key: key, taskId: taskId, wasCancelled: Task.isCancelled)
            }
            inFlightTasks[key] = (id: taskId, task: task)
        }
        notifyIdleIfNeeded()
    }

    private func finishItem(key: String, taskId: UInt64, wasCancelled: Bool) {
        guard inFlightTasks[key]?.id == taskId else { return }
        inFlightTasks.removeValue(forKey: key)
        if !wasCancelled {
            markDone(key)
        }
        drain()
    }

    private func markDone(_ key: String) {
        guard maxDoneKeys > 0 else { return }
        if doneKeys.insert(key).inserted {
            doneOrder.append(key)
            if doneKeys.count > maxDoneKeys {
                let evicted = doneOrder[doneHead]
                doneHead += 1
                doneKeys.remove(evicted)
                if doneHead >= 1024 && doneHead * 2 >= doneOrder.count {
                    doneOrder.removeFirst(doneHead)
                    doneHead = 0
                }
            }
        }
    }

    private func notifyIdleIfNeeded() {
        guard pending.isEmpty && inFlightTasks.isEmpty, !idleWaiters.isEmpty else { return }
        let waiters = idleWaiters
        idleWaiters.removeAll()
        for w in waiters {
            w.resume()
        }
    }
}
