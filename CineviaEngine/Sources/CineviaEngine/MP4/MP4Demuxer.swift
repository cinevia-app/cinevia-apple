import FilmhortKern
import Foundation

/// MP4/M4V/MOV-Leser (ISO-BMFF und QuickTime; Owner-Entscheidung 13.11.2026, Auftrag Engine 36): MP4 spielt wie MKV
/// ueber die eigene Videoschicht, ohne Umweg ueber den Server.
///
/// Ablauf: `open` liest die Boxen der obersten Ebene bis `moov` (auch hinter `mdat`, dann ein Kopf je Box), daraus
/// je Spur Beschreibung (avcC/hvcC, esds, dac3/dec3, tx3g, pasp, colr, clli, mdcv, Dolby Vision dvcC/dvvC),
/// Editliste und Probentabelle (stsz/stz2, stco/co64, stsc, stts, ctts, stss). `nextPacket()` liefert die Proben
/// aller Spuren nach ihrer Lage in der Datei (fortlaufendes Lesen auch ueber HTTP), mit Darstellungs- und
/// Decodierzeit. Fragmentierte Dateien (`mvex`, `moof`/`mdat`) liest er Fragment fuer Fragment; zum Spulen dienen
/// `mfra`/`tfra`, sonst `sidx`, sonst die Fragmentkoepfe (ohne die Daten dazwischen zu laden).
/// Kapitel: Kapitelspur (`tref/chap`) oder Nero `chpl` ueber den Kern (`MP4.kapitel`).
public actor MP4Demuxer: MediaDemuxer {
    public private(set) var info = MediaInfo()
    public private(set) var tracks: [MediaTrack] = []
    public private(set) var chapters: [Chapter] = []
    /// Hauptmarke aus `ftyp` ("isom", "mp42", "M4V ", "qt  ")
    public private(set) var marke: String?
    public private(set) var fragmentiert = false
    /// Fragmente, die zum Spulen bekannt sind (Lage des moof, Zeit in ns), aufsteigend
    public private(set) var fragmentListe: [(offset: Int64, zeit: Nanoseconds)] = []
    /// Nicht abspielbare Spuren mit Grund (Diagnose)
    public private(set) var hinweise: [UInt64: String] = [:]

    public nonisolated let sourceDescription: String
    private let source: any ByteSource
    private let reader: BufferedReader
    private let laenge: Int64
    private var spuren: [UInt32: MP4SpurInfo] = [:]
    /// Proben der gerade gelesenen Gegend je Spur (unfragmentiert: alle) und die naechste je Spur
    private var proben: [UInt32: [MP4Probe]] = [:]
    private var naechste: [UInt32: Int] = [:]
    /// Fragmentiert: Stelle hinter dem zuletzt geladenen moof, Ende der Decodierzeit je Spur
    private var fragmentWeiter: Int64?
    private var letzteDTS: [UInt32: Int64] = [:]
    private var ersterMoof: Int64?
    private var kleineLesungen = 0
    private var kleineBytes: Int64 = 0

    /// Obergrenze fuer moov und moof (moov eines 3-h-Films mit 60p: wenige MB)
    static let maxBox: Int64 = 256 << 20

    private init(source: any ByteSource, reader: BufferedReader, laenge: Int64) {
        self.source = source
        self.reader = reader
        self.laenge = laenge
        self.sourceDescription = source.description
    }

    public static func open(_ source: any ByteSource) async throws -> MP4Demuxer {
        let reader = try await BufferedReader(source: source)
        guard let n = reader.length else { throw MP4Boxen.Fehler.kaputt("Laenge der Quelle unbekannt") }
        let d = MP4Demuxer(source: source, reader: reader, laenge: n)
        try await d.lesenKopf()
        return d
    }

    public var ioStatistics: (reads: Int, bytes: Int64) {
        (reader.sourceReads + kleineLesungen, reader.sourceBytes + kleineBytes)
    }

    public func track(_ number: UInt64) -> MediaTrack? { spuren[UInt32(truncatingIfNeeded: number)]?.track }

    // MARK: - Lesen an der Quelle vorbei (Koepfe, moov, moof: kleine gezielte Bereiche, kein 4-MB-Block)

    private func direkt(_ offset: Int64, _ n: Int) async throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(n)
        var pos = offset
        while out.count < n {
            let d = try await source.read(at: pos, count: n - out.count)
            if d.isEmpty { break }
            out.append(contentsOf: d)
            pos += Int64(d.count)
        }
        kleineLesungen += 1
        kleineBytes += Int64(out.count)
        return out
    }

    struct Kopf { var typ: String; var kopf: Int; var groesse: Int64 }

    /// Kopf der Box bei `offset` (nil am Ende oder bei Unsinn)
    private func kopf(at offset: Int64) async throws -> Kopf? {
        guard offset + 8 <= laenge else { return nil }
        let b = try await direkt(offset, Int(min(16, laenge - offset)))
        guard b.count >= 8 else { return nil }
        let s = b[...]
        var g = Int64(MP4Boxen.be32(s, 0))
        let typ = MP4Boxen.typName(s, 4)
        var k = 8
        if g == 1 {
            guard b.count >= 16 else { return nil }
            g = Int64(clamping: MP4Boxen.be64(s, 8))
            k = 16
        } else if g == 0 {
            g = laenge - offset
        }
        guard g >= Int64(k) else { return nil }
        return Kopf(typ: typ, kopf: k, groesse: g)
    }

    private func inhalt(_ h: Kopf, at offset: Int64) async throws -> ArraySlice<UInt8> {
        let n = h.groesse - Int64(h.kopf)
        guard n <= Self.maxBox else { throw MP4Boxen.Fehler.zuGross(h.typ, n) }
        let b = try await direkt(offset + Int64(h.kopf), Int(n))
        guard Int64(b.count) == n else { throw MP4Boxen.Fehler.kaputt("\(h.typ) abgeschnitten") }
        return b[...]
    }

    // MARK: - Kopf

    private func lesenKopf() async throws {
        var pos: Int64 = 0
        var moov: ArraySlice<UInt8>?
        var sidx: (ende: Int64, inhalt: ArraySlice<UInt8>)?
        var erste = true
        while let h = try await kopf(at: pos) {
            if erste {
                guard MP4Boxen.anfangsTypen.contains(h.typ) else { throw MP4Boxen.Fehler.keinMP4 }
                erste = false
            }
            switch h.typ {
            case "ftyp":
                let b = try await inhalt(h, at: pos)
                marke = MP4Boxen.typName(b, b.startIndex)
            case "moov":
                moov = try await inhalt(h, at: pos)
            case "sidx" where sidx == nil:
                // Bezug der Verweise ist das Ende der Box
                sidx = (pos + h.groesse, try await inhalt(h, at: pos))
            case "moof":
                ersterMoof = ersterMoof ?? pos
            default: break
            }
            // moov da: unfragmentiert fertig; fragmentiert bis zum ersten moof
            if let m = moov {
                let mvex = MP4Boxen.kind(m, "mvex") != nil
                if !mvex || ersterMoof != nil { break }
            }
            pos += h.groesse
        }
        guard let moov else { throw MP4Boxen.Fehler.ohneMoov }
        try leseMoov(moov)
        if fragmentiert {
            fragmentWeiter = ersterMoof
            await fragmentIndexLesen(sidx: sidx)
        }
        // Kapitel ueber den Kern (Kapitelspur oder Nero chpl); Fehler darin halten die Wiedergabe nicht auf
        let kern = KernLeser(quelle: source, groesse: UInt64(laenge))
        chapters = (try? await FilmhortKern.MP4.kapitel(kern)) ?? []
        if let d = info.duration {
            for i in chapters.indices { chapters[i].end = i + 1 < chapters.count ? chapters[i + 1].start : d }
        }
    }

    private func leseMoov(_ moov: ArraySlice<UInt8>) throws {
        var filmSkala: UInt32 = 1000
        var filmDauer: UInt64 = 0
        if let mvhd = MP4Boxen.kind(moov, "mvhd") {
            var l = MP4Leser(mvhd)
            let (v, _) = l.vollKopf()
            l.ueberspringe(v == 1 ? 16 : 8)
            filmSkala = l.u32()
            filmDauer = v == 1 ? l.u64() : UInt64(l.u32())
        }
        var liste: [MP4SpurInfo] = []
        for k in try MP4Boxen.kinder(moov) where k.typ == "trak" {
            if let s = try MP4Spuren.lies(trak: k.inhalt, filmSkala: filmSkala) { liste.append(s) }
        }
        // mvex: Vorgaben fuer Fragmente, Gesamtdauer (mehd)
        if let mvex = MP4Boxen.kind(moov, "mvex") {
            fragmentiert = true
            for k in try MP4Boxen.kinder(mvex) {
                var l = MP4Leser(k.inhalt)
                let (v, _) = l.vollKopf()
                if k.typ == "trex" {
                    let id = l.u32()
                    l.ueberspringe(4)
                    let d = l.u32(), g = l.u32(), f = l.u32()
                    if let i = liste.firstIndex(where: { $0.id == id }) {
                        liste[i].trexDauer = d; liste[i].trexGroesse = g; liste[i].trexFlags = f
                    }
                } else if k.typ == "mehd", filmDauer == 0 {
                    filmDauer = v == 1 ? l.u64() : UInt64(l.u32())
                }
            }
        }
        // Kapitelspuren sind keine Untertitel
        let kapitelSpuren = Set(liste.flatMap(\.kapitelVerweise))
        liste.removeAll { kapitelSpuren.contains($0.id) }
        guard liste.contains(where: { $0.track.kind == .video || $0.track.kind == .audio }) else {
            throw MP4Boxen.Fehler.kaputt("keine Bild- oder Tonspur")
        }
        for s in liste {
            spuren[s.id] = s
            proben[s.id] = s.proben
            naechste[s.id] = 0
            if let h = s.hinweis { hinweise[UInt64(s.id)] = h }
            if let letzte = s.proben.last { letzteDTS[s.id] = letzte.dts + Int64(letzte.dauer) }
            spuren[s.id]?.proben = []
        }
        tracks = liste.map(\.track)
        if filmDauer > 0, filmSkala > 0 {
            info.duration = MP4Spuren.ns(Int64(clamping: filmDauer), filmSkala)
        } else {
            // Ohne Angabe: laengste Spur
            let d = liste.compactMap { s -> Nanoseconds? in
                guard let l = proben[s.id]?.last else { return nil }
                return s.ns(l.dts + Int64(l.dauer))
            }.max()
            info.duration = d
        }
        info.timestampScale = 1
        info.muxingApp = marke.map { "ISO-BMFF (\($0.trimmingCharacters(in: .whitespaces)))" }
    }

    // MARK: - Pakete

    /// Naechste Probe nach Lage in der Datei (ueber alle Spuren), `nil` am Ende
    public func nextPacket() async throws -> MediaPacket? {
        while true {
            if let (id, i) = naechsteProbe() {
                naechste[id] = i + 1
                guard let s = spuren[id], let p = proben[id]?[i] else { continue }
                if let pk = try await paket(s, p) { return pk }
                continue
            }
            guard fragmentiert, let pos = fragmentWeiter else { return nil }
            guard try await ladeFragment(ab: pos) else { return nil }
        }
    }

    private func naechsteProbe() -> (UInt32, Int)? {
        var best: (UInt32, Int, Int64)?
        for (id, liste) in proben {
            guard let i = naechste[id], i < liste.count else { continue }
            let off = liste[i].offset
            if best == nil || off < best!.2 || (off == best!.2 && id < best!.0) { best = (id, i, off) }
        }
        return best.map { ($0.0, $0.1) }
    }

    private func paket(_ s: MP4SpurInfo, _ p: MP4Probe) async throws -> MediaPacket? {
        guard p.groesse > 0, p.offset >= 0, p.offset < laenge else { return nil }
        let n = Int(min(Int64(p.groesse), laenge - p.offset))
        var daten = try await reader.readData(at: p.offset, count: n)
        if s.textProben {
            guard let t = Self.text(daten) else { return nil }
            daten = Data(t.utf8)
        }
        return MediaPacket(track: UInt64(s.id), timestamp: s.pts(p),
                           decodeTimestamp: s.track.kind == .video ? s.dts(p) : nil,
                           duration: p.dauer > 0 ? MP4Spuren.ns(Int64(p.dauer), s.zeitskala) : nil,
                           isKeyframe: p.sync, isInvisible: false, isDiscardable: false,
                           frames: [daten], offset: p.offset, fromBlockGroup: false)
    }

    /// tx3g/QuickTime-Text: 16-Bit-Laenge, Text (UTF-8, oder UTF-16 mit BOM), danach Stil-Boxen. Leer: Luecke.
    static func text(_ d: Data) -> String? {
        let b = [UInt8](d)
        guard b.count >= 2 else { return nil }
        let n = Int(b[0]) << 8 | Int(b[1])
        guard n > 0, 2 + n <= b.count else { return nil }
        let roh = Array(b[2..<(2 + n)])
        let s: String?
        if roh.count >= 2, roh[0] == 0xFE, roh[1] == 0xFF { s = String(bytes: roh[2...], encoding: .utf16BigEndian) }
        else if roh.count >= 2, roh[0] == 0xFF, roh[1] == 0xFE { s = String(bytes: roh[2...], encoding: .utf16LittleEndian) }
        else { s = String(bytes: roh, encoding: .utf8) ?? String(bytes: roh, encoding: .isoLatin1) }
        guard let t = s?.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"),
              !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return t
    }

    // MARK: - Fragmente

    /// Laedt das naechste moof ab `pos` (andere Boxen dazwischen werden uebersprungen). false am Ende.
    @discardableResult
    private func ladeFragment(ab start: Int64) async throws -> Bool {
        var pos = start
        while let h = try await kopf(at: pos) {
            if h.typ == "moof" {
                let b = try await inhalt(h, at: pos)
                let neu = try MP4Spuren.fragment(b, moofStart: pos, spuren: spuren, letzteDTS: letzteDTS)
                for id in spuren.keys {
                    let l = neu[id] ?? []
                    proben[id] = l
                    naechste[id] = 0
                    if let x = l.last { letzteDTS[id] = x.dts + Int64(x.dauer) }
                }
                if let z = fragmentZeit(neu) { merkeFragment(pos, z) }
                fragmentWeiter = pos + h.groesse
                return true
            }
            if h.typ == "mfra" { break }
            pos += h.groesse
        }
        fragmentWeiter = nil
        for id in spuren.keys { proben[id] = []; naechste[id] = 0 }
        return false
    }

    /// Bezugsspur fuers Spulen: Video, sonst die erste Spur
    private var bezug: UInt32? {
        spuren.values.filter { $0.track.kind == .video }.map(\.id).min() ?? spuren.keys.min()
    }

    private func fragmentZeit(_ f: [UInt32: [MP4Probe]]) -> Nanoseconds? {
        // Darstellungszeit der ersten Probe (wie sidx und tfra), bei der Bezugsspur ein Einstiegspunkt
        guard let id = bezug, let s = spuren[id], let p = f[id]?.first else {
            // Fragment ohne Bezugsspur: frueheste Zeit der anderen
            return f.compactMap { (id, l) in l.first.flatMap { p in spuren[id].map { $0.pts(p) } } }.min()
        }
        return s.pts(p)
    }

    private func merkeFragment(_ offset: Int64, _ zeit: Nanoseconds) {
        guard !fragmentListe.contains(where: { $0.offset == offset }) else { return }
        let i = fragmentListe.firstIndex { $0.offset > offset } ?? fragmentListe.endIndex
        fragmentListe.insert((offset, zeit), at: i)
    }

    /// Fragmentliste zum Spulen: mfra/tfra am Ende, sonst sidx; ohne beides entsteht sie beim Lesen und Suchen
    private func fragmentIndexLesen(sidx: (ende: Int64, inhalt: ArraySlice<UInt8>)?) async {
        if laenge >= 16, let ende = try? await direkt(laenge - 16, 16), MP4Boxen.typName(ende[...], 4) == "mfro" {
            let groesse = Int64(MP4Boxen.be32(ende[...], 12))
            if groesse > 16, groesse <= laenge, groesse <= Self.maxBox,
               let h = try? await kopf(at: laenge - groesse), h.typ == "mfra",
               let mfra = try? await inhalt(h, at: laenge - groesse) {
                tfraLesen(mfra)
            }
        }
        if fragmentListe.isEmpty, let sidx { sidxLesen(sidx.inhalt, ende: sidx.ende) }
        if fragmentListe.isEmpty, let m = ersterMoof { merkeFragment(m, 0) }
    }

    private func tfraLesen(_ mfra: ArraySlice<UInt8>) {
        guard let kinder = try? MP4Boxen.kinder(mfra) else { return }
        let ziel = bezug
        for k in kinder where k.typ == "tfra" {
            var l = MP4Leser(k.inhalt)
            let (v, _) = l.vollKopf()
            let id = l.u32()
            guard id == ziel || ziel == nil, let s = spuren[id] else { continue }
            let laengen = l.u32()
            let lt = Int((laengen >> 4) & 3) + 1, lr = Int((laengen >> 2) & 3) + 1, ls = Int(laengen & 3) + 1
            let n = Int(l.u32())
            for _ in 0..<min(n, 1_000_000) {
                let zeit = v == 1 ? Int64(clamping: l.u64()) : Int64(l.u32())
                let moof = v == 1 ? Int64(clamping: l.u64()) : Int64(l.u32())
                l.ueberspringe(lt + lr + ls)
                if l.ueberlauf { break }
                merkeFragment(moof, s.ns(zeit))
            }
        }
    }

    /// sidx: Verweise auf Teilsegmente (Lage ab dem Ende der sidx-Box plus first_offset, Dauer in seiner Zeitskala)
    private func sidxLesen(_ b: ArraySlice<UInt8>, ende: Int64) {
        var l = MP4Leser(b)
        let (v, _) = l.vollKopf()
        let id = l.u32()
        let skala = l.u32()
        var zeit = v == 0 ? Int64(l.u32()) : Int64(clamping: l.u64())
        let erster = v == 0 ? Int64(l.u32()) : Int64(clamping: l.u64())
        l.ueberspringe(2)
        let n = Int(l.u16())
        var pos = ende + erster
        let s = spuren[id]
        for _ in 0..<n {
            let ref = l.u32(), dauer = l.u32()
            l.ueberspringe(4)
            if l.ueberlauf { break }
            // Verweis auf ein weiteres sidx (Bit 31): nicht verfolgt
            if ref & 0x8000_0000 == 0 {
                let t = s.map { $0.ns(zeit) } ?? MP4Spuren.ns(zeit, skala)
                merkeFragment(pos, t)
            }
            pos += Int64(ref & 0x7FFF_FFFF)
            zeit += Int64(dauer)
        }
    }

    // MARK: - Spulen

    /// Springt zum letzten Einstiegspunkt (Bezugsspur, sonst `track`) <= `time`; die anderen Spuren lesen ab dessen
    /// Zeit. Liefert die Zeit des Einstiegspunkts.
    @discardableResult
    public func seek(to time: Nanoseconds, track: UInt64?) async throws -> Nanoseconds {
        let ref: UInt32? = bezug ?? track.map { UInt32(truncatingIfNeeded: $0) }
        guard let ref, let s = spuren[ref] else { return 0 }
        if fragmentiert {
            try await fragmentSuchen(time)
        }
        let liste = proben[ref] ?? []
        guard !liste.isEmpty else {
            for id in spuren.keys { naechste[id] = 0 }
            return 0
        }
        // Letzter Einstiegspunkt mit Darstellungszeit <= time (Einstiegspunkte liegen in Darstellungsreihenfolge)
        var k: Int?
        var lo = 0, hi = liste.count - 1
        while lo <= hi {
            let m = (lo + hi) / 2
            if s.pts(liste[m]) <= time { k = m; lo = m + 1 } else { hi = m - 1 }
        }
        var i = k ?? 0
        while i > 0, !liste[i].sync { i -= 1 }
        if !liste[i].sync, let j = liste.firstIndex(where: \.sync) { i = j }
        let ziel = s.pts(liste[i])
        naechste[ref] = i
        // Andere Spuren: erste Probe mit Darstellungszeit >= Ziel (Ton, Untertitel: Zeit steigt mit dem Index)
        for (id, l) in proben where id != ref {
            guard let o = spuren[id] else { continue }
            var lo = 0, hi = l.count
            while lo < hi {
                let m = (lo + hi) / 2
                if o.pts(l[m]) + MP4Spuren.ns(Int64(l[m].dauer), o.zeitskala) <= ziel { lo = m + 1 } else { hi = m }
            }
            naechste[id] = lo
        }
        return ziel
    }

    /// Laedt das Fragment, das `time` enthaelt: aus der Fragmentliste das letzte mit Zeit <= time; ist es das letzte
    /// bekannte, werden folgende Fragmentkoepfe gelesen, bis eines spaeter beginnt
    private func fragmentSuchen(_ time: Nanoseconds) async throws {
        var kandidat = fragmentListe.last { $0.zeit <= time } ?? fragmentListe.first
        // Nur bekannte Fragmente bis hierher: weiter vorn suchen (Koepfe lesen, moof laden, mdat ueberspringen)
        if let k = kandidat, k.offset == fragmentListe.last?.offset {
            var pos = k.offset
            var schritte = 0
            while schritte < 100_000, let h = try await kopf(at: pos) {
                schritte += 1
                if h.typ == "moof" {
                    let b = try await inhalt(h, at: pos)
                    let f = try MP4Spuren.fragment(b, moofStart: pos, spuren: spuren, letzteDTS: letzteDTS)
                    guard let z = fragmentZeit(f) else { pos += h.groesse; continue }
                    merkeFragment(pos, z)
                    if z > time { break }
                    kandidat = (pos, z)
                } else if h.typ == "mfra" { break }
                pos += h.groesse
            }
        }
        guard let k = kandidat else { return }
        try await ladeFragment(ab: k.offset)
    }
}
