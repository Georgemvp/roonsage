@testable import RoonSageCore
import XCTest

final class LogStoreTests: XCTestCase {
    private var dir = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("logtest-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testTestsDoNotWriteIntoTheRealLog() {
        XCTAssertFalse(Log.directory.path.contains("Application Support"), Log.directory.path)
    }

    /// The app and the analyzer share one file; each used to write at its own position, over the other's lines.
    func testTwoWritersKeepEachOthersLines() {
        let a = LogStore(directory: dir), b = LogStore(directory: dir)
        for i in 0..<200 {
            a.append(level: .info, category: .app, message: "a\(i)#", file: "t", line: 1)
            b.append(level: .info, category: .db, message: "b\(i)#", file: "t", line: 1)
        }
        _ = a.fullText()
        let text = b.fullText()
        XCTAssertEqual((0..<200).filter { !text.contains(" a\($0)#") || !text.contains(" b\($0)#") }, [])
    }

    /// When one of them rotates, the other must not throw the rotated file away.
    func testASecondWriterDoesNotRotateAgain() {
        let a = LogStore(directory: dir, maxBytes: 4_000), b = LogStore(directory: dir, maxBytes: 4_000)
        b.append(level: .info, category: .app, message: "eerste#", file: "t", line: 1)
        _ = b.fullText()                                     // b has the first file open
        for i in 0..<40 {                                     // a fills it and rotates once
            a.append(level: .info, category: .app, message: "vulling \(i) " + String(repeating: "x", count: 60), file: "t", line: 1)
        }
        _ = a.fullText()
        b.append(level: .info, category: .app, message: "laatste-in-oud#", file: "t", line: 1)
        b.append(level: .info, category: .app, message: "eerste-in-nieuw#", file: "t", line: 1)
        let text = b.fullText()
        for m in ["eerste#", "laatste-in-oud#", "eerste-in-nieuw#"] { XCTAssertTrue(text.contains(m), m) }
    }
}
