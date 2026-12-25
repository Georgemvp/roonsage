import Foundation

/// Append-only JSONL run logs for playlist generation, refreshes, feedback, votes, Roon plays.
/// Port of `mediasage-roon/backend/runlog.py`.
/// Files live in `~/Library/Application Support/RoonSage/logs/runs/` (or custom dir for tests).
public final class RunLogStore: Sendable {

    public static let shared = RunLogStore()
    public static let maxBytes: UInt64 = 20 * 1024 * 1024
    public static let keepFiles = 4

    public let directoryURL: URL
    private let lock = NSLock()

    public init(directoryURL: URL? = nil) {
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.directoryURL = appSupport.appendingPathComponent("RoonSage/logs/runs", isDirectory: true)
        }
    }

    public func write(kind: String, record: [String: Any]) {
        var full = record
        if full["at"] == nil {
            full["at"] = ISO8601DateFormatter().string(from: Date())
        }
        guard let data = try? JSONSerialization.data(withJSONObject: full, options: []),
              var line = String(data: data, encoding: .utf8) else { return }
        line.append("\n")
        let lineData = Data(line.utf8)

        lock.lock()
        defer { lock.unlock() }
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let fileURL = directoryURL.appendingPathComponent("\(kind).jsonl")
            rotateIfNeeded(fileURL, kind: kind)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let handle = try FileHandle(forWritingTo: fileURL)
                try handle.seekToEnd()
                try handle.write(contentsOf: lineData)
                try handle.close()
            } else {
                try lineData.write(to: fileURL, options: .atomic)
            }
        } catch {
            // Never break a playlist run because logging failed
        }
    }

    public func read(
        kind: String,
        limit: Int = 50,
        scheduleID: String? = nil,
        runID: String? = nil
    ) -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        let files = [directoryURL.appendingPathComponent("\(kind).jsonl")] +
            (1...Self.keepFiles).map { directoryURL.appendingPathComponent("\(kind).\($0).jsonl") }
        var out: [[String: Any]] = []
        for url in files {
            guard FileManager.default.fileExists(atPath: url.path),
                  let content = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let lines = content.split(separator: "\n", omittingEmptySubsequences: true)
            for raw in lines.reversed() {
                guard let data = raw.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                if let scheduleID, obj["schedule_id"] as? String != scheduleID { continue }
                if let runID, obj["run_id"] as? String != runID { continue }
                out.append(obj)
                if out.count >= limit { return out }
            }
        }
        return out
    }

    public func recentTracks(hours: Double = 36, now: Date = Date()) -> [VarietyEngine.RecentTrackRef] {
        let cutoff = now.addingTimeInterval(-hours * 3600)
        let iso = ISO8601DateFormatter()
        let runs = read(kind: "runs", limit: 1000)
        var out: [VarietyEngine.RecentTrackRef] = []
        for rec in runs {
            guard let atStr = rec["at"] as? String,
                  let at = iso.date(from: atStr) ?? Self.parseFlexibleISO(atStr) else { continue }
            if at < cutoff { break }
            if (rec["test"] as? Bool) == true { continue }
            guard (rec["outcome"] as? String) == "ok" else { continue }
            let runID = rec["run_id"] as? String ?? ""
            let schedID = rec["schedule_id"] as? String
            let hoursAgo = now.timeIntervalSince(at) / 3600.0
            for t in (rec["tracks"] as? [[String: Any]]) ?? [] {
                let tid = (t["rating_key"] as? String) ?? (t["track_id"] as? String) ?? ""
                guard !tid.isEmpty else { continue }
                out.append(VarietyEngine.RecentTrackRef(
                    trackID: tid,
                    artist: t["artist"] as? String ?? "",
                    title: t["title"] as? String ?? "",
                    runID: runID,
                    scheduleID: schedID,
                    hoursAgo: hoursAgo
                ))
            }
        }
        return out
    }

    private func rotateIfNeeded(_ fileURL: URL, kind: String) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attrs[.size] as? UInt64,
              size >= Self.maxBytes else { return }
        for i in stride(from: Self.keepFiles - 1, through: 1, by: -1) {
            let older = directoryURL.appendingPathComponent("\(kind).\(i).jsonl")
            let next = directoryURL.appendingPathComponent("\(kind).\(i + 1).jsonl")
            if FileManager.default.fileExists(atPath: older.path) {
                try? FileManager.default.removeItem(at: next)
                try? FileManager.default.moveItem(at: older, to: next)
            }
        }
        let rotated = directoryURL.appendingPathComponent("\(kind).1.jsonl")
        try? FileManager.default.removeItem(at: rotated)
        try? FileManager.default.moveItem(at: fileURL, to: rotated)
    }

    private static func parseFlexibleISO(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: text)
    }
}
