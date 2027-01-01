import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
/// What the AI calls of this server used. Providers only show this on their own website (Mistral's usage API is for
/// Enterprise plans), so every answer is counted here. No prompts or answers are kept, only numbers.
public enum LLMUsage {

    public enum Purpose: String, Sendable, CaseIterable {
        case mix, scheduled, album, discovery, prompt, chat, host, test, other
    }

    /// The token counts in one answer. `input` includes `cached`; `output` includes the thinking of a reasoning model.
    public struct Tokens: Sendable, Equatable {
        public var input = 0
        public var cached = 0
        public var output = 0
    }

    static let logKind = "usage"

    /// Reads the `usage` object of an OpenAI-shaped or Anthropic answer; nil when there is none (Ollama).
    static func tokens(in data: Data) -> Tokens? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let usage = json["usage"] as? [String: Any] else { return nil }
        func int(_ key: String, in d: [String: Any]? = nil) -> Int? { ((d ?? usage)[key] as? NSNumber)?.intValue }
        if let input = int("input_tokens") {
            // Anthropic counts the cached part apart from `input_tokens`.
            let cached = int("cache_read_input_tokens") ?? 0
            return Tokens(input: input + cached + (int("cache_creation_input_tokens") ?? 0), cached: cached, output: int("output_tokens") ?? 0)
        }
        guard let input = int("prompt_tokens") else { return nil }
        let details = usage["prompt_tokens_details"] as? [String: Any]
        let cached = details.flatMap { int("cached_tokens", in: $0) } ?? int("num_cached_tokens") ?? 0
        return Tokens(input: input, cached: min(max(cached, 0), input), output: int("completion_tokens") ?? 0)
    }

    /// The line for the log. `cost` is left out when the price of the model isn't known: 0 would read as free.
    static func record(vendor: String, model: String, purpose: Purpose, tokens: Tokens, limits: [String: String] = [:]) -> [String: Any] {
        var out: [String: Any] = [
            "vendor": vendor, "model": model, "purpose": purpose.rawValue,
            "input": tokens.input, "cached": tokens.cached, "output": tokens.output,
        ]
        if let entry = ModelCatalog.entry(vendor: vendor, model: model) {
            out["cost"] = entry.estimatedCost(promptTokens: tokens.input, completionTokens: tokens.output, cachedTokens: tokens.cached)
        }
        if !limits.isEmpty { out["limits"] = limits }
        return out
    }

    /// What the provider says about the room that is left, straight from its answer.
    static func limits(in response: HTTPURLResponse?) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in response?.allHeaderFields ?? [:] {
            if let key = (key as? String)?.lowercased(), key.contains("ratelimit"), let value = value as? String { out[key] = value }
        }
        return out
    }

    /// Totals per day, model and purpose over the last `days` days, in the time zone of this Mac.
    static func summary(records: [[String: Any]], days: Int, now: Date = Date(), calendar: Calendar = .current) -> [String: Any] {
        struct Key: Hashable { let day, vendor, model, purpose: String }
        struct Sum { var calls = 0, tokens = Tokens(), cost = 0.0, unpriced = 0, estimated = 0 }
        let parser = ISO8601DateFormatter()
        let day = DateFormatter()
        day.calendar = calendar
        day.timeZone = calendar.timeZone
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let start = calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: now)) ?? .distantPast

        var sums: [Key: Sum] = [:]
        var first: Date?
        var limits: (at: Date, values: [String: String])?
        for r in records {
            guard let at = (r["at"] as? String).flatMap(parser.date(from:)) else { continue }
            first = min(first ?? at, at)
            if let l = r["limits"] as? [String: String], at >= (limits?.at ?? .distantPast) { limits = (at, l) }
            guard at >= start else { continue }
            let key = Key(day: day.string(from: at), vendor: r["vendor"] as? String ?? "", model: r["model"] as? String ?? "",
                          purpose: r["purpose"] as? String ?? Purpose.other.rawValue)
            var s = sums[key] ?? Sum()
            s.calls += (r["calls"] as? NSNumber)?.intValue ?? 1
            s.tokens.input += (r["input"] as? NSNumber)?.intValue ?? 0
            s.tokens.cached += (r["cached"] as? NSNumber)?.intValue ?? 0
            s.tokens.output += (r["output"] as? NSNumber)?.intValue ?? 0
            if let cost = (r["cost"] as? NSNumber)?.doubleValue { s.cost += cost } else { s.unpriced += 1 }
            if r["estimated"] as? Bool == true { s.estimated += 1 }
            sums[key] = s
        }
        let rows = sums.sorted { ($0.key.day, $0.key.model, $0.key.purpose) < ($1.key.day, $1.key.model, $1.key.purpose) }.map { k, s in
            [
                "day": k.day, "vendor": k.vendor, "model": k.model, "purpose": k.purpose, "calls": s.calls,
                "input_tokens": s.tokens.input, "cached_tokens": s.tokens.cached, "output_tokens": s.tokens.output,
                "cost": s.cost, "unpriced_calls": s.unpriced, "estimated_calls": s.estimated,
            ] as [String: Any]
        }
        return [
            "days": days, "currency": "USD", "rows": rows,
            "since": first.map(parser.string(from:)) as Any? ?? NSNull(),
            "limits": limits.map { ["at": parser.string(from: $0.at), "values": $0.values] as [String: Any] } as Any? ?? NSNull(),
        ]
    }
}

