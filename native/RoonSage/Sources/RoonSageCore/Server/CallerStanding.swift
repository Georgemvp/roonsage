import Foundation

/// Whether the caller of the request being answered may see the owner's private settings (where the owner lives,
/// folder names, addresses). In-process callers (the apps, tests) leave the default, which is "yes"; the HTTP server
/// sets it per request. A guest on the home network with "Trust home network" on may use the page but may not read
/// these values: management needs a token, and so does reading what a token protects.
enum CallerStanding {
    @TaskLocal static var mayReadPrivateSettings = true

    /// The owner's own values that `GET /api/config` hides from a caller without a token.
    static let hiddenConfigKeys = ["weather_lat", "weather_lon", "roon_playlist_dir", "roon_playlist_dir_default", "roon_playlist_dir_in_use", "enrichment_storage_path",
                                   "enrichment_resolved_path", "soulsync_url", "concerts_city", "listenbrainz_user",
                                   "llm_base_url"]

    /// `config` with the private values blanked and `redacted: true`, for a caller without a token.
    static func redactingConfig(_ config: [String: Any]) -> [String: Any] {
        var out = config
        for key in hiddenConfigKeys where out[key] != nil {
            out[key] = key.hasPrefix("weather_") ? NSNull() : ""
        }
        out["redacted"] = true
        return out
    }
}
