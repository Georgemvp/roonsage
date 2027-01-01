import AudioAnalysis
import Foundation

/// What the bug report adds about mixes, the AI and the log, so a report says where a run stopped.
/// `GET /api/diagnostics/bundle` merges `DiagnosticsExtras.fields()` into its answer.
///
/// Privacy: no API key, no address, no wish text. The playlist title of a run is the only free text that could
/// echo a wish, so it is sent as `title` and the page adds it to the report only when the user ticks the box.
/// Error texts and log lines go through `ShareRedactor` first.
enum DiagnosticsExtras {
    static let runLimit = 5
    static let warningLimit = 20
    /// Only the end of the log is read: it can be several megabytes.
    static let logTailBytes = 128 * 1024
    static let lineLimit = 300

    /// The fields to merge into the bundle. Every part is left out when it cannot be read, never an error.
    static func fields(runLog: RunLogStore = .shared, logFile: URL = LogStore.shared.currentFileURL,
                       llm: LLMConfig = LLMConfigStore.load(),
                       features: [LLMFeature: LLMFeatureSetting] = LLMConfigStore.loadFeatureSettings(),
                       now: Date = Date()) -> [String: Any] {
        [
            "recent_runs": recentRuns(runLog.read(kind: "runs", limit: runLimit)),
            "mix_progress": MixProgress.shared.recent(limit: runLimit).map(redactedRow),
            "ai_state": aiState(llm: llm, features: features, runLog: runLog, now: now),
            "recent_warnings": recentWarnings(logFile: logFile),
            "utc_offset_hours": Double(TimeZone.current.secondsFromGMT(for: now)) / 3600,
        ]
    }

    /// Step, duration, outcome and error per run. The stage list is cut down to names and seconds.
    static func recentRuns(_ records: [[String: Any]]) -> [[String: Any]] {
        records.prefix(runLimit).map { rec in
            var row: [String: Any] = [
                "at": rec["at"] as? String ?? "",
                "outcome": rec["outcome"] as? String ?? "unknown",
                "duration_s": (rec["duration_s"] as? NSNumber)?.doubleValue ?? 0,
                "kind": (rec["schedule_id"] is NSNull || rec["schedule_id"] == nil) ? "manual" : "scheduled",
                "test": rec["test"] as? Bool ?? false,
                "ai": rec["ai"] as? Bool ?? false,
                "tracks": (rec["tracks"] as? [Any])?.count ?? 0,
            ]
            if let runID = rec["run_id"] as? String { row["run_id"] = runID }
            if let error = rec["error"] as? String { row["error"] = clip(ShareRedactor.redact(error)) }
            if let title = rec["title"] as? String, !title.isEmpty { row["title"] = clip(ShareRedactor.redact(title)) }
            let stages = (rec["stages"] as? [[String: Any]]) ?? []
            row["stages"] = stages.suffix(12).map { stage -> [String: Any] in
                ["stage": stage["stage"] as? String ?? "", "took_s": (stage["took_s"] as? NSNumber)?.doubleValue ?? 0]
            }
            // The last stage that finished is where a failed run stopped.
            if row["outcome"] as? String != "ok", let last = stages.last?["stage"] as? String { row["last_stage"] = last }
            return row
        }
    }

    /// Provider, model and switches, never a key. `usable` is the same question the settings page asks.
    static func aiState(llm: LLMConfig, features: [LLMFeature: LLMFeatureSetting], runLog: RunLogStore,
                        now: Date) -> [String: Any] {
        var enabled: [String: Bool] = [:]
        for feature in LLMFeature.allCases { enabled[feature.rawValue] = features[feature]?.enabled ?? true }
        let limit = LLMBudget.monthlyLimit
        return [
            "provider": llm.provider.rawValue,
            "model": llm.effectiveModel,
            "has_key": !llm.apiKey.isEmpty,
            "functions_enabled": enabled,
            "budget_limit_usd": limit,
            "budget_spent_usd": (LLMBudget.spentThisMonth(runLog: runLog, now: now) * 100).rounded() / 100,
            "budget_exhausted": LLMBudget.isExhausted(limit: limit, runLog: runLog, now: now),
        ]
    }

    /// The last warnings and errors of the log, redacted, oldest first.
    static func recentWarnings(logFile: URL, limit: Int = warningLimit) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: logFile) else { return [] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return [] }
        let start = size > UInt64(logTailBytes) ? size - UInt64(logTailBytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return [] }
        return warnings(in: String(decoding: data, as: UTF8.self), limit: limit)
    }

    static func warnings(in text: String, limit: Int) -> [String] {
        let hits = text.split(separator: "\n", omittingEmptySubsequences: true)
            .filter { $0.contains("[WARN") || $0.contains("[ERROR") }
            .suffix(limit)
        return hits.map { clip(ShareRedactor.redact(String($0))) }
    }

    private static func redactedRow(_ row: [String: Any]) -> [String: Any] {
        var out = row
        if let message = row["message"] as? String { out["message"] = clip(ShareRedactor.redact(message)) }
        return out
    }

    private static func clip(_ text: String) -> String {
        text.count > lineLimit ? String(text.prefix(lineLimit)) + "…" : text
    }
}
