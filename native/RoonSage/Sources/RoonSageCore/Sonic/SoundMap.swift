import AudioAnalysis
#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

/// Places every track on a flat map so that music that sounds alike lies together.
///
/// The PCA map (`PCAProjector`) keeps only the two widest directions of a 512-dimensional space, which piles most of a
/// library up in the middle. This is UMAP (McInnes et al., 2018): it keeps each track's nearest neighbours close, so
/// styles become islands. The idea of a map of islands with genre names comes from SUB/WAVE's Observatory
/// (github.com/perminder-klair/subwave, MIT); the code here is our own.
///
/// To stay fast on a large library, UMAP itself runs on a sample ("landmarks"); every other track is put between the
/// landmarks it sounds most like. Same input, same map: nothing here is random between runs.
public enum SoundMap {

    /// Raise it when the layout changes, so stored maps are made again.
    public static let version = "umap-1"

    public struct Options: Sendable {
        public var landmarks = 6000
        public var neighbours = 15
        public var epochs = 250
        public var components = 32
        public init() {}
    }

    /// `n` row-major vectors of length `dim` → points in [0,1]². Empty when there is too little to place.
    public static func project(flat: [Float], n: Int, dim: Int, options: Options = Options()) -> [PCAProjector.Point] {
        guard n >= 3, dim >= 2, flat.count == n * dim else { return [] }
        // Too few for neighbourhoods: the simple projection does fine.
        guard n >= 50 else { return PCAProjector.project(flat: flat, n: n, dim: dim) }

        let k = min(options.components, dim)
        let reduced = reduce(flat, n: n, dim: dim, to: k)
        if Task.isCancelled { return [] }

        let m = min(n, max(50, options.landmarks))
        let landmarkRows = (0..<m).map { $0 * n / m }
        var marks = [Float](); marks.reserveCapacity(m * k)
        for r in landmarkRows { marks.append(contentsOf: reduced[(r * k)..<((r + 1) * k)]) }

        let near = min(options.neighbours, m - 1)
        let graph = nearest(marks, count: m, to: marks, count: m, dim: k, k: near + 1)
        if Task.isCancelled { return [] }
        let layout = umap(graph: graph, start: marks, m: m, dim: k, neighbours: near, epochs: options.epochs)
        guard layout.count == m * 2 else { return [] }

        var xs = [Float](repeating: 0, count: n), ys = xs
        if m == n {
            for i in 0..<n { xs[i] = layout[2 * i]; ys[i] = layout[2 * i + 1] }
        } else {
            let anchors = nearest(marks, count: m, to: reduced, count: n, dim: k, k: 5)
            if Task.isCancelled { return [] }
            var isLandmark = [Int: Int](minimumCapacity: m)
            for (i, r) in landmarkRows.enumerated() { isLandmark[r] = i }
            for i in 0..<n {
                if let l = isLandmark[i] { xs[i] = layout[2 * l]; ys[i] = layout[2 * l + 1]; continue }
                (xs[i], ys[i]) = place(anchors.ids[(i * 5)..<(i * 5 + 5)], anchors.distances[(i * 5)..<(i * 5 + 5)], layout, seed: i)
            }
        }
        spread(&xs); spread(&ys)
        return (0..<n).map { PCAProjector.Point(x: xs[$0], y: ys[$0]) }
    }

    // MARK: - Steps

    /// Unit-length rows, centred, on their `k` strongest directions (orthogonal iteration on a sample's covariance).
    private static func reduce(_ flat: [Float], n: Int, dim: Int, to k: Int) -> [Float] {
        var x = flat
        for r in 0..<n {
            var sum: Float = 0
            x.withUnsafeMutableBufferPointer { p in
                let row = p.baseAddress! + r * dim
                vDSP_svesq(row, 1, &sum, vDSP_Length(dim))
                var inv = 1 / max(sum.squareRoot(), 1e-9)
                vDSP_vsmul(row, 1, &inv, row, 1, vDSP_Length(dim))
            }
        }
        var mean = [Float](repeating: 0, count: dim)
        let ones = [Float](repeating: 1 / Float(n), count: n)
        vDSP_mmul(ones, 1, x, 1, &mean, 1, 1, vDSP_Length(dim), vDSP_Length(n))
        for r in 0..<n { for c in 0..<dim { x[r * dim + c] -= mean[c] } }

        let s = min(n, 6000)
        var sample = [Float](); sample.reserveCapacity(s * dim)
        for i in 0..<s { let r = i * n / s; sample.append(contentsOf: x[(r * dim)..<((r + 1) * dim)]) }
        var turned = [Float](repeating: 0, count: s * dim)
        vDSP_mtrans(sample, 1, &turned, 1, vDSP_Length(dim), vDSP_Length(s))
        var cov = [Float](repeating: 0, count: dim * dim)
        vDSP_mmul(turned, 1, sample, 1, &cov, 1, vDSP_Length(dim), vDSP_Length(dim), vDSP_Length(s))

        var noise = Noise(seed: 7)
        var axes = (0..<k).map { _ in (0..<dim).map { _ in noise.next() - 0.5 } }
        orthonormalise(&axes)
        for _ in 0..<40 {
            for a in 0..<k {
                var out = [Float](repeating: 0, count: dim)
                vDSP_mmul(cov, 1, axes[a], 1, &out, 1, vDSP_Length(dim), 1, vDSP_Length(dim))
                axes[a] = out
            }
            orthonormalise(&axes)
        }
        var basis = [Float](repeating: 0, count: dim * k)      // dim × k
        for a in 0..<k { for c in 0..<dim { basis[c * k + a] = axes[a][c] } }
        var out = [Float](repeating: 0, count: n * k)
        vDSP_mmul(x, 1, basis, 1, &out, 1, vDSP_Length(n), vDSP_Length(k), vDSP_Length(dim))
        return out
    }

