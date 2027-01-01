import Foundation

/// Atomic M3U8 playlist writer for Roon watched folders.
/// Port of `mediasage-roon/backend/roon_export.py`.
public enum RoonM3U8Exporter {

    /// What kind of machine this is, so that the default folder can be decided (and tested) per platform.
    enum EnvironmentKind {
        static var isLinux: Bool {
            #if os(Linux)
            true
            #else
            false
            #endif
        }
    }

    public struct TrackItem: Sendable {
        public let filePath: String
        public let artist: String
        public let title: String
        public let durationSeconds: Int

        public init(filePath: String, artist: String, title: String, durationSeconds: Int = 0) {
            self.filePath = filePath; self.artist = artist; self.title = title; self.durationSeconds = durationSeconds
        }
    }

    public struct WriteResult: Sendable, Codable {
        public let written: Bool
        public let path: String?
        public let tracks: Int
        public let error: String?
    }

    public static var playlistDirectory: String {
        get { (UserDefaults.standard.string(forKey: "roon_playlist_dir") ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        set { UserDefaults.standard.set(newValue, forKey: "roon_playlist_dir") }
    }

    /// Name of the folder that RoonSage makes for its playlists when the user has not chosen one.
    public static let defaultFolderName = "RoonSage Playlists"

    /// Where playlists go when no folder is set, or nil when there is no safe place:
    /// - on a Mac, a "RoonSage Playlists" folder inside the music folder, when that folder exists and can be written to
    ///   (Roon watches the music folder, so the playlists show up by themselves; nothing else in it is touched);
    /// - in Docker, the `/playlists` folder, when it exists and can be written to.
    /// The folder itself is made when the first playlist is saved (`writePlaylist`). An unplugged music drive gives
    /// nil, so that a path on the wrong disk is never created.
    static func defaultDirectory(musicFolder: String, dockerPlaylists: String = "/playlists",
                                        isLinux: Bool = EnvironmentKind.isLinux,
                                        fileManager fm: FileManager = .default) -> String? {
        func usable(_ path: String) -> Bool {
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue && fm.isWritableFile(atPath: path)
        }
        if isLinux { return usable(dockerPlaylists) ? dockerPlaylists : nil }
        let music = musicFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard music.hasPrefix("/"), usable(music) else { return nil }
        return (music as NSString).appendingPathComponent(defaultFolderName)
    }

    /// The default for this machine, from the music folder that is set.
    public static var defaultDirectory: String? {
        defaultDirectory(musicFolder: UserDefaults.standard.string(forKey: "music_path") ?? "")
    }

    /// The folder that is used: the one the user chose, else the default.
    public static var effectiveDirectory: String {
        let chosen = playlistDirectory
        return chosen.isEmpty ? (defaultDirectory ?? "") : chosen
    }

    public static var isEnabled: Bool { !effectiveDirectory.isEmpty }

    public static func safeFilename(_ name: String) -> String {
        let unsafe = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = name.unicodeScalars.map { unsafe.contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        let result = cleaned.isEmpty ? "RoonSage playlist" : cleaned
        return String(result.prefix(150))
    }

    /// Computes a POSIX relative path from `baseDir` to `targetPath` (NFC normalized).
    public static func relativePath(from baseDir: String, to targetPath: String) -> String {
        let normBase = baseDir.precomposedStringWithCanonicalMapping
        let normTarget = targetPath.precomposedStringWithCanonicalMapping
        guard normBase.hasPrefix("/"), normTarget.hasPrefix("/") else { return normTarget }
        let baseComps = normBase.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let targetComps = normTarget.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var common = 0
        while common < baseComps.count && common < targetComps.count && baseComps[common] == targetComps[common] {
            common += 1
        }
        let up = Array(repeating: "..", count: baseComps.count - common)
        let down = targetComps[common...]
        let rel = (up + down).joined(separator: "/")
        return rel.isEmpty ? "." : rel
    }

    private static func cleanLine(_ s: String) -> String {
        s.replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\0", with: "")
    }

    public static func buildM3U8(name: String, tracks: [TrackItem], folder: String) -> (content: String, count: Int) {
        var lines = ["#EXTM3U", "#PLAYLIST:\(cleanLine(name))"]
        var written = 0
        for t in tracks where !t.filePath.isEmpty {
            let rel = cleanLine(relativePath(from: folder, to: t.filePath))
            lines.append("#EXTINF:\(max(0, t.durationSeconds)),\(cleanLine(t.artist)) - \(cleanLine(t.title))")
            lines.append(rel)
            written += 1
        }
        return (lines.joined(separator: "\n") + "\n", written)
    }

    @discardableResult
    public static func writePlaylist(name: String, tracks: [TrackItem], folder: String? = nil) -> WriteResult {
        let targetDir = (folder ?? effectiveDirectory).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetDir.isEmpty else {
            return WriteResult(written: false, path: nil, tracks: 0, error: "roon_playlist_dir is not set")
        }
        let (content, count) = buildM3U8(name: name, tracks: tracks, folder: targetDir)
        guard count > 0 else {
            return WriteResult(written: false, path: nil, tracks: 0, error: "no track file paths available")
        }
        let dirURL = URL(fileURLWithPath: targetDir, isDirectory: true)
        let targetURL = dirURL.appendingPathComponent("\(safeFilename(name)).m3u8")
        do {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            let data = Data(content.utf8)
            try data.write(to: targetURL, options: .atomic)
            return WriteResult(written: true, path: targetURL.path, tracks: count, error: nil)
        } catch {
            return WriteResult(written: false, path: nil, tracks: 0, error: error.localizedDescription)
        }
    }

    /// Writes a playlist from library ids (either form), looking up where the files are.
    @discardableResult
    public static func write(name: String, trackIDs: [String], database: DatabaseManager) async -> WriteResult {
        let byID = Dictionary(await database.unifiedTrackRows().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let items = trackIDs.compactMap { id -> TrackItem? in
            guard let t = byID[TrackKey.internalID(id)], let path = t.filePath else { return nil }
            return TrackItem(filePath: path, artist: t.artist, title: t.title, durationSeconds: Int(t.duration ?? 0))
        }
        return writePlaylist(name: name, tracks: items)
    }

    @discardableResult
    public static func renamePlaylist(old: String, new: String, folder: String? = nil) -> Bool {
        let dir = (folder ?? effectiveDirectory).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dir.isEmpty else { return false }
        let dirURL = URL(fileURLWithPath: dir, isDirectory: true)
        let src = dirURL.appendingPathComponent("\(safeFilename(old)).m3u8")
        let dst = dirURL.appendingPathComponent("\(safeFilename(new)).m3u8")
        guard src != dst, FileManager.default.fileExists(atPath: src.path) else { return false }
        do {
            if FileManager.default.fileExists(atPath: dst.path) {
                try FileManager.default.removeItem(at: dst)
            }
            try FileManager.default.moveItem(at: src, to: dst)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public static func deletePlaylist(name: String, folder: String? = nil) -> Bool {
        let dir = (folder ?? effectiveDirectory).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dir.isEmpty else { return false }
        let target = URL(fileURLWithPath: dir, isDirectory: true)
            .appendingPathComponent("\(safeFilename(name)).m3u8")
        guard FileManager.default.fileExists(atPath: target.path) else { return false }
        return (try? FileManager.default.removeItem(at: target)) != nil
    }
}
