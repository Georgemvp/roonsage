import XCTest
@testable import RoonSageCore

/// Own devices (home LAN, tailnet) connect without a token; the internet does not.
final class TrustedNetworkTests: XCTestCase {
    private let lan64: [UInt8] = [0x20, 0x01, 0x1c, 0x01, 0x3d, 0xc9, 0x41, 0x00]   // 2001:1c01:3dc9:4100::/64

    private func trusted(_ ip: String) -> Bool {
        TrustedNetwork.isHomeOrTailnet(ip, localIPv6Prefixes: [lan64])
    }

    func testHomeLANIPv4IsTrusted() {
        XCTAssertTrue(trusted("192.168.178.67"))
        XCTAssertTrue(trusted("10.0.0.5"))
        XCTAssertTrue(trusted("172.16.4.2"))
        XCTAssertTrue(trusted("172.31.255.1"))
        XCTAssertTrue(trusted("169.254.10.10"))
    }

    func testTailscaleIsTrusted() {
        XCTAssertTrue(trusted("100.95.125.38"))                       // tailnet IPv4
        XCTAssertTrue(trusted("100.64.0.1"))
        XCTAssertTrue(trusted("100.127.255.254"))
        XCTAssertTrue(trusted("fd7a:115c:a1e0::3901:7d26"))          // tailnet IPv6
    }

    func testIPv6LinkLocalWithScopeAndBracketsIsTrusted() {
        XCTAssertTrue(trusted("fe80::14fc:a2cb:1234:5678%en0"))
        XCTAssertTrue(trusted("[fe80::1]"))
    }

    func testGlobalIPv6OnOwnSegmentIsTrusted() {
        XCTAssertTrue(trusted("2001:1c01:3dc9:4100:461:6eeb:69c2:3d52"))
    }

    func testIPv4MappedIPv6FollowsTheIPv4Rule() {
        XCTAssertTrue(trusted("::ffff:192.168.178.67"))
        XCTAssertFalse(trusted("::ffff:8.8.8.8"))
    }

    func testInternetIsNotTrusted() {
        XCTAssertFalse(trusted("8.8.8.8"))
        XCTAssertFalse(trusted("172.32.0.1"))                         // just outside 172.16/12
        XCTAssertFalse(trusted("100.128.0.1"))                        // just outside 100.64/10
        XCTAssertFalse(trusted("2001:4860:4860::8888"))               // global, other prefix
        XCTAssertFalse(trusted(""))
        XCTAssertFalse(trusted("niet-een-adres"))
    }

    func testSwitchOffRestoresTokenForEverything() {
        let key = "share_trust_home_network"
        let before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        TrustedNetwork.enabled = false
        XCTAssertFalse(TrustedNetwork.isTrusted("192.168.178.67"))
        TrustedNetwork.enabled = true
        XCTAssertTrue(TrustedNetwork.isTrusted("192.168.178.67"))
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertFalse(TrustedNetwork.isTrusted("192.168.178.67"), "off until the owner turns it on")
    }

    func testAnExistingInstallKeepsItsDevicesConnected() throws {
        let name = "trusted-network-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        func stored() -> Bool? { defaults.object(forKey: TrustedNetwork.key) as? Bool }

        // New install: off, and the second start (which looks like an existing install) does not turn it on.
        TrustedNetwork.settleDefault(existingInstall: false, in: defaults)
        XCTAssertEqual(stored(), false)
        TrustedNetwork.settleDefault(existingInstall: true, in: defaults)
        XCTAssertEqual(stored(), false)

        // Existing install that never touched the switch: stays on.
        defaults.removeObject(forKey: TrustedNetwork.key)
        TrustedNetwork.settleDefault(existingInstall: true, in: defaults)
        XCTAssertEqual(stored(), true)
    }
}
