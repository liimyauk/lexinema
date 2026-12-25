import Foundation

/// Per-session in-memory cache of media segment lookup results keyed by item signature.
public final class SegmentQuery: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [String: SegmentQueryResult] = [:]

    public init() {}

    public func result(for signature: String) -> SegmentQueryResult? {
        lock.withLock { cache[signature] }
    }

    public func put(_ result: SegmentQueryResult, for signature: String) {
        lock.withLock { cache[signature] = result }
    }

    public func forget(_ signature: String) {
        lock.withLock { _ = cache.removeValue(forKey: signature) }
    }

    public func clear() {
        lock.withLock { cache.removeAll() }
    }

    public func hasSegments(for signature: String) -> Bool {
        lock.withLock { !(cache[signature]?.segments.isEmpty ?? true) }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
