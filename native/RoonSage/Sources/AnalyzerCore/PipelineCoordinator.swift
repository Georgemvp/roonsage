import Foundation

/// Shared, platform-independent pipeline stage metadata used by both the macOS
/// app (`AnalyzerModel`) and headless Linux/Docker server (`HeadlessAnalyzerService`).
public enum PipelineCoordinator {
    public struct StageFlags: Sendable, Equatable {
        public var audio: Bool
        public var loudness: Bool
        public var keys: Bool
        public var identity: Bool
        public var lyrics: Bool
        public var attributes: Bool
        public var tags: Bool
        public var mbGenres: Bool
        public var deezerGenres: Bool
        public var popularity: Bool
        public var calibration: Bool

        public init(
            audio: Bool = false,
            loudness: Bool = false,
            keys: Bool = false,
            identity: Bool = false,
            lyrics: Bool = false,
            attributes: Bool = false,
            tags: Bool = false,
            mbGenres: Bool = false,
            deezerGenres: Bool = false,
            popularity: Bool = false,
            calibration: Bool = false
        ) {
            self.audio = audio
            self.loudness = loudness
            self.keys = keys
            self.identity = identity
            self.lyrics = lyrics
            self.attributes = attributes
            self.tags = tags
            self.mbGenres = mbGenres
            self.deezerGenres = deezerGenres
            self.popularity = popularity
            self.calibration = calibration
        }

        public var isAnyActive: Bool {
            audio || loudness || keys || identity || lyrics || attributes
                || tags || mbGenres || deezerGenres || popularity || calibration
        }

        public var activeNames: [String] {
            var names: [String] = []
            if audio { names.append("audio") }
            if loudness { names.append("loudness") }
            if keys { names.append("keys") }
            if identity { names.append("identity") }
            if lyrics { names.append("lyrics") }
            if attributes { names.append("attributes") }
            if tags { names.append("tags") }
            if mbGenres { names.append("mb_genres") }
            if deezerGenres { names.append("deezer_genres") }
            if popularity { names.append("popularity") }
            if calibration { names.append("calibration") }
            return names
        }
    }

    /// Recommended stats cache TTL: shorter while workers actively update rows.
    public static func statsMaxAge(isActive: Bool) -> TimeInterval {
        isActive ? 5 : 30
    }
}
