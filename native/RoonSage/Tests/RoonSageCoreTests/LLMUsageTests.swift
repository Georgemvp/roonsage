import Foundation
import XCTest
@testable import RoonSageCore

final class LLMUsageTests: XCTestCase {
    private func data(_ json: String) -> Data { Data(json.utf8) }

    func testReadsTheTokenCountsOfEachProvider() {
        XCTAssertEqual(LLMUsage.tokens(in: data(#"{"usage":{"prompt_tokens":900,"completion_tokens":50,"total_tokens":950}}"#)),
                       .init(input: 900, cached: 0, output: 50))
        XCTAssertEqual(LLMUsage.tokens(in: data(#"{"usage":{"prompt_tokens":900,"completion_tokens":50,"prompt_tokens_details":{"cached_tokens":600}}}"#)),
                       .init(input: 900, cached: 600, output: 50))
        XCTAssertEqual(LLMUsage.tokens(in: data(#"{"usage":{"prompt_tokens":900,"num_cached_tokens":300,"completion_tokens":50}}"#)),
                       .init(input: 900, cached: 300, output: 50))
        // Anthropic leaves the cached part out of input_tokens.
        XCTAssertEqual(LLMUsage.tokens(in: data(#"{"usage":{"input_tokens":100,"cache_read_input_tokens":800,"output_tokens":50}}"#)),
                       .init(input: 900, cached: 800, output: 50))
        XCTAssertNil(LLMUsage.tokens(in: data(#"{"message":{"content":"hi"}}"#)))
        XCTAssertNil(LLMUsage.tokens(in: data("geen json")))
    }

    func testRepeatedInputIsCheaper() throws {
        let medium = try XCTUnwrap(ModelCatalog.entry(vendor: "mistral", model: "mistral-medium-latest"))
        XCTAssertEqual(medium.estimatedCost(promptTokens: 1_000_000, completionTokens: 100_000), 2.25, accuracy: 1e-9)
        XCTAssertEqual(medium.estimatedCost(promptTokens: 1_000_000, completionTokens: 0, cachedTokens: 1_000_000), 0.15, accuracy: 1e-9)
        XCTAssertTrue(medium.legacy)
    }

    func testAnUnknownPriceIsNotZero() {
        let known = LLMUsage.record(vendor: "mistral", model: "mistral-5-flash", purpose: .mix, tokens: .init(input: 1_000_000))
        XCTAssertEqual(known["cost"] as? Double ?? 0, 0.21, accuracy: 1e-9)
        XCTAssertNil(LLMUsage.record(vendor: "custom", model: "iets", purpose: .mix, tokens: .init(input: 10))["cost"])
    }

    func testSummaryAddsUpPerDayInTheLocalTimeZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Amsterdam"))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-26T12:00:00Z"))
        func call(_ at: String, _ purpose: String = "mix", cost: Double? = 0.1, limits: [String: String]? = nil) -> [String: Any] {
            var r: [String: Any] = ["at": at, "vendor": "mistral", "model": "m", "purpose": purpose, "input": 100, "cached": 40, "output": 10]
            if let cost { r["cost"] = cost }
            if let limits { r["limits"] = limits }
            return r
        }
        let out = LLMUsage.summary(records: [
            call("2026-12-25T23:30:00Z", limits: ["x-ratelimit-remaining": "5"]),   // already the 26th in Amsterdam
            call("2026-12-26T10:00:00Z", cost: nil),
            call("2026-12-26T10:00:00Z", "discovery", limits: ["x-ratelimit-remaining": "3"]),
            call("2026-12-24T10:00:00Z"), call("2026-11-01T10:00:00Z"), ["at": "onzin"],
        ], days: 2, now: now, calendar: calendar)
        let rows = try XCTUnwrap(out["rows"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["day"] as? String }, ["2026-12-26", "2026-12-26"])
        XCTAssertEqual(rows.map { $0["purpose"] as? String }, ["discovery", "mix"])
        XCTAssertEqual(rows[1]["calls"] as? Int, 2)
        XCTAssertEqual(rows[1]["cached_tokens"] as? Int, 80)
        XCTAssertEqual(rows[1]["cost"] as? Double ?? 0, 0.1, accuracy: 1e-9)
        XCTAssertEqual(rows[1]["unpriced_calls"] as? Int, 1)
        XCTAssertEqual(out["since"] as? String, "2026-11-01T10:00:00Z")
        XCTAssertEqual((out["limits"] as? [String: Any])?["values"] as? [String: String], ["x-ratelimit-remaining": "3"])
    }

    func testOnlyRateLimitHeadersAreKept() throws {
        let r = HTTPURLResponse(url: try XCTUnwrap(URL(string: "https://api.mistral.ai")), statusCode: 200, httpVersion: nil,
                                headerFields: ["X-RateLimit-Remaining": "9", "Set-Cookie": "geheim", "Content-Type": "application/json"])
        XCTAssertEqual(LLMUsage.limits(in: r), ["x-ratelimit-remaining": "9"])
        XCTAssertEqual(LLMUsage.limits(in: nil), [:])
    }

    func testTheRouteReadsTheLog() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("roonsage-usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = RunLogStore(directoryURL: dir)
        log.write(kind: LLMUsage.logKind, record: LLMUsage.record(vendor: "mistral", model: "mistral-5-flash", purpose: .album, tokens: .init(input: 10, output: 5)))
        let router = UnifiedAPIRouter(database: try DatabaseManager(url: dir.appendingPathComponent("l.db")), runLog: log, plexClient: { nil })
        let res = await router.handle(method: "GET", path: "/api/usage", target: "/api/usage?days=7", body: Data())
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(res).1) as? [String: Any])
        XCTAssertEqual(json["days"] as? Int, 7)
        XCTAssertEqual((json["rows"] as? [[String: Any]])?.first?["purpose"] as? String, "album")
    }

    /// Large 4 used all its room to think and sent no text. That was reported as "wrong model or provider".
    func testAnswerOfOnlyThinkingIsCutOffAndCounted() async throws {
        _ = StubProtocol.session { _ in
            .http(200, #"{"choices":[{"finish_reason":"length","message":{"content":[{"type":"thinking","thinking":[]}]}}],"usage":{"prompt_tokens":100,"completion_tokens":20}}"#)
        }
        URLProtocol.registerClass(StubProtocol.self)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("roonsage-usage-\(UUID().uuidString)")
        defer { URLProtocol.unregisterClass(StubProtocol.self); try? FileManager.default.removeItem(at: dir) }
        let log = RunLogStore(directoryURL: dir), client = LLMClient()
        await client.logUsage(to: log)
        do {
            _ = try await client.completeWithUsage(
                system: "s", user: "u", config: LLMConfig(provider: .custom, baseURL: "https://api.mistral.ai", model: "mistral-large-latest", apiKey: "k"),
                purpose: .album)
            XCTFail("an answer without text is no answer")
        } catch LLMError.truncated {}
        let calls = log.read(kind: LLMUsage.logKind)
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls.compactMap { $0["model"] as? String }.sorted(), ["mistral-large-latest", "mistral-small-latest"],
                       "the second try goes to a model that does not think")
        XCTAssertEqual(calls.first?["vendor"] as? String, "mistral")
        XCTAssertEqual(calls.first?["purpose"] as? String, "album")
    }
}
