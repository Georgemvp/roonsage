import AudioAnalysis
import Foundation

/// The service did not answer: no network, rate limited, a server error, or its `ProviderGate` is closed. NOT the same
/// as "the service knows nothing about this track": a row may only be stamped as looked up after a real answer.
public struct LookupUnavailable: Error, Sendable, CustomStringConvertible {
    public let service: String
    public let reason: String
    public var description: String { "\(service) unavailable (\(reason))" }
}

/// The lookups of one enrichment pass. Sits out a short outage and ends the pass on a long one, so that rows the
/// service never answered for stay unstamped and are asked again next time.
final class LookupRun {
    private let service: String
    private let gate: ProviderGate
    private let cancelled: AtomicFlag
    private let attempts: Int
    private let maxUnanswered: Int
    private let pause: @Sendable (TimeInterval) async -> Void
    private var unansweredInARow = 0
    /// True once several lookups in a row got no answer. The pass must stop.
    private(set) var isDown = false

    init(service: String, gate: ProviderGate, cancelled: AtomicFlag, attempts: Int = 3, maxUnanswered: Int = 3,
         pause: (@Sendable (TimeInterval) async -> Void)? = nil) {
        self.service = service
        self.gate = gate
        self.cancelled = cancelled
        self.attempts = max(1, attempts)
        self.maxUnanswered = max(1, maxUnanswered)
        self.pause = pause ?? { seconds in
            // In short steps: a cancel must not wait for a five-minute cooldown.
            let end = Date().addingTimeInterval(seconds)
            while Date() < end, !cancelled.get(), !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// The answer, or nil when the service gave none. On nil the caller leaves the row alone.
    func ask<T: Sendable>(_ lookup: @Sendable () async throws -> T) async -> T? {
        var lastError: any Error = LookupUnavailable(service: service, reason: "no attempt")
        for attempt in 1...attempts {
            guard !isDown, !cancelled.get(), !Task.isCancelled else { return nil }
            do {
                let answer = try await lookup()
                unansweredInARow = 0
                return answer
            } catch {
                lastError = error
                let isLast = attempt == attempts && unansweredInARow + 1 >= maxUnanswered
                if !isLast { await pause(await secondsUntilOpen()) }
            }
        }
        guard !cancelled.get(), !Task.isCancelled else { return nil }
        unansweredInARow += 1
        if unansweredInARow >= maxUnanswered {
            isDown = true
            AnalyzerIssues.shared.record("lookup", "\(lastError); pass stopped, the remaining tracks are retried later")
        }
        return nil
    }

    private func secondsUntilOpen() async -> TimeInterval {
        let until = await gate.status(for: service).disabledUntil
        return max(2, until?.timeIntervalSinceNow ?? 0)
    }
}
