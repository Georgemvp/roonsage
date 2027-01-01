import Foundation

/// Anti-brute-force throttle for the token-gated HTTP servers (LMS-style).
/// Lives in AudioAnalysis because it's the one library both servers
/// (RoonSageCore's LibraryShareServer on 5767, AnalyzerCore's HTTPServer on
/// 5766) already depend on.
///
/// Semantics: after `maxFailures` *consecutive* auth failures from one client
/// IP, that IP is refused for `penalty` seconds after its latest failure. Every
/// further failure doubles the wait, up to `maxPenalty` (15 minutes), so guessing
/// a token gets slower and slower instead of staying at a steady few per second.
/// A successful auth clears the counter, and so does a quiet `forgetAfter` (an
/// hour) since the last failure, so someone who forgot a token is not punished forever. The table is capped: when full, the
/// stalest entry is evicted (an attacker rotating IPs can't grow memory).
public final class AuthThrottler: @unchecked Sendable {
    private struct Entry {
        var failures: Int
        var lastFailure: Date
    }

    private let maxFailures: Int
    private let penalty: TimeInterval
    private let maxPenalty: TimeInterval
    private let forgetAfter: TimeInterval
    private let maxEntries: Int
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    public init(maxFailures: Int = 5, penalty: TimeInterval = 3, maxEntries: Int = 1000,
                maxPenalty: TimeInterval = 900, forgetAfter: TimeInterval = 3600) {
        self.maxFailures = max(1, maxFailures)
        self.penalty = penalty
        self.maxPenalty = max(penalty, maxPenalty)
        self.forgetAfter = max(self.maxPenalty, forgetAfter)
        self.maxEntries = max(1, maxEntries)
    }

    /// True when this IP must be refused right now (respond 429 without even
    /// comparing tokens — that's the point: no oracle, no timing).
    public func isThrottled(_ ip: String, now: Date = Date()) -> Bool {
        guard !ip.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        guard let e = entries[ip], e.failures >= maxFailures else { return false }
        return now.timeIntervalSince(e.lastFailure) < currentPenalty(failures: e.failures)
    }

    /// Seconds to wait after `failures` consecutive failures: `penalty`, then doubled for each one more, capped.
    private func currentPenalty(failures: Int) -> TimeInterval {
        let doublings = min(max(0, failures - maxFailures), 30)
        return min(maxPenalty, penalty * pow(2, Double(doublings)))
    }

    public func recordFailure(_ ip: String, now: Date = Date()) {
        guard !ip.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        if entries[ip] == nil, entries.count >= maxEntries,
           let stalest = entries.min(by: { $0.value.lastFailure < $1.value.lastFailure })?.key {
            entries.removeValue(forKey: stalest)
        }
        var e = entries[ip] ?? Entry(failures: 0, lastFailure: now)
        if now.timeIntervalSince(e.lastFailure) > forgetAfter { e.failures = 0 }
        e.failures += 1
        e.lastFailure = now
        entries[ip] = e
    }

    public func recordSuccess(_ ip: String) {
        guard !ip.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        entries.removeValue(forKey: ip)
    }
}

/// Request limits that the macOS and the Linux (NIO) servers share, so that the Docker image is not the weaker one.
public enum ServerLimits {
    /// Request line and headers together.
    public static let maxHeaderBytes = 32 * 1024
    /// One request body (library exports, audio for the embedder).
    public static let maxBodyBytes = 32 * 1024 * 1024
    /// How long one request may take to arrive once its first bytes are in.
    public static let requestTimeoutSeconds: TimeInterval = 120
    /// Open connections at the same time (open event streams count). More are closed at once.
    public static let maxConnections = 256
}
