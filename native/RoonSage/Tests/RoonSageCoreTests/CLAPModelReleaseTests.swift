import Foundation
import XCTest
@testable import AnalyzerCore

/// `CLAPModelDownloader.newestAsset`: pure parse of the GitHub Releases API
/// response, no network. The model lives in its own tag series (`clap-coreml-vN`)
/// between the app releases.
final class CLAPModelReleaseTests: XCTestCase {

    private func releasesJSON(_ releases: [(tag: String, assets: [String])]) -> Data {
        let arr = releases.map { r -> [String: Any] in
            [
                "tag_name": r.tag,
                "assets": r.assets.map { name in
                    ["name": name, "browser_download_url": "https://example.com/\(name)"]
                },
            ]
        }
        return try! JSONSerialization.data(withJSONObject: arr)
    }

    func testPicksNewestModelTagWithAnArchive() {
        let data = releasesJSON([
            (tag: "v1.10.150", assets: ["RoonSage.zip"]),                        // wrong prefix — ignored
            (tag: "clap-coreml-v1.9.0", assets: ["clap-coreml-v1.9.0.tar.gz"]),
            (tag: "clap-coreml-v1.10.0", assets: ["SHA256SUMS.txt", "clap-coreml-v1.10.0.tar.gz"]),
            (tag: "analyzer-v2.1.0", assets: ["RoonSageAnalyzer.zip"]),          // wrong prefix — ignored
        ])
        let release = CLAPModelDownloader.newestAsset(fromReleasesJSON: data)
        XCTAssertEqual(release?.version, "1.10.0")
        XCTAssertEqual(release?.archiveURL.absoluteString, "https://example.com/clap-coreml-v1.10.0.tar.gz")
        XCTAssertEqual(release?.sha256URL?.absoluteString, "https://example.com/SHA256SUMS.txt")
    }

    func testIgnoresModelReleaseWithoutAnArchive() {
        let data = releasesJSON([
            (tag: "clap-coreml-v2.0.0", assets: ["README.md"]),   // nothing to install — skip
            (tag: "clap-coreml-v1.0.0", assets: ["clap-coreml-v1.0.0.tar.gz"]),
        ])
        let release = CLAPModelDownloader.newestAsset(fromReleasesJSON: data)
        XCTAssertEqual(release?.version, "1.0.0", "the tag without a usable asset must not win")
    }

    func testNoModelReleaseYieldsNil() {
        let data = releasesJSON([(tag: "v1.10.150", assets: ["RoonSage.zip"])])
        XCTAssertNil(CLAPModelDownloader.newestAsset(fromReleasesJSON: data))
    }

    func testMalformedJSONYieldsNil() {
        XCTAssertNil(CLAPModelDownloader.newestAsset(fromReleasesJSON: Data("not json".utf8)))
    }

    func testAModelWithoutAChecksumIsRefused() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clap-release-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = dir.appendingPathComponent("model.tar.gz")
        try Data("archive".utf8).write(to: archive)
        let destination = dir.appendingPathComponent("CLAP")
        let asset = CLAPModelDownloader.ReleaseAsset(version: "1.0.0", archiveURL: archive, archiveName: "model.tar.gz",
                                                     sha256URL: nil, sizeBytes: 7)
        do {
            try await CLAPModelDownloader.downloadAndInstall(asset, to: destination) { _ in }
            XCTFail("must be refused")
        } catch CLAPModelDownloader.DownloadError.checksumUnavailable {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
}
