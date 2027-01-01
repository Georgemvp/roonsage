import XCTest
@testable import AnalyzerCore

/// Audit 4, S7: a damaged analyzer.db must not crash-loop an unattended server.
final class Audit4AnalyzerRecoveryTests: XCTestCase {
    private var dir = ""

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "audit4-recovery-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir + "/backups", withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    private func damage(_ path: String) throws {
        try Data(repeating: 0x41, count: 8192).write(to: URL(fileURLWithPath: path))
        for s in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) }
    }

    func testAGoodDatabaseIsLeftAlone() throws {
        let path = dir + "/analyzer.db"
        _ = try FeatureStore(path: path)
        let r = try FeatureStore.openOrRecover(path: path, backupDirectory: dir + "/backups")
        XCTAssertEqual(r.recovery, .none)
    }

    func testADamagedDatabaseIsRestoredFromTheNewestSnapshotAndKeptAside() throws {
        let path = dir + "/analyzer.db"
        let good = try FeatureStore(path: path)
        let snapshot = try XCTUnwrap(try AnalyzerBackup.runIfDue(store: good, directory: dir + "/backups"))
        try damage(path)
        let r = try FeatureStore.openOrRecover(path: path, backupDirectory: dir + "/backups")
        XCTAssertEqual(r.recovery, .restored(from: snapshot))
        XCTAssertEqual(r.store.verifyIntegrity(), "ok")
        let kept = try FileManager.default.contentsOfDirectory(atPath: dir).filter { $0.contains(".damaged-") }
        XCTAssertFalse(kept.isEmpty, "the damaged file is never deleted")
    }

    func testWithoutASnapshotItStartsEmptyInsteadOfCrashing() throws {
        let path = dir + "/analyzer.db"
        try damage(path)
        let r = try FeatureStore.openOrRecover(path: path, backupDirectory: dir + "/backups")
        XCTAssertEqual(r.recovery, .startedEmpty)
        XCTAssertEqual(r.store.fastCount(), 0)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir).contains { $0.contains(".damaged-") })
    }

    func testAFailureThatIsNotDamageIsThrown() throws {
        XCTAssertThrowsError(try FeatureStore.openOrRecover(path: dir + "/no-such-folder/analyzer.db",
                                                            backupDirectory: dir + "/backups"))
    }
}
