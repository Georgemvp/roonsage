@testable import AnalyzerCore
import Foundation
import XCTest

/// "Luister mee" — `POST /audio-embed` takes a binary audio body. The route must
/// read the whole body (it arrives in several TCP chunks), never read it as UTF-8,
/// and answer cleanly when no CLAP model is loaded.
final class AudioEmbedRouteTests: XCTestCase {
    private var store: FeatureStore!
    private var dbPath: String!

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory() + "audio_embed_\(UUID().uuidString).sqlite"
        store = try FeatureStore(path: dbPath)
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(atPath: dbPath)
    }

    func testContentTypePicksTheDecoderExtension() {
        XCTAssertEqual(HTTPServer.audioExtension(for: "audio/mp4"), "m4a")
        XCTAssertEqual(HTTPServer.audioExtension(for: "audio/wav"), "wav")
        XCTAssertEqual(HTTPServer.audioExtension(for: "audio/x-wav; charset=binary"), "wav")
        XCTAssertEqual(HTTPServer.audioExtension(for: "audio/x-caf"), "caf")
        XCTAssertEqual(HTTPServer.audioExtension(for: nil), "m4a")
    }

    private func post(port: UInt16, body: Data, length: Int? = nil) async throws -> (Int, String) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/audio-embed")!)
        req.httpMethod = "POST"
        req.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let (data, resp) = try await URLSession.shared.data(for: req)
        return ((resp as? HTTPURLResponse)?.statusCode ?? -1, String(decoding: data, as: UTF8.self))
    }

    func testBinaryBodyLargerThanOneReadIsAcceptedWithoutCLAP() async throws {
        let server = HTTPServer(port: 57671, store: store, token: "meet-token")
        try server.start()
        defer { server.stop() }
        // 600 KB of non-UTF-8 bytes: several receive() chunks, and invalid UTF-8.
        let body = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ 0x80) })
        let (status, text) = try await post(port: 57671, body: body)
        // No CLAP model in tests: the body was read in full and the route answers
        // 404 "unavailable" instead of dropping the connection.
        XCTAssertEqual(status, 404, text)
        XCTAssertTrue(text.contains("audio embedding unavailable"), text)
    }
}
