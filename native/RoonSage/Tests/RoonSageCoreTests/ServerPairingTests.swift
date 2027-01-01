import XCTest
@testable import RoonSageCore

final class ServerPairingTests: XCTestCase {
    private let ticket = "ABCDEFGHJKLMNPQRSTUVWXYZ"

    func testAddressForms() {
        XCTAssertEqual(ServerPairing.parseAddress("192.168.1.5"), .init(host: "192.168.1.5", port: nil))
        XCTAssertEqual(ServerPairing.parseAddress(" mac.local:5767 "), .init(host: "mac.local", port: 5767))
        XCTAssertEqual(ServerPairing.parseAddress("http://10.0.0.2:5766/path?x=1"), .init(host: "10.0.0.2", port: 5766))
        XCTAssertEqual(ServerPairing.parseAddress("[fd00::1]:5767"), .init(host: "[fd00::1]", port: 5767))
    }

    func testBadAddressesAreRejected() {
        for bad in ["", "   ", "a b", "host:99999", "host:", "host:abc", "[fd00::1", ".local", "http://"] {
            XCTAssertNil(ServerPairing.parseAddress(bad), bad)
        }
    }

    func testBaseURLUsesFallbackPort() {
        XCTAssertEqual(ServerPairing.Address(host: "a", port: nil).baseURL(fallbackPort: 5767), "http://a:5767")
        XCTAssertEqual(ServerPairing.Address(host: "a", port: 1).baseURL(fallbackPort: 5767), "http://a:1")
    }

    func testPairingLink() {
        let p = ServerPairing.parsePairing("http://192.168.1.5:5766/#pair=\(ticket)")
        XCTAssertEqual(p?.ticket, ticket)
        XCTAssertEqual(p?.address, .init(host: "192.168.1.5", port: 5766))
    }

    func testBareCodeHasNoAddress() {
        let p = ServerPairing.parsePairing("  \(ticket)\n")
        XCTAssertEqual(p?.ticket, ticket)
        XCTAssertNil(p?.address)
    }

    func testTicketStopsAtAmpersandOrSpace() {
        XCTAssertEqual(ServerPairing.parsePairing("http://a/#pair=\(ticket)&x=1")?.ticket, ticket)
        XCTAssertEqual(ServerPairing.parsePairing("http://a/#pair=\(ticket) extra")?.ticket, ticket)
    }

    func testNotAPairing() {
        XCTAssertNil(ServerPairing.parsePairing("192.168.1.5"))
        XCTAssertNil(ServerPairing.parsePairing("mac.local"))
        XCTAssertNil(ServerPairing.parsePairing("http://a/#pair=short"))
        XCTAssertNil(ServerPairing.parsePairing(""))
    }

    func testLinkWithUnreadableAddressIsRefused() {
        // Never fall back to another server than the one in the link.
        XCTAssertNil(ServerPairing.parsePairing("ht tp://bad host/#pair=\(ticket)"))
    }

    func testServerAnswers() {
        func body(_ s: String) -> Data { Data(s.utf8) }
        XCTAssertEqual(ServerPairing.interpret(status: 200, body: body("{\"ok\":true}")), .approved)
        XCTAssertEqual(ServerPairing.interpret(status: 401,
            body: body("{\"error\":\"unauthorized; awaiting approval\",\"pending\":true,\"code\":\"A1B2C3\"}")),
            .waiting(code: "A1B2C3"))
        XCTAssertEqual(ServerPairing.interpret(status: 401,
            body: body("{\"error\":\"unauthorized; too many devices are waiting\",\"pending\":false}")), .full)
        XCTAssertEqual(ServerPairing.interpret(status: 429, body: body("{}")), .rateLimited)
        XCTAssertEqual(ServerPairing.interpret(status: 404, body: body("nope")), .notRoonSage)
        XCTAssertEqual(ServerPairing.interpret(status: 401, body: body("<html>")), .notRoonSage)
    }
}
