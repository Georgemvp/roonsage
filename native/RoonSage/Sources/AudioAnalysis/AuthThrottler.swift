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
///
/// A key that starts with `sharedPrefix` stands for many clients behind one proxy whose real address is unknown. It
/// has a much higher threshold (`sharedMaxFailures`), so one guesser cannot lock everybody out after five tries,
/// and it is never cleared by another client's success.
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
    private let sharedPrefix: String
    private let sharedMaxFailures: Int
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    public init(maxFailures: Int = 5, penalty: TimeInterval = 3, maxEntries: Int = 1000,
                maxPenalty: TimeInterval = 900, forgetAfter: TimeInterval = 3600,
                sharedPrefix: String = "proxy:", sharedMaxFailures: Int = 30) {
        self.sharedPrefix = sharedPrefix
        self.sharedMaxFailures = max(1, sharedMaxFailures)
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
        guard let e = entries[ip], e.failures >= limit(for: ip) else { return false }
        return now.timeIntervalSince(e.lastFailure) < currentPenalty(failures: e.failures, limit: limit(for: ip))
    }

    /// Seconds left before `ip` may try again; 0 when it is not throttled. For a Retry-After header.
    public func retryAfter(_ ip: String, now: Date = Date()) -> Int {
        guard !ip.isEmpty else { return 0 }
        lock.lock(); defer { lock.unlock() }
        guard let e = entries[ip], e.failures >= limit(for: ip) else { return 0 }
        let left = currentPenalty(failures: e.failures, limit: limit(for: ip)) - now.timeIntervalSince(e.lastFailure)
        return left > 0 ? Int(left.rounded(.up)) : 0
    }

    private func limit(for key: String) -> Int {
        key.hasPrefix(sharedPrefix) ? sharedMaxFailures : maxFailures
    }

    /// Seconds to wait after `failures` consecutive failures: `penalty`, then doubled for each one more, capped.
    private func currentPenalty(failures: Int, limit: Int) -> TimeInterval {
        let doublings = min(max(0, failures - limit), 30)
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
        // Another client's success says nothing about the guesser who shares this key.
        guard !ip.isEmpty, !ip.hasPrefix(sharedPrefix) else { return }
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


/// The bitrates that a client may ask for when it has music transcoded (`format=aac|opus&bitrate=`). One rule for the
/// Mac server, the Linux servers and the transcoder, so that the value in the cache key is already a sensible one.
public enum TranscodeLimits {
    /// Inside the range, and in steps of 16: the apps ask for 64, 96, 128, 192, 256 or 320, and a script that tries
    /// every number can make at most 18 files per track and codec instead of hundreds.
    public static func clampedKbps(_ kbps: Int, opus: Bool) -> Int {
        let inRange = opus ? min(320, max(32, kbps)) : min(320, max(48, kbps))
        return min(320, max(opus ? 32 : 48, (inRange + 8) / 16 * 16))
    }
}
