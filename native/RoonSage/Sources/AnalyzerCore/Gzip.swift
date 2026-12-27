import Foundation

/// gzip for HTTP bodies: Foundation only produces the raw deflate stream, so the header and trailer are added here.
enum Gzip {
    private static let table: [UInt32] = (0..<256).map { n in
        (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }

    static func crc32(_ data: Data) -> UInt32 {
        table.withUnsafeBufferPointer { t in
            data.withUnsafeBytes { bytes in
                ~bytes.reduce(~UInt32(0)) { t[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
            }
        }
    }

    /// Nil when compression fails; the caller then sends the plain body.
    static func compress(_ data: Data) -> Data? {
        #if !os(Linux)
        guard let deflated = try? (data as NSData).compressed(using: .zlib) as Data else { return nil }
        var out = Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 0xFF])
        out.append(deflated)
        withUnsafeBytes(of: crc32(data).littleEndian) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(truncatingIfNeeded: data.count).littleEndian) { out.append(contentsOf: $0) }
        return out
        #else
        return nil
        #endif
    }

    static func isAccepted(_ header: String?) -> Bool {
        (header ?? "").lowercased().split(separator: ",").contains { part in
            let p = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            return p.first == "gzip" && !p.dropFirst().contains { $0 == "q=0" || $0 == "q=0.0" }
        }
    }
}
