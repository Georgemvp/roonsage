import XCTest
@testable import RoonSageCore

/// The bug report must say where a mix stopped without carrying a key, a wish or a private path.
final class DiagnosticsExtrasTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("roonsage-diagextras-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        LLMBudget.forgetSpent()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testRunsShowStepDurationAndErrorButNoTracks() {
        let log = RunLogStore(directoryURL: dir.appendingPathComponent("runs"))
        log.write(kind: "runs", record: [
            "run_id": "r1", "outcome": "error", "error": "Could not read /Users/someone/secret/file.db", "duration_s": 12.5,
            "schedule_id": NSNull(), "title": "My private wish", "tracks": [["artist": "A", "title": "T"]],
            "stages": [["stage": "fetch", "took_s": 1.0], ["stage": "ask_ai", "took_s": 11.5]],
        ])
        let rows = DiagnosticsExtras.recentRuns(log.read(kind: "runs", limit: 5))
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0]["last_stage"] as? String, "ask_ai")
        XCTAssertEqual(rows[0]["duration_s"] as? Double, 12.5)
        XCTAssertEqual(rows[0]["kind"] as? String, "manual")
        XCTAssertEqual(rows[0]["tracks"] as? Int, 1, "only a count of tracks, never their names")
        let error = rows[0]["error"] as? String ?? ""
        XCTAssertFalse(error.contains("someone"), "a user name in a path is redacted: \(error)")
        let text = String(decoding: (try? JSONSerialization.data(withJSONObject: rows)) ?? Data(), as: UTF8.self)
        XCTAssertFalse(text.contains("\"artist\""))
    }

    func testOnlyTheLastFiveRunsAreKept() {
        let records: [[String: Any]] = (0..<9).map { ["run_id": "r\($0)", "outcome": "ok"] }
        XCTAssertEqual(DiagnosticsExtras.recentRuns(records).count, 5)
    }

    func testAIStateCarriesNoKey() {
        let log = RunLogStore(directoryURL: dir.appendingPathComponent("runs"))
        let llm = LLMConfig(provider: .openai, baseURL: "https://example.invalid", model: "", apiKey: "sk-SECRET-VALUE-123456")
        let state = DiagnosticsExtras.aiState(
            llm: llm, features: [.host: LLMFeatureSetting(enabled: false)], runLog: log, now: Date())
        let text = String(decoding: (try? JSONSerialization.data(withJSONObject: state)) ?? Data(), as: UTF8.self)
        XCTAssertFalse(text.contains("SECRET"))
        XCTAssertEqual(state["has_key"] as? Bool, true)
        XCTAssertEqual((state["functions_enabled"] as? [String: Bool])?["host"], false)
        XCTAssertEqual((state["functions_enabled"] as? [String: Bool])?["mix"], true)
    }

    func testWarningsKeepOnlyWarningsAndErrorsAndRedactThem() throws {
        let file = dir.appendingPathComponent("roonsage.log")
        let lines = [
            "2027-01-01 10:00:00.000 [INFO] [audio] all fine",
            "2027-01-01 10:00:01.000 [WARN] [network] token=abc123def456ghi789 rejected",
            "2027-01-01 10:00:02.000 [ERROR] [db] open failed at /Users/someone/Library/x",
        ]
        try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let out = DiagnosticsExtras.recentWarnings(logFile: file)
        XCTAssertEqual(out.count, 2)
        XCTAssertFalse(out.joined().contains("abc123def456ghi789"))
        XCTAssertFalse(out.joined().contains("someone"))
    }

    func testMissingLogGivesEmptyList() {
        XCTAssertEqual(DiagnosticsExtras.recentWarnings(logFile: dir.appendingPathComponent("nope.log")), [])
    }

    func testMixProgressRecentHasNoRunKey() {
        let progress = MixProgress()
        let key = "abcdefghijklmnop1234"
        progress.start(key)
        progress.record(key, event: "error", payload: ["message": "boom"])
        let rows = progress.recent()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0]["state"] as? String, "failed")
        XCTAssertFalse(String(describing: rows).contains(key))
    }
}
