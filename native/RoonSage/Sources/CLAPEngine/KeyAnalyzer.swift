#if canImport(Accelerate)
import Accelerate
#endif
import AudioAnalysis
import Foundation

/// Musical key from a harmonic pitch-class profile (HPCP-style chroma) matched against key profiles LEARNED
/// from this library, with a confidence that means something.
///
/// Why (measured on the mini, 2026-12-20): the previous Krumhansl chromagram agreed with Essentia's
/// KeyExtractor on ~30% of 22.5k tracks and put 35k of 81k rows in just 10B or 8A. On 2,000 tracks with a
/// clear key (5-fold, held out) this version agrees on 67% where the old one managed 32% of the same tracks;
/// 85% counting the keys a fifth away and the relative key, which mix harmonically; 83% of the tracks it
/// gives a confidence >= 0.7 (about half).
///
/// Method, our own implementation of the published idea (Gómez 2006, harmonic pitch-class profiles):
/// 1. 4096-sample Hann frames, hop 2048, magnitude spectrum; per frame up to 60 spectral peaks (local maxima,
///    parabolic interpolation) between 40 Hz and 5 kHz.
/// 2. One global tuning offset (magnitude-weighted circular mean of the peaks' deviation from A440).
/// 3. Each peak, and its 2nd-4th subharmonics as candidate fundamentals (weight 0.6^(h-1)), adds amplitude²
///    to 36 pitch bins (1/3 semitone) with a cos² window 4/3 semitone wide. Each frame is scaled to max 1,
///    then frames are averaged.
/// 4. The 36-bin profile is correlated with a major and a minor template for each of the 12 roots. The
///    templates are the mean profiles of 2,000 tracks whose key Essentia measured with strength >= 0.7
///    (`native/scripts/key-lab/`); no Essentia code or tables are used.
/// 5. Confidence = estimated chance of agreeing with Essentia, from the margin between the best and the
///    second-best key (logistic fit on held-out tracks).
public struct KeyAnalyzer {

    public struct Estimate: Sendable, Equatable {
        public let rootIndex: Int      // 0 = C … 11 = B
        public let mode: String        // "major" | "minor"
        public let confidence: Double  // 0…1, chance this agrees with Essentia's KeyExtractor
    }

    /// Stored in `track_features.key_model`, so consumers can tell these keys from the old Krumhansl ones.
    public static let model = "hpcp-learned-v1"

    static let frameSize = 4096
    static let hop = 2048
    static let bins = 36

    /// Returns the tonic pitch class (0 = C … 11 = B) and mode. Kept for existing callers.
    public static func detect(_ samples: [Float], sampleRate: Double) -> (rootIndex: Int, mode: String) {
        let e = estimate(samples, sampleRate: sampleRate)
        return (e.rootIndex, e.mode)
    }

    public static func estimate(_ samples: [Float], sampleRate: Double) -> Estimate {
        let profile = pitchProfile(samples, sampleRate: sampleRate)
        guard profile.contains(where: { $0 > 0 }) else { return Estimate(rootIndex: 0, mode: "major", confidence: 0) }
        var scores: [(Double, Int, String)] = []
        for (mode, template) in [("major", KeyTemplates.major), ("minor", KeyTemplates.minor)] {
            for root in 0..<12 {
                scores.append((correlation(rotated(profile, by: root * 3), template), root, mode))
            }
        }
        scores.sort { $0.0 > $1.0 }
        let margin = scores[0].0 - scores[1].0
        let conf = 1 / (1 + exp(-(KeyTemplates.confidenceSlope * margin + KeyTemplates.confidenceBias)))
        return Estimate(rootIndex: scores[0].1, mode: scores[0].2, confidence: conf)
    }

