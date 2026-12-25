import Foundation

/// Fetches the listener's own scrobbles from ListenBrainz into `listening_history`, so what they play outside Roon
/// (Plexamp on the phone, say) teaches the mixes too. Only reads, and needs just the username.
public actor ListenBrainzListens {

    public static let source = "listenbrainz"
    private let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    struct Page: Decodable {
        struct Payload: Decodable { let listens: [Listen] }
        struct Listen: Decodable {
            struct Metadata: Decodable {
                let artist_name: String?
                let track_name: String?
                let release_name: String?
            }
            let listened_at: Int
            let track_metadata: Metadata
        }
        let payload: Payload
    }

    /// Everything since the newest listen we have; returns how many were read. The first time it goes back 90 days.
    @discardableResult
    public func sync(username: String, database: DatabaseManager, now: Date = Date()) async throws -> Int {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else { return 0 }
        // A little overlap: a phone that was offline sends its listens later.
        let newest = await database.newestScrobble().map { $0.addingTimeInterval(-2 * 86_400) }
        let from = Int(max(newest ?? .distantPast, now.addingTimeInterval(-90 * 86_400)).timeIntervalSince1970)
        var before = Int(now.timeIntervalSince1970) + 1
        var read = 0
        let iso = ISO8601DateFormatter()
        for _ in 0..<60 {
            var url = URLComponents(string: "https://api.listenbrainz.org/1/user/")!
            url.path += user + "/listens"
            url.queryItems = [.init(name: "count", value: "100"), .init(name: "max_ts", value: "\(before)")]
            let (data, response) = try await session.data(from: url.url!)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let listens = try JSONDecoder().decode(Page.self, from: data).payload.listens
            let fresh = listens.filter { $0.listened_at > from }
            try await database.appendDedupedScrobbles(fresh.compactMap { l in
                guard let title = l.track_metadata.track_name, let artist = l.track_metadata.artist_name else { return nil }
                return .init(title: title, artist: artist, album: l.track_metadata.release_name,
                             playedAt: iso.string(from: Date(timeIntervalSince1970: Double(l.listened_at))))
            }, source: Self.source, zoneName: "ListenBrainz")
            read += fresh.count
            guard let oldest = listens.map(\.listened_at).min(), fresh.count == listens.count, oldest < before else { break }
            before = oldest
        }
        return read
    }
}

extension DatabaseManager {
    /// When the newest scrobble from ListenBrainz was (MediaSage's history came from there as well).
    public func newestScrobble() async -> Date? {
        let text = (try? await pool.read { db in
            try String.fetchOne(db, sql: """
                SELECT MAX(played_at) FROM listening_history WHERE source IN ('listenbrainz', 'mediasage')
                """)
        }) ?? nil
        return text.flatMap { ISO8601DateFormatter().date(from: $0) }
    }
}