    private static func orthonormalise(_ axes: inout [[Float]]) {
        for a in axes.indices {
            for b in 0..<a {
                var d: Float = 0
                vDSP_dotpr(axes[a], 1, axes[b], 1, &d, vDSP_Length(axes[a].count))
                for i in axes[a].indices { axes[a][i] -= d * axes[b][i] }
            }
            axes[a] = VectorIndex.normalized(axes[a])
        }
    }

    struct Neighbours { var ids: [Int32]; var distances: [Float] }

    /// For every query row its `k` closest base rows, closest first. Exact, in blocks.
    static func nearest(_ base: [Float], count m: Int, to query: [Float], count n: Int, dim: Int, k: Int) -> Neighbours {
        let k = min(k, m)
        var baseT = [Float](repeating: 0, count: m * dim)
        vDSP_mtrans(base, 1, &baseT, 1, vDSP_Length(dim), vDSP_Length(m))
        func squares(_ v: [Float], _ rows: Int) -> [Float] {
            (0..<rows).map { r in v[(r * dim)..<((r + 1) * dim)].reduce(0) { $0 + $1 * $1 } }
        }
        let bb = squares(base, m), qq = squares(query, n)
        var ids = [Int32](repeating: 0, count: n * k)
        var dist = [Float](repeating: .infinity, count: n * k)
        let block = 512
        for start in stride(from: 0, to: n, by: block) {
            if Task.isCancelled { break }
            let rows = min(block, n - start)
            var dots = [Float](repeating: 0, count: rows * m)
            query.withUnsafeBufferPointer { q in
                vDSP_mmul(q.baseAddress! + start * dim, 1, baseT, 1, &dots, 1, vDSP_Length(rows), vDSP_Length(m), vDSP_Length(dim))
            }
            for r in 0..<rows {
                let o = (start + r) * k
                for j in 0..<m {
                    let d = max(0, qq[start + r] + bb[j] - 2 * dots[r * m + j])
                    if d >= dist[o + k - 1] { continue }
                    var p = k - 1
                    while p > 0, dist[o + p - 1] > d { dist[o + p] = dist[o + p - 1]; ids[o + p] = ids[o + p - 1]; p -= 1 }
                    dist[o + p] = d; ids[o + p] = Int32(j)
                }
            }
        }
        for i in dist.indices { dist[i] = dist[i].squareRoot() }
        return Neighbours(ids: ids, distances: dist)
    }

