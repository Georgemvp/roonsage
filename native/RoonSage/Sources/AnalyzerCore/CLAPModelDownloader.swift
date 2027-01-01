import CLAPEngine
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
/// Downloads and installs the pre-converted CLAP Core ML model bundle directly
/// inside the app so new users never need Python, PyTorch, or Terminal scripts.
public enum CLAPModelDownloader {
    public struct ReleaseAsset: Sendable, Equatable {
        public let version: String
        public let archiveURL: URL
        public let archiveName: String
        public let sha256URL: URL?
        public let sizeBytes: Int64
    }

    public enum DownloadError: LocalizedError, Sendable {
        case noReleaseFound
        case invalidArchive
        case checksumMismatch(expected: String, actual: String)
        case checksumUnavailable
        case unpackFailed(String)
        case installFailed(String)
        case notEnoughSpace(neededBytes: Int64)

        public var errorDescription: String? {
            switch self {
            case .noReleaseFound: return "No published CLAP model bundle was found."
            case .invalidArchive: return "Downloaded archive does not contain a valid CLAP model bundle."
            case let .checksumMismatch(expected, actual):
                return "SHA-256 mismatch (expected \(expected.prefix(12))…, got \(actual.prefix(12))…)."
            case .checksumUnavailable: return "The published checksum could not be read. Try again later."
            case let .unpackFailed(msg): return "Failed to unpack model archive: \(msg)"
            case let .installFailed(msg): return "Failed to install CLAP model: \(msg)"
            case let .notEnoughSpace(needed): return "The model needs \(needed / 1_000_000) MB of free disk space."
            }
        }
    }

    public static let tagPrefix = "clap-coreml-v"

    public static func defaultInstallDir() -> URL {
        CLAPModel.defaultInstallDir()
    }

    public static func isInstalled(at dir: URL = defaultInstallDir()) -> Bool {
        CLAPModel.resourceDir(customDir: dir) != nil
    }

    /// Pure parser for a GitHub Releases JSON page. Exposed for unit tests.
    public static func newestAsset(fromReleasesJSON data: Data) -> ReleaseAsset? {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        var best: ReleaseAsset?
        for rel in arr {
            guard let tag = rel["tag_name"] as? String, tag.hasPrefix(tagPrefix) else { continue }
            let version = String(tag.dropFirst(tagPrefix.count))
            let assets = rel["assets"] as? [[String: Any]] ?? []
            guard let arch = assets.first(where: {
                guard let name = ($0["name"] as? String)?.lowercased() else { return false }
                return name.hasSuffix(".tar.gz") || name.hasSuffix(".tgz") || name.hasSuffix(".zip")
            }),
                  let name = arch["name"] as? String,
                  let urlStr = arch["browser_download_url"] as? String,
                  let url = URL(string: urlStr) else { continue }
            let size = (arch["size"] as? NSNumber)?.int64Value ?? 0
            let shaURL = assets.first(where: {
                let n = ($0["name"] as? String)?.lowercased() ?? ""
                return n == "\(name.lowercased()).sha256" || n == "sha256sums.txt"
            }).flatMap { ($0["browser_download_url"] as? String).flatMap(URL.init(string:)) }
            let candidate = ReleaseAsset(version: version, archiveURL: url, archiveName: name,
                                         sha256URL: shaURL, sizeBytes: size)
            if best == nil || isNewerVersion(version, than: best!.version) {
                best = candidate
            }
        }
        return best
    }

