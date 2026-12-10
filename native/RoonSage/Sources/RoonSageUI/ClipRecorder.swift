import AVFoundation
import Foundation
import Observation

/// Records a short microphone clip for "search by recording" (Luister mee).
///
/// AAC in an .m4a, mono, 44.1 kHz: small enough to upload in a moment (~0.3 MB for
/// 15 s) and decoded by the analyzer exactly like a library file. The clip lives in
/// the temp directory; the caller deletes it after the search.
@MainActor
@Observable
public final class ClipRecorder: NSObject, AVAudioRecorderDelegate {
    public enum State: Equatable { case idle, recording(secondsLeft: Int), denied, failed }

    public private(set) var state: State = .idle
    public static let defaultSeconds = 15

    private var recorder: AVAudioRecorder?
    private var ticker: Task<Void, Never>?
    private var finished: ((URL?) -> Void)?

    public override init() { super.init() }

    /// Ask for the microphone, record `seconds`, then call `done` with the clip
    /// (nil when permission is refused or recording failed).
    public func record(seconds: Int = ClipRecorder.defaultSeconds, done: @escaping (URL?) -> Void) {
        guard recorder == nil else { return }
        finished = done
        Task {
            guard await Self.microphoneAllowed() else {
                state = .denied
                finish(nil)
                return
            }
            start(seconds: seconds)
        }
    }

    public func cancel() {
        recorder?.stop()
        finish(nil)
    }

    private func start(seconds: Int) {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        try? session.setActive(true)
        #endif
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("luister-mee-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        guard let r = try? AVAudioRecorder(url: url, settings: settings) else {
            state = .failed
            finish(nil)
            return
        }
        r.delegate = self
        recorder = r
        guard r.record(forDuration: TimeInterval(seconds)) else {
            state = .failed
            finish(nil)
            return
        }
        state = .recording(secondsLeft: seconds)
        ticker = Task { [weak self] in
            for left in stride(from: seconds - 1, through: 1, by: -1) {
                try? await Task.sleep(for: .seconds(1))
                guard let self, case .recording = self.state else { return }
                self.state = .recording(secondsLeft: left)
            }
        }
    }

    nonisolated public func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let url = recorder.url
        Task { @MainActor in self.finish(flag ? url : nil) }
    }

    nonisolated public func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in
            self.state = .failed
            self.finish(nil)
        }
    }

    private func finish(_ url: URL?) {
        ticker?.cancel()
        ticker = nil
        recorder = nil
        if case .recording = state { state = .idle }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        let done = finished
        finished = nil
        done?(url)
    }

    private static func microphoneAllowed() async -> Bool {
        #if os(iOS)
        return await AVAudioApplication.requestRecordPermission()
        #else
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
        #endif
    }
}
