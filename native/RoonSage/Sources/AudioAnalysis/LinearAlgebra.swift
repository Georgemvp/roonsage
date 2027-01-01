#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

/// Deterministic SplitMix64 PRNG (no external dependencies, reproducible across runs).
public struct SplitMix64RNG: Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        self.state = seed
    }

    public mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform double in `[0, 1)`.
    public mutating func nextDouble() -> Double {
        Double(nextUInt64() >> 11) * (1.0 / 9_007_199_254_740_992.0)
    }

    /// Uniform integer in `0..<upperBound`.
    public mutating func nextInt(upperBound: Int) -> Int {
        guard upperBound > 0 else { return 0 }
        return Int(nextUInt64() % UInt64(upperBound))
    }

    /// Standard normal sample via Box-Muller transform.
    public mutating func nextGaussian() -> Double {
        let u1 = max(nextDouble(), 1e-12)
        let u2 = nextDouble()
        return (-2.0 * log(u1)).squareRoot() * cos(2.0 * .pi * u2)
    }
}

/// Pure-Swift Cholesky solver for symmetric positive-definite linear systems `A x = b`.
/// Avoids deprecated CLAPACK (`dgesv_`) on modern Apple SDKs.
public enum CholeskySolver {

    /// Solves `matrix * x = rhs` for an `n × n` symmetric positive-definite matrix (row-major).
    /// Returns `nil` if the matrix is not positive definite even after small diagonal jitter.
    public static func solve(matrix: inout [Double], rhs: [Double], n: Int) -> [Double]? {
        guard n > 0, matrix.count == n * n, rhs.count == n else { return nil }
        for attempt in 0..<4 {
            let jitter = attempt == 0 ? 0.0 : pow(10.0, Double(-9 + attempt * 2))
            if attempt > 0 {
                for i in 0..<n { matrix[i * n + i] += jitter }
            }
            if let x = trySolve(matrix: matrix, rhs: rhs, n: n) {
                return x
            }
        }
        return nil
    }

    private static func trySolve(matrix: [Double], rhs: [Double], n: Int) -> [Double]? {
        var lower = [Double](repeating: 0.0, count: n * n)
        for i in 0..<n {
            for j in 0...i {
                var sum = matrix[i * n + j]
                let rowI = i * n
                let rowJ = j * n
                if j > 0 {
                    for k in 0..<j {
                        sum -= lower[rowI + k] * lower[rowJ + k]
                    }
                }
                if i == j {
                    guard sum > 1e-15, sum.isFinite else { return nil }
                    lower[rowI + j] = sum.squareRoot()
                } else {
                    let diag = lower[rowJ + j]
                    guard diag > 1e-15 else { return nil }
                    lower[rowI + j] = sum / diag
                }
            }
        }

        // Forward substitution: L y = b
        var y = [Double](repeating: 0.0, count: n)
        for i in 0..<n {
            var sum = rhs[i]
            let rowI = i * n
            for k in 0..<i {
                sum -= lower[rowI + k] * y[k]
            }
            y[i] = sum / lower[rowI + i]
        }

        // Back substitution: L^T x = y
        var x = [Double](repeating: 0.0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            var sum = y[i]
            for k in (i + 1)..<n {
                sum -= lower[k * n + i] * x[k]
            }
            x[i] = sum / lower[i * n + i]
        }
        return x.allSatisfy(\.isFinite) ? x : nil
    }
}

/// L2-regularized logistic regression solved with Newton-Raphson (Cholesky Hessian).
/// Matches `backend/audio.py::_logistic` exactly (intercept appended at index `cols`, unpenalized).
public enum LogisticRegression {

