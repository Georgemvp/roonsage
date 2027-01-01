import Foundation

extension UnifiedAPIRouter {
    private static func isoTimestamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        return f.string(from: date)
    }

    private func devicesPayload() async -> [String: Any] {
        let overview = await bridge.analyzerOverview?() ?? [:]
        let pending = LibraryShareServer.pendingDevices().map { d -> [String: Any] in
            let hash = SecretsEnvelope.tokenHash(d.token)
            let suffix = String(d.token.suffix(4))
            return [
                "token_hash": hash,
                "token_preview": "••••\(suffix)",
                "name": d.name,
                "ip": d.ip,
                "code": d.code,
                "via": d.via,
                "first_seen": Self.isoTimestamp(d.firstSeen),
                "last_seen": Self.isoTimestamp(d.lastSeen),
            ]
        }
        let approved = LibraryShareServer.approvedDevices().map { d -> [String: Any] in
            [
                "token_hash": d.tokenHash,
                "name": d.name,
                "approved_at": Self.isoTimestamp(d.approvedAt),
            ]
        }
        return [
            "pending": pending,
            "approved": approved,
            "enforce_token": LibraryShareServer.enforceToken,
            "trust_home_network": TrustedNetwork.enabled,
            "feature_port": (overview["feature_port"] as? Int) ?? 5766,
            "share_port": (overview["share_port"] as? Int) ?? Int(LibraryShareServer.defaultPort),
            "is_serving": (overview["is_serving"] as? Bool) ?? false,
            "local_addresses": (overview["local_addresses"] as? [String]) ?? [],
        ]
    }

    /// Analyzer dashboard, control actions, and device/network pairing routes.
    func handleAnalyzerRoutes(method: String, path: String, query: [String: String], body: Data) async -> (String, Data, String)? {
        if method == "GET", path == "/api/analyzer/overview" {
            guard let overview = await bridge.analyzerOverview?() else {
                return Self.jsonResponse(["available": false])
            }
            return Self.jsonResponse(overview)
        }

        if method == "POST", path == "/api/analyzer/action" {
            guard let runAction = bridge.analyzerAction else {
                return Self.errorResponse("503 Service Unavailable", "Analyzer actions unavailable")
            }
            let payload = Self.parseJSONBody(body)
            guard let action = (payload["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !action.isEmpty else {
                return Self.errorResponse("400 Bad Request", "Missing action field")
            }
            let result = await runAction(action, payload)
            await PlaybackEventHub.shared.publish(event: "analyzer", payload: ["action": action])
            let ok = (result["ok"] as? Bool) ?? true
            return Self.jsonResponse(result, status: ok ? "200 OK" : "400 Bad Request")
        }

        if method == "GET", path == "/api/analyzer/devices" {
            return Self.jsonResponse(await devicesPayload())
        }

        if method == "POST", path == "/api/analyzer/devices/approve" {
            let payload = Self.parseJSONBody(body)
            let token: String? = {
                if let hash = payload["token_hash"] as? String, !hash.isEmpty {
                    return LibraryShareServer.pendingDevices()
                        .first(where: { SecretsEnvelope.tokenHash($0.token) == hash })?.token
                }
                if let raw = payload["token"] as? String, !raw.isEmpty { return raw }
                return nil
            }()
            guard let token, LibraryShareServer.approveDevice(token: token) else {
                return Self.errorResponse("404 Not Found", "Pending device not found")
            }
            var out = await devicesPayload()
            out["ok"] = true
            return Self.jsonResponse(out)
        }

        if method == "POST", path == "/api/analyzer/devices/reject" {
            let payload = Self.parseJSONBody(body)
            if let hash = payload["token_hash"] as? String, !hash.isEmpty {
                if let match = LibraryShareServer.pendingDevices()
                    .first(where: { SecretsEnvelope.tokenHash($0.token) == hash }) {
                    LibraryShareServer.rejectDevice(token: match.token)
                }
            } else if let raw = payload["token"] as? String, !raw.isEmpty {
                LibraryShareServer.rejectDevice(token: raw)
            } else {
                return Self.errorResponse("400 Bad Request", "Missing token_hash")
            }
            var out = await devicesPayload()
            out["ok"] = true
            return Self.jsonResponse(out)
        }

        if method == "POST", path == "/api/analyzer/devices/revoke" {
            let payload = Self.parseJSONBody(body)
            guard let hash = payload["token_hash"] as? String, !hash.isEmpty else {
                return Self.errorResponse("400 Bad Request", "Missing token_hash")
            }
            LibraryShareServer.revokeDevice(tokenHash: hash)
            var out = await devicesPayload()
            out["ok"] = true
            return Self.jsonResponse(out)
        }

        if method == "POST", path == "/api/analyzer/devices/security" {
            let payload = Self.parseJSONBody(body)
            if let trust = payload["trust_home_network"] as? Bool {
                TrustedNetwork.enabled = trust
            }
            if let enforce = payload["enforce_token"] as? Bool {
                LibraryShareServer.enforceToken = enforce
            }
            return Self.jsonResponse([
                "ok": true,
                "trust_home_network": TrustedNetwork.enabled,
                "enforce_token": LibraryShareServer.enforceToken,
            ])
        }

        return nil
    }
}
