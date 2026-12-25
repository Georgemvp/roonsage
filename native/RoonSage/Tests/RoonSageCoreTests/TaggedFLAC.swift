import AVFoundation
import Foundation

/// A short silent FLAC file with exactly these Vorbis comments, in this order: the order of the tags decides what a
/// reader that takes the first match finds.
enum TaggedFLAC {
    static func write(to url: URL, tags: [(String, String)]) throws {
        try writeSilence(to: url)
        let audio = try Data(contentsOf: url)
        // "fLaC", then blocks of a 4-byte header (last flag + type, 24-bit length) and a body. Keep only STREAMINFO (0).
        var offset = 4
        var streamInfo = Data()
        var last = false
        while !last {
            last = audio[offset] & 0x80 != 0
            let type = audio[offset] & 0x7f
            let length = Int(audio[offset + 1]) << 16 | Int(audio[offset + 2]) << 8 | Int(audio[offset + 3])
            if type == 0 { streamInfo = audio.subdata(in: offset + 4 ..< offset + 4 + length) }
            offset += 4 + length
        }

        func string(_ s: String) -> Data { Data(withUnsafeBytes(of: UInt32(s.utf8.count).littleEndian, Array.init)) + Data(s.utf8) }
        var comments = string("test") + Data(withUnsafeBytes(of: UInt32(tags.count).littleEndian, Array.init))
        for (name, value) in tags { comments += string("\(name)=\(value)") }

        func block(_ type: UInt8, _ body: Data, last: Bool) -> Data {
            Data([type | (last ? 0x80 : 0), UInt8(body.count >> 16 & 0xff), UInt8(body.count >> 8 & 0xff), UInt8(body.count & 0xff)]) + body
        }
        try (Data("fLaC".utf8) + block(0, streamInfo, last: false) + block(4, comments, last: true) + audio[offset...]).write(to: url)
    }

    private static func writeSilence(to url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
        ])
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44_100) else {
            throw CocoaError(.fileWriteUnknown)
        }
        buffer.frameLength = 44_100
        try file.write(from: buffer)
    }
}
