import Foundation

/// Reading boxes of ISO-BMFF (MP4, M4V) and QuickTime (MOV): header, children, numbers. Basis for `MP4Demuxer`.
enum MP4Boxes {
    struct Box {
        var type: String
        var content: ArraySlice<UInt8>
    }

    enum Problem: Error, CustomStringConvertible, Equatable {
        case noMP4
        case withoutMoov
        case broken(String)
        case tooLarge(String, Int64)

        var description: String {
            switch self {
            case .noMP4: "not an MP4/MOV (no ftyp/moov box at the start)"
            case .withoutMoov: "no moov (file incomplete?)"
            case let .broken(w): "MP4 broken: \(w)"
            case let .tooLarge(t, n): "Box \(t) too large (\(n) bytes)"
            }
        }
    }

    /// Types that can appear at the start of an MP4/MOV (detection from the first bytes)
    static let initialTypes: Set<String> = ["ftyp", "moov", "mdat", "free", "skip", "wide", "pnot", "styp", "sidx", "uuid"]

    /// Detects MP4/MOV by the first box: known type, plausible size; `ftyp` or `moov` in the first boxes
    static func detect(_ b: [UInt8]) -> Bool {
        var pos = 0
        var watched = 0
        while pos + 8 <= b.count, watched < 4 {
            let size = Int(be32(b[...], pos))
            let type = typeName(b[...], pos + 4)
            guard initialTypes.contains(type) else { return false }
            if type == "ftyp" || type == "moov" { return true }
            var n = size
            if size == 1 {
                guard pos + 16 <= b.count else { return false }
                n = Int(clamping: be64(b[...], pos + 8))
            }
            guard n >= 8, n <= b.count - pos else { return false }
            pos += n
            watched += 1
        }
        return false
    }

    /// Children of a box (or of a list of boxes). Size 1: 64 bits, size 0: to the end.
    static func children(_ b: ArraySlice<UInt8>) throws -> [Box] {
        var r: [Box] = []
        var i = b.startIndex
        while i + 8 <= b.endIndex {
            var size = Int(be32(b, i))
            let type = typeName(b, i + 4)
            var header = 8
            if size == 1 {
                guard i + 16 <= b.endIndex else { throw Problem.broken("64-bit size of \(type) truncated") }
                let g = be64(b, i + 8)
                guard g <= UInt64(Int.max) else { throw Problem.broken("size of \(type)") }
                size = Int(g)
                header = 16
            } else if size == 0 {
                size = b.endIndex - i
            }
            guard size >= header, size <= b.endIndex - i else {
                // Some writers append 4 zero bytes (QuickTime terminator): not an error
                if size == 0 || b[i..<min(i + 4, b.endIndex)].allSatisfy({ $0 == 0 }) { break }
                throw Problem.broken("box \(type) longer than its surroundings")
            }
            r.append(Box(type: type, content: b[(i + header)..<(i + size)]))
            i += size
        }
        return r
    }

    /// First child of a type
    static func kind(_ b: ArraySlice<UInt8>, _ type: String) -> ArraySlice<UInt8>? {
        (try? children(b))?.first { $0.type == type }?.content
    }

    /// Path through nested boxes, e.g. ["mdia", "minf", "stbl"]
    static func path(_ b: ArraySlice<UInt8>, _ types: [String]) -> ArraySlice<UInt8>? {
        var x = b
        for t in types {
            guard let k = kind(x, t) else { return nil }
            x = k
        }
        return x
    }

    static func typeName(_ b: ArraySlice<UInt8>, _ i: Int) -> String {
        guard i + 4 <= b.endIndex else { return "" }
        return String(decoding: b[i..<(i + 4)].map { $0 >= 0x20 && $0 < 0x7F ? $0 : 0x3F }, as: UTF8.self)
    }

    static func fourCC(_ s: String) -> UInt64 {
        s.utf8.prefix(4).reduce(0) { ($0 << 8) | UInt64($1) }
    }
}

// MARK: - Numbers (big endian, indices absolute in the slice)

extension MP4Boxes {
@inline(__always) static func be16(_ b: ArraySlice<UInt8>, _ i: Int) -> UInt16 {
    guard i >= b.startIndex, i + 2 <= b.endIndex else { return 0 }
    return UInt16(b[i]) << 8 | UInt16(b[i + 1])
}

@inline(__always) static func be32(_ b: ArraySlice<UInt8>, _ i: Int) -> UInt32 {
    guard i >= b.startIndex, i + 4 <= b.endIndex else { return 0 }
    return UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
}

@inline(__always) static func be64(_ b: ArraySlice<UInt8>, _ i: Int) -> UInt64 {
    UInt64(be32(b, i)) << 32 | UInt64(be32(b, i + 4))
}
}

/// Reader in a slice with a running position; reading past the end yields 0 and sets `overflow`
struct MP4Reader {
    let b: ArraySlice<UInt8>
    var i: Int
    var overflow = false

    init(_ b: ArraySlice<UInt8>) {
        self.b = b
        self.i = b.startIndex
    }

    var rest: Int { max(0, b.endIndex - i) }

    mutating func u8() -> UInt8 {
        guard i < b.endIndex else { overflow = true; return 0 }
        defer { i += 1 }
        return b[i]
    }

    mutating func u16() -> UInt16 {
        guard i + 2 <= b.endIndex else { overflow = true; i = b.endIndex; return 0 }
        defer { i += 2 }
        return MP4Boxes.be16(b, i)
    }

    mutating func u24() -> UInt32 { UInt32(u8()) << 16 | UInt32(u16()) }

    mutating func u32() -> UInt32 {
        guard i + 4 <= b.endIndex else { overflow = true; i = b.endIndex; return 0 }
        defer { i += 4 }
        return MP4Boxes.be32(b, i)
    }

    mutating func u64() -> UInt64 {
        guard i + 8 <= b.endIndex else { overflow = true; i = b.endIndex; return 0 }
        defer { i += 8 }
        return MP4Boxes.be64(b, i)
    }

    mutating func s32() -> Int32 { Int32(bitPattern: u32()) }

    mutating func skip(_ n: Int) {
        if n > b.endIndex - i { overflow = true; i = b.endIndex } else { i += n }
    }

    /// Version and flags of a FullBox
    mutating func fullBoxHeader() -> (version: UInt8, flags: UInt32) { (u8(), u24()) }
}
