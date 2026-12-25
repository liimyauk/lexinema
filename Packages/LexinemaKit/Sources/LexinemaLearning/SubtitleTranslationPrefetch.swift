import Foundation

/// Lookahead subtitle translation prefetcher (port of `lib/learning/subtitle_translation_prefetch.dart`).
///
/// Queues up to `lookahead` upcoming lines, deduplicates across in-flight, queued, and
/// completed lines, and enforces a bounded `concurrency`.
public actor SubtitleTranslationPrefetch {
    public let translator: SubtitleTranslator
    public let lookahead: Int
    public let concurrency: Int

    private var pending: [(text: String, to: String)] = []
    private var queuedKeys: Set<String> = []
    private var inFlightTasks: [String: Task<Void, Never>] = [:]
    private var doneKeys: Set<String> = []
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        translator: SubtitleTranslator,
        lookahead: Int = 5,
        concurrency: Int = 2
    ) {
        self.translator = translator
        self.lookahead = max(0, lookahead)
        self.concurrency = max(1, concurrency)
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
            pending.append((text: text, to: to))
            added += 1
        }
        drain()
    }

    /// Cancels all queued and in-flight prefetch work without clearing completed keys.
    public func cancel() {
        pending.removeAll()
        queuedKeys.removeAll()
        let tasks = inFlightTasks.values
        inFlightTasks.removeAll()
        for task in tasks {
            task.cancel()
        }
        notifyIdleIfNeeded()
    }

    /// Resets queued, in-flight, and completed history (call when switching media).
    public func reset() {
        cancel()
        doneKeys.removeAll()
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
            let key = SubtitleTranslator.cacheKey(text: item.text, to: item.to)
            queuedKeys.remove(key)
            let translator = self.translator
            let task = Task { [weak self] in
                if !Task.isCancelled {
                    _ = await translator.translate(item.text, to: item.to)
                }
                await self?.finishItem(key: key, wasCancelled: Task.isCancelled)
            }
            inFlightTasks[key] = task
        }
        notifyIdleIfNeeded()
    }

    private func finishItem(key: String, wasCancelled: Bool) {
        inFlightTasks.removeValue(forKey: key)
        if !wasCancelled {
            doneKeys.insert(key)
        }
        drain()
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
