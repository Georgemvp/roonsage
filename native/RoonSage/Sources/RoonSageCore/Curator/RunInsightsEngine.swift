import Foundation

/// Statistical run-log insights engine (two-proportion z-test, `|z| >= 2.0`, `MIN_N = 20`).
/// Port of `mediasage-roon/backend/run_insights.py`.
public enum RunInsightsEngine {

    public static let minSampleN = 20

    public struct RateBucket: Sendable, Codable {
        public let n: Int
        public let skipped: Int
        public let rate: Double?
        public let enough: Bool
    }

    public struct Finding: Sendable, Codable, Equatable {
        public let dimension: String
        public let group: String
        public let skipRate: Double
        public let others: Double
        public let n: Int
        public let z: Double
        public let text: String

        enum CodingKeys: String, CodingKey {
            case dimension, group, others, n, z, text
            case skipRate = "skip_rate"
        }
    }

    private static let groupText: [String: [String: String]] = [
        "position": [
            "start": "Het begin van een playlist",
            "middle": "Het midden van een playlist",
            "end": "Het einde van een playlist",
        ],
        "energy": [
            "low": "Rustige nummers",
            "mid": "Nummers met gemiddelde energie",
            "high": "Energieke nummers",
            "very high": "De meest energieke nummers",
        ],
        "tempo": [
            "<85": "Langzame nummers (onder 85 bpm)",
            "85-110": "Nummers van 85 tot 110 bpm",
            "110-130": "Nummers van 110 tot 130 bpm",
            "130+": "Snelle nummers (boven 130 bpm)",
        ],
        "arc": [
            "build": "Playlists die opbouwen",
            "peak": "Playlists die naar een piek gaan",
            "high": "Playlists met veel energie",
            "steady": "Gelijkmatige playlists",
            "wind_down": "Playlists die afbouwen",
            "none": "Playlists zonder energieboog",
        ],
        "shape": ["wave": "Golvende energie", "smooth": "Vloeiende energie"],
        "listenbrainz": [
            "recommended": "Aanraders van ListenBrainz",
            "other": "Nummers zonder ListenBrainz-aanrader",
        ],
        "taste": [
            "far": "Nummers verder van je smaak",
            "near": "Nummers dicht bij je smaak",
            "closest": "Nummers die het best bij je smaak passen",
        ],
        "familiar": [
            "heard": "Nummers die je al kende",
            "artist": "Nieuwe nummers van bekende artiesten",
            "new": "Nummers van nieuwe artiesten",
        ],
    ]

    public static func findingText(dimension: String, group: String, skipRate: Double, others: Double, n: Int) -> String {
        let name: String
        if dimension == "moment" {
            name = (group == "none") ? "Playlists zonder dagdeel" : "Playlists voor de \(group)"
        } else {
            name = groupText[dimension]?[group] ?? group.capitalized
        }
        let cmp = skipRate > others ? "vaker" : "minder vaak"
        return "\(name) sla je \(cmp) over: \(Int((skipRate * 100).rounded()))% tegen " +
               "\(Int((others * 100).rounded()))% bij de rest (\(n) nummers)."
    }

    public static func computeFindings(skips: [String: [String: RateBucket]]) -> [Finding] {
        var out: [Finding] = []
        for (dim, rows) in skips where dim != "schedule" {
            let totalN = rows.values.reduce(0) { $0 + $1.n }
            let totalS = rows.values.reduce(0) { $0 + $1.skipped }
            for (name, r) in rows where r.enough && name != "unknown" {
                let restN = totalN - r.n
                let restS = totalS - r.skipped
                guard restN >= minSampleN, totalN > 0 else { continue }
                let p1 = Double(r.skipped) / Double(r.n)
                let p2 = Double(restS) / Double(restN)
                let pooled = Double(totalS) / Double(totalN)
                guard pooled > 0, pooled < 1 else { continue }
                let se = (pooled * (1.0 - pooled) * (1.0 / Double(r.n) + 1.0 / Double(restN))).squareRoot()
                guard se > 0 else { continue }
                let z = (p1 - p2) / se
                if abs(z) >= 2.0 {
                    let sr = (p1 * 1000.0).rounded() / 1000.0
                    let oth = (p2 * 1000.0).rounded() / 1000.0
                    out.append(Finding(
                        dimension: dim, group: name, skipRate: sr, others: oth, n: r.n,
                        z: (z * 10.0).rounded() / 10.0,
                        text: findingText(dimension: dim, group: name, skipRate: sr, others: oth, n: r.n)
                    ))
                }
            }
        }
        return out.sorted { abs($0.z) > abs($1.z) }
    }

