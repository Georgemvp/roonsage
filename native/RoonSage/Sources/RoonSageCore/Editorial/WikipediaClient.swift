import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
/// Fetches short editorial extracts from Wikipedia's REST summary endpoint
/// (`/api/rest_v1/page/summary/<title>`) — no auth, returns a plain-text lead
/// paragraph. Best-effort: any failure returns nil so the detail page just omits
/// the section. Tries Dutch first, then English (matches the app's NL-first bias
/// while still finding content for artists/albums without an NL page).
public actor WikipediaClient {
    public static let shared = WikipediaClient()

    public struct Summary: Sendable {
        public let text: String
        public let lang: String
        public let url: String?

        public init(text: String, lang: String, url: String? = nil) {
            self.text = text
            self.lang = lang
            self.url = url
        }
    }

    public func summary(title: String, langs: [String] = ["nl", "en"], timeout: TimeInterval = 15) async -> Summary? {
        for lang in langs {
            if let hit = await fetch(title: title, lang: lang, timeout: timeout), !hit.text.isEmpty {
                return hit
            }
        }
        return nil
    }

    /// Wikipedia expects spaces as underscores. A slash belongs to the title ("AC/DC") and must not split the path.
    static func encodedTitle(_ title: String) -> String? {
        title.replacingOccurrences(of: " ", with: "_")
            .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/")))
    }

    private func fetch(title: String, lang: String, timeout: TimeInterval) async -> Summary? {
        guard let encoded = Self.encodedTitle(title),
              let url = URL(string: "https://\(lang).wikipedia.org/api/rest_v1/page/summary/\(encoded)")
        else { return nil }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue("RoonSage/2.0 ( https://github.com/georgemvp/roonsage )", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        // Disambiguation / list pages have no real editorial body.
        if let type = json["type"] as? String, type != "standard" { return nil }
        guard let text = (json["extract"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        let desktopURL = ((json["content_urls"] as? [String: Any])?["desktop"] as? [String: Any])?["page"] as? String
        let fallbackURL = "https://\(lang).wikipedia.org/wiki/\(encoded)"
        let pageURL = (desktopURL?.hasPrefix("https://") == true) ? desktopURL : fallbackURL
        return Summary(text: text, lang: lang, url: pageURL)
    }
}