    /// Returns `cols + 1` weights `[w_0, ..., w_{cols-1}, bias]`.
    public static func fit(
        xFlat: [Double],
        rows: Int,
        cols: Int,
        y: [Double],
        sampleWeights: [Double]? = nil,
        lambda: Double = 10.0,
        iterations: Int = 12
    ) -> [Double] {
        let p = cols + 1
        guard rows > 0, cols > 0, xFlat.count == rows * cols, y.count == rows else {
            return [Double](repeating: 0.0, count: p)
        }
        // Build augmented row-major design matrix Z = [X, 1]
        var z = [Double](repeating: 1.0, count: rows * p)
        for r in 0..<rows {
            let srcStart = r * cols
            let dstStart = r * p
            z.replaceSubrange(dstStart..<(dstStart + cols), with: xFlat[srcStart..<(srcStart + cols)])
        }

        var w = [Double](repeating: 0.0, count: p)
        var logits = [Double](repeating: 0.0, count: rows)
        var grad = [Double](repeating: 0.0, count: p)
        var hess = [Double](repeating: 0.0, count: p * p)
        var zWeighted = [Double](repeating: 0.0, count: rows * p)
        var diagW = [Double](repeating: 0.0, count: rows)
        var residual = [Double](repeating: 0.0, count: rows)
        var ztRes = [Double](repeating: 0.0, count: p)
        // Hoist transpose buffers once outside the Newton loop to eliminate ~37 GB of churn.
        var zt = [Double](repeating: 0.0, count: p * rows)
        z.withUnsafeBufferPointer { zp in
            vDSP_mtransD(zp.baseAddress!, 1, &zt, 1, vDSP_Length(p), vDSP_Length(rows))
        }
        var zwT = [Double](repeating: 0.0, count: p * rows)

        for _ in 0..<iterations {
            // logits = Z * w
            z.withUnsafeBufferPointer { zp in
                w.withUnsafeBufferPointer { wp in
                    logits.withUnsafeMutableBufferPointer { lp in
                        vDSP_mmulD(
                            zp.baseAddress!, 1,
                            wp.baseAddress!, 1,
                            lp.baseAddress!, 1,
                            vDSP_Length(rows), 1, vDSP_Length(p)
                        )
                    }
                }
            }

            // gradient & diagonal weight vector for Hessian
            for j in 0..<p {
                grad[j] = (j < cols) ? lambda * w[j] : 0.0
            }
            for r in 0..<rows {
                let clipped = min(30.0, max(-30.0, logits[r]))
                let prob = 1.0 / (1.0 + exp(-clipped))
                let sw = sampleWeights?[r] ?? 1.0
                residual[r] = sw * (prob - y[r])
                let hw = max(sw * prob * (1.0 - prob), 0.0)
                diagW[r] = hw
                let rowStart = r * p
                for j in 0..<p {
                    zWeighted[rowStart + j] = z[rowStart + j] * hw
                }
            }

            // grad += Z^T * residual (reusing precomputed Z^T and scratch vector)
            zt.withUnsafeBufferPointer { ztp in
                residual.withUnsafeBufferPointer { rp in
                    ztRes.withUnsafeMutableBufferPointer { gp in
                        vDSP_mmulD(ztp.baseAddress!, 1, rp.baseAddress!, 1, gp.baseAddress!, 1,
                                   vDSP_Length(p), 1, vDSP_Length(rows))
                    }
                }
            }
            for j in 0..<p { grad[j] += ztRes[j] }

            // hess = Z_weighted^T * Z + diag(lambda, ..., lambda, 0) (reusing preallocated zwT)
            zWeighted.withUnsafeBufferPointer { zwp in
                zwT.withUnsafeMutableBufferPointer { zwtp in
                    vDSP_mtransD(zwp.baseAddress!, 1, zwtp.baseAddress!, 1, vDSP_Length(p), vDSP_Length(rows))
                }
            }
            zwT.withUnsafeBufferPointer { zwtp in
                z.withUnsafeBufferPointer { zp in
                    hess.withUnsafeMutableBufferPointer { hp in
                        vDSP_mmulD(
                            zwtp.baseAddress!, 1,
                            zp.baseAddress!, 1,
                            hp.baseAddress!, 1,
                            vDSP_Length(p), vDSP_Length(p), vDSP_Length(rows)
                        )
                    }
                }
            }
            for j in 0..<cols {
                hess[j * p + j] += lambda
            }
            hess[(p - 1) * p + (p - 1)] += 1e-8 // tiny numerical stabilization for intercept

            guard let step = CholeskySolver.solve(matrix: &hess, rhs: grad, n: p) else { break }
            var maxDelta = 0.0
            for j in 0..<p {
                w[j] -= step[j]
                maxDelta = max(maxDelta, abs(step[j]))
            }
            if maxDelta < 1e-6 { break }
        }
        return w
    }

