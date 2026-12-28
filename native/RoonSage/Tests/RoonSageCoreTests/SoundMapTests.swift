@testable import RoonSageCore
import XCTest

final class SoundMapTests: XCTestCase {

    /// Four groups, each around a direction of its own.
    private func groups(per: Int, dim: Int = 24) -> [Float] {
        var state: UInt64 = 5
        func noise() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(state >> 40) / Float(1 << 24) - 0.5
        }
        var flat: [Float] = []
        for i in 0..<(4 * per) {
            for c in 0..<dim { flat.append((c == (i % 4) * 5 ? 1 : 0) + noise() * 0.25) }
        }
        return flat
    }

    /// How often a point's closest neighbour on the map is from its own group.
    private func purity(_ pts: [PCAProjector.Point]) -> Double {
        var same = 0
        for i in pts.indices {
            var best = -1, near = Float.infinity
            for j in pts.indices where j != i {
                let d = pow(pts[i].x - pts[j].x, 2) + pow(pts[i].y - pts[j].y, 2)
                if d < near { near = d; best = j }
            }
            if best % 4 == i % 4 { same += 1 }
        }
        return Double(same) / Double(pts.count)
    }

    func testKeepsMusicThatSoundsAlikeTogether() {
        let pts = SoundMap.project(flat: groups(per: 60), n: 240, dim: 24)
        XCTAssertEqual(pts.count, 240)
        XCTAssertGreaterThan(purity(pts), 0.97)
        XCTAssertTrue(pts.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })
    }

    func testTracksOutsideTheSampleLandInTheirOwnGroup() {
        var o = SoundMap.Options()
        o.landmarks = 120
        let pts = SoundMap.project(flat: groups(per: 150), n: 600, dim: 24, options: o)
        XCTAssertEqual(pts.count, 600)
        XCTAssertGreaterThan(purity(pts), 0.95)
    }

    func testSameLibrarySameMap() {
        let flat = groups(per: 40)
        let a = SoundMap.project(flat: flat, n: 160, dim: 24), b = SoundMap.project(flat: flat, n: 160, dim: 24)
        XCTAssertEqual(a.map(\.x), b.map(\.x))
        XCTAssertEqual(a.map(\.y), b.map(\.y))
    }

    func testTooLittleToPlace() {
        XCTAssertTrue(SoundMap.project(flat: [1, 2, 3, 4], n: 2, dim: 2).isEmpty)
        XCTAssertEqual(SoundMap.project(flat: groups(per: 5), n: 20, dim: 24).count, 20)
    }
}
