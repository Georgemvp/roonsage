import XCTest
@testable import AudioAnalysis

/// Audit 4, S11: every way to write the cloud-metadata or link-local address is refused.
final class Audit4URLSafetyTests: XCTestCase {
    func testMetadataAddressInAnyNotationIsRefused() {
        for host in ["169.254.169.254", "2852039166", "0xa9fea9fe", "0251.0376.0251.0376", "169.254.43518",
                     "[::ffff:169.254.169.254]", "[::ffff:a9fe:a9fe]", "[0:0:0:0:0:ffff:a9fe:a9fe]", "[::169.254.169.254]",
                     "[64:ff9b::a9fe:a9fe]", "[fe80::1]", "[fe80:0:0:0::1]", "[fd00:ec2::254]", "[::]", "0.0.0.0", "0"] {
            XCTAssertNil(URLSafety.validateOutboundURL("http://\(host)/latest/meta-data/", allowPrivateLAN: true), host)
        }
    }

    func testOrdinaryAddressesAndNamesStillWork() {
        for host in ["192.168.1.5:8008", "10.0.0.2", "localhost:11434", "127.0.0.1:11434", "[::1]:11434", "example.com",
                     "100.101.102.103", "my-nas.local", "[fd7a:115c:a1e0::1]", "[2606:4700::1111]", "8.8.8.8"] {
            XCTAssertNotNil(URLSafety.validateOutboundURL("http://\(host)/x", allowPrivateLAN: true), host)
        }
    }

    func testLoopbackInOtherNotationsIsPrivateWhenLANIsNotAllowed() {
        for host in ["2130706433", "127.1", "0x7f.1", "[::ffff:7f00:1]", "[::1]", "10.1.2.3", "[fc00::1]"] {
            XCTAssertNil(URLSafety.validateOutboundURL("http://\(host)/", allowPrivateLAN: false), host)
        }
        XCTAssertNotNil(URLSafety.validateOutboundURL("https://api.openai.com/v1", allowPrivateLAN: false))
    }
}

@testable import AnalyzerCore

final class Audit4TranscodeTests: XCTestCase {
    func testBitratesAreClampedBeforeTheCacheKey() {
        XCTAssertEqual(TranscodeLimits.clampedKbps(1, opus: true), 32)
        XCTAssertEqual(TranscodeLimits.clampedKbps(1, opus: false), 48)
        XCTAssertEqual(TranscodeLimits.clampedKbps(99_999, opus: false), 320)
        XCTAssertEqual(TranscodeLimits.clampedKbps(128, opus: true), 128)
        XCTAssertEqual([64, 96, 128, 192, 256, 320].map { TranscodeLimits.clampedKbps($0, opus: false) }, [64, 96, 128, 192, 256, 320],
                       "the values the apps use stay as they are")
        // Every number a script may try lands on one of a few cache files.
        let files = Set((0...1000).map { TranscodeLimits.clampedKbps($0, opus: true) })
        XCTAssertLessThanOrEqual(files.count, 19)
    }
}

@testable import RoonSageCore

final class Audit4BridgeTests: XCTestCase {
    func testDockerBridgeRangeIsRecognised() {
        XCTAssertTrue(TrustedNetwork.isDockerBridgeAddress("172.17.0.1"))
        XCTAssertTrue(TrustedNetwork.isDockerBridgeAddress("172.31.0.1"))
        XCTAssertFalse(TrustedNetwork.isDockerBridgeAddress("172.32.0.1"))
        XCTAssertFalse(TrustedNetwork.isDockerBridgeAddress("192.168.1.2"))
        XCTAssertFalse(TrustedNetwork.isDockerBridgeAddress("fe80::1"))
    }
}