/// An optional limit on what the AI may cost in one calendar month. Off by default (no limit).
///
/// When the month's cost has reached the limit, mixes are made from the library without the AI and the DJ host
/// keeps to the facts, until the month is over or the limit is raised. The cost is the estimate from the usage log;
/// calls to a model with no known price count as free.
public enum LLMBudget {

    public static let defaultsKey = "llm_monthly_budget"

    /// In US dollars, like the usage log. Zero or less: no limit.
    public static var monthlyLimit: Double {
        get { UserDefaults.standard.double(forKey: defaultsKey) }
        set {
            if newValue > 0 { UserDefaults.standard.set(newValue, forKey: defaultsKey) } else { UserDefaults.standard.removeObject(forKey: defaultsKey) }
        }
    }

    /// The cost of the records that fall in the month of `now`.
    static func spent(records: [[String: Any]], monthOf now: Date = Date(), calendar: Calendar = .current) -> Double {
        let parser = ISO8601DateFormatter()
        var total = 0.0
        for r in records {
            guard let at = (r["at"] as? String).flatMap(parser.date(from:)),
                  calendar.isDate(at, equalTo: now, toGranularity: .month),
                  let cost = (r["cost"] as? NSNumber)?.doubleValue else { continue }
            total += cost
        }
        return total
    }

    private struct Remembered { var key: String; var at: Date; var value: Double }
    nonisolated(unsafe) private static var remembered: Remembered?
    private static let lock = NSLock()

    /// What this month has cost so far. The log is read again at most once a minute: the DJ asks for every track.
    public static func spentThisMonth(runLog: RunLogStore = .shared, now: Date = Date()) -> Double {
        let month = Calendar.current.dateComponents([.year, .month], from: now)
        let key = "\(runLog.directoryURL.path)|\(month.year ?? 0)-\(month.month ?? 0)"
        if let hit = lock.withLock({ remembered }), hit.key == key, now.timeIntervalSince(hit.at) < 60, now >= hit.at {
            return hit.value
        }
        let value = spent(records: runLog.read(kind: LLMUsage.logKind, limit: .max), monthOf: now)
        lock.withLock { remembered = Remembered(key: key, at: now, value: value) }
        return value
    }

    /// Forgets the amount read a moment ago (after the limit changed, or in tests).
    public static func forgetSpent() { lock.withLock { remembered = nil } }

    /// Whether the month's limit is used up. Always false when no limit is set.
    public static func isExhausted(limit: Double = monthlyLimit, runLog: RunLogStore = .shared, now: Date = Date()) -> Bool {
        limit > 0 && spentThisMonth(runLog: runLog, now: now) >= limit
    }
}
