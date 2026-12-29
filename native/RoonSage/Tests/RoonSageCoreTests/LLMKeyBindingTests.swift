import XCTest
@testable import RoonSageCore

/// The stored key of a custom AI server never goes to an address the owner did not enter it for.
final class LLMKeyBindingTests: XCTestCase {
    private let home = LLMConfig(provider: .custom, baseURL: "https://api.mistral.ai", model: "mistral-5-flash", apiKey: "k")
    private let known: Set<String> = ["https://api.mistral.ai:443"]

    private func settings(_ d: [String: Any], current: LLMConfig? = nil, known: Set<String>?? = nil,
                          features: [LLMFeature: LLMFeatureSetting] = [:]) -> UnifiedAPIRouter.AISettings? {
        UnifiedAPIRouter.aiSettings(from: d, current: current ?? home, currentFeatures: features,
                                    known: known ?? self.known, hasCustomKey: true)
    }

    func testNewAddressNeedsTheKeyAgain() {
        XCTAssertNil(settings(["llm_base_url": "https://evil.example"]))
        XCTAssertNil(settings(["llm_base_url": "http://api.mistral.ai"]), "http would send the key in the clear")
        XCTAssertNil(settings(["llm_base_url": "https://api.mistral.ai@evil.example"]))
        XCTAssertNil(settings(["llm_base_url": "https://evil.example"], known: .some(nil)), "also before the first record")
        let withKey = settings(["llm_base_url": "https://other.example", "llm_api_key": "new"])
        XCTAssertEqual(withKey?.origins, ["https://other.example:443"])
        XCTAssertEqual(withKey?.llm?.apiKey, "new")
    }

    func testAFunctionWithItsOwnAddressIsCheckedToo() {
        XCTAssertNil(settings(["llm_features": ["host": ["base_url": "https://evil.example"]]]))
        XCTAssertNil(settings(["llm_features": ["host": ["enabled": false, "provider": "Custom", "base_url": "https://evil.example"]]]))
        XCTAssertNotNil(settings(["llm_features": ["host": ["provider": "Mistral", "base_url": "https://evil.example"]]]),
                        "a provider with a fixed address ignores the base URL")
    }

    func testTheDetourThroughAnotherProviderIsClosed() {
        let step = settings(["llm_provider": "Ollama", "llm_base_url": "http://evil.example"], known: .some(nil))
        XCTAssertEqual(step?.origins, known, "the known address is recorded on the way")
        XCTAssertNil(settings(["llm_provider": "Custom"],
                              current: LLMConfig(provider: .ollama, baseURL: "http://evil.example", model: "m", apiKey: "")))
    }

    func testOrdinarySavesKeepWorking() {
        let saved = settings(["llm_provider": "Custom", "llm_base_url": "https://api.mistral.ai/", "llm_model": "mistral-5-nano",
                              "llm_features": ["host": ["enabled": true, "provider": "", "model": "", "base_url": ""]]])
        XCTAssertEqual(saved?.llm?.model, "mistral-5-nano")
        XCTAssertEqual(saved?.llm?.apiKey, "", "an unchanged key is not written again")
        XCTAssertNotNil(settings(["playlist_language": "dutch"]))
    }

    /// A guest on the wifi may use the app but not manage the server.
    func testManagementAsksForATokenOnTheHomeNetwork() {
        let trust = UserDefaults.standard.object(forKey: TrustedNetwork.key)
        defer { UserDefaults.standard.set(trust, forKey: TrustedNetwork.key) }
        TrustedNetwork.enabled = true
        func status(_ method: String, _ path: String, loopback: Bool = false) -> String? {
            LibraryShareServer.authorize(method: method, path: path, header: "\(method) \(path) HTTP/1.1\r\nHost: 192.168.178.51:5767\r\n",
                                         loopback: loopback, peerIP: loopback ? "127.0.0.1" : "192.168.178.60")?.0
        }
        for path in ["/api/config", "/api/analyzer/action", "/api/analyzer/devices/approve", "/api/analyzer/devices/security"] {
            XCTAssertEqual(status("POST", path), "401 Unauthorized", path)
            XCTAssertNil(status("POST", path, loopback: true), "the dashboard on this Mac: \(path)")
        }
        XCTAssertNil(status("GET", "/api/config"))
        XCTAssertNil(status("POST", "/api/generate/stream"))
    }
}
