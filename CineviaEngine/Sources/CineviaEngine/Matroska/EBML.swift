import Foundation

public enum EBMLError: Error, CustomStringConvertible, Sendable {
    case invalidVint(offset: Int64)
    case unexpectedEnd(offset: Int64)
    case notEBML
    case unsupportedDocType(String)
    case elementTooLarge(id: UInt32, size: UInt64)
    case invalidBlock(String)
    case missing(String)

    public var description: String {
        switch self {
        case let .invalidVint(o): "Invalid EBML number at byte \(o)"
        case let .unexpectedEnd(o): "File ends unexpectedly at byte \(o)"
        case .notEBML: "Not an EBML file"
        case let .unsupportedDocType(t): "DocType \(t) is not supported"
        case let .elementTooLarge(id, size): "Element 0x\(String(id, radix: 16)) too large (\(size) bytes)"
        case let .invalidBlock(s): "Invalid block: \(s)"
        case let .missing(s): "Missing: \(s)"
        }
    }
}

/// Basic building blocks of EBML (RFC 8794): variable-length numbers and element headers.
public enum EBML {
    /// Size "unknown" (all data bits 1), e.g. for live recordings.
    public static let unknownSize = UInt64.max

    /// Length of a vint from its first byte, 0 if invalid (first byte 0).
    @inline(__always)
    static func vintLength(_ first: UInt8) -> Int {
        first == 0 ? 0 : first.leadingZeroBitCount + 1
    }

    /// Element ID: the marker bit is kept (0x1A45DFA3 etc.). At most 4 bytes.
    static func readID(_ b: UnsafeRawBufferPointer, at i: Int) -> (id: UInt32, length: Int)? {
        guard i < b.count else { return nil }
        let len = vintLength(b[i])
        guard len >= 1, len <= 4, i + len <= b.count else { return nil }
        var v: UInt32 = 0
        for k in 0..<len { v = (v << 8) | UInt32(b[i + k]) }
        return (v, len)
    }

    /// Size/number without the marker bit. All data bits 1 -> `unknownSize`.
    static func readVint(_ b: UnsafeRawBufferPointer, at i: Int) -> (value: UInt64, length: Int)? {
        guard i < b.count else { return nil }
        let len = vintLength(b[i])
        guard len >= 1, len <= 8, i + len <= b.count else { return nil }
        var v = UInt64(b[i]) & (0xFF >> UInt64(len))
        var allOnes = v == (0xFF >> UInt64(len))
        for k in 1..<len {
            v = (v << 8) | UInt64(b[i + k])
            allOnes = allOnes && b[i + k] == 0xFF
        }
        return (allOnes ? unknownSize : v, len)
    }

    /// Signed vint (EBML lacing): value minus (2^(7n-1) - 1).
    static func readSignedVint(_ b: UnsafeRawBufferPointer, at i: Int) -> (value: Int64, length: Int)? {
        guard i < b.count else { return nil }
        let len = vintLength(b[i])
        guard len >= 1, len <= 8, i + len <= b.count else { return nil }
        var v = UInt64(b[i]) & (0xFF >> UInt64(len))
        for k in 1..<len { v = (v << 8) | UInt64(b[i + k]) }
        let bias = (Int64(1) << (7 * Int64(len) - 1)) - 1
        return (Int64(v) - bias, len)
    }

    static func uint(_ b: UnsafeRawBufferPointer) -> UInt64 {
        var v: UInt64 = 0
        for x in b.prefix(8) { v = (v << 8) | UInt64(x) }
        return v
    }

    static func int(_ b: UnsafeRawBufferPointer) -> Int64 {
        guard !b.isEmpty else { return 0 }
        var v = Int64(Int8(bitPattern: b[0]))
        for x in b.dropFirst().prefix(7) { v = (v << 8) | Int64(x) }
        return v
    }

    static func float(_ b: UnsafeRawBufferPointer) -> Double {
        switch b.count {
        case 4: Double(Float(bitPattern: UInt32(truncatingIfNeeded: uint(b))))
        case 8: Double(bitPattern: uint(b))
        default: 0
        }
    }

    static func string(_ b: UnsafeRawBufferPointer) -> String {
        let end = b.firstIndex(of: 0) ?? b.count
        return String(decoding: UnsafeRawBufferPointer(rebasing: b[0..<end]), as: UTF8.self)
    }
}

/// Header of an element: ID, length of the header, size of the payload.
public struct ElementHeader: Sendable, Equatable {
    public var id: UInt32
    public var headerLength: Int
    public var size: UInt64
    public var isUnknownSize: Bool { size == EBML.unknownSize }
}

/// A child element within a fully loaded master element.
struct EBMLElement {
    var id: UInt32
    /// Range of the payload relative to the buffer
    var payload: Range<Int>
    /// Absolute position of the element header in the source (if known)
    var absoluteOffset: Int64
}

/// Reads master elements that lie completely in memory (Info, Tracks, Cues, Chapters, BlockGroup).
struct EBMLBuffer {
    let bytes: [UInt8]
    /// Absolute position of bytes[0] in the source
    let baseOffset: Int64

    init(_ bytes: [UInt8], baseOffset: Int64 = 0) {
        self.bytes = bytes
        self.baseOffset = baseOffset
    }

    /// All child elements in `range`. Unknown size is not allowed within loaded elements.
    func children(in range: Range<Int>? = nil) throws -> [EBMLElement] {
        let range = range ?? 0..<bytes.count
        return try bytes.withUnsafeBytes { raw in
            var out: [EBMLElement] = []
            var i = range.lowerBound
            while i < range.upperBound {
                // Tolerate padding bytes (0x00) at the end
                if raw[i] == 0 { break }
                guard let (id, idLen) = EBML.readID(raw, at: i),
                      let (size, sizeLen) = EBML.readVint(raw, at: i + idLen) else {
                    throw EBMLError.invalidVint(offset: baseOffset + Int64(i))
                }
                let start = i + idLen + sizeLen
                // The size field itself can reach beyond the parent
                guard start <= range.upperBound else { break }
                guard size != EBML.unknownSize, UInt64(range.upperBound - start) >= size else {
                    // Truncated last element: take what is there
                    if size != EBML.unknownSize {
                        out.append(EBMLElement(id: id, payload: start..<range.upperBound, absoluteOffset: baseOffset + Int64(i)))
                    }
                    break
                }
                let end = start + Int(size)
                out.append(EBMLElement(id: id, payload: start..<end, absoluteOffset: baseOffset + Int64(i)))
                i = end
            }
            return out
        }
    }

    func uint(_ e: EBMLElement) -> UInt64 { bytes.withUnsafeBytes { EBML.uint(UnsafeRawBufferPointer(rebasing: $0[e.payload])) } }
    func int(_ e: EBMLElement) -> Int64 { bytes.withUnsafeBytes { EBML.int(UnsafeRawBufferPointer(rebasing: $0[e.payload])) } }
    func float(_ e: EBMLElement) -> Double { bytes.withUnsafeBytes { EBML.float(UnsafeRawBufferPointer(rebasing: $0[e.payload])) } }
    func string(_ e: EBMLElement) -> String { bytes.withUnsafeBytes { EBML.string(UnsafeRawBufferPointer(rebasing: $0[e.payload])) } }
    func data(_ e: EBMLElement) -> Data { Data(bytes[e.payload]) }
    func sub(_ e: EBMLElement) -> [UInt8] { Array(bytes[e.payload]) }
}
