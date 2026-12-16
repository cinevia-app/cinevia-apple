import FilmhortKern
import Foundation

/// Mehrere Quellen als eine (DVD: VTS_xx_1.VOB … VTS_xx_9.VOB, je hoechstens 1 GB).
public struct ConcatenatedByteSource: ByteSource {
    public let parts: [(source: any ByteSource, length: Int64)]
    private let starts: [Int64]
    public let total: Int64

    public init(parts: [(source: any ByteSource, length: Int64)]) {
        self.parts = parts
        var s: [Int64] = [], t: Int64 = 0
        for p in parts { s.append(t); t += p.length }
        starts = s
        total = t
    }

    public func length() async throws -> Int64? { total }
    public var description: String { parts.map(\.source.description).joined(separator: " + ") }
    public var isRemote: Bool { parts.contains { $0.source.isRemote } }

    public func read(at offset: Int64, count: Int) async throws -> Data {
        guard offset < total, count > 0 else { return Data() }
        var out = Data()
        var pos = offset
        var left = Int64(min(Int64(count), total - offset))
        var i = (starts.lastIndex { $0 <= pos }) ?? 0
        while left > 0, i < parts.count {
            let inPart = pos - starts[i]
            let n = min(left, parts[i].length - inPart)
            if n > 0 {
                let d = try await parts[i].source.read(at: inPart, count: Int(n))
                out.append(d)
                if Int64(d.count) < n { break }
                pos += n; left -= n
            }
            i += 1
        }
        return out
    }
}

/// Fehler beim Oeffnen einer DVD als Program Stream
public enum DVDError: Error, CustomStringConvertible, Sendable {
    case noTitle
    case missingVOB(String)

    public var description: String {
        switch self {
        case .noTitle: "DVD ohne abspielbaren Titel"
        case let .missingVOB(n): "\(n) fehlt"
        }
    }
}

/// DVD-Video im Dateisystem eines Abbilds (oder Ordners): Haupttitel waehlen und als Program Stream oeffnen.
/// Den Aufbau (Titel, Programmketten mit Zellen und Sektoren, Winkelbloecke, Kapitel, Spuren mit Kennung im Strom,
/// Farbtabelle, Zeitkarte, VOBU-Adressen) liest der Disc-Kern (`FilmhortKern.DVDDisc`); hier entsteht daraus nur der
/// Demuxer ueber die aneinandergehaengten VOB-Dateien des Titelsatzes.
public struct DVDDisc: Sendable {
    public let provider: any CineviaEngine.FileProvider
    /// Pfad des Ordners VIDEO_TS im Provider (Schreibweise wie im Abbild)
    public let folder: String
    public let kern: FilmhortKern.DVDDisc

    public var titles: [DVDTitel] { kern.titel }
    /// Haupttitel nach der Regel des Kerns (laengste Laufzeit, dann mehr Kapitel, dann kleinere Nummer)
    public var mainTitle: DVDTitel? { kern.hauptTitel }

    public static func open(_ provider: any CineviaEngine.FileProvider) async throws -> DVDDisc {
        let root = try await provider.list("")
        guard let folder = root.first(where: { $0.uppercased() == "VIDEO_TS" }) else { throw DVDError.noTitle }
        let namen = try await provider.list(folder)
        let kern = try await FilmhortKern.DVDDisc.open(DVDOrdner(provider: provider, folder: folder, namen: namen))
        return DVDDisc(provider: provider, folder: folder, kern: kern)
    }

    /// Zahl der Winkel eines Titels (1 ohne Winkelblock)
    public func winkel(title number: Int? = nil) -> Int {
        guard let t = number.flatMap({ n in titles.first { $0.nummer == n } }) ?? mainTitle, let satz = kern.titelsaetze[t.titelsatz] else { return 1 }
        return t.ketten.compactMap { satz.ketten[$0] }.map { DVDWinkel.anzahl($0.zellen) }.max() ?? 1
    }