    /// Scores `rows × cols` Float32 matrix with weights `[w_0, ..., w_{cols-1}, bias]`.
    public static func score(xFlat: [Float], rows: Int, cols: Int, weights: [Double]) -> [Float] {
        guard rows > 0, cols > 0, xFlat.count == rows * cols, weights.count == cols + 1 else {
            return [Float](repeating: 0.0, count: max(0, rows))
        }
        let wF = weights.prefix(cols).map { Float($0) }
        var bias = Float(weights[cols])
        var out = [Float](repeating: 0.0, count: rows)
        xFlat.withUnsafeBufferPointer { xp in
            wF.withUnsafeBufferPointer { wp in
                out.withUnsafeMutableBufferPointer { op in
                    vDSP_mmul(
                        xp.baseAddress!, 1,
                        wp.baseAddress!, 1,
                        op.baseAddress!, 1,
                        vDSP_Length(rows), 1, vDSP_Length(cols)
                    )
                    vDSP_vsadd(op.baseAddress!, 1, &bias, op.baseAddress!, 1, vDSP_Length(rows))
                }
            }
        }
        return out
    }

    /// Exact rank-based Mann-Whitney ROC-AUC. Returns `.nan` when only one class is present.
    public static func auc(scores: [Double], labels: [Double]) -> Double {
        let n = scores.count
        guard n > 0, labels.count == n else { return .nan }
        let n1 = labels.reduce(0.0) { $0 + ($1 >= 0.5 ? 1.0 : 0.0) }
        let n0 = Double(n) - n1
        guard n1 > 0, n0 > 0 else { return .nan }
        var order = Array(0..<n)
        order.sort { scores[$0] < scores[$1] }
        // Average ranks for ties
        var rankSumPos = 0.0
        var i = 0
        while i < n {
            var j = i + 1
            while j < n && scores[order[j]] == scores[order[i]] {
                j += 1
            }
            let avgRank = Double(i + j + 1) * 0.5 // 1-indexed average rank
            for k in i..<j where labels[order[k]] >= 0.5 {
                rankSumPos += avgRank
            }
            i = j
        }
        return (rankSumPos - n1 * (n1 + 1.0) * 0.5) / (n1 * n0)
    }

    /// Computes 101 quantile thresholds (`0%, 1%, ..., 100%`) matching `SoundCalibration.Head`.
    public static func quantiles101(values: [Float]) -> [Float] {
        guard !values.isEmpty else { return [] }
        let sorted = values.sorted()
        let maxIdx = Double(sorted.count - 1)
        return (0...100).map { pct in
            let idx = Int((Double(pct) / 100.0 * maxIdx).rounded())
            return sorted[min(sorted.count - 1, max(0, idx))]
        }
    }
}

/// L2-regularized Ridge regression solver `(X^T X + λI) w = X^T y`.
public enum RidgeRegression {
    public static func fit(
        xFlat: [Double],
        rows: Int,
        cols: Int,
        y: [Double],
        lambda: Double = 3.0
    ) -> [Double] {
        guard rows > 0, cols > 0, xFlat.count == rows * cols, y.count == rows else {
            return [Double](repeating: 0.0, count: max(0, cols))
        }
        var xt = [Double](repeating: 0.0, count: cols * rows)
        xFlat.withUnsafeBufferPointer { xp in
            vDSP_mtransD(xp.baseAddress!, 1, &xt, 1, vDSP_Length(cols), vDSP_Length(rows))
        }
        var xtx = [Double](repeating: 0.0, count: cols * cols)
        xFlat.withUnsafeBufferPointer { xp in
            xt.withUnsafeBufferPointer { xtp in
                vDSP_mmulD(
                    xtp.baseAddress!, 1,
                    xp.baseAddress!, 1,
                    &xtx, 1,
                    vDSP_Length(cols), vDSP_Length(cols), vDSP_Length(rows)
                )
            }
        }
        for j in 0..<cols {
            xtx[j * cols + j] += lambda
        }
        var xty = [Double](repeating: 0.0, count: cols)
        xt.withUnsafeBufferPointer { xtp in
            y.withUnsafeBufferPointer { yp in
                vDSP_mmulD(
                    xtp.baseAddress!, 1,
                    yp.baseAddress!, 1,
                    &xty, 1,
                    vDSP_Length(cols), 1, vDSP_Length(rows)
                )
            }
        }
        return CholeskySolver.solve(matrix: &xtx, rhs: xty, n: cols) ?? [Double](repeating: 0.0, count: cols)
    }
}

/// Deterministic PCA reduction producing L2-normalized reduced vectors (`_pca_unit` parity).
/// Uses randomized subspace iteration (Halko-Martinsson-Tropp) with modified Gram-Schmidt.
public enum ReducedEmbeddingSpace {

    public struct Result: Sendable {
        public let rows: Int
        public let dim: Int
        /// Row-major `rows × dim` L2-normalized Float32 matrix.
        public let vectors: [Float]
    }

