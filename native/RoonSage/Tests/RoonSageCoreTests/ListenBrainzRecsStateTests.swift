import XCTest
@testable import RoonSageCore

final class ListenBrainzRecsStateTests: XCTestCase {
    /// One bad answer from ListenBrainz used to empty the table and count as a refresh for a day.
    func testAFailedRefreshKeepsTheRecommendationsAndTheirDate() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DatabaseManager(url: dir.appendingPathComponent("t.db"))
        try await db.replaceListenBrainzRecs([("1", "explore", 1)], cfTotal: 5, cfMatched: 0,
                                             exploreTitle: "Week", exploreTotal: 50, exploreMatched: 1)
        let before = await db.listenBrainzRecState()

        try await db.recordListenBrainzRecError("no answer")

        let after = await db.listenBrainzRecState()
        XCTAssertEqual(after["error"] as? String, "no answer")
        XCTAssertEqual(after["fetched_at"] as? Double, before["fetched_at"] as? Double)
        XCTAssertEqual(after["explore_matched"] as? Int, 1)
        let bonuses = await db.listenBrainzRecBonuses()
        XCTAssertEqual(bonuses.count, 1)
    }

    func testAFailureBeforeTheFirstRefreshIsRecordedToo() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DatabaseManager(url: dir.appendingPathComponent("t.db"))
        try await db.recordListenBrainzRecError("no answer")
        let state = await db.listenBrainzRecState()
        XCTAssertEqual(state["error"] as? String, "no answer")
    }
}