    /// 36-bin pitch-class profile, bin 0 = C (each semitone in three 1/3-semitone bins, the middle one centred).
    public static func pitchProfile(_ samples: [Float], sampleRate: Double) -> [Double] {
        guard samples.count >= frameSize, sampleRate > 0 else { return [Double](repeating: 0, count: bins) }
        let peaks = spectralPeaks(samples, sampleRate: sampleRate)
        let tune = tuning(peaks)
        let frames = peaks.count
        var sum = [Double](repeating: 0, count: bins)
        var used = 0
        var frame = [Double](repeating: 0, count: bins)
        let half = (4.0 / 3.0) / 2 * 3  // window half-width in bins
        let reach = Int(half.rounded(.up))
        for f in 0..<frames {
            for k in 0..<bins { frame[k] = 0 }
            for p in peaks[f] {
                for h in 1...4 {
                    let w = pow(0.6, Double(h - 1)) * p.amp * p.amp
                    var pos = (36 * log2(p.freq / Double(h) / 440.0) - 3 * tune).truncatingRemainder(dividingBy: 36)
                    if pos < 0 { pos += 36 }
                    let centre = pos.rounded()
                    for off in -reach...reach {
                        var b = (centre + Double(off)).truncatingRemainder(dividingBy: 36)
                        if b < 0 { b += 36 }
                        var d = (pos - b + 18).truncatingRemainder(dividingBy: 36)
                        if d < 0 { d += 36 }
                        d = abs(d - 18)
                        guard d < half else { continue }
                        let c = cos(Double.pi / 2 * d / half)
                        frame[Int(b)] += c * c * w
                    }
                }
            }
            guard let mx = frame.max(), mx > 0 else { continue }
            for k in 0..<bins { sum[k] += frame[k] / mx }
            used += 1
        }
        guard used > 0 else { return sum }
        // bin 0 = A so far; rotate so bin 0 = C (A + 3 semitones = 9 bins)
        return rotated(sum.map { $0 / Double(used) }, by: 9)
    }

    struct Peak { let freq: Double; let amp: Double }

    /// Per frame up to 60 strongest local maxima between 40 Hz and 5 kHz, parabolically interpolated on log
    /// magnitude. Magnitudes on numpy's rfft scale (vDSP's packed FFT is 2x), so the 1e-4 floor matches the lab.
    static func spectralPeaks(_ samples: [Float], sampleRate: Double) -> [[Peak]] {
        let fft = RealFFT(size: frameSize)
        // symmetric Hann, as numpy.hanning
        let window = (0..<frameSize).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(frameSize - 1))) }
        let k0 = Int(40 * Double(frameSize) / sampleRate)
        let k1 = min(Int(5000 * Double(frameSize) / sampleRate) + 1, frameSize / 2 - 2)
        var out: [[Peak]] = []
        out.reserveCapacity(max(0, (samples.count - frameSize) / hop + 1))
        var frame = [Float](repeating: 0, count: frameSize)
        var mag = [Float](repeating: 0, count: frameSize / 2)
        var i = 0
        samples.withUnsafeBufferPointer { sPtr in
            guard let sBase = sPtr.baseAddress else { return }
            while i + frameSize <= samples.count {
                vDSP_vmul(sBase + i, 1, window, 1, &frame, 1, vDSP_Length(frameSize))
                fft.magnitudes(frame, into: &mag)
                var found: [Peak] = []
                found.reserveCapacity(64)
                for k in max(k0, 1)..<k1 {  // same bins as the lab: k0 … k1-1
                    let a = Double(mag[k - 1]) * 0.5, b = Double(mag[k]) * 0.5, c = Double(mag[k + 1]) * 0.5
                    guard b > a, b >= c, b > 1e-4 else { continue }
                    let la = log(a + 1e-12), lb = log(b + 1e-12), lc = log(c + 1e-12)
                    let den = la - 2 * lb + lc
                    var delta = abs(den) > 1e-12 ? 0.5 * (la - lc) / den : 0
                    delta = min(max(delta.isFinite ? delta : 0, -0.5), 0.5)
                    found.append(Peak(freq: (Double(k) + delta) * sampleRate / Double(frameSize),
                                      amp: exp(lb - 0.25 * (la - lc) * delta)))
                }
                if found.count > 60 {
                    found.sort { $0.amp > $1.amp }
                    found = Array(found.prefix(60))
                }
                out.append(found)
                i += hop
            }
        }
        return out
    }

    /// Deviation from A440 equal temperament in semitones (-0.5…0.5): magnitude-weighted circular mean.
    static func tuning(_ peaks: [[Peak]]) -> Double {
        var re = 0.0, im = 0.0
        for frame in peaks {
            for p in frame {
                let st = 12 * log2(p.freq / 440.0)
                let ang = 2 * Double.pi * (st - st.rounded())
                re += p.amp * cos(ang)
                im += p.amp * sin(ang)
            }
        }
        return re == 0 && im == 0 ? 0 : atan2(im, re) / (2 * Double.pi)
    }

    static func rotated(_ v: [Double], by n: Int) -> [Double] {
        let c = v.count
        return (0..<c).map { v[(($0 + n) % c + c) % c] }
    }

    static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let n = Double(a.count)
        let ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n
        var num = 0.0, da = 0.0, db = 0.0
        for i in 0..<a.count {
            let x = a[i] - ma, y = b[i] - mb
            num += x * y; da += x * x; db += y * y
        }
        let den = (da * db).squareRoot()
        return den > 0 ? num / den : 0
    }
}