    /// L2-normalizes each row of a `rows × dim` matrix in place.
    public static func l2NormalizeRows(_ matrix: inout [Float], rows: Int, dim: Int) {
        guard rows > 0, dim > 0, matrix.count == rows * dim else { return }
        for r in 0..<rows {
            let start = r * dim
            var normSq: Float = 0
            matrix.withUnsafeBufferPointer { mp in
                vDSP_svesq(mp.baseAddress! + start, 1, &normSq, vDSP_Length(dim))
            }
            let inv = 1.0 / max(normSq.squareRoot(), 1e-9)
            var scale = inv
            matrix.withUnsafeMutableBufferPointer { mp in
                vDSP_vsmul(mp.baseAddress! + start, 1, &scale, mp.baseAddress! + start, 1, vDSP_Length(dim))
            }
        }
    }

    /// Standardizes columns of a `rows × dim` L2-normalized matrix: `(X - mu) / (sd + 1e-6)`.
    public static func standardizeColumns(
        normalizedMatrix: [Float],
        rows: Int,
        dim: Int
    ) -> (standardized: [Float], mean: [Double], scale: [Double]) {
        var mean = [Double](repeating: 0.0, count: dim)
        var meanSq = [Double](repeating: 0.0, count: dim)
        for r in 0..<rows {
            let base = r * dim
            for c in 0..<dim {
                let v = Double(normalizedMatrix[base + c])
                mean[c] += v
                meanSq[c] += v * v
            }
        }
        let invN = 1.0 / Double(max(1, rows))
        var scale = [Double](repeating: 1.0, count: dim)
        for c in 0..<dim {
            let m = mean[c] * invN
            mean[c] = m
            let variance = max(0.0, meanSq[c] * invN - m * m)
            scale[c] = variance.squareRoot() + 1e-6
        }
        var out = normalizedMatrix
        let meanF = mean.map { Float($0) }
        let invScaleF = scale.map { Float(1.0 / $0) }
        for r in 0..<rows {
            let base = r * dim
            for c in 0..<dim {
                out[base + c] = (normalizedMatrix[base + c] - meanF[c]) * invScaleF[c]
            }
        }
        return (out, mean, scale)
    }

    /// Reduces `rows × dim` embeddings to `targetDim` (clamped to `min(targetDim, rows - 1, dim)`)
    /// using deterministic seeded subspace iteration over a subsample for large libraries.
    public static func reduce(
        rawFlat: [Float],
        rows: Int,
        dim: Int,
        targetDim: Int = 128,
        iterations: Int = 3,
        seed: UInt64 = 42,
        subsample: Int = 12_000
    ) -> Result {
        guard rows > 1, dim > 1, rawFlat.count == rows * dim else {
            var copy = rawFlat
            l2NormalizeRows(&copy, rows: rows, dim: dim)
            return Result(rows: rows, dim: dim, vectors: copy)
        }
        var norm = rawFlat
        l2NormalizeRows(&norm, rows: rows, dim: dim)

        let k = min(targetDim, min(rows - 1, dim))
        if k >= dim {
            return Result(rows: rows, dim: dim, vectors: norm)
        }

        // Center using full mean
        var mean = [Float](repeating: 0, count: dim)
        for r in 0..<rows {
            let base = r * dim
            for c in 0..<dim { mean[c] += norm[base + c] }
        }
        var invN = 1.0 / Float(rows)
        vDSP_vsmul(mean, 1, &invN, &mean, 1, vDSP_Length(dim))

        // Build centered subsample for fast basis fitting
        let fitRows = min(rows, subsample)
        var rng = SplitMix64RNG(seed: seed)
        var xSub = [Float](repeating: 0, count: fitRows * dim)
        if fitRows == rows {
            for r in 0..<rows {
                let base = r * dim
                for c in 0..<dim { xSub[base + c] = norm[base + c] - mean[c] }
            }
        } else {
            for i in 0..<fitRows {
                let srcRow = (i * rows) / fitRows // stratified deterministic sample
                let srcBase = srcRow * dim
                let dstBase = i * dim
                for c in 0..<dim { xSub[dstBase + c] = norm[srcBase + c] - mean[c] }
            }
        }

        // Initialize orthonormal basis Q (dim × k) stored column-major as k vectors of length dim
        var qCols = (0..<k).map { _ in
            (0..<dim).map { _ in Float(rng.nextGaussian()) }
        }
        orthonormalize(&qCols)

        // Subspace iteration: Q <- ortho(X^T (X Q))
        var qMat = [Float](repeating: 0, count: dim * k)
        var projSub = [Float](repeating: 0, count: fitRows * k)
        var xSubT = [Float](repeating: 0, count: dim * fitRows)
        xSub.withUnsafeBufferPointer { xsp in
            vDSP_mtrans(xsp.baseAddress!, 1, &xSubT, 1, vDSP_Length(k == 0 ? 1 : dim), vDSP_Length(fitRows))
        }
        var newQMat = [Float](repeating: 0, count: dim * k)

        for _ in 0..<iterations {
            for j in 0..<k {
                for c in 0..<dim { qMat[c * k + j] = qCols[j][c] }
            }
            // projSub = xSub (fitRows × dim) * qMat (dim × k)
            vDSP_mmul(xSub, 1, qMat, 1, &projSub, 1, vDSP_Length(fitRows), vDSP_Length(k), vDSP_Length(dim))
            // newQMat = xSubT (dim × fitRows) * projSub (fitRows × k)
            vDSP_mmul(xSubT, 1, projSub, 1, &newQMat, 1, vDSP_Length(dim), vDSP_Length(k), vDSP_Length(fitRows))
            for j in 0..<k {
                for c in 0..<dim { qCols[j][c] = newQMat[c * k + j] }
            }
            orthonormalize(&qCols)
        }

        // Pack final Q (dim × k) and project all centered rows
        for j in 0..<k {
            for c in 0..<dim { qMat[c * k + j] = qCols[j][c] }
        }
        // Shift norm by -mean in place
        for r in 0..<rows {
            let base = r * dim
            for c in 0..<dim { norm[base + c] -= mean[c] }
        }
        var reduced = [Float](repeating: 0, count: rows * k)
        vDSP_mmul(norm, 1, qMat, 1, &reduced, 1, vDSP_Length(rows), vDSP_Length(k), vDSP_Length(dim))
        l2NormalizeRows(&reduced, rows: rows, dim: k)
        return Result(rows: rows, dim: k, vectors: reduced)
    }

