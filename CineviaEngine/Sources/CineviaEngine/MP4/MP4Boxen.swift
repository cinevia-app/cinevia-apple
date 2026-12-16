import Foundation

/// Boxen von ISO-BMFF (MP4, M4V) und QuickTime (MOV) lesen: Kopf, Kinder, Zahlen. Grundlage fuer `MP4Demuxer`.
enum MP4Boxen {
    struct Box {
        var typ: String
        var inhalt: ArraySlice<UInt8>
    }

    enum Fehler: Error, CustomStringConvertible, Equatable {
        case keinMP4
        case ohneMoov
        case kaputt(String)
        case zuGross(String, Int64)

        var description: String {
            switch self {
            case .keinMP4: "kein MP4/MOV (keine ftyp/moov-Box am Anfang)"
            case .ohneMoov: "kein moov (Datei unvollstaendig?)"
            case let .kaputt(w): "MP4 kaputt: \(w)"
            case let .zuGross(t, n): "Box \(t) zu gross (\(n) Bytes)"
            }
        }
    }

    /// Typen, die am Anfang einer MP4/MOV stehen koennen (Erkennen an den ersten Bytes)
    static let anfangsTypen: Set<String> = ["ftyp", "moov", "mdat", "free", "skip", "wide", "pnot", "styp", "sidx", "uuid"]

    /// Erkennt MP4/MOV an der ersten Box: bekannter Typ, plausible Groesse; `ftyp` oder `moov` in den ersten Boxen
    static func erkennen(_ b: [UInt8]) -> Bool {
        var pos = 0
        var gesehen = 0
        while pos + 8 <= b.count, gesehen < 4 {
            let groesse = Int(be32(b[...], pos))
            let typ = typName(b[...], pos + 4)
            guard anfangsTypen.contains(typ) else { return false }
            if typ == "ftyp" || typ == "moov" { return true }
            var n = groesse
            if groesse == 1 {
                guard pos + 16 <= b.count else { return false }
                n = Int(clamping: be64(b[...], pos + 8))
            }
            guard n >= 8 else { return false }
            pos += n
            gesehen += 1
        }
        return false
    }

    /// Kinder einer Box (oder einer Liste von Boxen). Groesse 1: 64 Bit, Groesse 0: bis zum Ende.
    static func kinder(_ b: ArraySlice<UInt8>) throws -> [Box] {
        var r: [Box] = []
        var i = b.startIndex
        while i + 8 <= b.endIndex {
            var groesse = Int(be32(b, i))
            let typ = typName(b, i + 4)
            var kopf = 8
            if groesse == 1 {
                guard i + 16 <= b.endIndex else { throw Fehler.kaputt("64-Bit-Groesse von \(typ) abgeschnitten") }
                let g = be64(b, i + 8)
                guard g <= UInt64(Int.max) else { throw Fehler.kaputt("Groesse von \(typ)") }
                groesse = Int(g)
                kopf = 16
            } else if groesse == 0 {
                groesse = b.endIndex - i
            }
            guard groesse >= kopf, i + groesse <= b.endIndex else {
                // Einige Schreiber haengen 4 Nullbytes an (QuickTime-Terminator): kein Fehler
                if groesse == 0 || b[i..<min(i + 4, b.endIndex)].allSatisfy({ $0 == 0 }) { break }
                throw Fehler.kaputt("Box \(typ) laenger als ihre Umgebung")
            }
            r.append(Box(typ: typ, inhalt: b[(i + kopf)..<(i + groesse)]))
            i += groesse
        }
        return r
    }

    /// Erstes Kind eines Typs
    static func kind(_ b: ArraySlice<UInt8>, _ typ: String) -> ArraySlice<UInt8>? {
        (try? kinder(b))?.first { $0.typ == typ }?.inhalt
    }

    /// Pfad durch verschachtelte Boxen, etwa ["mdia", "minf", "stbl"]
    static func pfad(_ b: ArraySlice<UInt8>, _ typen: [String]) -> ArraySlice<UInt8>? {
        var x = b
        for t in typen {
            guard let k = kind(x, t) else { return nil }
            x = k
        }
        return x
    }

    static func typName(_ b: ArraySlice<UInt8>, _ i: Int) -> String {
        guard i + 4 <= b.endIndex else { return "" }
        return String(decoding: b[i..<(i + 4)].map { $0 >= 0x20 && $0 < 0x7F ? $0 : 0x3F }, as: UTF8.self)
    }

    static func fourCC(_ s: String) -> UInt64 {
        s.utf8.prefix(4).reduce(0) { ($0 << 8) | UInt64($1) }
    }
}

// MARK: - Zahlen (big endian, Indizes absolut im Slice)

extension MP4Boxen {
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

/// Leser in einem Slice mit fortlaufender Stelle; ueber das Ende gelesen ergibt 0 und setzt `ueberlauf`
struct MP4Leser {
    let b: ArraySlice<UInt8>
    var i: Int
    var ueberlauf = false

    init(_ b: ArraySlice<UInt8>) {
        self.b = b
        self.i = b.startIndex
    }

    var rest: Int { max(0, b.endIndex - i) }

    mutating func u8() -> UInt8 {
        guard i < b.endIndex else { ueberlauf = true; return 0 }
        defer { i += 1 }
        return b[i]
    }

    mutating func u16() -> UInt16 {
        guard i + 2 <= b.endIndex else { ueberlauf = true; i = b.endIndex; return 0 }
        defer { i += 2 }
        return MP4Boxen.be16(b, i)
    }

    mutating func u24() -> UInt32 { UInt32(u8()) << 16 | UInt32(u16()) }

    mutating func u32() -> UInt32 {
        guard i + 4 <= b.endIndex else { ueberlauf = true; i = b.endIndex; return 0 }
        defer { i += 4 }
        return MP4Boxen.be32(b, i)
    }

    mutating func u64() -> UInt64 {
        guard i + 8 <= b.endIndex else { ueberlauf = true; i = b.endIndex; return 0 }
        defer { i += 8 }
        return MP4Boxen.be64(b, i)
    }

    mutating func s32() -> Int32 { Int32(bitPattern: u32()) }

    mutating func ueberspringe(_ n: Int) {
        if i + n > b.endIndex { ueberlauf = true; i = b.endIndex } else { i += n }
    }

    /// Version und Flags einer FullBox
    mutating func vollKopf() -> (version: UInt8, flags: UInt32) { (u8(), u24()) }
}
