import Foundation

/// Per-client request budget for the share server.
///
/// `AuthThrottler` already stops someone guessing tokens, but a client holding a
/// *valid* token had no limit at all — and the expensive routes are wide open
/// work triggers: `POST /generate` starts a full LLM pipeline, `POST
/// /discovery/run` a pass that takes about two minutes, `GET /library`
/// serialises the whole library. One approved device stuck in a retry loop could
/// therefore flatten the mini, which also runs Docker, Plex, rclone and the *arr
/// stack.
///
/// Token bucket per (client, class): `rate` tokens trickle back per second up to
/// `capacity`, so ordinary bursts pass untouched and only sustained hammering is
/// refused. Refusal is a 429 with `Retry-After`, never a silent drop.
public actor RequestLimiter {

    public struct Budget: Sendable {
        /// Tokens restored per second.
        public let rate: Double
        /// Maximum tokens held — i.e. the largest burst allowed from cold.
        public let capacity: Double

        public init(rate: Double, capacity: Double) {
            self.rate = rate
            self.capacity = capacity
        }
    }

    /// Ordinary reads and small mutations. Generous: the apps legitimately fan out
    /// several calls when a screen opens.
    public static let defaultBudget = Budget(rate: 5, capacity: 60)

    /// Routes that kick off minutes of work or serialise the whole library.
    /// Deliberately tight — a human pressing "ververs" twice is fine, a loop isn't.
    public static let heavyBudget = Budget(rate: 1.0 / 30.0, capacity: 3)

    /// Covers: a page with a few mixes on it shows a hundred of them at once.
    public static let coverBudget = Budget(rate: 40, capacity: 400)

    /// GET routes that call the AI and cache per name: a random name is a new paid call, so even a caller on this
    /// Mac gets a limit (ten a minute is far more than a person browsing artists makes).
    public static let aiBudget = Budget(rate: 1.0 / 6.0, capacity: 10)

    static func isAIPath(_ path: String) -> Bool {
        ["/api/artist/story", "/api/taste/story", "/api/year-in-review/story", "/api/dj/host",
         "/api/lyrics/translate"].contains { path.hasPrefix($0) }
    }

    /// Which budget a path falls under. `/health` and `/events` are exempt:
    /// discovery must work before pairing, and the event stream is one long-lived
    /// connection rather than a stream of requests.
    public static func budget(forPath path: String) -> Budget? {
        if path.hasPrefix("/health") || path.hasPrefix("/events") { return nil }
        // Asking how a discovery pass is doing is one database row, not the pass itself.
        if path.hasPrefix("/discovery/run-status") { return defaultBudget }
        if path.hasPrefix("/generate") || path.hasPrefix("/api/generate")
            || path.hasPrefix("/api/journey") || path.hasPrefix("/api/recommend/generate")
            || path.hasPrefix("/discovery/run")
            || path.hasPrefix("/library") || path.hasPrefix("/discover-weekly/refresh") {
            return heavyBudget
        }
        if path.hasPrefix("/api/art/") { return coverBudget }
        if isAIPath(path) { return aiBudget }
        return defaultBudget
    }

    /// Path → bucket class, so all heavy routes share one budget per client
    /// instead of each getting its own (three loops on three routes would
    /// otherwise still be three times the load).
    public static func bucketClass(forPath path: String) -> String {
        guard let budget = budget(forPath: path) else { return "exempt" }
        switch budget.rate {
        case heavyBudget.rate: return "heavy"
        case coverBudget.rate: return "covers"
        case aiBudget.rate: return "ai"
        default: return "default"
        }
    }

    private struct Bucket {
        var tokens: Double
        var updated: Date
    }

    /// Bounded like `AuthThrottler`: an attacker rotating tokens must not be able
    /// to grow this without limit.
    static let maxBuckets = 500

    private var buckets: [String: Bucket] = [:]

    public init() {}

    /// Spend one token. Returns nil when allowed, or the seconds to wait when the
    /// budget is exhausted.
    public func consume(client: String, path: String, now: Date = Date()) -> Double? {
        guard let budget = Self.budget(forPath: path) else { return nil }
        let key = "\(client)|\(Self.bucketClass(forPath: path))"

        var bucket = buckets[key] ?? Bucket(tokens: budget.capacity, updated: now)
        // Refill for the time elapsed, capped at capacity.
        let elapsed = max(0, now.timeIntervalSince(bucket.updated))
        bucket.tokens = min(budget.capacity, bucket.tokens + elapsed * budget.rate)
        bucket.updated = now

        if bucket.tokens < 1 {
            let wait = (1 - bucket.tokens) / budget.rate
            buckets[key] = bucket
            return max(1, wait.rounded(.up))
        }

        bucket.tokens -= 1
        if buckets[key] == nil, buckets.count >= Self.maxBuckets {
            // Evict the stalest entry rather than growing without bound.
            if let stalest = buckets.min(by: { $0.value.updated < $1.value.updated })?.key {
                buckets.removeValue(forKey: stalest)
            }
        }
        buckets[key] = bucket
        return nil
    }

    /// Test/diagnostics hook.
    public func bucketCount() -> Int { buckets.count }
}