    /// Titel `number` (1-basiert, wie in VIDEO_TS.IFO) oder der Haupttitel; `winkel` ab 1 (ausserhalb des Bereichs:
    /// je Block die letzte Zelle)
    public func demuxer(title number: Int? = nil, winkel: Int = 1) async throws -> ProgramStreamDemuxer {
        guard let t = number.flatMap({ n in titles.first { $0.nummer == n } }) ?? mainTitle,
              let satz = kern.titelsaetze[t.titelsatz] else { throw DVDError.noTitle }
        let names = try await provider.list(folder)
        var parts: [(source: any ByteSource, length: Int64)] = []
        for k in 1...9 {
            let n = String(format: "VTS_%02d_%d.VOB", t.titelsatz, k)
            guard let name = names.first(where: { $0.uppercased() == n }) else { break }
            let s = try provider.source("\(folder)/\(name)")
            guard let len = try await s.length() else { throw DVDError.missingVOB(n) }
            parts.append((s, len))
        }
        guard !parts.isEmpty else { throw DVDError.missingVOB(String(format: "VTS_%02d_1.VOB", t.titelsatz)) }
        let source = ConcatenatedByteSource(parts: parts)
        // Verschachtelte Zellen, die spielen: ihre ILVUs (sonst laese der Demuxer die Bytes der anderen Winkel mit).
        // Ohne lesbare Kette bleibt die Zelle ein Bereich (wie vorher).
        var ilvus: [Int: [DVDWinkel.ILVU]] = [:]
        for k in t.ketten.compactMap({ satz.ketten[$0] }) {
            let spielt = DVDWinkel.gespielt(k.zellen, winkel: winkel)
            for (i, c) in k.zellen.enumerated() where c.verschachtelt && spielt.contains(i) && ilvus[Int(c.ersterSektor)] == nil {
                let von = Int64(c.ersterSektor) * 2048, bis = min(source.total, (Int64(c.letzterSektor) + 1) * 2048)
                if let l = try? await DVDWinkel.ilvus(source, von: von, bis: bis) { ilvus[Int(c.ersterSektor)] = l }
            }
        }
        let o = Self.options(title: t, satz: satz, total: source.total, winkel: winkel, ilvus: ilvus)
        return try await ProgramStreamDemuxer.open(source, options: o)
    }

    static func ns(_ sekunden: Double) -> Nanoseconds { Nanoseconds((sekunden * 1e9).rounded()) }

