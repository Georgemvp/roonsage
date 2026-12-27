import AudioAnalysis
#if canImport(Accelerate)
import Accelerate

/// Reusable real-FFT (power-of-two size) producing a magnitude spectrum.
/// Scratch buffers are allocated once and reused across frames — a hot loop
/// (hundreds of frames per track) no longer churns the allocator.
/// Not thread-safe: use one instance per analysis.
final class RealFFT {
    let n: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private var realp: [Float]
    private var imagp: [Float]

    init(size: Int) {
        precondition(size > 1 && (size & (size - 1)) == 0, "FFT size must be a power of two")
        n = size
        log2n = vDSP_Length(log2(Double(size)).rounded())
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        realp = [Float](repeating: 0, count: size / 2)
        imagp = [Float](repeating: 0, count: size / 2)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Magnitude spectrum (length n/2) of a real frame of length n, written into
    /// `out` (resized to n/2 if needed). Reuses internal scratch buffers.
    func magnitudes(_ frame: [Float], into out: inout [Float]) {
        let half = n / 2
        if out.count != half { out = [Float](repeating: 0, count: half) }
        realp.withUnsafeMutableBufferPointer { rp in
            imagp.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                frame.withUnsafeBufferPointer { fp in
                    fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                out.withUnsafeMutableBufferPointer { op in
                    vDSP_zvabs(&split, 1, op.baseAddress!, 1, vDSP_Length(half))
                }
            }
        }
    }

    /// Convenience allocating variant.
    func magnitudes(_ frame: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: n / 2)
        magnitudes(frame, into: &out)
        return out
    }

    /// Power spectrum (length n/2 + 1) of an already-windowed real frame,
    /// matching numpy's `np.abs(np.fft.rfft(x))**2`. Unlike `magnitudes` this
    /// keeps DC (bin 0) and Nyquist (bin n/2) as *separate* bins and undoes the
    /// ×2 scaling vDSP's packed real FFT applies — required for an exact match
    /// against the CLAP mel front-end. `out` is resized to n/2 + 1 if needed.
    func powerSpectrum(_ frame: [Float], into out: inout [Float]) {
        let half = n / 2
        if out.count != half + 1 { out = [Float](repeating: 0, count: half + 1) }
        realp.withUnsafeMutableBufferPointer { rp in
            imagp.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                frame.withUnsafeBufferPointer { fp in
                    fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                // Packed format: realp[0] = 2·DC, imagp[0] = 2·Nyquist; bins
                // 1..half-1 are the usual complex pairs scaled by 2.
                out.withUnsafeMutableBufferPointer { op in
                    let dc = rp[0] * 0.5
                    let nyq = ip[0] * 0.5
                    op[0] = dc * dc
                    op[half] = nyq * nyq
                    for k in 1..<half {
                        let re = rp[k] * 0.5
                        let im = ip[k] * 0.5
                        op[k] = re * re + im * im
                    }
                }
            }
        }
    }
}

#else
import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Pure-Swift iterative radix-2 Cooley-Tukey real FFT for Linux (mirrors vDSP scaling).
final class RealFFT {
    let n: Int
    private var re: [Float]
    private var im: [Float]
    private let bitRev: [Int]
    private let twCos: [Float]
    private let twSin: [Float]

    init(size: Int) {
        precondition(size > 1 && (size & (size - 1)) == 0, "FFT size must be a power of two")
        n = size
        re = [Float](repeating: 0, count: size)
        im = [Float](repeating: 0, count: size)
        let bits = Int(log2(Double(size)).rounded())
        var rev = [Int](repeating: 0, count: size)
        for i in 0..<size {
            var x = i, y = 0
            for _ in 0..<bits { y = (y << 1) | (x & 1); x >>= 1 }
            rev[i] = y
        }
        bitRev = rev
        var c = [Float](repeating: 0, count: size / 2)
        var s = [Float](repeating: 0, count: size / 2)
        for k in 0..<(size / 2) {
            let angle = -2.0 * Double.pi * Double(k) / Double(size)
            c[k] = Float(cos(angle))
            s[k] = Float(sin(angle))
        }
        twCos = c
        twSin = s
    }

    private func transform(_ frame: [Float]) {
        for i in 0..<n {
            re[bitRev[i]] = frame[i]
            im[bitRev[i]] = 0
        }
        var len = 2
        while len <= n {
            let half = len >> 1
            let step = n / len
            var start = 0
            while start < n {
                for k in 0..<half {
                    let tw = k * step
                    let wr = twCos[tw], wi = twSin[tw]
                    let i0 = start + k
                    let i1 = i0 + half
                    let tr = wr * re[i1] - wi * im[i1]
                    let ti = wr * im[i1] + wi * re[i1]
                    re[i1] = re[i0] - tr
                    im[i1] = im[i0] - ti
                    re[i0] += tr
                    im[i0] += ti
                }
                start += len
            }
            len <<= 1
        }
    }

    func magnitudes(_ frame: [Float], into out: inout [Float]) {
        let half = n / 2
        if out.count != half { out = [Float](repeating: 0, count: half) }
        transform(frame)
        let dc = re[0], nyq = re[half]
        out[0] = 2.0 * (dc * dc + nyq * nyq).squareRoot()
        for k in 1..<half {
            out[k] = 2.0 * (re[k] * re[k] + im[k] * im[k]).squareRoot()
        }
    }

    func magnitudes(_ frame: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: n / 2)
        magnitudes(frame, into: &out)
        return out
    }

    func powerSpectrum(_ frame: [Float], into out: inout [Float]) {
        let half = n / 2
        if out.count != half + 1 { out = [Float](repeating: 0, count: half + 1) }
        transform(frame)
        out[0] = re[0] * re[0]
        out[half] = re[half] * re[half]
        for k in 1..<half {
            out[k] = re[k] * re[k] + im[k] * im[k]
        }
    }
}
#endif

func hannWindow(_ n: Int) -> [Float] {
    var w = [Float](repeating: 0, count: n)
    vDSP_hann_window(&w, vDSP_Length(n), Int32(vDSP_HANN_NORM))
    return w
}
