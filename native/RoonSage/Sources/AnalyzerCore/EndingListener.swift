import AudioAnalysis
import CLAPEngine
import Foundation

/// Reads the last seconds of a file and says how the song ends.
public enum EndingListener {
    public static func measure(_ path: String?) async -> EndingReading {
        guard let path else { return .unreadable }
        guard !MusicVolume.isMissing(for: path) else { return .unavailable }
        guard FileManager.default.fileExists(atPath: path) else { return .unreadable }
        return await Task.detached(priority: .background) {
            autoreleasepool {
                guard let audio = try? AudioDecoder.decode(
                    url: URL(fileURLWithPath: path), targetSampleRate: 22_050, maxSeconds: EndingAnalyzer.tailSeconds, startFraction: 1),
                    let ending = EndingAnalyzer.classify(audio.samples, sampleRate: 22_050) else { return .unreadable }
                return .measured(ending)
            }
        }.value
    }
}
