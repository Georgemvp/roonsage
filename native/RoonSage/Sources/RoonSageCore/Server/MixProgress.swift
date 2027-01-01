import Foundation

/// How the mixes that are being made are doing, so a page that lost its connection can ask for the outcome.
/// A phone drops the event stream when it locks or changes network, while the server finishes the mix.
/// Kept in memory only: after a restart a run is unknown, and was not finished either.
final class MixProgress: @unchecked Sendable {
    static let shared = MixProgress()
    private static let kept = 40

    private struct Run {
        var state = "running"
        var step = "fetching"
        var resultID: String?
        var message: String?
    }

    private let lock = NSLock()
    private var runs: [String: Run] = [:]
    private var order: [String] = []

    /// The key is made by the page (`run_key`), so it knows it before the first answer arrives.
    static func validKey(_ raw: Any?) -> String? {
        guard let key = raw as? String, (16...64).contains(key.count),
              key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return key
    }

    func start(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        if runs[key] == nil { order.append(key) }
        runs[key] = Run()
        while order.count > Self.kept { runs[order.removeFirst()] = nil }
    }

    /// Follows the same events that go to the page.
    func record(_ key: String, event: String, payload: [String: Any]) {
        lock.lock()
        defer { lock.unlock() }
        guard var run = runs[key] else { return }
        switch event {
        case "progress":
            if let step = payload["step"] as? String { run.step = step }
        case "complete":
            run.state = "done"
            run.resultID = payload["result_id"] as? String
        case "error":
            run.state = "failed"
            run.message = payload["message"] as? String
        default: return
        }
        runs[key] = run
    }

    func status(_ key: String) -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        guard let run = runs[key] else { return ["state": "unknown"] }
        return [
            "state": run.state, "step": run.step,
            "result_id": run.resultID as Any? ?? NSNull(), "message": run.message as Any? ?? NSNull(),
        ]
    }

    /// The latest runs, newest first, for the bug report: state, step and the error text. The run keys stay out.
    func recent(limit: Int = 5) -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return order.suffix(limit).reversed().compactMap { key in
            guard let run = runs[key] else { return nil }
            var row: [String: Any] = ["state": run.state, "step": run.step]
            if let message = run.message { row["message"] = message }
            return row
        }
    }

    /// How long a mix usually takes here: the middle half of the latest finished runs, in seconds.
    /// A mix without AI takes far less time, so only runs of the same kind as the latest one count.
    static func usualSeconds(_ records: [[String: Any]]) -> (low: Double, high: Double)? {
        let finished = records.filter { $0["outcome"] as? String == "ok" }
        guard let latest = finished.first else { return nil }
        let withAI = latest["ai"] as? Bool ?? true
        let times = finished.filter { ($0["ai"] as? Bool ?? true) == withAI }
            .compactMap { $0["duration_s"] as? Double }.sorted()
        guard times.count >= 3 else { return nil }
        return (times[times.count / 4], times[times.count * 3 / 4])
    }
}
