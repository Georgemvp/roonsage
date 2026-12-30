@testable import RoonSageCore
import XCTest

/// Backup retention and the housekeeping boundaries. The retention rule is where
/// this class of code goes wrong — "delete the old ones" that deletes the newest,
/// or that eats a neighbouring file — so it is pure and asserted directly.
final class MaintenanceTests: XCTestCase {

    // MARK: - Backup filenames

    func testBackupFilenamesSortChronologicallyAsStrings() {
        let early = DatabaseManager.backupFilename(at: Date(timeIntervalSince1970: 1_700_000_000))
        let late = DatabaseManager.backupFilename(at: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertLessThan(early, late, "de retentie leunt op lexicografische volgorde")
        XCTAssertTrue(late.hasPrefix("library-"))
        XCTAssertTrue(late.hasSuffix(".db"))
    }

    func testBackupDirectorySitsNextToTheDatabase() {
        let db = URL(fileURLWithPath: "/data/RoonSage/library.db")
        XCTAssertEqual(DatabaseManager.backupDirectory(for: db).path, "/data/RoonSage/backups")
    }

    // MARK: - Retention

    private let names = [
        "library-20260801-030000.db",
        "library-20260802-030000.db",
        "library-20260803-030000.db",
        "library-20260804-030000.db",
        "library-20260805-030000.db",
    ]

    func testPruneKeepsTheNewestN() {
        let doomed = DatabaseManager.prunableBackups(names, keep: 2)
        XCTAssertEqual(doomed, [
            "library-20260801-030000.db",
            "library-20260802-030000.db",
            "library-20260803-030000.db",
        ])
        XCTAssertFalse(doomed.contains("library-20260805-030000.db"),
                       "de nieuwste back-up mag NOOIT weg")
    }

    func testPruneIsANoOpWhenThereAreFewerThanKeep() {
        XCTAssertEqual(DatabaseManager.prunableBackups(names, keep: 5), [])
        XCTAssertEqual(DatabaseManager.prunableBackups(names, keep: 10), [])
        XCTAssertEqual(DatabaseManager.prunableBackups([], keep: 3), [])
    }

    /// The directory sits next to `library.db`; anything that is not one of our
    /// own backups must be left strictly alone.
    func testPruneNeverTouchesForeignFiles() {
        let mixed = names + [
            "library.db",                    // the live database
            "library.db-wal",
            "aantekeningen.txt",
            "library-oud.db.bak",
        ]
        let doomed = DatabaseManager.prunableBackups(mixed, keep: 1)
        XCTAssertFalse(doomed.contains("library.db"), "de LIVE database mag nooit in de lijst staan")
        XCTAssertFalse(doomed.contains("library.db-wal"))
        XCTAssertFalse(doomed.contains("aantekeningen.txt"))
        XCTAssertFalse(doomed.contains("library-oud.db.bak"))
        XCTAssertEqual(doomed.count, 4, "alleen onze eigen back-ups, min de nieuwste")
    }

    func testKeepZeroPrunesEverythingOfOurs() {
        XCTAssertEqual(DatabaseManager.prunableBackups(names, keep: 0).count, names.count)
    }

    func testNegativeKeepIsRefusedRatherThanInterpreted() {
        XCTAssertEqual(DatabaseManager.prunableBackups(names, keep: -1), [],
                       "een onzinnige retentie mag niet alles wissen")
    }

    // MARK: - Scheduled library sync guards

    /// The Roon Browse API is single-session, so two walks at once fight each
    /// other. A manual sync must always win; the scheduled one steps aside.
    func testScheduledSyncStepsAsideForAManualOne() {
        XCTAssertEqual(
            RoonClient.shouldRunScheduledSync(isSyncing: true, isConnected: true), .skipBusy)
    }

    /// No Core attached is "try again later", not a failure — the connect loop is
    /// already retrying and a red task would be noise.
    func testScheduledSyncWaitsWhenTheCoreIsAbsent() {
        XCTAssertEqual(
            RoonClient.shouldRunScheduledSync(isSyncing: false, isConnected: false), .waitForCore)
    }

    func testScheduledSyncRunsWhenIdleAndConnected() {
        XCTAssertEqual(
            RoonClient.shouldRunScheduledSync(isSyncing: false, isConnected: true), .run)
    }

    /// Busy beats disconnected: if a walk is somehow in flight we never start a
    /// second one, whatever the connection says.
    func testBusyTakesPrecedenceOverDisconnected() {
        XCTAssertEqual(
            RoonClient.shouldRunScheduledSync(isSyncing: true, isConnected: false), .skipBusy)
    }

    // MARK: - Live DatabaseManager execution (VACUUM / VACUUM INTO)

    func testRunBackupCreatesValidDatabase() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("roonsage-backup-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("library.db")
        let db = try DatabaseManager(url: dbURL)
        let backupURL = try await db.runBackup(databaseURL: dbURL, keep: 3)

        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))
        // Verify the backed up DB opens and passes integrity check
        let backupDB = try DatabaseManager(url: backupURL)
        let count = try await backupDB.trackCount()
        XCTAssertEqual(count, 0)
    }

    func testRunBackupKeepsTwoByDefault() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("roonsage-backup-keep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("library.db")
        let db = try DatabaseManager(url: dbURL)
        let day: TimeInterval = 24 * 60 * 60
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var written: [String] = []
        for i in 0..<4 {
            let url = try await db.runBackup(databaseURL: dbURL, now: start.addingTimeInterval(Double(i) * day))
            written.append(url.lastPathComponent)
        }

        let left = try FileManager.default
            .contentsOfDirectory(atPath: DatabaseManager.backupDirectory(for: dbURL).path)
            .filter { $0.hasPrefix("library-") && $0.hasSuffix(".db") }
            .sorted()
        XCTAssertEqual(left, Array(written.suffix(2)).sorted(),
                       "only the two newest backups survive with the default retention")
    }

    // MARK: - Restore after corruption

    private func temporaryFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("roonsage-restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func writeLibraryWithOneListen(at url: URL, backupAt dates: [Date]) async throws {
        let db = try DatabaseManager(url: url)
        try await db.logListen(title: "So What", artist: "Miles Davis", album: "Kind of Blue", zoneID: "z", zoneName: "Zone")
        for date in dates { try await db.runBackup(databaseURL: url, now: date) }
        try db.pool.close()
    }

    private func damage(_ url: URL) throws {
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        try Data(repeating: 0x58, count: 8192).write(to: url)
    }

    private let day1 = Date(timeIntervalSince1970: 1_800_000_000)
    private let day2 = Date(timeIntervalSince1970: 1_800_086_400)

    func testCorruptLibraryComesBackFromTheBackup() async throws {
        let url = try temporaryFolder().appendingPathComponent("library.db")
        try await writeLibraryWithOneListen(at: url, backupAt: [day1])
        try damage(url)

        let db = try XCTUnwrap(DatabaseManager.open(url: url))
        let listens = try await db.totalListens()
        XCTAssertEqual(listens, 1, "the listening history exists nowhere else")
        XCTAssertEqual(DatabaseManager.quarantinedDatabases(for: url).count, 1)
        XCTAssertEqual(DatabaseManager.backups(for: url).count, 1, "restoring must not use up the backup")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + ".restoring"))
    }

    func testRestoreSkipsADamagedAndAnEmptyBackup() async throws {
        let url = try temporaryFolder().appendingPathComponent("library.db")
        try await writeLibraryWithOneListen(at: url, backupAt: [day1, day2])
        try damage(url)
        try damage(DatabaseManager.backups(for: url)[0])
        // SQLite opens a zero-byte file as a valid, empty database.
        let empty = DatabaseManager.backupFilename(at: day2.addingTimeInterval(86_400))
        try Data().write(to: DatabaseManager.backupDirectory(for: url).appendingPathComponent(empty))

        let db = try XCTUnwrap(DatabaseManager.open(url: url))
        let listens = try await db.totalListens()
        XCTAssertEqual(listens, 1)
    }

    func testCorruptLibraryWithoutBackupStartsFresh() async throws {
        let url = try temporaryFolder().appendingPathComponent("library.db")
        try damage(url)
        let db = try XCTUnwrap(DatabaseManager.open(url: url))
        let listens = try await db.totalListens()
        XCTAssertEqual(listens, 0)
    }

    /// Client and server databases share a folder on the mini.
    func testClientDatabaseNeverTakesTheServersBackup() async throws {
        let dir = try temporaryFolder()
        try await writeLibraryWithOneListen(at: dir.appendingPathComponent("library.db"), backupAt: [day1])
        let client = dir.appendingPathComponent("client-library.db")
        try damage(client)

        let db = try XCTUnwrap(DatabaseManager.open(url: client))
        let listens = try await db.totalListens()
        XCTAssertEqual(listens, 0)
    }

    func testFailedBackupLeavesTheOldOnesAndNoPartialFile() async throws {
        let url = try temporaryFolder().appendingPathComponent("library.db")
        try await writeLibraryWithOneListen(at: url, backupAt: [day1])
        let before = DatabaseManager.backups(for: url)

        // A closed pool stands in for any failure while the copy is written.
        let db = try DatabaseManager(url: url)
        try db.pool.close()
        do {
            try await db.runBackup(databaseURL: url, keep: 1, now: day2)
            XCTFail("a failed backup must throw, so the task shows up as failed")
        } catch {}
        let left = try FileManager.default.contentsOfDirectory(atPath: DatabaseManager.backupDirectory(for: url).path)
        XCTAssertEqual(left, before.map(\.lastPathComponent))
    }

    func testBackupDateReadsBackWhatTheFilenameSays() {
        XCTAssertEqual(DatabaseManager.backupDate(fromFilename: DatabaseManager.backupFilename(at: day1)), day1)
        XCTAssertNil(DatabaseManager.backupDate(fromFilename: "library-oud.db"))
        XCTAssertNil(DatabaseManager.backupDate(fromFilename: "library.db"))
    }

    func testRunHousekeepingExecutesVacuumSuccessfully() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("roonsage-housekeeping-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("library.db")
        let db = try DatabaseManager(url: dbURL)
        let report = try await db.runHousekeeping(editorialTTLDays: 30, batchRetentionDays: 180)
        XCTAssertEqual(report.expiredEditorial, 0)
        XCTAssertEqual(report.oldBatches, 0)
        XCTAssertEqual(report.oldBatchItems, 0)
    }
}

