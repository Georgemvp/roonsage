@testable import CLAPEngine
import AudioAnalysis
import Foundation
import XCTest

/// The learned HPCP key estimator (KeyAnalyzer + KeyTemplates). Real-music accuracy is measured in
/// native/scripts/key-lab/ against Essentia; these pin the behaviour that must hold for any template set.
final class KeyAnalyzerTests: XCTestCase {

    private let sr = 22050.0

    /// A I–IV–V–I (major) or i–iv–V–i (minor) cadence in `root`, each chord 1.5 s of harmonic-rich tones,
    /// played twice, optionally detuned by `cents`.
    private func cadence(root: Int, minor: Bool, cents: Double = 0) -> [Float] {
        let third = minor ? 3 : 4
        let chords: [[Int]] = [[0, third, 7], [5, 5 + (minor ? 3 : 4), 12], [7, 11, 14], [0, third, 7]]
        let chordLen = Int(sr * 1.5)
        var s: [Float] = []
        for _ in 0..<2 {
            for chord in chords {
                var block = [Float](repeating: 0, count: chordLen)
                // bass note an octave down plus the triad
                for (i, semis) in ([chord[0] - 12] + chord).enumerated() {
                    let f0 = 261.63 * pow(2, (Double(root + semis) + cents / 100) / 12)
                    for h in 1...4 {
                        let w = 2 * Double.pi * f0 * Double(h) / sr
                        let a = (i == 0 ? 0.8 : 0.5) / Double(h)
                        for n in 0..<chordLen { block[n] += Float(a * sin(w * Double(n))) }
                    }
                }
                s += block
            }
        }
        let peak = s.map { abs($0) }.max() ?? 1
        return s.map { $0 / peak }
    }

    func testFindsMajorCadenceInEveryKey() {
        for root in 0..<12 {
            let e = KeyAnalyzer.estimate(cadence(root: root, minor: false), sampleRate: sr)
            XCTAssertEqual(e.rootIndex, root, "major root \(root): got \(e.rootIndex) \(e.mode)")
            XCTAssertEqual(e.mode, "major", "major root \(root)")
        }
    }

    func testFindsMinorCadenceInEveryKey() {
        for root in 0..<12 {
            let e = KeyAnalyzer.estimate(cadence(root: root, minor: true), sampleRate: sr)
            XCTAssertEqual(e.rootIndex, root, "minor root \(root): got \(e.rootIndex) \(e.mode)")
            XCTAssertEqual(e.mode, "minor", "minor root \(root)")
        }
    }

    func testSurvivesDetunedRecording() {
        // A recording a third of a semitone sharp must not be read a semitone up.
        let e = KeyAnalyzer.estimate(cadence(root: 2, minor: false, cents: 30), sampleRate: sr)
        XCTAssertEqual(e.rootIndex, 2)
        XCTAssertEqual(e.mode, "major")
    }

    func testSilenceHasNoConfidence() {
        let e = KeyAnalyzer.estimate([Float](repeating: 0, count: Int(sr * 5)), sampleRate: sr)
        XCTAssertEqual(e.confidence, 0)
        let short = KeyAnalyzer.estimate([Float](repeating: 0.1, count: 100), sampleRate: sr)
        XCTAssertEqual(short.confidence, 0)
    }

    func testConfidenceIsAProbabilityThatGrowsWithTheMargin() {
        let e = KeyAnalyzer.estimate(cadence(root: 7, minor: false), sampleRate: sr)
        XCTAssert((0...1).contains(e.confidence))
        XCTAssertGreaterThan(KeyTemplates.confidenceSlope, 0, "a wider margin must mean more confidence")
    }

    func testTemplatesLookLikeKeys() {
        XCTAssertEqual(KeyTemplates.major.count, 36)
        XCTAssertEqual(KeyTemplates.minor.count, 36)
        func semitone(_ t: [Double]) -> [Double] {
            var out = [Double](repeating: 0, count: 12)
            for (i, v) in t.enumerated() { out[i / 3] += v }
            return out
        }
        let major = semitone(KeyTemplates.major), minor = semitone(KeyTemplates.minor)
        // The tonic is the strongest pitch class, the fifth is above the tritone, and the mode shows in the third.
        XCTAssertEqual(major.firstIndex(of: major.max()!), 0)
        XCTAssertEqual(minor.firstIndex(of: minor.max()!), 0)
        XCTAssertGreaterThan(major[7], major[6])
        XCTAssertGreaterThan(major[4], major[3])
        XCTAssertGreaterThan(minor[3], minor[4])
    }

    func testDetectStillReportsTheEstimate() {
        let samples = cadence(root: 9, minor: true)
        let d = KeyAnalyzer.detect(samples, sampleRate: sr)
        let e = KeyAnalyzer.estimate(samples, sampleRate: sr)
        XCTAssertEqual(d.rootIndex, e.rootIndex)
        XCTAssertEqual(d.mode, e.mode)
    }
}
