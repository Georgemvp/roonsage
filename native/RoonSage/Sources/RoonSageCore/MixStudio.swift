#if canImport(Observation) && !os(Linux)
import Foundation
import Observation

/// What `MixStudio` needs from the server. A protocol, so the tests can lose the connection on purpose.
public protocol MixServing: Sendable {
    func streamGenerate(_ request: SmartMixGenerator.GenerateRequest, runKey: String,
                        onEvent: @escaping @Sendable (UnifiedServerClient.SSEEvent) async -> Void) async throws
    func fetchMixStatus(runKey: String) async throws -> UnifiedServerClient.MixStatusDTO
    func fetchResultDetail(id: String) async throws -> UnifiedServerClient.ResultSummaryDTO
}

extension UnifiedServerClient: MixServing {}

/// Makes mixes for the app and keeps the one that is open.
///
/// It lives as long as the app, not as long as a screen: leaving the tab does not stop a mix. iOS cuts the connection
/// when the phone locks, while the server finishes the mix, so every run has a key with which its outcome is fetched
/// later, even after the app was closed.
@MainActor
@Observable
public final class MixStudio {
    public static let shared = MixStudio(server: UnifiedServerClient.shared)

    /// The steps of a mix, in the order in which the server reports them.
    public enum Step: String, CaseIterable, Sendable, Identifiable {
        case fetching, searching, choosing = "ai_working", matching, narrative
        public var id: String { rawValue }
    }

    public struct Mix: Sendable, Equatable {
        public var title: String
        public var story: String
        /// Why this mix was made without AI, as the server says it. Empty with AI.
        public var note: String
        public var tracks: [UnifiedServerClient.TrackDTO]
        /// Set when the mix can be adjusted: the wish it was made from.
        public var request: SmartMixGenerator.GenerateRequest?
        public var resultID: String?
        public var playlistID: String?

        public init(title: String = "", story: String = "", note: String = "", tracks: [UnifiedServerClient.TrackDTO] = [],
                    request: SmartMixGenerator.GenerateRequest? = nil, resultID: String? = nil, playlistID: String? = nil) {
            self.title = title; self.story = story; self.note = note; self.tracks = tracks
            self.request = request; self.resultID = resultID; self.playlistID = playlistID
        }

        public static func == (a: Mix, b: Mix) -> Bool {
            a.title == b.title && a.story == b.story && a.note == b.note && a.tracks == b.tracks
                && a.resultID == b.resultID && a.playlistID == b.playlistID
        }
    }

    public enum Problem: Error, Equatable, Sendable {
        /// The server was restarted in between, so the mix was never finished.
        case lost
        case noTracks
        case server(String)
    }

    public private(set) var isMaking = false
    public private(set) var step: Step = .fetching
    public private(set) var startedAt = Date.distantPast
    /// How long a mix usually takes on this server, in seconds.
    public private(set) var usual: ClosedRange<Double>?
    /// The connection is gone and the outcome is being asked for.
    public private(set) var isCatchingUp = false
    public private(set) var problem: Problem?
    public var mix: Mix?
    /// Tracks that stay when the mix is adjusted, and tracks that must not come back.
    public private(set) var kept: Set<String> = []
    public private(set) var leftOut: Set<String> = []

    private let server: any MixServing
    private let defaults: UserDefaults
    private let pause: Duration
    private var lastRequest: SmartMixGenerator.GenerateRequest?
    private var job: Task<Void, Never>?

    private static let runKeyName = "mix.run.key"
    private static let runStartName = "mix.run.started"
    /// The server forgets old runs, so after this long there is nothing to find back.
    private static let keptFor: TimeInterval = 3600

    public init(server: any MixServing, defaults: UserDefaults = .standard, pause: Duration = .seconds(3)) {
        self.server = server; self.defaults = defaults; self.pause = pause
    }

    // MARK: - Making

    public func make(_ request: SmartMixGenerator.GenerateRequest) {
        guard !isMaking else { return }
        let key = Self.newKey()
        lastRequest = request
        begin(key: key, at: Date())
        job = Task { await run(request, key: key) }
    }

