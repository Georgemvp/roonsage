import Foundation
import GRDB

extension DatabaseManager {

    public struct WishStateRecord: Sendable {
        public var currentJSON: String?
        public var historyJSON: String
        public var updatedAt: String?
    }

    public func loadWishState() async -> WishStateRecord {
        (try? await pool.read { db in
            guard let r = try Row.fetchOne(db, sql: """
                SELECT current_json, history_json, updated_at FROM wish_state WHERE id = 1
            """) else {
                return WishStateRecord(currentJSON: nil, historyJSON: "[]", updatedAt: nil)
            }
            return WishStateRecord(
                currentJSON: r["current_json"],
                historyJSON: (r["history_json"] as String?) ?? "[]",
                updatedAt: r["updated_at"]
            )
        }) ?? WishStateRecord(currentJSON: nil, historyJSON: "[]", updatedAt: nil)
    }

    public func saveWishState(currentJSON: String?, historyJSON: String) async throws -> String {
        let iso = Self.isoFormatter.string(from: Date())
        try await pool.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO wish_state (id, current_json, history_json, updated_at)
                VALUES (1, ?, ?, ?)
            """, arguments: [currentJSON, historyJSON, iso])
        }
        return iso
    }
}
