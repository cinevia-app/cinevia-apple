import Foundation

/// MPEG-1/2/2.5 Audio Layer III (MP3) frame header (ISO/IEC 11172-3 2.4.1.3, 13818-3): rate, channels, samples per
/// frame and frame size. Decoding goes through AudioToolbox (`kAudioFormatMPEGLayer3`), like AC-3 and AAC; the engine
/// only splits into single frames, because each packet description must hold exactly one frame (task Engine 37, item 3).
public struct MPEGAudioHeader: Sendable, Equatable {
    /// 1 = MPEG-1, 2 = MPEG-2, 25 = MPEG-2.5
    public var version: Int
    public var sampleRate: Int
    public var channels: Int
    /// 1152 (MPEG-1), 576 (MPEG-2 and 2.5)
    public var samplesPerFrame: Int
    /// Frame size in bytes (with padding byte)
    public var frameSize: Int
    public var bitrateKbps: Int

    static let bitratesV1: [Int] = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
    static let bitratesV2: [Int] = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
    static let ratesV1: [Int] = [44100, 48000, 32000]

    /// Header at `i`; nil without sync, for a layer other than III, free format (bitrate 0) or invalid fields
    public static func parse(_ b: [UInt8], at i: Int = 0) -> MPEGAudioHeader? {
        guard i >= 0, i + 4 <= b.count, b[i] == 0xFF, b[i + 1] & 0xE0 == 0xE0 else { return nil }
        let v = Int(b[i + 1] >> 3) & 3          // 0 = 2.5, 1 = reserved, 2 = 2, 3 = 1
        let layer = Int(b[i + 1] >> 1) & 3      // 1 = layer III
        let bitIndex = Int(b[i + 2] >> 4), rateIndex = Int(b[i + 2] >> 2) & 3, fill = Int(b[i + 2] >> 1) & 1
        guard v != 1, layer == 1, bitIndex > 0, bitIndex < 15, rateIndex < 3 else { return nil }
        let version = v == 3 ? 1 : v == 2 ? 2 : 25
        let rate = ratesV1[rateIndex] / (version == 1 ? 1 : version == 2 ? 2 : 4)
        let kbps = (version == 1 ? bitratesV1 : bitratesV2)[bitIndex]
        let perFrameSamples = version == 1 ? 1152 : 576
        let size = (perFrameSamples / 8) * kbps * 1000 / rate + fill
        let mono = (b[i + 3] >> 6) == 3
        return MPEGAudioHeader(version: version, sampleRate: rate, channels: mono ? 1 : 2, samplesPerFrame: perFrameSamples,
                               frameSize: size, bitrateKbps: kbps)
    }

    public static func parse(_ d: Data) -> MPEGAudioHeader? { earliest([UInt8](d.prefix(4096))).map(\.1) }

    /// First valid header (e.g. an ID3 remnant in front), confirmed by the following header if the buffer contains it
    static func earliest(_ b: [UInt8]) -> (Int, MPEGAudioHeader)? {
        var i = 0
        while i + 4 <= b.count {
            if let h = parse(b, at: i) {
                let n = i + h.frameSize
                if n + 4 > b.count || parse(b, at: n) != nil { return (i, h) }
            }
            i += 1
        }
        return nil
    }

    /// Splits a buffer into frames. Bytes without sync are skipped; a remainder without a complete frame stays
    /// as its own part (the decoder discards it), so that no data disappears. No header: the whole buffer.
    public static func splitFrames(_ b: [UInt8]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var i = 0
        while i + 4 <= b.count {
            guard let h = parse(b, at: i), h.frameSize >= 4 else { i += 1; continue }
            let end = min(i + h.frameSize, b.count)
            out.append(i..<end)
            i = end
        }
        return out.isEmpty ? (b.isEmpty ? [] : [0..<b.count]) : out
    }

    /// One frame per packet: split container packets with several MP3 frames (MKV without lacing, MP4 with grouped samples)
    public static func singleFrames(_ frames: [Data]) -> [Data] {
        var off: [Data] = []
        off.reserveCapacity(frames.count)
        for f in frames {
            let b = [UInt8](f)
            let parts = splitFrames(b)
            if parts.count == 1, parts[0] == 0..<b.count { off.append(f) } else { off += parts.map { Data(b[$0]) } }
        }
        return off
    }
}