    /// The same mix with a change: kept tracks stay and removed ones do not come back.
    public func adjust(_ change: String) {
        guard var request = mix?.request else { return }
        request.prompt = [request.prompt, change].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". ")
        request.keepKeys = kept.sorted()
        request.leaveOutKeys = leftOut.sorted()
        make(request)
    }

    public var canRetry: Bool { lastRequest != nil && problem != nil }

    public func retry() {
        guard let lastRequest else { return }
        make(lastRequest)
    }

    /// Picks up a mix that was being made when the app was closed. Call it when the app opens.
    public func resume() {
        guard !isMaking, let key = defaults.string(forKey: Self.runKeyName) else { return }
        let started = Date(timeIntervalSince1970: defaults.double(forKey: Self.runStartName))
        guard Date().timeIntervalSince(started) < Self.keptFor else { forgetRun(); return }
        begin(key: key, at: started)
        job = Task {
            await finish { try await self.catchUp(key: key) }
        }
    }

    public func dismissProblem() { problem = nil }

    /// For the tests: waits until the mix that is being made has ended.
    func settled() async { await job?.value }

    private func begin(key: String, at start: Date) {
        isMaking = true
        problem = nil
        isCatchingUp = false
        step = .fetching
        usual = nil
        startedAt = start
        defaults.set(key, forKey: Self.runKeyName)
        defaults.set(start.timeIntervalSince1970, forKey: Self.runStartName)
    }

    private func forgetRun() {
        defaults.removeObject(forKey: Self.runKeyName)
        defaults.removeObject(forKey: Self.runStartName)
    }

    private func run(_ request: SmartMixGenerator.GenerateRequest, key: String) async {
        await finish {
            let draft = Draft()
            do {
                try await self.server.streamGenerate(request, runKey: key) { event in
                    await self.take(event, into: draft)
                }
            } catch let error as URLError where error.code != .userAuthenticationRequired {
                // Cut off halfway: the server is still working on it. Without a single answer the server is just not there.
                return try await self.catchUp(key: key, patience: draft.heard ? 100 : 1)
            }
            if let message = draft.error { throw Problem.server(message) }
            // The stream ended without an outcome: a proxy or a network change closed it.
            guard draft.complete else { return try await self.catchUp(key: key) }
            var mix = draft.mix
            mix.request = request
            return mix
        }
    }

    private func finish(_ work: () async throws -> Mix) async {
        do {
            let made = try await work()
            guard !made.tracks.isEmpty else { throw Problem.noTracks }
            mix = made
            let keys = Set(made.tracks.map(\.ratingKey))
            kept.formIntersection(keys)
            if made.request?.leaveOutKeys == nil { leftOut = [] }
        } catch let error as Problem {
            problem = error
        } catch {
            problem = .server(error.localizedDescription)
        }
        forgetRun()
        isCatchingUp = false
        isMaking = false
    }

    /// Asks how the mix is doing until it is ready.
    private func catchUp(key: String, patience: Int = 100) async throws -> Mix {
        isCatchingUp = true
        var misses = 0
        while true {
            do {
                let status = try await server.fetchMixStatus(runKey: key)
                misses = 0
                switch status.state {
                case "done":
                    guard let id = status.resultID else { throw Problem.noTracks }
                    return try await fetched(id)
                case "failed": throw Problem.server(status.message ?? "")
                case "unknown": throw Problem.lost
                default: if let now = status.step.flatMap(Step.init(rawValue:)) { step = now }
                }
            } catch let error as URLError {
                // Still no connection. While the app is open that can last a while, but not for ever.
                misses += 1
                if misses > patience { throw error }
            }
            try await Task.sleep(for: pause)
        }
    }

    private final class Draft: @unchecked Sendable {   // only touched on the main actor
        var mix = Mix()
        var reasons: [String: String] = [:]
        var heard = false
        var complete = false
        var error: String?
    }

    private func take(_ event: UnifiedServerClient.SSEEvent, into draft: Draft) {
        guard let body = (try? JSONSerialization.jsonObject(with: event.json)) as? [String: Any] else { return }
        draft.heard = true
        switch event.event {
        case "estimate":
            if let low = (body["low_s"] as? NSNumber)?.doubleValue, let high = (body["high_s"] as? NSNumber)?.doubleValue, low <= high {
                usual = low...high
            }
        case "progress":
            if let now = (body["step"] as? String).flatMap(Step.init(rawValue:)) { step = now }
        case "narrative":
            draft.mix.title = body["playlist_title"] as? String ?? ""
            let withoutAI = body["ai"] as? Bool == false
            draft.mix.note = withoutAI ? body["note"] as? String ?? "" : ""
            draft.mix.story = draft.mix.note.isEmpty ? body["narrative"] as? String ?? "" : ""
        case "tracks":
            guard let batch = body["batch"], let data = try? JSONSerialization.data(withJSONObject: batch),
                  let tracks = try? JSONDecoder().decode([UnifiedServerClient.TrackDTO].self, from: data) else { return }
            draft.mix.tracks += tracks
        case "complete":
            draft.mix.resultID = body["result_id"] as? String
            draft.complete = true
        case "error":
            draft.error = body["message"] as? String ?? ""
        default: break
        }
    }

    // MARK: - The open mix

    /// Opens an earlier mix.
    public func open(resultID: String) async throws {
        let found = try await fetched(resultID)
        guard !found.tracks.isEmpty else { throw Problem.noTracks }
        show(found)
    }

    /// Shows a mix that was not made here, such as one from a scene.
    public func show(_ next: Mix) {
        kept = []
        leftOut = []
        problem = nil
        mix = next
    }

    public func close() { mix = nil }

    public func toggleKept(_ key: String) {
        if kept.remove(key) == nil { kept.insert(key) }
    }

    public func remove(_ key: String) {
        kept.remove(key)
        leftOut.insert(key)
        mix?.tracks.removeAll { $0.ratingKey == key }
    }

    private func fetched(_ id: String) async throws -> Mix {
        let result = try await server.fetchResultDetail(id: id)
        let saved = result.requestJSON.map { Data($0.utf8) }
        var request = saved.flatMap { try? JSONDecoder().decode(SmartMixGenerator.GenerateRequest.self, from: $0) } ?? .init()
        request.prompt = result.prompt ?? request.prompt
        request.keepKeys = nil
        request.leaveOutKeys = nil
        let note = saved.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }?["without_ai"] as? String ?? ""
        // Older mixes carry the wish as their subtitle; that is not a story.
        let story = result.subtitle.flatMap { text in
            (result.prompt.map { !$0.isEmpty && text.hasPrefix($0) } ?? false) ? nil : text
        } ?? ""
        return Mix(title: result.title, story: story, note: note, tracks: result.tracks, request: request, resultID: result.id)
    }

    private static func newKey() -> String {
        (0..<12).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
    }
}
#endif