    private static func orthonormalize(_ cols: inout [[Float]]) {
        guard !cols.isEmpty else { return }
        let d = cols[0].count
        for j in 0..<cols.count {
            var col = cols[j]
            for prev in 0..<j {
                var dot: Float = 0
                vDSP_dotpr(col, 1, cols[prev], 1, &dot, vDSP_Length(d))
                var negDot = -dot
                var tmp = [Float](repeating: 0, count: d)
                vDSP_vsma(cols[prev], 1, &negDot, col, 1, &tmp, 1, vDSP_Length(d))
                col = tmp
            }
            var normSq: Float = 0
            vDSP_svesq(col, 1, &normSq, vDSP_Length(d))
            let len = normSq.squareRoot()
            if len > 1e-8 {
                var inv = 1.0 / len
                var scaled = [Float](repeating: 0, count: d)
                vDSP_vsmul(col, 1, &inv, &scaled, 1, vDSP_Length(d))
                cols[j] = scaled
            } else {
                var unit = [Float](repeating: 0, count: d)
                unit[j % d] = 1
                cols[j] = unit
            }
        }
    }
}

/// Deterministic vectorized spherical k-means (k-means++ init, cosine/unit-norm centroids).
/// Matches `backend/discovery.py::kmeans(..., spherical=True)`.
public enum SphericalKMeans {

    public struct Output: Sendable {
        public let labels: [Int]
        public let centroids: [[Float]]
    }

