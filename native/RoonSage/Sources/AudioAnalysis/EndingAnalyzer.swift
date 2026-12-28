import Foundation

/// How a song ends, from the last part of its audio.
public struct TrackEnding: Sendable, Equatable {
    public enum Kind: String, Sendable { case fade, cold }
    public let kind: Kind
    /// Seconds between the last moment at full level and the last thing you hear.
    public let windDown: Double

    public init(kind: Kind, windDown: Double) { self.kind = kind; self.windDown = windDown }
}

/// What came of listening to one file.
public enum EndingReading: Sendable, Equatable {
    case measured(TrackEnding)
    /// The file is there but cannot be judged: damaged, silent or too short.
    case unreadable
    /// Not now: the analyzer is paused or the music drive is away. Try again later.
    case unavailable
}

/// Tells a song that fades out from one that stops: a fade is still going down for seconds when the music ends.
/// The approach (level against the loudest part of the tail) follows SUB/WAVE's tail reading (MIT).
public enum EndingAnalyzer {

    /// Enough to hold a long fade and the silence many files end with.
    public static let tailSeconds: Double = 30

    public static func classify(_ samples: [Float], sampleRate: Double) -> TrackEnding? {
        let step = 0.05
        let size = Int(sampleRate * step)
        guard size > 0, samples.count >= size * 100 else { return nil }
        let levels: [Float] = stride(from: 0, through: samples.count - size, by: size).map { start in
            var sum: Float = 0
            for i in start..<(start + size) { sum += samples[i] * samples[i] }
            return (sum / Float(size)).squareRoot()
        }
        guard let peak = levels.max(), peak > 1e-4 else { return nil }
        // Silence after the music does not belong to the ending.
        guard let end = levels.lastIndex(where: { $0 > peak * 0.01 }) else { return nil }
        let from = max(0, end - Int(20 / step))
        let window = Array(levels[from...end])
        guard Double(window.count) * step >= 5 else { return nil }
        let loud = window.sorted()[Int(Double(window.count - 1) * 0.95)]
        guard loud > 0, let lastFull = window.lastIndex(where: { $0 >= loud * 0.6 }) else { return nil }
        let windDown = Double(window.count - 1 - lastFull) * step
        let closing = window.suffix(Int(1.5 / step))
        let level = closing.reduce(0, +) / Float(closing.count) / loud
        return TrackEnding(kind: windDown >= 3 && level < 0.15 ? .fade : .cold, windDown: windDown)
    }
}