    /// Parses either a single-hash `.sha256` file or a multi-line `SHA256SUMS.txt`.
    public static func parseSHA256(_ text: String, forFile fileName: String) -> String? {
        let lowerTarget = fileName.lowercased()
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let hash = parts.first, hash.count == 64, hash.allSatisfy(\.isHexDigit) else { continue }
            if parts.count == 1 { return hash.lowercased() }
            let name = parts.dropFirst().joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "* "))
            if name.lowercased() == lowerTarget || (name as NSString).lastPathComponent.lowercased() == lowerTarget {
                return hash.lowercased()
            }
        }
        return nil
    }

    public static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The archive and the unpacked model exist side by side for a moment, and the disk should not end up full.
    static func spaceNeeded(for asset: ReleaseAsset) -> Int64 { asset.sizeBytes * 2 + 500_000_000 }

    /// nil when no model has been published. Throws when GitHub does not answer.
    public static func fetchLatestRelease() async throws -> ReleaseAsset? {
        try await ReleaseLookup.newest(tagPrefix: tagPrefix, parse: newestAsset(fromReleasesJSON:))
    }

    /// Downloads, verifies SHA-256 (the release must have a checksum, and it must match), unpacks atomically, validates
    /// the `.mlpackage` files + `clap_mel.json`, and moves them into `destination`.
    public static func downloadAndInstall(
        _ asset: ReleaseAsset,
        to destination: URL = defaultInstallDir(),
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        // First the checksum: without it the large download is of no use.
        guard let shaURL = asset.sha256URL,
              let (shaData, shaResp) = try? await URLSession.shared.data(from: shaURL),
              (shaResp as? HTTPURLResponse)?.statusCode == 200,
              let expected = parseSHA256(String(bytes: shaData, encoding: .utf8) ?? "", forFile: asset.archiveName) else {
            throw DownloadError.checksumUnavailable
        }

        let free = (try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()))?[.systemFreeSize] as? NSNumber
        if let free, free.int64Value < spaceNeeded(for: asset) {
            throw DownloadError.notEnoughSpace(neededBytes: spaceNeeded(for: asset))
        }

        let delegate = ProgressDelegate(onProgress: onProgress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (tmpFile, resp) = try await session.download(from: asset.archiveURL)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw DownloadError.unpackFailed("HTTP download failed")
        }

        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("roonsage-clap-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        let archive = staging.appendingPathComponent(asset.archiveName)
        try fm.moveItem(at: tmpFile, to: archive)

        let actual = try sha256Hex(of: archive)
        guard actual == expected else {
            throw DownloadError.checksumMismatch(expected: expected, actual: actual)
        }

        let extracted = staging.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extracted, withIntermediateDirectories: true)
        try unpack(archive: archive, to: extracted)

        guard let modelRoot = findModelRoot(in: extracted) else {
            throw DownloadError.invalidArchive
        }

        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let backup = parent.appendingPathComponent("CLAP.backup-\(UUID().uuidString)", isDirectory: true)
        do {
            if fm.fileExists(atPath: destination.path) {
                try fm.moveItem(at: destination, to: backup)
            }
            try fm.moveItem(at: modelRoot, to: destination)
            try? fm.removeItem(at: backup)
        } catch {
            if !fm.fileExists(atPath: destination.path), fm.fileExists(atPath: backup.path) {
                try? fm.moveItem(at: backup, to: destination)
            }
            throw DownloadError.installFailed(error.localizedDescription)
        }
        onProgress(1.0)
    }

    static func unpack(archive: URL, to destination: URL) throws {
        let lower = archive.lastPathComponent.lowercased()
        let proc = Process()
        if lower.hasSuffix(".zip") {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            proc.arguments = ["-x", "-k", archive.path, destination.path]
        } else {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            proc.arguments = ["-xzf", archive.path, "-C", destination.path]
        }
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let err = String(bytes: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw DownloadError.unpackFailed(err.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    static func findModelRoot(in dir: URL) -> URL? {
        let fm = FileManager.default
        func isValid(_ u: URL) -> Bool {
            fm.fileExists(atPath: u.appendingPathComponent("clap_mel.json").path)
                && fm.fileExists(atPath: u.appendingPathComponent("CLAPAudio.mlpackage").path)
                && fm.fileExists(atPath: u.appendingPathComponent("CLAPText.mlpackage").path)
        }
        if isValid(dir) { return dir }
        guard let kids = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return nil
        }
        return kids.first(where: isValid)
    }

    public static func nextLinkURL(from linkHeader: String?) -> URL? {
        guard let linkHeader else { return nil }
        for part in linkHeader.split(separator: ",") {
            let segs = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard segs.count >= 2, segs.contains(where: { $0 == "rel=\"next\"" }) else { continue }
            let raw = segs[0].trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            return URL(string: raw)
        }
        return nil
    }

    static func isNewerVersion(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").compactMap { Int($0) }
        let pb = b.split(separator: ".").compactMap { Int($0) }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private final class ProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let onProgress: @Sendable (Double) -> Void
        init(onProgress: @escaping @Sendable (Double) -> Void) { self.onProgress = onProgress }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {}
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            guard totalBytesExpectedToWrite > 0 else { return }
            onProgress(min(0.99, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        }
    }
}