    public static func analyse(store: RunLogStore = .shared, days: Int = 30) -> [String: Any] {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        let iso = ISO8601DateFormatter()
        func parseDate(_ s: String?) -> Date? {
            guard let s else { return nil }
            if let d = iso.date(from: s) { return d }
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.date(from: s)
        }
        func filterDays(_ kind: String, limit: Int = 1000) -> [[String: Any]] {
            store.read(kind: kind, limit: limit).filter {
                guard (parseDate($0["at"] as? String) ?? .distantFuture) >= cutoff else { return false }
                return ($0["test"] as? Bool) != true
            }
        }

        let runs = filterDays("runs")
        let refreshes = filterDays("refreshes")
        let feedback = filterDays("feedback")
        let votes = filterDays("votes")

        var byRun: [String: [String: Any]] = [:]
        for r in runs {
            if let rid = r["run_id"] as? String { byRun[rid] = r }
        }

        var dims: [String: [String: (heard: Int, skipped: Int)]] = [:]
        func bump(_ dim: String, _ key: String, skipped: Bool) {
            var c = dims[dim]?[key] ?? (0, 0)
            if skipped { c.skipped += 1 } else { c.heard += 1 }
            dims[dim, default: [:]][key] = c
        }

        var joined = 0
        for fb in feedback {
            guard let rid = fb["run_id"] as? String,
                  let run = byRun[rid],
                  (fb["in_order"] as? Bool ?? true) else { continue }
            joined += 1
            // Lines taken over from MediaSage have bare Plex numbers, new ones library ids.
            let heard = Set(((fb["heard_keys"] as? [String]) ?? []).map(TrackKey.internalID))
            let skipped = Set(((fb["skipped_keys"] as? [String]) ?? []).map(TrackKey.internalID))
            let tracks = (run["tracks"] as? [[String: Any]]) ?? []
            let stages = (run["stages"] as? [[String: Any]]) ?? []
            let flow = stages.first { ($0["stage"] as? String) == "flow" } ?? [:]
            let ctx = stages.first { ($0["stage"] as? String) == "context" } ?? [:]
            let arc = (flow["arc"] as? String) ?? (ctx["arc"] as? String) ?? "none"
            let shape = flow["shape"] as? String
            let moment = (ctx["daypart"] as? String) ?? ((run["request"] as? [String: Any])?["moment_daypart"] as? String) ?? "none"
            let sched = (run["schedule"] as? String) ?? "?"

            for (i, t) in tracks.enumerated() {
                let key = TrackKey.internalID((t["rating_key"] as? String) ?? (t["track_id"] as? String) ?? "")
                guard heard.contains(key) || skipped.contains(key) else { continue }
                let isSkip = skipped.contains(key)
                let third = ["start", "middle", "end"][min(2, (3 * i) / max(1, tracks.count))]
                bump("position", third, skipped: isSkip)
                bump("energy", bucket(t["energy"] as? Double, edges: [0.35, 0.55, 0.75], labels: ["low", "mid", "high", "very high"]), skipped: isSkip)
                bump("tempo", bucket(t["bpm"] as? Double, edges: [85, 110, 130], labels: ["<85", "85-110", "110-130", "130+"]), skipped: isSkip)
                bump("arc", arc, skipped: isSkip)
                bump("moment", moment, skipped: isSkip)
                bump("schedule", sched, skipped: isSkip)
                if let shape { bump("shape", shape, skipped: isSkip) }
                bump("listenbrainz", ((t["lb"] as? Bool) == true) ? "recommended" : "other", skipped: isSkip)
                if let taste = t["taste"] as? Double {
                    bump("taste", bucket(taste, edges: [0.7, 0.9, 2.0], labels: ["far", "near", "closest"]), skipped: isSkip)
                }
                if let group = t["group"] as? String {
                    bump("familiar", group, skipped: isSkip)
                }
            }
        }

        var skipRates: [String: [String: RateBucket]] = [:]
        var skipRatesJSON: [String: [String: [String: Any]]] = [:]
        for (dim, groupMap) in dims {
            for (k, c) in groupMap {
                let total = c.heard + c.skipped
                let rate = total > 0 ? ((Double(c.skipped) / Double(total)) * 1000.0).rounded() / 1000.0 : nil
                let rb = RateBucket(n: total, skipped: c.skipped, rate: rate, enough: total >= minSampleN)
                skipRates[dim, default: [:]][k] = rb
                skipRatesJSON[dim, default: [:]][k] = [
                    "n": rb.n, "skipped": rb.skipped, "rate": rb.rate ?? NSNull(), "enough": rb.enough,
                ]
            }
        }

        let found = computeFindings(skips: skipRates)
        var voteCounts: [String: Int] = [:]
        for v in votes {
            let kind = v["vote"] as? String ?? "unknown"
            voteCounts[kind, default: 0] += 1
        }

        return [
            "days": days,
            "runs": runs.count,
            "refreshes": refreshes.count,
            "feedback": feedback.count,
            "feedback_joined": joined,
            "votes": voteCounts,
            "skips": skipRatesJSON,
            "findings": found.map { f in
                [
                    "dimension": f.dimension, "group": f.group, "skip_rate": f.skipRate,
                    "others": f.others, "n": f.n, "z": f.z, "text": f.text,
                ] as [String: Any]
            },
            "slow_refreshes": refreshes.compactMap { r -> [String: Any]? in
                guard let dur = r["duration_s"] as? Double, dur > 300 else { return nil }
                return ["at": r["at"] ?? "", "schedule": r["schedule"] ?? "", "s": dur]
            },
        ]
    }

