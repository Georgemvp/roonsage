#if canImport(AVFoundation)
import AVFoundation
#endif
import Foundation

public enum AudioDecodeError: LocalizedError, Equatable {
    case formatFailed
    case converterFailed
    /// No bytes, or only zeros: a download that never got its contents.
    case empty
    case notAudio
    /// Playable up to this percentage of the track.
    case damaged(percent: Int)

    /// Stored with the file; the web app recognises these sentences to translate them.
    public var errorDescription: String? {
        switch self {
        case .formatFailed: "Unsupported audio format"
        case .converterFailed: "Audio conversion failed"
        case .empty: "Empty file"
        case .notAudio: "Not a readable audio file"
        case .damaged(let percent): "Damaged after \(percent)%"
        }
    }

    /// Why a file could not be opened, or nil when its first bytes can't be read either (a hiccup of the drive).
    static func opening(_ url: URL) -> AudioDecodeError? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do { return try (handle.read(upToCount: 4096) ?? Data()).contains { $0 != 0 } ? .notAudio : .empty } catch { return nil }
    }
}

public struct DecodedAudio: Sendable {
    public let samples: [Float]      // mono (possibly an excerpt)
    public let sampleRate: Double
    public var fullDurationSec: Double = 0   // duration of the WHOLE track
    public var duration: Double { sampleRate > 0 ? Double(samples.count) / sampleRate : 0 }
}

#if canImport(AVFoundation)

/// Decodes any AVFoundation-supported file (FLAC/ALAC/AAC/MP3/WAV/AIFF on
/// modern macOS) to mono Float32 at a target analysis sample rate.
public struct AudioDecoder {

    /// Decode (optionally just an excerpt) to mono Float32 at `targetSampleRate`.
    /// `maxSeconds > 0` reads only a bounded segment starting at `startFraction`
    /// of the track — far less I/O on slow drives, and representative for
    /// BPM/key/energy. `startFraction` is clamped so the window fits.
    public static func decode(
        url: URL,
        targetSampleRate: Double = 22050,
        maxSeconds: Double = 0,
        startFraction: Double = 0
    ) throws -> DecodedAudio {
        var samples = [Float]()
        let fullDuration = try streamConvert(
            url: url, targetSampleRate: targetSampleRate,
            maxSeconds: maxSeconds, startFraction: startFraction,
            onEstimate: { samples.reserveCapacity($0) },
            onChunk: { samples.append(contentsOf: $0) })
        return DecodedAudio(samples: samples, sampleRate: targetSampleRate, fullDurationSec: fullDuration)
    }

    /// Decode to mono Float32 and emit fixed-size overlapping windows WITHOUT ever
    /// holding the whole track in memory — the bounded-footprint path for CLAP's
    /// full-track embedding (a 30-min hi-res track is otherwise ~345 MB of PCM per
    /// in-flight file). Windows are `windowSamples` long, advanced by `hopSamples`,
    /// starting at absolute samples 0, hop, 2·hop, …, PLUS a final flush-to-end
    /// window `[total-windowSamples, total)` when the last hop didn't already land
    /// there — reproducing `CLAPModel.embedWindowed`'s window set exactly, so the
    /// mean-direction embedding is byte-identical to the decode-all path. Tracks
    /// shorter than one window emit a single (short) window covering everything.
    ///
    /// `emit` receives each window as its own `[Float]`; peak memory is one window
    /// plus a bounded sliding buffer, not the full track.
    public static func decodeWindows(
        url: URL,
        targetSampleRate: Double,
        windowSamples: Int,
        hopSamples: Int,
        maxSeconds: Double = 0,
        _ emit: (_ window: [Float]) throws -> Void
    ) throws {
        precondition(windowSamples > 0 && hopSamples > 0, "window/hop must be positive")
        let w = windowSamples, hop = hopSamples
        var buf = [Float]()            // sliding buffer; buf[0] is absolute index `bufStart`
        var bufStart = 0               // absolute index of buf[0]
        var total = 0                  // total samples produced so far (== bufStart + buf.count)
        var nextStart = 0              // next window start to emit (absolute)
        var lastEmitted = -1           // last emitted absolute start (for the tail check)

        _ = try streamConvert(
            url: url, targetSampleRate: targetSampleRate,
            maxSeconds: maxSeconds, startFraction: 0,
            onChunk: { chunk in
                buf.append(contentsOf: chunk)
                total += chunk.count
                while nextStart + w <= total {                 // a full window is available
                    let lo = nextStart - bufStart
                    try emit(Array(buf[lo..<lo + w]))
                    lastEmitted = nextStart
                    nextStart += hop
                    // Compact the front, but retain the trailing `w` samples so the
                    // EOF tail window is always reconstructable. keepFrom == nextStart
                    // during steady streaming (total-w is ahead of nextStart).
                    let keepFrom = min(nextStart, max(0, total - w))
                    if keepFrom > bufStart {
                        buf.removeFirst(keepFrom - bufStart)
                        bufStart = keepFrom
                    }
                }
            })

        if lastEmitted < 0 {
            // Track shorter than one window (or empty): emit everything once, mirroring
            // embedWindowed's `guard samples.count > w else { embed(samples:) }`.
            if !buf.isEmpty { try emit(Array(buf[0..<buf.count])) }
            return
        }
        let tail = total - w
        if tail > lastEmitted && tail >= bufStart {            // flush-to-end window
            let lo = tail - bufStart
            try emit(Array(buf[lo..<lo + w]))
        }
    }

