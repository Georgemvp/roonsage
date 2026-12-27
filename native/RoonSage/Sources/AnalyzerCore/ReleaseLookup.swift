import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
/// Finds the newest release of one tag series in the repository.
///
/// The Mac app, the iOS app, the analyzer, the CLAP model and the dataset publish into one list of releases. Paging
/// through that list loses a series that is rarely published, such as the model, behind hundreds of app releases. So
/// this asks for the tags of the series itself.
public enum ReleaseLookup {
    static let repositoryURL = "https://api.github.com/repos/Georgemvp/roonsage"
    /// A new tag has no release until its build is finished, so look a little further back.
    static let candidates = 3

    /// The first non-nil answer of `parse` (which gets a JSON array of releases), from the newest tag back. nil when
    /// the series has no usable release. Throws when GitHub does not answer, which says nothing about the release.
    public static func newest<T>(tagPrefix: String, session: URLSession = .shared,
                                 parse: (Data) -> T?) async throws -> T? {
        guard let refs = try await get("git/matching-refs/tags/\(tagPrefix)", session) else { return nil }
        for tag in newestTags(fromRefsJSON: refs, tagPrefix: tagPrefix).prefix(candidates) {
            guard let release = try await get("releases/tags/\(tag)", session) else { continue }
            if let found = parse(Data("[".utf8) + release + Data("]".utf8)) { return found }
        }
        return nil
    }

    static func newestTags(fromRefsJSON data: Data, tagPrefix: String) -> [String] {
        let refs = (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        return refs.compactMap { ($0["ref"] as? String)?.replacingOccurrences(of: "refs/tags/", with: "") }
            .filter { $0.hasPrefix(tagPrefix) && $0.dropFirst(tagPrefix.count).first?.isNumber == true }
            .sorted { CLAPModelDownloader.isNewerVersion(String($0.dropFirst(tagPrefix.count)),
                                                         than: String($1.dropFirst(tagPrefix.count))) }
    }

    /// nil for 404.
    private static func get(_ path: String, _ session: URLSession) async throws -> Data? {
        guard let url = URL(string: "\(repositoryURL)/\(path)") else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 404: return nil
        default: throw URLError(.badServerResponse)
        }
    }
}
