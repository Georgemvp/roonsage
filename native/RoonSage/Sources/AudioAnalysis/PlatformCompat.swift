import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Cross-platform data directory helper.
/// When `ROONSAGE_DATA_DIR` is set (e.g. `/data` in Docker), every store, log,
/// run log, diagnostic stream, secret file, and CLAP model dir lives under it.
public enum PlatformPaths {
    public static var dataRoot: URL {
        if let env = ProcessInfo.processInfo.environment["ROONSAGE_DATA_DIR"], !env.isEmpty {
            let url = URL(fileURLWithPath: env, isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        #if os(macOS) || os(iOS)
        if let testRoot { return testRoot }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library/Application Support", isDirectory: true)
        #else
        if let xdg = ProcessInfo.processInfo.environment["XDG_DATA_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share", isDirectory: true)
        #endif
    }

    #if os(macOS) || os(iOS)
    /// Under XCTest every store lives in a temporary folder: a test must never open, let alone migrate, the library
    /// of the person who runs it (that happened on 2027-01-01). The same goes for the app that makes the pictures.
    private static let testRoot: URL? = {
        guard NSClassFromString("XCTestCase") != nil || CommandLine.arguments.contains("--screenshot-demo") else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("RoonSage-testdata/\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    #endif

    /// Creates a data folder that only its owner can open: it holds listening history, device names and logs.
    /// Not on Linux, where the folder is a mount that the owner of the machine manages.
    public static func makePrivate(_ dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #if os(macOS)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        #endif
    }

    public static func directory(_ relative: String) -> URL {
        let dir = dataRoot.appendingPathComponent(relative, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static var isUsingExplicitDataDir: Bool {
        if let env = ProcessInfo.processInfo.environment["ROONSAGE_DATA_DIR"], !env.isEmpty { return true }
        return false
    }
}

#if !canImport(os)
/// Minimal `OSAllocatedUnfairLock` shim for Linux backed by `NSLock`.
public final class OSAllocatedUnfairLock<State>: @unchecked Sendable {
    private let lock = NSLock()
    private var state: State

    public init(initialState: State) {
        self.state = initialState
    }

    public func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }

    public func withLockUnchecked<R>(_ body: (inout State) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }
}
#endif

#if !canImport(Accelerate)
public typealias vDSP_Length = UInt
public typealias vDSP_Stride = Int
public let vDSP_HANN_NORM: Int32 = 2

@inline(__always)
public func vDSP_dotpr(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ B: UnsafePointer<Float>, _ IB: vDSP_Stride,
    _ C: UnsafeMutablePointer<Float>, _ N: vDSP_Length
) {
    var acc: Float = 0
    let count = Int(N)
    if IA == 1 && IB == 1 {
        for i in 0..<count { acc += A[i] * B[i] }
    } else {
        for i in 0..<count { acc += A[i * IA] * B[i * IB] }
    }
    C.pointee = acc
}

@inline(__always)
public func vDSP_svesq(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ C: UnsafeMutablePointer<Float>, _ N: vDSP_Length
) {
    var acc: Float = 0
    let count = Int(N)
    for i in 0..<count {
        let v = A[i * IA]
        acc += v * v
    }
    C.pointee = acc
}

@inline(__always)
public func vDSP_sve(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ C: UnsafeMutablePointer<Float>, _ N: vDSP_Length
) {
    var acc: Float = 0
    let count = Int(N)
    for i in 0..<count { acc += A[i * IA] }
    C.pointee = acc
}

@inline(__always)
public func vDSP_meanv(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ C: UnsafeMutablePointer<Float>, _ N: vDSP_Length
) {
    let count = Int(N)
    guard count > 0 else { C.pointee = 0; return }
    var acc: Float = 0
    for i in 0..<count { acc += A[i * IA] }
    C.pointee = acc / Float(count)
}

@inline(__always)
public func vDSP_minv(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ C: UnsafeMutablePointer<Float>, _ N: vDSP_Length
) {
    let count = Int(N)
    guard count > 0 else { C.pointee = 0; return }
    var m = A[0]
    for i in 1..<count {
        let v = A[i * IA]
        if v < m { m = v }
    }
    C.pointee = m
}

@inline(__always)
public func vDSP_maxv(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ C: UnsafeMutablePointer<Float>, _ N: vDSP_Length
) {
    let count = Int(N)
    guard count > 0 else { C.pointee = 0; return }
    var m = A[0]
    for i in 1..<count {
        let v = A[i * IA]
        if v > m { m = v }
    }
    C.pointee = m
}

@inline(__always)
public func vDSP_vsmul(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ B: UnsafePointer<Float>,
    _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
    _ N: vDSP_Length
) {
    let s = B.pointee
    let count = Int(N)
    for i in 0..<count { C[i * IC] = A[i * IA] * s }
}

@inline(__always)
public func vDSP_vsdiv(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ B: UnsafePointer<Float>,
    _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
    _ N: vDSP_Length
) {
    let s = B.pointee
    let count = Int(N)
    for i in 0..<count { C[i * IC] = A[i * IA] / s }
}

@inline(__always)
public func vDSP_vsadd(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ B: UnsafePointer<Float>,
    _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
    _ N: vDSP_Length
) {
    let s = B.pointee
    let count = Int(N)
    for i in 0..<count { C[i * IC] = A[i * IA] + s }
}

@inline(__always)
public func vDSP_vadd(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ B: UnsafePointer<Float>, _ IB: vDSP_Stride,
    _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
    _ N: vDSP_Length
) {
    let count = Int(N)
    for i in 0..<count { C[i * IC] = A[i * IA] + B[i * IB] }
}

@inline(__always)
public func vDSP_vsub(
    _ B: UnsafePointer<Float>, _ IB: vDSP_Stride,
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
    _ N: vDSP_Length
) {
    // Note Accelerate convention: C[n] = A[n] - B[n].
    let count = Int(N)
    for i in 0..<count { C[i * IC] = A[i * IA] - B[i * IB] }
}

@inline(__always)
public func vDSP_vmul(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ B: UnsafePointer<Float>, _ IB: vDSP_Stride,
    _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
    _ N: vDSP_Length
) {
    let count = Int(N)
    for i in 0..<count { C[i * IC] = A[i * IA] * B[i * IB] }
}

@inline(__always)
public func vDSP_vsma(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ B: UnsafePointer<Float>,
    _ C: UnsafePointer<Float>, _ IC: vDSP_Stride,
    _ D: UnsafeMutablePointer<Float>, _ ID: vDSP_Stride,
    _ N: vDSP_Length
) {
    let s = B.pointee
    let count = Int(N)
    for i in 0..<count { D[i * ID] = A[i * IA] * s + C[i * IC] }
}

@inline(__always)
public func vDSP_vthres(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ B: UnsafePointer<Float>,
    _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
    _ N: vDSP_Length
) {
    let threshold = B.pointee
    let count = Int(N)
    for i in 0..<count {
        let v = A[i * IA]
        C[i * IC] = v >= threshold ? v : 0
    }
}

@inline(__always)
public func vDSP_vclip(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ B: UnsafePointer<Float>,
    _ C: UnsafePointer<Float>,
    _ D: UnsafeMutablePointer<Float>, _ ID: vDSP_Stride,
    _ N: vDSP_Length
) {
    let lo = B.pointee
    let hi = C.pointee
    let count = Int(N)
    for i in 0..<count {
        let v = A[i * IA]
        D[i * ID] = v < lo ? lo : (v > hi ? hi : v)
    }
}

public func vDSP_mmul(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ B: UnsafePointer<Float>, _ IB: vDSP_Stride,
    _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
    _ M: vDSP_Length, _ N: vDSP_Length, _ P: vDSP_Length
) {
    let m = Int(M), n = Int(N), p = Int(P)
    for i in 0..<m {
        for j in 0..<n {
            var sum: Float = 0
            let aBase = i * p
            for k in 0..<p {
                sum += A[(aBase + k) * IA] * B[(k * n + j) * IB]
            }
            C[(i * n + j) * IC] = sum
        }
    }
}

public func vDSP_mmulD(
    _ A: UnsafePointer<Double>, _ IA: vDSP_Stride,
    _ B: UnsafePointer<Double>, _ IB: vDSP_Stride,
    _ C: UnsafeMutablePointer<Double>, _ IC: vDSP_Stride,
    _ M: vDSP_Length, _ N: vDSP_Length, _ P: vDSP_Length
) {
    let m = Int(M), n = Int(N), p = Int(P)
    for i in 0..<m {
        for j in 0..<n {
            var sum: Double = 0
            let aBase = i * p
            for k in 0..<p {
                sum += A[(aBase + k) * IA] * B[(k * n + j) * IB]
            }
            C[(i * n + j) * IC] = sum
        }
    }
}

public func vDSP_mtrans(
    _ A: UnsafePointer<Float>, _ IA: vDSP_Stride,
    _ C: UnsafeMutablePointer<Float>, _ IC: vDSP_Stride,
    _ M: vDSP_Length, _ N: vDSP_Length
) {
    let rows = Int(M), cols = Int(N)
    for i in 0..<rows {
        for j in 0..<cols {
            C[(i * cols + j) * IC] = A[(j * rows + i) * IA]
        }
    }
}

public func vDSP_mtransD(
    _ A: UnsafePointer<Double>, _ IA: vDSP_Stride,
    _ C: UnsafeMutablePointer<Double>, _ IC: vDSP_Stride,
    _ M: vDSP_Length, _ N: vDSP_Length
) {
    let rows = Int(M), cols = Int(N)
    for i in 0..<rows {
        for j in 0..<cols {
            C[(i * cols + j) * IC] = A[(j * rows + i) * IA]
        }
    }
}

public func vDSP_hann_window(_ C: UnsafeMutablePointer<Float>, _ N: vDSP_Length, _ flag: Int32) {
    let count = Int(N)
    guard count > 0 else { return }
    let denom = Double(count)
    let scale: Float = flag == vDSP_HANN_NORM ? Float((8.0 / 3.0).squareRoot()) : 1.0
    for i in 0..<count {
        C[i] = scale * Float(0.5 - 0.5 * cos(2.0 * Double.pi * Double(i) / denom))
    }
}

@inline(__always)
public func vvlog10f(_ y: UnsafeMutablePointer<Float>, _ x: UnsafePointer<Float>, _ n: UnsafePointer<Int32>) {
    let count = Int(n.pointee)
    for i in 0..<count { y[i] = log10f(x[i]) }
}
#endif

#if os(Linux)
@inline(__always)
public func autoreleasepool<Result>(invoking body: () throws -> Result) rethrows -> Result {
    try body()
}
#endif
