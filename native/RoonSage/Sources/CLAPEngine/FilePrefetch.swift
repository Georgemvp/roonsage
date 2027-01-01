import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Reads a whole file into the system's file cache, one file at a time across the process, before it is decoded.
///
/// The library lives on a spinning USB drive and AVFoundation reads in small pieces, so parallel decoders kept the
/// disk head jumping between files. Measured 2026-12-22 on unread FLACs (tracks per hour, key estimate included):
/// 2 workers 5.600–6.800, 4 workers 6.500, 4 workers after a prefetch 14.400, 6 workers after a prefetch 12.700.
public enum FilePrefetch {
    private actor Gate {
        private var busy = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func enter() async {
            if !busy { busy = true; return }
            await withCheckedContinuation { waiting.append($0) }
        }
        func leave() {
            if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
        }
    }
    private static let gate = Gate()
    /// Dedicated utility I/O queue so blocking sequential disk reads never starve Swift's cooperative pool.
    private static let ioQueue = DispatchQueue(label: "nl.roonsage.file-prefetch", qos: .utility)
    /// Larger files (hour-long hi-res recordings) would push the other prefetched files out of the cache.
    static let maxBytes = 512 << 20

    /// Best effort: an unreadable file is left for the decoder to report. Files on the startup disk are skipped.
    public static func load(_ path: String) async {
        guard path.hasPrefix("/Volumes/") else { return }
        await gate.enter()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            ioQueue.async {
                _ = read(path)
                cont.resume()
            }
        }
        await gate.leave()
    }

    @discardableResult
    static func read(_ path: String) -> Int {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return 0 }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size <= maxBytes else { return 0 }
        let size = 4 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16_384)
        defer { buffer.deallocate() }
        var total = 0
        #if canImport(Darwin)
        while case let n = Darwin.read(fd, buffer, size), n > 0 { total += n }
        #elseif canImport(Glibc)
        while case let n = Glibc.read(fd, buffer, size), n > 0 { total += n }
        #endif
        return total
    }
}