    /// Single-pass decode: reads and decodes the file ONCE at `clapSampleRate`
    /// (48 kHz), simultaneously streaming overlapping CLAP windows AND
    /// downsampling in-memory to `analysisSampleRate` (22.05 kHz) for tempo,
    /// key, energy and loudness. Cuts disk I/O and decode CPU roughly in half.
    public static func decodeSinglePass(
        url: URL,
        analysisSampleRate: Double = 22050,
        analysisMaxSeconds: Double = 0,
        clapSampleRate: Double = 48000,
        clapWindowSamples: Int = 480_000,
        clapHopSamples: Int = 240_000,
        clapMaxSeconds: Double = 1800,
        onClapWindow: (_ window: [Float]) throws -> Void
    ) throws -> DecodedAudio {
        precondition(clapWindowSamples > 0 && clapHopSamples > 0, "window/hop must be positive")
        guard let srcFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: clapSampleRate,
                                            channels: 1, interleaved: false),
              let dstFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: analysisSampleRate,
                                            channels: 1, interleaved: false),
              let downsampler = AVAudioConverter(from: srcFormat, to: dstFormat) else {
            throw AudioDecodeError.converterFailed
        }

        let w = clapWindowSamples, hop = clapHopSamples
        var clapBuf = [Float]()
        var bufStart = 0
        var totalClap = 0
        var nextStart = 0
        var lastEmitted = -1

        var analysisSamples = [Float]()
        let maxAnalysisSamples = analysisMaxSeconds > 0 ? Int(analysisMaxSeconds * analysisSampleRate) : Int.max
        let ratio = analysisSampleRate / clapSampleRate
        let needResample = abs(analysisSampleRate - clapSampleRate) > 1.0

        func emitDownsampled(_ chunk: UnsafeBufferPointer<Float>) {
            guard analysisSamples.count < maxAnalysisSamples, !chunk.isEmpty else { return }
            if !needResample {
                let take = min(chunk.count, maxAnalysisSamples - analysisSamples.count)
                analysisSamples.append(contentsOf: chunk[0..<take])
                return
            }
            let inCount = AVAudioFrameCount(chunk.count)
            guard let inBuf = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: inCount),
                  let inCh = inBuf.floatChannelData?[0] else { return }
            inBuf.frameLength = inCount
            inCh.update(from: chunk.baseAddress!, count: chunk.count)

            let outCap = AVAudioFrameCount(Double(chunk.count) * ratio) + 64
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: outCap) else { return }
            var fed = false
            var convErr: NSError?
            downsampler.convert(to: outBuf, error: &convErr) { _, outStatus in
                if !fed {
                    fed = true
                    outStatus.pointee = .haveData
                    return inBuf
                }
                outStatus.pointee = .noDataNow
                return nil
            }
            let produced = Int(outBuf.frameLength)
            if convErr == nil, produced > 0, let outCh = outBuf.floatChannelData?[0] {
                let take = min(produced, maxAnalysisSamples - analysisSamples.count)
                analysisSamples.append(contentsOf: UnsafeBufferPointer(start: outCh, count: take))
            }
        }

        let fullDuration = try streamConvert(
            url: url,
            targetSampleRate: clapSampleRate,
            maxSeconds: clapMaxSeconds,
            startFraction: 0,
            onEstimate: { est in
                let estAnalysis = min(maxAnalysisSamples == Int.max ? Int.max : maxAnalysisSamples,
                                      Int(Double(est) * ratio) + 4096)
                if estAnalysis > 0 && estAnalysis < 100_000_000 {
                    analysisSamples.reserveCapacity(estAnalysis)
                }
            },
            onChunk: { chunk in
                emitDownsampled(chunk)
                clapBuf.append(contentsOf: chunk)
                totalClap += chunk.count
                while nextStart + w <= totalClap {
                    let lo = nextStart - bufStart
                    try onClapWindow(Array(clapBuf[lo..<lo + w]))
                    lastEmitted = nextStart
                    nextStart += hop
                    let keepFrom = min(nextStart, max(0, totalClap - w))
                    if keepFrom > bufStart {
                        clapBuf.removeFirst(keepFrom - bufStart)
                        bufStart = keepFrom
                    }
                }
            }
        )

        if lastEmitted < 0 {
            if !clapBuf.isEmpty { try onClapWindow(Array(clapBuf[0..<clapBuf.count])) }
        } else {
            let tail = totalClap - w
            if tail > lastEmitted && tail >= bufStart {
                let lo = tail - bufStart
                try onClapWindow(Array(clapBuf[lo..<lo + w]))
            }
        }

        return DecodedAudio(samples: analysisSamples, sampleRate: analysisSampleRate, fullDurationSec: fullDuration)
    }

    /// A failed read with under a second to go is the end of the track; with more to go the file is damaged or cut off.
    static func isEndOfTrack(missing: AVAudioFrameCount, of total: AVAudioFrameCount, sampleRate: Double) -> Bool {
        missing < total && Double(missing) < sampleRate
    }

    /// Shared read+convert engine for `decode` and `decodeWindows`. Reads the file
    /// in chunks, converts to mono Float32 at `targetSampleRate`, and hands each
    /// produced buffer to `onChunk`. `onEstimate` (optional) receives an output-size
    /// hint before the loop so callers that accumulate can reserve capacity.
    /// Returns the WHOLE track's duration in seconds. The sample stream is identical
    /// regardless of the sink, so both callers see the same PCM.
    @discardableResult
    private static func streamConvert(
        url: URL,
        targetSampleRate: Double,
        maxSeconds: Double,
        startFraction: Double,
        onEstimate: (_ estimatedOutputSamples: Int) -> Void = { _ in },
        onChunk: (_ chunk: UnsafeBufferPointer<Float>) throws -> Void
    ) throws -> Double {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw AudioDecodeError.opening(url) ?? error }
        let inFormat = file.processingFormat
        let totalFrames = AVAudioFrameCount(file.length)
        guard totalFrames > 0 else { return 0 }

        var startFrame: AVAudioFramePosition = 0
        var framesToRead = totalFrames
        if maxSeconds > 0 {
            let want = AVAudioFrameCount(maxSeconds * inFormat.sampleRate)
            if want < totalFrames {
                framesToRead = want
                let raw = AVAudioFramePosition(Double(totalFrames) * max(0, min(1, startFraction)))
                startFrame = max(0, min(raw, AVAudioFramePosition(totalFrames - want)))
            }
        }

        guard let outFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw AudioDecodeError.converterFailed
        }

        // Chunked read+convert: a whole hi-res track no longer needs one giant
        // input buffer (a 20-min 192 kHz stereo file would be ~1.8 GB one-shot).
        // The converter keeps its resample state across chunks, so the output
        // matches the previous single-shot path.
        let chunkFrames: AVAudioFrameCount = 1 << 18   // input frames per read (~1.4-6 s; a few MB)
        var remaining = framesToRead
        if startFrame > 0 { file.framePosition = startFrame }

        let ratio = targetSampleRate / inFormat.sampleRate
        onEstimate(Int(Double(framesToRead) * ratio) + 8192)
        let outCapacity = AVAudioFrameCount(Double(chunkFrames) * ratio) + 8192
        var readError: Error?

        // Reuse the output buffer across chunks and drain ObjC temporaries per
        // iteration so long hi-res tracks stay bounded to one chunk in memory.
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCapacity) else {
            throw AudioDecodeError.formatFailed
        }

        // chunkFrames=4: framesToRead=0 -> 0 reads; 3 -> read 3, EOS; 9 -> 4+4+1, EOS.
        conversion: while true {
            var shouldBreak = false
            var loopError: Error?
            try autoreleasepool {
                outBuf.frameLength = 0
                var convErr: NSError?
                let status = converter.convert(to: outBuf, error: &convErr) { _, outStatus in
                    guard remaining > 0, readError == nil else { outStatus.pointee = .endOfStream; return nil }
                    let toRead = min(chunkFrames, remaining)
                    guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: toRead) else {
                        readError = AudioDecodeError.formatFailed
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    do { try file.read(into: inBuf, frameCount: toRead) } catch {
                        // FLAC in a fragmented MP4 (downloads from streaming services): `length` counts up to one block too
                        // many, so the last read fails — without an NSError — with everything else already decoded.
                        if isEndOfTrack(missing: remaining, of: framesToRead, sampleRate: inFormat.sampleRate) {
                            remaining = 0
                        } else {
                            let good = Double(startFrame) + Double(framesToRead - remaining)
                            readError = AudioDecodeError.damaged(percent: Int(good / Double(totalFrames) * 100))
                        }
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    guard inBuf.frameLength > 0 else { remaining = 0; outStatus.pointee = .endOfStream; return nil }
                    remaining -= min(remaining, inBuf.frameLength)   // min() guards UInt32 underflow
                    outStatus.pointee = .haveData
                    return inBuf
                }
                if let convErr { loopError = convErr; return }
                if let readError { loopError = readError; return }
                let produced = Int(outBuf.frameLength)
                if produced > 0, let ch = outBuf.floatChannelData?[0] {
                    try onChunk(UnsafeBufferPointer(start: ch, count: produced))
                }
                switch status {
                case .endOfStream, .error: shouldBreak = true
                default: if produced == 0 { shouldBreak = true }   // defensive: no progress
                }
            }
            if let loopError { throw loopError }
            if shouldBreak { break conversion }
        }

        return Double(totalFrames) / inFormat.sampleRate
    }
}
#else
/// Linux audio decoder powered by `ffmpeg` / `ffprobe` streaming mono Float32 PCM over a pipe.
public struct AudioDecoder {
    private static func findExecutable(_ name: String) -> String? {
        for dir in ["/usr/bin", "/usr/local/bin", "/opt/homebrew/bin"] {
            let p = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    public static func probeDuration(url: URL) -> Double {
        guard let ffprobe = findExecutable("ffprobe") else { return 0 }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffprobe)
        proc.arguments = ["-v", "error", "-show_entries", "format=duration",
                          "-of", "default=noprint_wrappers=1:nokey=1", url.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return 0 }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return 0 }
        return Double(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    public static func decode(
        url: URL,
        targetSampleRate: Double = 22050,
        maxSeconds: Double = 0,
        startFraction: Double = 0
    ) throws -> DecodedAudio {
        var samples = [Float]()
        let fullDuration = try streamConvert(
            url: url, targetSampleRate: targetSampleRate,
            maxSeconds: maxSeconds, startFraction: startFraction,
            onChunk: { samples.append(contentsOf: $0) }
        )
        return DecodedAudio(samples: samples, sampleRate: targetSampleRate, fullDurationSec: fullDuration)
    }

    public static func decodeWindows(
        url: URL,
        targetSampleRate: Double,
        windowSamples: Int,
        hopSamples: Int,
        maxSeconds: Double = 0,
        _ emit: (_ window: [Float]) throws -> Void
    ) throws {
        precondition(windowSamples > 0 && hopSamples > 0, "window/hop must be positive")
        let w = windowSamples, hop = hopSamples
        var buf = [Float]()
        var bufStart = 0, total = 0, nextStart = 0, lastEmitted = -1

        _ = try streamConvert(
            url: url, targetSampleRate: targetSampleRate,
            maxSeconds: maxSeconds, startFraction: 0
        ) { chunk in
            buf.append(contentsOf: chunk)
            total += chunk.count
            while nextStart + w <= total {
                let lo = nextStart - bufStart
                try emit(Array(buf[lo..<lo + w]))
                lastEmitted = nextStart
                nextStart += hop
                let keepFrom = min(nextStart, max(0, total - w))
                if keepFrom > bufStart {
                    buf.removeFirst(keepFrom - bufStart)
                    bufStart = keepFrom
                }
            }
        }
        if lastEmitted < 0 {
            if !buf.isEmpty { try emit(Array(buf)) }
            return
        }
        let tail = total - w
        if tail > lastEmitted && tail >= bufStart {
            let lo = tail - bufStart
            try emit(Array(buf[lo..<lo + w]))
        }
    }

    public static func decodeSinglePass(
        url: URL,
        analysisSampleRate: Double = 22050,
        analysisMaxSeconds: Double = 0,
        clapSampleRate: Double = 48000,
        clapWindowSamples: Int = 480_000,
        clapHopSamples: Int = 240_000,
        clapMaxSeconds: Double = 1800,
        onClapWindow: (_ window: [Float]) throws -> Void
    ) throws -> DecodedAudio {
        let w = clapWindowSamples, hop = clapHopSamples
        var clapBuf = [Float]()
        var bufStart = 0, totalClap = 0, nextStart = 0, lastEmitted = -1
        var analysisSamples = [Float]()
        let maxAnalysisSamples = analysisMaxSeconds > 0 ? Int(analysisMaxSeconds * analysisSampleRate) : Int.max
        let step = clapSampleRate / max(1.0, analysisSampleRate)
        var nextPos = 0.0
        var globalInIdx = 0

        let fullDuration = try streamConvert(
            url: url, targetSampleRate: clapSampleRate,
            maxSeconds: clapMaxSeconds, startFraction: 0
        ) { chunk in
            // Streaming linear resampler from clapSampleRate -> analysisSampleRate
            if analysisSamples.count < maxAnalysisSamples {
                let chunkStart = Double(globalInIdx)
                let chunkEnd = chunkStart + Double(chunk.count)
                while nextPos < chunkEnd - 1.0 && analysisSamples.count < maxAnalysisSamples {
                    let local = nextPos - chunkStart
                    let i0 = max(0, min(chunk.count - 1, Int(local)))
                    let i1 = min(chunk.count - 1, i0 + 1)
                    let frac = Float(max(0.0, local - Double(i0)))
                    analysisSamples.append(chunk[i0] * (1.0 - frac) + chunk[i1] * frac)
                    nextPos += step
                }
            }
            globalInIdx += chunk.count
            clapBuf.append(contentsOf: chunk)
            totalClap += chunk.count
            while nextStart + w <= totalClap {
                let lo = nextStart - bufStart
                try onClapWindow(Array(clapBuf[lo..<lo + w]))
                lastEmitted = nextStart
                nextStart += hop
                let keepFrom = min(nextStart, max(0, totalClap - w))
                if keepFrom > bufStart {
                    clapBuf.removeFirst(keepFrom - bufStart)
                    bufStart = keepFrom
                }
            }
        }

        if lastEmitted < 0 {
            if !clapBuf.isEmpty { try onClapWindow(Array(clapBuf)) }
        } else {
            let tail = totalClap - w
            if tail > lastEmitted && tail >= bufStart {
                let lo = tail - bufStart
                try onClapWindow(Array(clapBuf[lo..<lo + w]))
            }
        }
        return DecodedAudio(samples: analysisSamples, sampleRate: analysisSampleRate, fullDurationSec: fullDuration)
    }

    @discardableResult
    private static func streamConvert(
        url: URL,
        targetSampleRate: Double,
        maxSeconds: Double,
        startFraction: Double,
        onChunk: (_ chunk: UnsafeBufferPointer<Float>) throws -> Void
    ) throws -> Double {
        guard let ffmpeg = findExecutable("ffmpeg") else { throw AudioDecodeError.converterFailed }
        let fullDuration = probeDuration(url: url)
        var args = ["-v", "error", "-nostdin"]
        if maxSeconds > 0, fullDuration > maxSeconds {
            let start = max(0, min(fullDuration - maxSeconds, fullDuration * max(0, min(1, startFraction))))
            if start > 0.05 { args += ["-ss", String(format: "%.3f", start)] }
            args += ["-t", String(format: "%.3f", maxSeconds)]
        }
        args += ["-i", url.path, "-vn", "-ac", "1", "-ar", "\(Int(targetSampleRate.rounded()))", "-f", "f32le", "pipe:1"]

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpeg)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()

        let fh = pipe.fileHandleForReading
        var carry = Data()
        let byteChunk = 256 * 1024
        while true {
            let data = fh.readData(ofLength: byteChunk)
            if data.isEmpty { break }
            carry.append(data)
            let aligned = (carry.count / 4) * 4
            if aligned > 0 {
                try carry.withUnsafeBytes { raw in
                    let base = raw.baseAddress!.assumingMemoryBound(to: Float.self)
                    try onChunk(UnsafeBufferPointer(start: base, count: aligned / 4))
                }
                if aligned == carry.count { carry.removeAll(keepingCapacity: true) } else { carry = carry.subdata(in: aligned..<carry.count) }
            }
        }
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw AudioDecodeError.formatFailed }
        return fullDuration
    }
}
#endif
