/// What a player needs to know before it decodes: read from the codec data of a container or the first packet.
public struct VC1StreamInfo: Sendable {
    public let sequence: VC1SequenceHeader
    /// Coded size (of the entry point if present)
    public let width: Int, height: Int
    /// The bytes from the sequence header to the end of the entry-point header
    public let headers: [UInt8]

    /// nil without a readable sequence header of the advanced profile. Bytes before it (BITMAPINFOHEADER) do not matter.
    public init?(_ data: [UInt8]) {
        var sequence: VC1SequenceHeader?, entry: VC1EntryPoint?
        var start: Int?, end = data.count
        data.withUnsafeBytes { p in
            for unit in VC1Decoder.units(p) where unit.type == 0x0F || unit.type == 0x0E || unit.type == 0x0D {
                if unit.type == 0x0D {
                    if start != nil { end = unit.range.lowerBound - 4 }
                    break
                }
                // Headers are short; the padding makes the reader safe.
                let bytes = VC1Decoder.withoutEmulation(p, unit.range) + [UInt8](repeating: 0, count: VC1Bits.padding)
                bytes.withUnsafeBufferPointer { b in
                    var bits = VC1Bits(base: b.baseAddress!, byteCount: b.count - VC1Bits.padding)
                    if unit.type == 0x0F {
                        guard let s = try? VC1SequenceHeader(&bits) else { return }
                        sequence = s
                        start = start ?? unit.range.lowerBound - 4
                    } else if let s = sequence {
                        entry = try? VC1EntryPoint(&bits, sequence: s)
                    }
                }
            }
        }
        guard let sequence, let start, start < end else { return nil }
        self.sequence = sequence
        width = entry?.width ?? sequence.maxWidth
        height = entry?.height ?? sequence.maxHeight
        headers = Array(data[start..<end])
    }

    public enum Picture: Sendable { case intra, other, interlaced }

    /// Kind of the first picture in a packet; nil without a picture
    public static func picture(in packet: some Collection<UInt8>, sequence: VC1SequenceHeader) -> Picture? {
        // Headers and the start of the picture are at the front.
        let front = Array(packet.prefix(512))
        guard front.count > 4 else { return nil }
        var first = 0
        if front[0] == 0, front[1] == 0, front[2] == 1 {
            guard let i = front.indices.dropLast(4).first(where: {
                front[$0] == 0 && front[$0 + 1] == 0 && front[$0 + 2] == 1 && (front[$0 + 3] == 0x0D || front[$0 + 3] == 0x0C)
            }) else { return nil }
            if front[i + 3] == 0x0C { return .interlaced }
            first = i + 4
        }
        var byte = front[first]
        if sequence.interlace {
            if byte & 0x80 != 0 { return .interlaced }
            byte <<= 1
        }
        return byte >> 5 == 0b110 ? .intra : .other
    }
}
