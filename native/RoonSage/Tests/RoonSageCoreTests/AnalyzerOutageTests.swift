import AudioAnalysis
import CLAPEngine
import Foundation
import GRDB
import os
import XCTest
@testable import AnalyzerCore

/// Answers requests of a `URLSession` without a network.
final class StubProtocol: URLProtocol {
    enum Reply { case http(Int, String), offline }
    private static let state = OSAllocatedUnfairLock<(reply: @Sendable (URL) -> Reply, asked: [URL])>(
        initialState: ({ _ in .offline }, []))

    static func session(_ reply: @escaping @Sendable (URL) -> Reply) -> URLSession {
        state.withLock { $0 = (reply, []) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: config)
    }

    static var asked: [URL] { state.withLock { $0.asked } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        let reply = Self.state.withLock { $0.asked.append(url); return $0.reply }
        switch reply(url) {
        case .offline:
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        case .http(let code, let body):
            let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

/// An outage is not an answer. Up to 2.1.0 every lookup without an answer was stamped as "looked up, nothing found",
/// and those tracks were never asked again.
final class AnalyzerOutageTests: XCTestCase {

    private func gate() async -> ProviderGate {
        let gate = ProviderGate()
        for name in ["musicbrainz", "deezer"] {
            await gate.configure(provider: name, config: .init(minInterval: 0, failureThreshold: 1_000))
        }
        return gate
    }

    private func store(_ rows: [TrackFeatureRow]) throws -> FeatureStore {
        let store = try FeatureStore(path: ":memory:")
        try store.upsertBatch(rows)
        return store
    }

    private func row(_ key: String, artist: String = "Artist", album: String? = "Blue", mtime: Double = 1,
                     embedding: [Float]? = nil, model: String? = nil, moods: String? = nil) -> TrackFeatureRow {
        TrackFeatureRow(matchKey: key, artist: artist, title: "T-\(key)", album: album, year: 2001,
                        filePath: "/m/\(key).flac", fileMtime: mtime, bpm: 120, bpmConfidence: 0.9, keyRoot: "C",
                        keyMode: "major", camelot: "8B", energy: 0.5, duration: 200, tags: nil,
                        analyzedAt: "2026-06-27T00:00:00Z", embedding: embedding, embeddingModel: model, moods: moods,
                        attributes: moods)
    }

    private func assertUnavailable<T>(_ body: () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await body()
            XCTFail("expected LookupUnavailable", file: file, line: line)
        } catch { XCTAssertTrue(error is LookupUnavailable, "\(error)", file: file, line: line) }
    }

    // MARK: - Clients

    func testMusicBrainzTellsNoAnswerFromNothingFound() async throws {
        for reply in [StubProtocol.Reply.offline, .http(429, "{}"), .http(500, "{}"), .http(200, "<html>log in</html>")] {
            let client = MusicBrainzClient(session: StubProtocol.session { _ in reply }, gate: await gate())
            await assertUnavailable { try await client.genresForAlbum(artist: "A", album: "B") }
        }
        for body in [StubProtocol.Reply.http(200, #"{"releases":[]}"#), .http(404, "{}"), .http(400, "{}")] {
            let client = MusicBrainzClient(session: StubProtocol.session { _ in body }, gate: await gate())
            let genres = try await client.genresForAlbum(artist: "A", album: "B")
            XCTAssertEqual(genres, [])
        }
    }

    /// MusicBrainz refuses everybody for a second when it is busy. With the real limits of `ProviderGate` such a
    /// refusal may not start the cooldown for outages.
    func testABusyMusicBrainzIsAskedAgainWithoutACooldown() async throws {
        let waits = OSAllocatedUnfairLock(initialState: [TimeInterval]())
        let gate = ProviderGate()
        await gate.configure(provider: "musicbrainz", config: .init(minInterval: 0, failureThreshold: 3, initialCooldown: 15))
        let busy = MusicBrainzClient(session: StubProtocol.session { _ in
            StubProtocol.asked.count < 5 ? .http(503, "{}") : .http(200, #"{"releases":[]}"#)
        }, gate: gate, pause: { s in waits.withLock { $0.append(s) } })
        let genres = try await busy.genresForAlbum(artist: "A", album: "B")
        XCTAssertEqual(genres, [])
        XCTAssertEqual(waits.withLock { $0.count }, 4)
        let afterwards = await gate.status(for: "musicbrainz")
        XCTAssertEqual(afterwards.consecutiveFailures, 0)

        // Busy for longer is an outage: one failure, and no answer.
        let down = MusicBrainzClient(session: StubProtocol.session { _ in .http(503, "{}") }, gate: gate, pause: { _ in })
        await assertUnavailable { try await down.genresForAlbum(artist: "A", album: "B") }
        XCTAssertEqual(StubProtocol.asked.count, BusyRetry.attempts)
        let failed = await gate.status(for: "musicbrainz")
        XCTAssertEqual(failed.consecutiveFailures, 1)
    }

    func testTheWaitFollowsWhatTheServerAsks() throws {
        func response(_ retryAfter: String?) -> HTTPURLResponse? {
            URL(string: "https://e.example").flatMap {
                HTTPURLResponse(url: $0, statusCode: 503, httpVersion: nil, headerFields: retryAfter.map { ["Retry-After": $0] })
            }
        }
        XCTAssertTrue((1..<1.5).contains(BusyRetry.delay(attempt: 0, response: response("1"))))
        XCTAssertTrue((7..<7.5).contains(BusyRetry.delay(attempt: 4, response: response("5"))))
        XCTAssertTrue((30..<30.5).contains(BusyRetry.delay(attempt: 0, response: response("86400"))))
        XCTAssertTrue((2..<2.5).contains(BusyRetry.delay(attempt: 0, response: response(nil))))
    }

    func testClosedGateIsNoAnswerAndSendsNothing() async {
        let gate = ProviderGate()
        await gate.configure(provider: "musicbrainz", config: .init(minInterval: 0, failureThreshold: 1))
        await gate.recordFailure(for: "musicbrainz")
        let client = MusicBrainzClient(session: StubProtocol.session { _ in .http(200, "{}") }, gate: gate)
        await assertUnavailable { try await client.genresForArtist(artist: "A") }
        XCTAssertTrue(StubProtocol.asked.isEmpty)
    }

    func testDeezerQuotaIsNoAnswerButNoDataIs() async throws {
        let quota = DeezerClient(session: StubProtocol.session { _ in
            .http(200, #"{"error":{"type":"Exception","message":"Quota limit exceeded","code":4}}"#)
        }, gate: await gate())
        await assertUnavailable { try await quota.popularity(artist: "A", title: "B") }

        let noData = DeezerClient(session: StubProtocol.session { _ in
            .http(200, #"{"error":{"type":"DataException","message":"no data","code":800}}"#)
        }, gate: await gate())
        let genres = try await noData.albumGenres(albumID: 1)
        XCTAssertNil(genres)
    }

    // MARK: - LookupRun

    func testShortOutageIsSatOutAndLongOneEndsThePass() async {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let pauses = OSAllocatedUnfairLock(initialState: [TimeInterval]())
        let run = LookupRun(service: "musicbrainz", gate: await gate(), cancelled: AtomicFlag(false),
                            pause: { s in pauses.withLock { $0.append(s) } })
        let answer = await run.ask { () async throws -> Int in
            let n = calls.withLock { $0 += 1; return $0 }
            if n < 3 { throw LookupUnavailable(service: "musicbrainz", reason: "test") }
            return n
        }
        XCTAssertEqual(answer, 3)
        XCTAssertEqual(pauses.withLock { $0 }, [2, 2])
        XCTAssertFalse(run.isDown)

        calls.withLock { $0 = 0 }
        for _ in 0..<10 {
            let none: Int? = await run.ask {
                calls.withLock { $0 += 1 }
                throw LookupUnavailable(service: "musicbrainz", reason: "test")
            }
            XCTAssertNil(none)
        }
        XCTAssertTrue(run.isDown)
        XCTAssertEqual(calls.withLock { $0 }, 9, "three lookups of three attempts, then silence")
    }

    // MARK: - Enrichers

    func testOutageLeavesEveryRowToBeAskedAgain() async throws {
        let store = try store([row("a"), row("b", artist: "Other", album: "Red"), row("c", artist: "Third", album: nil)])
        let mb = GenreEnricher(store: store, client: MusicBrainzClient(session: StubProtocol.session { _ in .offline },
                                                                       gate: await gate()))
        mb.pause = { _ in }
        let mbDone = await mb.run { _ in }
        XCTAssertFalse(mbDone)
        XCTAssertEqual(store.mbCheckedCount(), 0)

        let deezer = DeezerClient(session: StubProtocol.session { _ in .offline }, gate: await gate())
        let genres = DeezerGenreEnricher(store: store, client: deezer)
        genres.pause = { _ in }
        let genresDone = await genres.run { _ in }
        XCTAssertEqual(store.deezerGenreCheckedCount(), 0)
        let popularity = PopularityEnricher(store: store, client: deezer)
        popularity.pause = { _ in }
        let popularityDone = await popularity.run { _ in }
        XCTAssertEqual(store.popularityCheckedCount(), 0)
        // Two albums are too few to call Deezer down; three tracks are not.
        XCTAssertTrue(genresDone)
        XCTAssertFalse(popularityDone)
    }

    func testOneTrackWithoutAnswerDoesNotStopTheOthers() async throws {
        let store = try store((1...5).map { row("t\($0)") })
        let client = DeezerClient(session: StubProtocol.session { url in
            url.absoluteString.contains("T-t2") ? .http(500, "") :
                .http(200, #"{"data":[{"rank":7,"artist":{"name":"Artist"}}]}"#)
        }, gate: await gate())
        let enricher = PopularityEnricher(store: store, client: client, batch: 2)
        enricher.pause = { _ in }
        let done = await enricher.run { _ in }
        XCTAssertTrue(done)
        XCTAssertEqual(store.popularityCount(), 4)
        XCTAssertEqual(store.tracksNeedingPopularity(limit: 10).map(\.matchKey), ["t2"])
    }

    func testFruitlessAlbumLookupKeepsGenresFoundThroughTheArtist() throws {
        let store = try store([row("a"), row("b")])
        try store.setArtistMBGenres(matchKeys: ["a"], genres: ["jazz"], checkedAt: "2026-01-01T00:00:00Z")
        try store.setMBGenres(matchKeys: ["a", "b"], genres: [], checkedAt: "2026-01-02T00:00:00Z")
        XCTAssertEqual(store.mbEnrichedCount(), 1)
        XCTAssertEqual(store.mbCheckedCount(), 2)
    }

    /// A database from before the fix gets its fruitless stamps dropped, once.
    func testFruitlessStampsAreDroppedOnceOnUpgrade() throws {
        let path = NSTemporaryDirectory() + "outage-\(UUID().uuidString).db"
        defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
        let at = "2026-12-21T00:00:00Z"
        do {
            let old = try FeatureStore(path: path)
            try old.upsertBatch([row("found"), row("nothing", album: "Red")])
            try old.setMBGenres(matchKeys: ["found"], genres: ["jazz"], checkedAt: at)
            try old.setMBGenres(matchKeys: ["nothing"], genres: [], checkedAt: at)
            try old.setPopularity(matchKey: "found", popularity: 5, checkedAt: at)
            try old.setPopularity(matchKey: "nothing", popularity: nil, checkedAt: at)
        }
        try DatabaseQueue(path: path).write { db in
            try db.execute(sql: "DELETE FROM analyzer_meta WHERE key = 'fruitless_lookups_reset'")
        }
        do {
            let upgraded = try FeatureStore(path: path)
            XCTAssertEqual(upgraded.albumsNeedingMBGenres(limit: 10).map(\.album), ["Red"])
            XCTAssertEqual(upgraded.tracksNeedingPopularity(limit: 10).map(\.matchKey), ["nothing"])
            try upgraded.setPopularity(matchKey: "nothing", popularity: nil, checkedAt: at)
        }
        XCTAssertTrue(try FeatureStore(path: path).tracksNeedingPopularity(limit: 10).isEmpty, "only once")
    }

    // MARK: - Vectors

    func testAnalysisWithoutModelKeepsTheVectorAndMarksItDue() throws {
        let store = try store([row("a", embedding: [1, 2], model: "clap-v3", moods: #"{"happy":1}"#)])
        try store.upsert(row("a", mtime: 2))
        let kept = try XCTUnwrap(store.featureRow(path: "/m/a.flac", mtime: 2))
        XCTAssertEqual(kept.embedding, [1, 2])
        XCTAssertEqual(kept.moods, #"{"happy":1}"#)
        XCTAssertEqual(kept.attributes, #"{"happy":1}"#)
        XCTAssertNil(kept.embeddingModel, "the next walk with a model computes it again")
        XCTAssertEqual(LibraryWalker.decide(row: store.rowState(matchKey: "a"), path: "/m/a.flac", mtime: 2,
                                            currentModel: "clap-v3"), .analyze(.embeddingOnly))
    }

    func testFailedEmbedKeepsTheOldVectorUnderItsOwnModel() throws {
        let store = try store([row("a", embedding: [1, 2], model: "clap-v2")])
        try store.upsert(row("a", mtime: 2, embedding: nil, model: "clap-v3"))
        XCTAssertEqual(store.rowState(matchKey: "a")?.model, "clap-v2")
        try store.upsert(row("a", mtime: 3, embedding: [3, 4], model: "clap-v3"))
        XCTAssertEqual(store.featureRow(path: "/m/a.flac", mtime: 3)?.embedding, [3, 4])
        XCTAssertEqual(store.rowState(matchKey: "a")?.model, "clap-v3")
    }

    // MARK: - Walk

    /// A round that finds nothing to do still moves: without it the stall alarm went off in every daily round.
    func testRoundWithoutWorkReportsScannedFiles() async throws {
        let dir = NSTemporaryDirectory() + "scan-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        for n in 0..<70 { FileManager.default.createFile(atPath: "\(dir)/\(n).flac", contents: Data()) }
        FileManager.default.createFile(atPath: "\(dir)/cover.jpg", contents: Data())
        let store = try FeatureStore(path: ":memory:")
        for url in LibraryWalker.findAudioFiles(URL(fileURLWithPath: dir)) {
            let mtime = try XCTUnwrap(LibraryWalker.mtime(url))
            for _ in 0..<2 { try store.markUnreadable(path: url.path, mtime: mtime, at: "2026-01-01T00:00:00Z", reason: "x") }
        }
        let last = OSAllocatedUnfairLock<AnalyzeProgress?>(initialState: nil)
        let result = await LibraryWalker(store: store).run(musicDir: dir) { p in last.withLock { $0 = p } }
        XCTAssertEqual(result.analyzed + result.failed, 0)
        XCTAssertEqual(last.withLock { $0?.scanned }, 70)
    }

    // MARK: - Finding a release

    func testReleaseLookupSkipsATagWithoutARelease() async throws {
        let session = StubProtocol.session { url in
            if url.path.contains("matching-refs") {
                return .http(200, #"[{"ref":"refs/tags/clap-coreml-v1"},{"ref":"refs/tags/clap-coreml-v2"}]"#)
            }
            return url.path.hasSuffix("clap-coreml-v2") ? .http(404, "{}") : .http(200, #"{"tag_name":"clap-coreml-v1","assets":[{"name":"model.tar.gz","browser_download_url":"https://e.example/m"}]}"#)
        }
        let found = try await ReleaseLookup.newest(tagPrefix: "clap-coreml-v", session: session,
                                                   parse: CLAPModelDownloader.newestAsset(fromReleasesJSON:))
        XCTAssertEqual(found?.version, "1")
    }

    func testReleaseLookupTellsNoReleaseFromNoAnswer() async throws {
        let empty = StubProtocol.session { _ in .http(200, "[]") }
        let none = try await ReleaseLookup.newest(tagPrefix: "clap-coreml-v", session: empty) { $0 }
        XCTAssertNil(none)
        for reply in [StubProtocol.Reply.offline, .http(403, "{}")] {
            let down = StubProtocol.session { _ in reply }
            do {
                _ = try await ReleaseLookup.newest(tagPrefix: "clap-coreml-v", session: down) { $0 }
                XCTFail("no answer must throw")
            } catch {}
        }
    }

    // MARK: - Taxonomy & stats cache

    func testBuildTaxonomyStopsWhenParentRelationsUnavailable() async throws {
        let store = try store([row("a")])
        let genres = ["g1", "g2", "g3", "g4", "g5", "g6"]
        try store.setMBGenres(matchKeys: ["a"], genres: genres, checkedAt: "2026-01-01T00:00:00Z")
        try store.setArtistMBGenres(matchKeys: ["a"], genres: genres, checkedAt: "2026-01-01T00:00:00Z")
        try store.upsertGenres(genres.map { MusicBrainzClient.GenreNode(name: $0, mbid: "id-\($0)") })
        try store.markTaxonomyComplete()

        let calls = OSAllocatedUnfairLock<Int>(initialState: 0)
        let client = MusicBrainzClient(session: StubProtocol.session { url in
            if url.path.contains("/genre/") { calls.withLock { $0 += 1 } }
            return .http(400, "")
        }, gate: await gate())
        let enricher = GenreEnricher(store: store, client: client)
        enricher.pause = { _ in }
        let progressCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        _ = await enricher.run { _ in progressCount.withLock { $0 += 1 } }

        XCTAssertEqual(calls.withLock { $0 }, 3, "should stop after 3 consecutive nil parentGenres replies")
        XCTAssertGreaterThan(progressCount.withLock { $0 }, 0)
    }

    func testStatsMaxAgeCachesAndRespectsZeroMaxAge() throws {
        let store = try FeatureStore(path: ":memory:")
        try store.upsertBatch([row("a")])
        XCTAssertEqual(store.stats().total, 1)

        try store.upsertBatch([row("b", artist: "Other", album: "Red")])
        XCTAssertEqual(store.stats(maxAge: 30).total, 1, "cached stats should be reused within maxAge")
        XCTAssertEqual(store.stats().total, 2, "maxAge 0 must always recompute")
        XCTAssertEqual(store.stats(maxAge: 30).total, 2, "fresh scan should update the cache")
    }
}
