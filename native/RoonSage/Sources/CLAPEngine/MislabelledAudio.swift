import Foundation

/// Files whose extension says FLAC while the content is MP4 (some downloaders write them). AVFoundation picks its
/// parser by extension and refuses them, so they are opened through a temporary link with the right extension.
/// The file itself is left alone: renaming it would break Beets, Plex and Roon.
enum MislabelledAudio {
    static func withReadableURL<T>(_ url: URL, _ body: (URL) throws -> T) rethrows -> T {
        guard isMP4NamedFLAC(url) else { return try body(url) }
        let link = FileManager.default.temporaryDirectory.appendingPathComponent("roonsage-\(UUID().uuidString).m4a")
        guard (try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)) != nil else { return try body(url) }
        defer { try? FileManager.default.removeItem(at: link) }
        return try body(link)
    }

    static func isMP4NamedFLAC(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "flac", let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 8), head.count == 8 else { return false }
        return head.suffix(4) == Data("ftyp".utf8)
    }
}
