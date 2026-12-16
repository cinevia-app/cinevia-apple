import Foundation

/// Kopf und Rahmen eines SimpleBlock oder Block, einschliesslich Lacing (Xiph, fest, EBML).
public struct ParsedBlock: Sendable, Equatable {
    public enum Lacing: Sendable, Equatable { case none, xiph, fixed, ebml }
    public var track: UInt64
    /// Zeit relativ zum Cluster, in TimestampScale-Einheiten
    public var relativeTimestamp: Int16
    public var flags: UInt8
    public var lacing: Lacing
    /// Bereiche der Rahmen im uebergebenen Puffer
    public var frameRanges: [Range<Int>]

    /// Nur in SimpleBlock gueltig
    public var isKeyframe: Bool { flags & 0x80 != 0 }
    public var isInvisible: Bool { flags & 0x08 != 0 }
    public var isDiscardable: Bool { flags & 0x01 != 0 }
}

public enum MatroskaBlock {
    /// Zerlegt die Nutzdaten eines SimpleBlock/Block.
    public static func parse(_ bytes: [UInt8]) throws -> ParsedBlock {
        try bytes.withUnsafeBytes { b in
            guard let (track, tlen) = EBML.readVint(b, at: 0), track != EBML.unknownSize else {
                throw EBMLError.invalidBlock("Spurnummer")
            }
            var i = tlen
            guard i + 3 <= b.count else { throw EBMLError.invalidBlock("Kopf zu kurz") }
            let rel = Int16(bitPattern: UInt16(b[i]) << 8 | UInt16(b[i + 1]))
            let flags = b[i + 2]
            i += 3
            let lacing: ParsedBlock.Lacing = switch (flags >> 1) & 0x03 {
            case 0: .none
            case 1: .xiph
            case 2: .fixed
            default: .ebml
            }
            if lacing == .none {
                return ParsedBlock(track: track, relativeTimestamp: rel, flags: flags, lacing: lacing, frameRanges: [i..<b.count])
            }
            guard i < b.count else { throw EBMLError.invalidBlock("Lacing ohne Rahmenzahl") }
            let count = Int(b[i]) + 1
            i += 1
            var sizes: [Int] = []
            sizes.reserveCapacity(count)
            switch lacing {
            case .xiph:
                for _ in 0..<(count - 1) {
                    var size = 0
                    while true {
                        guard i < b.count else { throw EBMLError.invalidBlock("Xiph-Lacing abgeschnitten") }
                        let v = Int(b[i]); i += 1
                        size += v
                        if v != 255 { break }
                    }
                    sizes.append(size)
                }
            case .ebml:
                guard let (first, l) = EBML.readVint(b, at: i), first != EBML.unknownSize else {
                    throw EBMLError.invalidBlock("EBML-Lacing erste Groesse")
                }
                i += l
                var last = Int64(first)
                sizes.append(Int(first))
                // weitere count-2 Groessen als Differenz zur vorigen
                for _ in 0..<max(count - 2, 0) {
                    guard let (delta, dl) = EBML.readSignedVint(b, at: i) else {
                        throw EBMLError.invalidBlock("EBML-Lacing Differenz")
                    }
                    i += dl
                    last += delta
                    guard last >= 0 else { throw EBMLError.invalidBlock("EBML-Lacing negative Groesse") }
                    sizes.append(Int(last))
                }
            case .fixed:
                let rest = b.count - i
                guard rest % count == 0 else { throw EBMLError.invalidBlock("festes Lacing: \(rest) Byte nicht durch \(count) teilbar") }
                sizes = Array(repeating: rest / count, count: count - 1)
            case .none:
                break
            }
            let used = sizes.reduce(0, +)
            guard i + used <= b.count else { throw EBMLError.invalidBlock("Lacing-Groessen groesser als Block") }
            sizes.append(b.count - i - used)
            var ranges: [Range<Int>] = []
            ranges.reserveCapacity(count)
            for s in sizes {
                ranges.append(i..<(i + s))
                i += s
            }
            return ParsedBlock(track: track, relativeTimestamp: rel, flags: flags, lacing: lacing, frameRanges: ranges)
        }
    }
}