    private static func umap(graph: Neighbours, start: [Float], m: Int, dim: Int, neighbours: Int, epochs: Int) -> [Float] {
        // How strongly each track is tied to its neighbours, on a scale of its own.
        let width = neighbours + 1
        var weights: [Int64: Float] = [:]
        weights.reserveCapacity(m * neighbours)
        let target = Float(log2(Double(neighbours)))
        for i in 0..<m {
            var ids: [Int] = [], ds: [Float] = []
            for p in 0..<width where Int(graph.ids[i * width + p]) != i && ids.count < neighbours {
                ids.append(Int(graph.ids[i * width + p])); ds.append(graph.distances[i * width + p])
            }
            let rho = ds.first(where: { $0 > 0 }) ?? 0
            var lo: Float = 0, hi: Float = .infinity, sigma: Float = 1
            for _ in 0..<48 {
                let sum = ds.reduce(Float(0)) { $0 + exp(-max(0, $1 - rho) / sigma) }
                if abs(sum - target) < 1e-4 { break }
                if sum > target { hi = sigma; sigma = (lo + hi) / 2 } else { lo = sigma; sigma = hi.isInfinite ? sigma * 2 : (lo + hi) / 2 }
            }
            for (j, d) in zip(ids, ds) { weights[Int64(i) << 32 | Int64(j)] = exp(-max(0, d - rho) / max(sigma, 1e-6)) }
        }
        var edges: [(a: Int, b: Int, w: Float)] = []
        for (key, w) in weights {
            let a = Int(key >> 32), b = Int(key & 0xffff_ffff)
            let back = weights[Int64(b) << 32 | Int64(a)] ?? 0
            if a < b || back == 0 { edges.append((a, b, w + back - w * back)) }
        }
        edges.sort { ($0.a, $0.b) < ($1.a, $1.b) }      // a dictionary has no order of its own

        // Start from the two widest directions, so the large shape of the map means something.
        var noise = Noise(seed: 42)
        var y = [Float](repeating: 0, count: m * 2)
        for axis in 0..<2 {
            let top = max((0..<m).map { abs(start[$0 * dim + axis]) }.max() ?? 1, 1e-6)
            for i in 0..<m { y[2 * i + axis] = start[i * dim + axis] / top * 10 + (noise.next() - 0.5) * 0.01 }
        }

        let a: Float = 1.577, b: Float = 0.895          // the curve for min_dist 0.1
        let strongest = max(edges.map(\.w).max() ?? 1, 1e-6)
        var due = edges.map { strongest / max($0.w, 1e-6) }
        let every = due
        func clip(_ v: Float) -> Float { min(4, max(-4, v)) }
        for epoch in 0..<epochs {
            if epoch % 10 == 0, Task.isCancelled { return [] }
            let rate = 1 - Float(epoch) / Float(epochs)
            for e in edges.indices where due[e] <= Float(epoch + 1) {
                due[e] += every[e]
                let i = edges[e].a, j = edges[e].b
                var dx = y[2 * i] - y[2 * j], dy = y[2 * i + 1] - y[2 * j + 1]
                var d2 = dx * dx + dy * dy
                if d2 > 0 {
                    let p = pow(d2, b)
                    let g = -2 * a * b * (p / d2) / (1 + a * p)
                    let gx = clip(g * dx) * rate, gy = clip(g * dy) * rate
                    y[2 * i] += gx; y[2 * i + 1] += gy
                    y[2 * j] -= gx; y[2 * j + 1] -= gy
                }
                for side in [i, j] {
                    for _ in 0..<5 {
                        let o = noise.index(below: m)
                        if o == side { continue }
                        dx = y[2 * side] - y[2 * o]; dy = y[2 * side + 1] - y[2 * o + 1]
                        d2 = dx * dx + dy * dy
                        let g = 2 * b / ((0.001 + d2) * (1 + a * pow(d2, b)))
                        y[2 * side] += clip(g * dx) * rate
                        y[2 * side + 1] += clip(g * dy) * rate
                    }
                }
            }
        }
        return y
    }

    /// Between the landmarks it sounds most like, the closest one counting most. A little off centre, or thousands of
    /// tracks would lie on the straight lines between landmarks.
    private static func place(_ ids: ArraySlice<Int32>, _ distances: ArraySlice<Float>, _ layout: [Float], seed: Int) -> (Float, Float) {
        let first = Int(ids[ids.startIndex]), closest = max(distances[distances.startIndex], 1e-4)
        let ax = layout[2 * first], ay = layout[2 * first + 1]
        var x: Float = 0, y: Float = 0, total: Float = 0
        for (id, d) in zip(ids, distances) where d.isFinite {
            let lx = layout[2 * Int(id)], ly = layout[2 * Int(id) + 1]
            // A landmark on another island would drag the track into the empty sea between them.
            guard (lx - ax) * (lx - ax) + (ly - ay) * (ly - ay) < 9 else { continue }
            let w = exp(-6 * (d / closest - 1))
            x += w * lx; y += w * ly; total += w
        }
        var noise = Noise(seed: UInt64(seed) &+ 99)
        let angle = noise.next() * 2 * .pi, radius = noise.next().squareRoot() * 0.18
        guard total > 0 else { return (ax, ay) }
        return (x / total + cos(angle) * radius, y / total + sin(angle) * radius)
    }

    /// To [0,1], leaving a few far-off tracks at the edge instead of letting them squeeze all the others together.
    private static func spread(_ v: inout [Float]) {
        let sorted = v.sorted()
        let lo = sorted[Int(Float(v.count - 1) * 0.001)], hi = sorted[Int(Float(v.count - 1) * 0.999)]
        guard hi - lo > 1e-9 else { return }
        for i in v.indices { v[i] = min(1, max(0, 0.04 + 0.92 * (v[i] - lo) / (hi - lo))) }
    }

    /// SplitMix64: the same numbers every time.
    private struct Noise {
        var state: UInt64
        init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
        mutating func bits() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func next() -> Float { Float(bits() >> 40) / Float(1 << 24) }
        mutating func index(below n: Int) -> Int { Int(bits() % UInt64(n)) }
    }
}
