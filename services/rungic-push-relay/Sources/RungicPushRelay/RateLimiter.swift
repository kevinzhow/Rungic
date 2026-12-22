import Foundation

/// Fixed-window counters in memory.
public actor RateLimiter {
    public struct Rule: Sendable {
        public var key: String
        public var limit: Int
        /// Window length in seconds; windows are aligned to multiples of it since the epoch.
        public var window: Int

        public init(key: String, limit: Int, window: Int) {
            self.key = key
            self.limit = limit
            self.window = window
        }
    }

    private struct Bucket {
        var windowStart: Int
        var window: Int
        var count: Int
    }

    private var buckets: [String: Bucket] = [:]
    private var acquisitionsSincePrune = 0

    public init() {}

    /// Counts one event against every rule if all of them still have room.
    /// Returns nil when allowed, else the seconds until the earliest moment all rules allow it again.
    public func acquire(_ rules: [Rule], now: Date) -> Int? {
        let t = now.timeIntervalSince1970
        var retryAfter: Int?
        for rule in rules {
            let start = windowStart(t, rule.window)
            let count = buckets[rule.key].flatMap { $0.windowStart == start ? $0.count : nil } ?? 0
            if count >= rule.limit {
                let wait = max(1, Int((Double(start + rule.window) - t).rounded(.up)))
                retryAfter = max(retryAfter ?? 0, wait)
            }
        }
        if let retryAfter { return retryAfter }
        for rule in rules {
            let start = windowStart(t, rule.window)
            if var bucket = buckets[rule.key], bucket.windowStart == start {
                bucket.count += 1
                buckets[rule.key] = bucket
            } else {
                buckets[rule.key] = Bucket(windowStart: start, window: rule.window, count: 1)
            }
        }
        pruneIfNeeded(t)
        return nil
    }

    private func windowStart(_ t: Double, _ window: Int) -> Int {
        Int((t / Double(window)).rounded(.down)) * window
    }

    /// Drops buckets whose window has ended, so idle gateways do not accumulate.
    private func pruneIfNeeded(_ t: Double) {
        acquisitionsSincePrune += 1
        guard acquisitionsSincePrune >= 1000 else { return }
        acquisitionsSincePrune = 0
        buckets = buckets.filter { Double($0.value.windowStart + $0.value.window) > t }
    }
}