    static func options(title t: DVDTitel, satz: DVDTitelsatz, total: Int64, winkel: Int = 1,
                        ilvus: [Int: [DVDWinkel.ILVU]] = [:]) -> ProgramStreamDemuxer.Options {
        var o = ProgramStreamDemuxer.Options()
        let ketten = t.ketten.compactMap { satz.ketten[$0] }
        // Zeitleiste: die gespielten Zellen aller Ketten des Titels nacheinander
        var time: Nanoseconds = 0
        var segments: [ProgramStreamDemuxer.Segment] = []
        var programmStarts: [Nanoseconds] = []
        for k in ketten {
            var start: [Int: Nanoseconds] = [:]
            let spielt = DVDWinkel.gespielt(k.zellen, winkel: winkel)
            for (i, c) in k.zellen.enumerated() where spielt.contains(i) {
                let d = ns(c.dauer)
                start[i + 1] = time
                if let l = ilvus[Int(c.ersterSektor)], let p0 = l.first?.ptm {
                    // Je ILVU ein Segment, Zeit aus dem vobu_s_ptm relativ zur ersten ILVU der Zelle; nahtlos aneinander
                    for (j, u) in l.enumerated() {
                        let ab = min(d, max(0, (u.ptm - p0) * 100_000 / 9))
                        let bis = j + 1 < l.count ? min(d, max(ab, (l[j + 1].ptm - p0) * 100_000 / 9)) : d
                        segments.append(.init(start: u.bereich.lowerBound, end: min(total, u.bereich.upperBound), time: time + ab,
                                              duration: bis - ab, nahtlos: j > 0 || c.nahtlos))
                    }
                } else {
                    // Nahtlose Zelle (Kategorie Bit 3): die Stroeme laufen ueber die Grenze weiter, auch wenn die Bytes
                    // nicht anschliessen (vor einem Winkelblock, anderer Winkel als 1)
                    segments.append(.init(start: Int64(c.ersterSektor) * 2048, end: min(total, (Int64(c.letzterSektor) + 1) * 2048),
                                          time: time, duration: d, nahtlos: c.nahtlos))
                }
                time += d
            }
            // Programm beginnt in einem nicht gespielten Winkel: naechste gespielte Zelle
            programmStarts += k.programmkarte.map { z in start[z] ?? start.filter { $0.key >= z }.min { $0.key < $1.key }?.value ?? time }
        }
        o.segments = segments
        o.duration = time
        o.title = "Titel \(t.nummer)"
        // Kapitel: wie der Kern sie aus PTT_SRPT bestimmt; ohne die Programme der Ketten
        let starts = t.kapitelStarts.isEmpty ? programmStarts : t.kapitelStarts.map(ns)
        o.chapters = starts.enumerated().map { k, s in
            Chapter(uid: UInt64(k + 1), start: s, end: k + 1 < starts.count ? starts[k + 1] : time, title: "Kapitel \(k + 1)")
        }
        // Spuren in der Reihenfolge der Attribute (logische Nummern), Kennung im Strom vom Kern
        for a in t.audio {
            let number: UInt64
            switch a.format {
            case .ac3, .dts, .lpcm: number = 0xBD00 + UInt64(a.kennung)
            case .mpeg1, .mpeg2: number = UInt64(a.kennung)
            case .sdds, .unbekannt: continue
            }
            var name: String?
            switch a.zusatz {
            case 2: name = "fuer Sehbehinderte"
            case 3, 4: name = "Kommentar"
            default: break
            }
            o.declared.append(.init(number: number, language: LanguageCodes.iso6392(a.sprache), name: name))
        }
        // In Schritten mit festen Typen: als ein Ausdruck scheiterte die Typpruefung im Release-Test-Bau fuer iphoneos
        let tabelle: [UInt32] = ketten.first?.farbtabelle ?? []
        let farben: [(y: UInt8, cr: UInt8, cb: UInt8)] = tabelle.map { (v: UInt32) -> (y: UInt8, cr: UInt8, cb: UInt8) in
            let y = UInt8(truncatingIfNeeded: v >> 16)
            let cr = UInt8(truncatingIfNeeded: v >> 8)
            let cb = UInt8(truncatingIfNeeded: v)
            return (y: y, cr: cr, cb: cb)
        }
        let palette = vobSubIndex(width: t.video.breite, height: t.video.hoehe, palette: farben)
        for u in t.untertitel {
            o.declared.append(.init(number: 0xBD00 + UInt64(u.kennung), language: LanguageCodes.iso6392(u.sprache), codecPrivate: palette))
        }
        o.onlyDeclared = true
        // Zeitkarte als Einstiegspunkte (Eintrag k = Zeit (k+1) × Einheit); nur bei einer Kette, sonst passt die
        // Zeitleiste der Karte nicht zu der des Titels
        if ketten.count == 1, let nr = t.ketten.first, let m = satz.zeitkarten[nr], m.einheit > 0 {
            o.entryPoints = [(0, o.segments?.first?.start ?? 0)]
                + m.eintraege.enumerated().map { (Nanoseconds(($0.offset + 1) * m.einheit) * 1_000_000_000, Int64($0.element.sektor) * 2048) }
        }
        o.vobuOffsets = satz.vobuAdressen.map { Int64($0) * 2048 }
        // Mit Luecken (anderer Winkel, ILVUs): Einstiege nur in gespielten Bytes. Ein Einstieg in einer Luecke rueckt an
        // den Anfang des naechsten Segments (die ILVUs der Winkel wechseln sich in der Zeit ab), VOBUs dort fallen weg.
        let segs = segments
        func drin(_ b: Int64) -> Bool { segs.contains { $0.start <= b && b < $0.end } }
        if zip(segs, segs.dropFirst()).contains(where: { $0.end != $1.start }) {
            o.entryPoints = o.entryPoints.compactMap { e in
                drin(e.offset) ? e : segs.first { $0.start > e.offset }.map { (e.time, $0.start) }
            }
            var gesehen = Set<Int64>()
            o.entryPoints = o.entryPoints.filter { gesehen.insert($0.offset).inserted }
            o.vobuOffsets = o.vobuOffsets.filter(drin)
        }
        return o
    }