    public static func fit(
        xFlat: [Float],
        rows: Int,
        dim: Int,
        k requestedK: Int,
        iterations: Int = 15,
        seed: UInt64 = 3,
        subsample: Int = 20_000
    ) -> Output {
        guard rows > 0, dim > 0, requestedK > 0, xFlat.count == rows * dim else {
            return Output(labels: [], centroids: [])
        }
        let k = min(requestedK, rows)
        var x = xFlat
        ReducedEmbeddingSpace.l2NormalizeRows(&x, rows: rows, dim: dim)

        // Subsample rows deterministically for fitting when library is huge
        let fitRows: Int
        let fitData: [Float]
        if rows > subsample {
            fitRows = subsample
            var sub = [Float](repeating: 0, count: fitRows * dim)
            for i in 0..<fitRows {
                let src = (i * rows) / fitRows
                sub.replaceSubrange((i * dim)..<((i + 1) * dim), with: x[(src * dim)..<((src + 1) * dim)])
            }
            fitData = sub
        } else {
            fitRows = rows
            fitData = x
        }

        // k-means++ initialization on unit vectors (distance^2 = 2 - 2*dot)
        var rng = SplitMix64RNG(seed: seed)
        var centroids = [Float](repeating: 0, count: k * dim)
        let first = rng.nextInt(upperBound: fitRows)
        centroids.replaceSubrange(0..<dim, with: fitData[(first * dim)..<((first + 1) * dim)])

        var minDist = [Float](repeating: .greatestFiniteMagnitude, count: fitRows)
        var sims = [Float](repeating: 0, count: fitRows)
        for cIdx in 0..<k {
            if cIdx > 0 {
                let prevPtr = centroids[(cIdx - 1) * dim..<cIdx * dim]
                let prev = Array(prevPtr)
                vDSP_mmul(fitData, 1, prev, 1, &sims, 1, vDSP_Length(fitRows), 1, vDSP_Length(dim))
                var total: Double = 0
                for r in 0..<fitRows {
                    let d = max(Float(0), 2.0 - 2.0 * sims[r])
                    if d < minDist[r] { minDist[r] = d }
                    total += Double(minDist[r])
                }
                let chosen: Int
                if total > 0 {
                    var target = rng.nextDouble() * total
                    var pick = fitRows - 1
                    for r in 0..<fitRows {
                        target -= Double(minDist[r])
                        if target <= 0 { pick = r; break }
                    }
                    chosen = pick
                } else {
                    chosen = rng.nextInt(upperBound: fitRows)
                }
                centroids.replaceSubrange((cIdx * dim)..<((cIdx + 1) * dim),
                                          with: fitData[(chosen * dim)..<((chosen + 1) * dim)])
            }
        }

        var labels = [Int](repeating: 0, count: fitRows)
        var prevLabels = [Int](repeating: -1, count: fitRows)
        var cT = [Float](repeating: 0, count: dim * k)
        var dotMat = [Float](repeating: 0, count: fitRows * k)

        for _ in 0..<iterations {
            centroids.withUnsafeBufferPointer { cp in
                vDSP_mtrans(cp.baseAddress!, 1, &cT, 1, vDSP_Length(dim), vDSP_Length(k))
            }
            vDSP_mmul(fitData, 1, cT, 1, &dotMat, 1, vDSP_Length(fitRows), vDSP_Length(k), vDSP_Length(dim))

            var changed = false
            for r in 0..<fitRows {
                let base = r * k
                var bestC = 0
                var bestS = dotMat[base]
                for c in 1..<k {
                    let s = dotMat[base + c]
                    if s > bestS { bestS = s; bestC = c }
                }
                labels[r] = bestC
                if bestC != prevLabels[r] { changed = true }
            }
            if !changed { break }
            prevLabels = labels

            var sums = [Float](repeating: 0, count: k * dim)
            var counts = [Int](repeating: 0, count: k)
            for r in 0..<fitRows {
                let c = labels[r]
                counts[c] += 1
                let srcBase = r * dim
                let dstBase = c * dim
                for d in 0..<dim { sums[dstBase + d] += fitData[srcBase + d] }
            }
            for c in 0..<k where counts[c] == 0 {
                // Keep old centroid for empty clusters
                sums.replaceSubrange((c * dim)..<((c + 1) * dim),
                                     with: centroids[(c * dim)..<((c + 1) * dim)])
            }
            ReducedEmbeddingSpace.l2NormalizeRows(&sums, rows: k, dim: dim)
            centroids = sums
        }

        // Assign full dataset to final centroids
        let finalLabels: [Int]
        if fitRows == rows {
            finalLabels = labels
        } else {
            centroids.withUnsafeBufferPointer { cp in
                vDSP_mtrans(cp.baseAddress!, 1, &cT, 1, vDSP_Length(dim), vDSP_Length(k))
            }
            var fullDots = [Float](repeating: 0, count: rows * k)
            vDSP_mmul(x, 1, cT, 1, &fullDots, 1, vDSP_Length(rows), vDSP_Length(k), vDSP_Length(dim))
            finalLabels = (0..<rows).map { r in
                let base = r * k
                var bestC = 0
                var bestS = fullDots[base]
                for c in 1..<k {
                    let s = fullDots[base + c]
                    if s > bestS { bestS = s; bestC = c }
                }
                return bestC
            }
        }

        let centerArrays = (0..<k).map { c in
            Array(centroids[(c * dim)..<((c + 1) * dim)])
        }
        return Output(labels: finalLabels, centroids: centerArrays)
    }
}
