import Foundation
#if canImport(os)
import os
#endif
import AudioAnalysis

/// Canonical path-traversal-hardened static file server for the bundled `RoonSageWebApp`.
public enum StaticFileServer {

    public struct AssetResponse: Sendable {
        public let status: String
        public let data: Data
        public let contentType: String
        public let cacheControl: String
    }

    private struct CachedAsset: Sendable {
        let mtime: Date?
        let response: AssetResponse
    }

    private static let cache = OSAllocatedUnfairLock<[String: CachedAsset]>(initialState: [:])

    /// Clears the in-memory static asset cache (useful under memory pressure or tests).
    public static func clearCache() {
        cache.withLock { $0.removeAll() }
    }

    /// Resolves `requestPath` strictly inside `rootURL`. Returns `nil` for path traversal or missing files.
    public static func serve(requestPath: String, rootURL: URL) -> AssetResponse? {
        let cleaned = requestPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? requestPath
        guard !cleaned.contains("\0") else { return nil }
        guard !cleaned.contains("..") else { return nil }

        let relative: String
        if cleaned == "/" || cleaned.isEmpty {
            relative = "index.html"
        } else {
            relative = cleaned.hasPrefix("/") ? String(cleaned.dropFirst()) : cleaned
        }

        let canonicalRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let candidate = canonicalRoot.appendingPathComponent(relative).resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        guard candidate.path.hasPrefix(rootPrefix) || candidate.path == canonicalRoot.path else {
            return nil
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        let mtime = (try? FileManager.default.attributesOfItem(atPath: candidate.path)[.modificationDate]) as? Date
        if let hit = cache.withLock({ $0[candidate.path] }), hit.mtime == mtime {
            return hit.response
        }
        guard let data = try? Data(contentsOf: candidate) else { return nil }

        let ext = candidate.pathExtension.lowercased()
        let ctype = mimeType(for: ext)
        let cacheHeader = (ext == "html") ? "no-cache" : "public, max-age=3600"
        let response = AssetResponse(status: "200 OK", data: data, contentType: ctype, cacheControl: cacheHeader)
        cache.withLock { $0[candidate.path] = CachedAsset(mtime: mtime, response: response) }
        return response
    }

    public static func mimeType(for ext: String) -> String {
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "webmanifest": return "application/manifest+json"
        case "json": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "ico": return "image/x-icon"
        case "woff2": return "font/woff2"
        default: return "application/octet-stream"
        }
    }
}