    /// Heard and skipped per kind of track (heard / artist / new), over the scheduled mixes. Feeds the shares.
    public static func groupOutcomes(store: RunLogStore, days: Int = 120) -> [String: ListenerBalance.OutcomeCount] {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        var groups: [String: [String: String]] = [:]
        for run in store.read(kind: "runs", limit: 1000) {
            guard let id = run["run_id"] as? String, (run["test"] as? Bool) != true else { continue }
            for t in (run["tracks"] as? [[String: Any]]) ?? [] {
                if let key = t["rating_key"] as? String, let g = t["group"] as? String {
                    groups[id, default: [:]][TrackKey.internalID(key)] = g
                }
            }
        }
        var out: [String: ListenerBalance.OutcomeCount] = [:]
        for fb in store.read(kind: "feedback", limit: 1000) {
            guard let id = fb["run_id"] as? String, let of = groups[id],
                  (MixScheduler.parseDate(fb["at"] as? String ?? "") ?? .distantPast) >= cutoff else { continue }
            for k in (fb["heard_keys"] as? [String]) ?? [] { if let g = of[TrackKey.internalID(k)] { out[g, default: .init()].heard += 1 } }
            for k in (fb["skipped_keys"] as? [String]) ?? [] { if let g = of[TrackKey.internalID(k)] { out[g, default: .init()].skipped += 1 } }
        }
        return out
    }

    private static func bucket(_ value: Double?, edges: [Double], labels: [String]) -> String {
        guard let value else { return "unknown" }
        for (edge, label) in zip(edges, labels) where value < edge {
            return label
        }
        return labels.last ?? "unknown"
    }
}