    /// CodecPrivate fuer S_VOBSUB wie im .idx (Groesse, Farbtabelle als RGB)
    static func vobSubIndex(width: Int, height: Int, palette: [(y: UInt8, cr: UInt8, cb: UInt8)]) -> Data {
        let rgb = palette.map { p -> String in
            let y = Double(p.y), cr = Double(p.cr) - 128, cb = Double(p.cb) - 128
            func c(_ v: Double) -> Int { Int(min(255, max(0, v.rounded()))) }
            // BT.601, Studio-Bereich wie in libdvdread/VobSub
            let yy = 1.164 * (y - 16)
            return String(format: "%02x%02x%02x", c(yy + 1.596 * cr), c(yy - 0.813 * cr - 0.391 * cb), c(yy + 2.018 * cb))
        }
        return Data("size: \(width)x\(height)\npalette: \(rgb.joined(separator: ", "))\n".utf8)
    }
}

/// Der Ordner VIDEO_TS als `FileProvider` des Kerns: der Kern fragt `VIDEO_TS.IFO`, `VTS_nn_0.IFO` und die `.BUP`
/// in genau dieser Schreibweise, das Abbild bzw. der Server darf sie anders schreiben.
struct DVDOrdner: FilmhortKern.FileProvider {
    let provider: any CineviaEngine.FileProvider
    let folder: String
    let namen: [String]

    private func pfad(_ p: String) -> String? {
        var teil = Substring(p)
        if teil.uppercased().hasPrefix("VIDEO_TS/") { teil = teil.dropFirst(9) }
        guard !teil.contains("/") else { return nil }
        return namen.first { $0.uppercased() == teil.uppercased() }.map { "\(folder)/\($0)" }
    }

    /// Der DVD-Teil des Kerns liest nur ganze IFO-Dateien (`contents`); die VOBs oeffnet die Engine selbst
    func source(_ path: String) throws -> any Bereichsleser {
        throw FilmhortKern.FileProviderError.notFound(path)
    }

    func list(_ directory: String) async throws -> [String] { namen }

    func contents(of path: String) async throws -> [UInt8]? {
        guard let p = pfad(path) else { return nil }
        return try await provider.contents(of: p).map { [UInt8]($0) }
    }

    var description: String { "\(provider.description)/\(folder)" }
}

/// ISO 639-1 (IFO) -> ISO 639-2/B (Engine, Matroska)
enum LanguageCodes {
    static func iso6392(_ c: String?) -> String {
        guard let c = c?.lowercased() else { return "und" }
        return table[c] ?? "und"
    }

    static let table: [String: String] = [
        "en": "eng", "de": "ger", "fr": "fre", "es": "spa", "it": "ita", "nl": "dut", "pt": "por", "sv": "swe",
        "da": "dan", "no": "nor", "nb": "nob", "nn": "nno", "fi": "fin", "is": "ice", "pl": "pol", "cs": "cze",
        "sk": "slo", "hu": "hun", "ro": "rum", "bg": "bul", "hr": "hrv", "sr": "srp", "sl": "slv", "el": "gre",
        "tr": "tur", "ru": "rus", "uk": "ukr", "he": "heb", "iw": "heb", "ar": "ara", "hi": "hin", "th": "tha",
        "zh": "chi", "ja": "jpn", "ko": "kor", "id": "ind", "ms": "may", "vi": "vie", "et": "est", "lv": "lav",
        "lt": "lit", "ca": "cat", "eu": "baq", "gl": "glg", "ga": "gle", "cy": "wel", "la": "lat", "fa": "per",
        "ta": "tam", "te": "tel", "bn": "ben", "ur": "urd", "af": "afr", "sq": "alb", "mk": "mac", "be": "bel",
    ]
}
