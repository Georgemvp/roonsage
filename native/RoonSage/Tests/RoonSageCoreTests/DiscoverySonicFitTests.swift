import XCTest
@testable import RoonSageCore

/// How a fragment sounds decides by its place among the others, so that a listener whose cosines are all low still gets
/// an order.
final class DiscoverySonicFitTests: XCTestCase {

    func testRanksRunFromZeroToOne() {
        XCTAssertEqual(DiscoverySonicFit.ranks([0.10, 0.30, 0.20, 0.50, 0.40]).map { $0 ?? -1 }, [0, 0.5, 0.25, 1, 0.75])
    }

    func testLevelOfTheCosinesDoesNotMatter() {
        let a: [Double?] = [0.01, 0.05, 0.02, 0.04, 0.03]
        XCTAssertEqual(DiscoverySonicFit.ranks(a), DiscoverySonicFit.ranks(a.map { $0! + 0.6 }))
    }

    func testMissingFragmentGetsNoRankAndTiesShareOne() {
        let r = DiscoverySonicFit.ranks([nil, 0.1, 0.2, 0.2, 0.3, 0.4])
        XCTAssertNil(r[0])
        XCTAssertEqual(r[2], r[3])
        XCTAssertEqual(r[1], 0)
        XCTAssertEqual(r[5], 1)
    }

    func testTooFewOrAllEqualSaysNothing() {
        XCTAssertEqual(DiscoverySonicFit.ranks([0.1, 0.9]), [nil, nil])
        XCTAssertEqual(DiscoverySonicFit.ranks([Double?](repeating: 0.3, count: 9)), [Double?](repeating: nil, count: 9))
    }
}
