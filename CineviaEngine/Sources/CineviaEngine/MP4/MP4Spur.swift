import Foundation

/// Eine Probe (Bild, Tonrahmen, Untertitel) einer MP4-Spur: Lage in der Datei und Zeiten in der Zeitskala der Spur
struct MP4Probe: Equatable {
    var offset: Int64
    var groesse: UInt32
    /// Decodierzeit (Zeitskala der Spur)
    var dts: Int64
    /// Darstellung = dts + cto
    var cto: Int32
    var dauer: UInt32
    var sync: Bool
}

/// Eine Spur aus `moov/trak`: Beschreibung fuer die Engine (`MediaTrack` mit Matroska-Codec-ID) und Zeitbezug
struct MP4SpurInfo {
    var id: UInt32
    var track: MediaTrack
    var zeitskala: UInt32
    /// Editliste: Medienzeit, die bei 0 liegt (Zeitskala der Spur), und leerer Vorlauf (ns)
    var medienStart: Int64 = 0
    var vorlauf: Nanoseconds = 0
    /// tx3g/text: Proben sind 16-Bit-Laenge + Text
    var textProben = false
    /// Verweise dieser Spur auf Kapitelspuren (`tref/chap`)
    var kapitelVerweise: [UInt32] = []
    /// Nicht abspielbar (Grund), etwa unbekanntes Probenformat; die Spur bleibt sichtbar
    var hinweis: String?
    /// Probentabelle aus `stbl` (leer bei fragmentierten Dateien)
    var proben: [MP4Probe] = []
    /// Vorgaben aus `mvex/trex` fuer Fragmente
    var trexDauer: UInt32 = 0
    var trexGroesse: UInt32 = 0
    var trexFlags: UInt32 = 0

    /// Zeit in ns nach Editliste
    func ns(_ t: Int64) -> Nanoseconds { MP4Spuren.ns(t - medienStart, zeitskala) + vorlauf }
    func pts(_ p: MP4Probe) -> Nanoseconds { ns(p.dts + Int64(p.cto)) }
    func dts(_ p: MP4Probe) -> Nanoseconds { ns(p.dts) }
}

enum MP4Spuren {
    /// t / skala Sekunden in ns, ohne Ueberlauf bei grossen t
    static func ns(_ t: Int64, _ skala: UInt32) -> Nanoseconds {
        guard skala > 0 else { return 0 }
        let s = Int64(skala)
        let (q, r) = t.quotientAndRemainder(dividingBy: s)
        let (a, ov) = q.multipliedReportingOverflow(by: 1_000_000_000)
        if ov { return t < 0 ? .min / 2 : .max / 2 }
        return a + r * 1_000_000_000 / s
    }

    // MARK: - trak

    static func lies(trak: ArraySlice<UInt8>, filmSkala: UInt32) throws -> MP4SpurInfo? {
        var id: UInt32 = 0
        var aktiv = true
        var verweise: [UInt32] = []
        var edits: (start: Int64, vorlauf: UInt64)?
        for k in try MP4Boxen.kinder(trak) {
            switch k.typ {
            case "tkhd":
                var l = MP4Leser(k.inhalt)
                let (v, f) = l.vollKopf()
                aktiv = f & 1 != 0
                l.ueberspringe(v == 1 ? 16 : 8)
                id = l.u32()
            case "tref":
                for r in try MP4Boxen.kinder(k.inhalt) where r.typ == "chap" {
                    var l = MP4Leser(r.inhalt)
                    while l.rest >= 4 { verweise.append(l.u32()) }
                }
            case "edts":
                if let e = MP4Boxen.kind(k.inhalt, "elst") { edits = elst(e) }
            default: break
            }
        }
        guard let mdia = MP4Boxen.kind(trak, "mdia"), let mdhd = MP4Boxen.kind(mdia, "mdhd") else { return nil }
        var l = MP4Leser(mdhd)
        let (v, _) = l.vollKopf()
        l.ueberspringe(v == 1 ? 16 : 8)
        let skala = l.u32()
        l.ueberspringe(v == 1 ? 8 : 4)
        let spracheCode = l.u16()
        guard skala > 0 else { return nil }
        let handler: String = MP4Boxen.kind(mdia, "hdlr").map { MP4Boxen.typName($0, $0.startIndex + 8) } ?? ""

        var t = MediaTrack()
        t.number = UInt64(id)
        t.uid = UInt64(id)
        t.isEnabled = aktiv
        t.isDefault = aktiv
        t.language = sprache(spracheCode)
        if let elng = MP4Boxen.kind(mdia, "elng"), elng.count > 4 {
            let s = String(decoding: elng.dropFirst(4).prefix { $0 != 0 }, as: UTF8.self)
            if !s.isEmpty { t.languageBCP47 = s }
        }
        var info = MP4SpurInfo(id: id, track: t, zeitskala: skala)
        info.kapitelVerweise = verweise
        if let e = edits {
            info.medienStart = e.start
            info.vorlauf = ns(Int64(clamping: e.vorlauf), filmSkala)
        }
        guard let stbl = MP4Boxen.pfad(mdia, ["minf", "stbl"]) else { return info }
        if let stsd = MP4Boxen.kind(stbl, "stsd") { beschreibung(stsd, handler: handler, &info) }
        info.proben = try probentabelle(stbl)
        if let d = gleicheDauer(stbl) { info.track.defaultDuration = ns(Int64(d), skala) }
        return info
    }

    /// Editliste: leere Eintraege vorn (media_time -1) sind Vorlauf in der Zeitskala des Films; der erste echte
    /// Eintrag legt die Medienzeit fest, die bei 0 liegt
    static func elst(_ b: ArraySlice<UInt8>) -> (start: Int64, vorlauf: UInt64) {
        var l = MP4Leser(b)
        let (v, _) = l.vollKopf()
        let n = l.u32()
        var vorlauf: UInt64 = 0
        for _ in 0..<min(n, 1000) {
            let dauer = v == 1 ? l.u64() : UInt64(l.u32())
            let medienzeit = v == 1 ? Int64(bitPattern: l.u64()) : Int64(l.s32())
            l.ueberspringe(4)
            if l.ueberlauf { break }
            if medienzeit == -1 { vorlauf += dauer; continue }
            return (medienzeit, vorlauf)
        }
        return (0, vorlauf)
    }

    /// ISO 639-2/T aus mdhd (gepackt, 3 x 5 Bit) wie der Server (FilmhortKern `MP4.sprache`); die Engine vergleicht
    /// Sprachen ohnehin ueber `Sprache` (deu = ger). QuickTime-Sprachcodes unter 0x400: 0 Englisch, sonst "und".
    static func sprache(_ c: UInt16) -> String {
        if c == 0x7FFF { return "und" }
        if c < 0x400 { return c == 0 ? "eng" : "und" }
        let z = [(c >> 10) & 0x1F, (c >> 5) & 0x1F, c & 0x1F].map { UInt8($0 + 0x60) }
        guard z.allSatisfy({ (0x61...0x7A).contains($0) }) else { return "und" }
        return String(decoding: z, as: UTF8.self)
    }

    // MARK: - stsd

    static func beschreibung(_ stsd: ArraySlice<UInt8>, handler: String, _ info: inout MP4SpurInfo) {
        var l = MP4Leser(stsd)
        _ = l.vollKopf()
        guard l.u32() > 0, let eintrag = try? MP4Boxen.kinder(stsd[l.i...]).first else {
            info.hinweis = "ohne Probenbeschreibung"
            return
        }
        let format = eintrag.typ
        let e = eintrag.inhalt
        switch handler {
        case "vide":
            info.track.kind = .video
            video(format, e, &info)
        case "soun":
            info.track.kind = .audio
            audio(format, e, &info)
        case "sbtl", "subt", "text":
            if format == "tx3g" || format == "text" {
                info.track.kind = .subtitle
                info.track.codecID = "S_TEXT/UTF8"
                info.textProben = true
            } else {
                info.track.kind = .subtitle
                info.track.codecID = "S_MP4/" + format
                info.hinweis = "Untertitelformat \(format) nicht unterstuetzt"
            }
        default:
            info.track.kind = .other(MP4Boxen.fourCC(handler))
            info.track.codecID = "MP4/" + format
        }
    }

    static func video(_ format: String, _ e: ArraySlice<UInt8>, _ info: inout MP4SpurInfo) {
        // VisualSampleEntry: 6 reserviert, 2 Datenverweis, 16 vordefiniert, Breite, Hoehe, ... = 78 Bytes vor den Kindern
        var v = VideoSettings()
        v.pixelWidth = Int(MP4Boxen.be16(e, e.startIndex + 24))
        v.pixelHeight = Int(MP4Boxen.be16(e, e.startIndex + 26))
        let kinder = e.count > 78 ? ((try? MP4Boxen.kinder(e.dropFirst(78))) ?? []) : []
        var atom: Data?
        for k in kinder {
            switch k.typ {
            case "avcC" where format.hasPrefix("avc") || format.hasPrefix("dva"):
                info.track.codecID = "V_MPEG4/ISO/AVC"; atom = Data(k.inhalt)
            case "hvcC" where format.hasPrefix("hv") || format.hasPrefix("dvh") || format == "hev1":
                info.track.codecID = "V_MPEGH/ISO/HEVC"; atom = Data(k.inhalt)
            case "dvcC", "dvvC", "dvwC":
                info.track.blockAdditionMappings.append(BlockAdditionMapping(idValue: nil, idType: MP4Boxen.fourCC(k.typ),
                                                                             extraData: Data(k.inhalt)))
            case "pasp" where k.inhalt.count >= 8:
                let h = MP4Boxen.be32(k.inhalt, k.inhalt.startIndex), vs = MP4Boxen.be32(k.inhalt, k.inhalt.startIndex + 4)
                if h > 0, vs > 0, h != vs, v.pixelWidth > 0 {
                    v.displayWidth = Int((Double(v.pixelWidth) * Double(h) / Double(vs)).rounded())
                    v.displayHeight = v.pixelHeight
                }
            case "colr" where k.inhalt.count >= 10:
                let typ = MP4Boxen.typName(k.inhalt, k.inhalt.startIndex)
                guard typ == "nclx" || typ == "nclc" else { continue }
                let s = k.inhalt.startIndex
                v.colour.primaries = UInt64(MP4Boxen.be16(k.inhalt, s + 4))
                v.colour.transferCharacteristics = UInt64(MP4Boxen.be16(k.inhalt, s + 6))
                v.colour.matrixCoefficients = UInt64(MP4Boxen.be16(k.inhalt, s + 8))
                if typ == "nclx", k.inhalt.count >= 11 { v.colour.range = k.inhalt[s + 10] & 0x80 != 0 ? 2 : 1 }
            case "clli" where k.inhalt.count >= 4:
                v.colour.maxCLL = UInt64(MP4Boxen.be16(k.inhalt, k.inhalt.startIndex))
                v.colour.maxFALL = UInt64(MP4Boxen.be16(k.inhalt, k.inhalt.startIndex + 2))
            case "mdcv" where k.inhalt.count >= 24:
                // Primaerfarben in der Reihenfolge des SEI (G, B, R), Einheit 0,00002; Leuchtdichte 0,0001 cd/m²
                let s = k.inhalt.startIndex
                func xy(_ i: Int) -> (x: Double, y: Double) {
                    (Double(MP4Boxen.be16(k.inhalt, s + i)) * 0.00002, Double(MP4Boxen.be16(k.inhalt, s + i + 2)) * 0.00002)
                }
                v.colour.mastering = MasteringDisplay(red: xy(8), green: xy(0), blue: xy(4), whitePoint: xy(12),
                                                      maxLuminance: Double(MP4Boxen.be32(k.inhalt, s + 16)) * 0.0001,
                                                      minLuminance: Double(MP4Boxen.be32(k.inhalt, s + 20)) * 0.0001)
            default: break
            }
        }
        info.track.video = v
        if let atom { info.track.codecPrivate = atom }
        if info.track.codecID.isEmpty {
            // Nicht unterstuetzt (mp4v, av01, vp09, ProRes, ...): sichtbar, aber nicht abspielbar
            info.track.codecID = "V_MP4/" + format
            info.hinweis = "Videoformat \(format) nicht unterstuetzt"
        }
    }

    static func audio(_ format: String, _ e: ArraySlice<UInt8>, _ info: inout MP4SpurInfo) {
        // AudioSampleEntry: 8 (SampleEntry), Version, Revision, Hersteller, Kanaele, Bits, 4, Rate 16.16 = 28 Bytes.
        // QuickTime Version 1: 16 Bytes mehr, Version 2: 36 Bytes mehr (Rate als Float64, Kanaele 32 Bit).
        // ISO AudioSampleEntryV1 hat Version 1 ohne Zusatz: dann beginnen bei 28 schon die Kinder.
        let s = e.startIndex
        let version = MP4Boxen.be16(e, s + 8)
        var a = AudioSettings()
        a.channels = Int(MP4Boxen.be16(e, s + 16))
        a.bitDepth = Int(MP4Boxen.be16(e, s + 18))
        a.samplingFrequency = Double(MP4Boxen.be32(e, s + 24) >> 16)
        var start = 28
        if version == 1, !kinderAb(e, 28) { start = 44 }
        if version == 2 {
            start = 64
            let bits = MP4Boxen.be64(e, s + 32)
            a.samplingFrequency = Double(bitPattern: bits)
            a.channels = Int(MP4Boxen.be32(e, s + 40))
            a.bitDepth = Int(MP4Boxen.be32(e, s + 48))
        }
        let kinder = e.count > start ? ((try? MP4Boxen.kinder(e.dropFirst(start))) ?? []) : []
        func suche(_ typ: String, in liste: [MP4Boxen.Box]) -> ArraySlice<UInt8>? {
            for k in liste {
                if k.typ == typ { return k.inhalt }
                // QuickTime: esds steckt in 'wave'
                if k.typ == "wave", let w = try? MP4Boxen.kinder(k.inhalt), let x = suche(typ, in: w) { return x }
            }
            return nil
        }
        switch format {
        case "mp4a":
            if let esds = suche("esds", in: kinder), let (objekt, asc) = esdsLesen(esds) {
                switch objekt {
                case 0x40, 0x66, 0x67, 0x68:
                    info.track.codecID = "A_AAC"
                    if let asc, !asc.isEmpty { info.track.codecPrivate = asc }
                case 0x69, 0x6B:
                    info.track.codecID = "A_MPEG/L3"
                case 0xA5:
                    info.track.codecID = "A_AC3"
                case 0xA6:
                    info.track.codecID = "A_EAC3"
                default:
                    info.track.codecID = "A_MP4/\(objekt)"; info.hinweis = "Tonformat (Objekt \(objekt)) nicht unterstuetzt"
                }
            } else {
                info.track.codecID = "A_AAC"
            }
        case ".mp3": info.track.codecID = "A_MPEG/L3"   // QuickTime
        case "ac-3": info.track.codecID = "A_AC3"
        case "ec-3": info.track.codecID = "A_EAC3"
        case "twos":
            info.track.codecID = "A_PCM/INT/BIG"
            if a.bitDepth == nil || a.bitDepth == 0 { a.bitDepth = 16 }
        case "lpcm", "sowt", "in24", "in32", "fl32", "fl64":
            info.track.codecID = "A_PCM/MP4/" + format
            info.hinweis = "PCM (\(format)) nicht unterstuetzt"
        default:
            info.track.codecID = "A_MP4/" + format
            info.hinweis = "Tonformat \(format) nicht unterstuetzt"
        }
        info.track.audio = a
    }

    /// Stehen ab `ab` (relativ) gueltige Boxen bis zum Ende?
    static func kinderAb(_ e: ArraySlice<UInt8>, _ ab: Int) -> Bool {
        guard e.count >= ab + 8 else { return e.count == ab }
        let x = e.dropFirst(ab)
        guard let k = try? MP4Boxen.kinder(x), !k.isEmpty else { return false }
        return k.allSatisfy { $0.typ.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x7A) || $0 == 0x20 || $0 == 0x2D } }
    }

    /// esds: ES_Descriptor (3) > DecoderConfigDescriptor (4: objectTypeIndication) > DecoderSpecificInfo (5: ASC)
    static func esdsLesen(_ b: ArraySlice<UInt8>) -> (UInt8, Data?)? {
        var l = MP4Leser(b)
        _ = l.vollKopf()
        func laenge() -> Int {
            var n = 0
            for _ in 0..<4 {
                let x = l.u8()
                n = n << 7 | Int(x & 0x7F)
                if x & 0x80 == 0 { break }
            }
            return n
        }
        guard l.u8() == 0x03 else { return nil }
        _ = laenge()
        l.ueberspringe(2)
        let f = l.u8()
        if f & 0x80 != 0 { l.ueberspringe(2) }
        if f & 0x40 != 0 { l.ueberspringe(Int(l.u8())) }
        if f & 0x20 != 0 { l.ueberspringe(2) }
        guard l.u8() == 0x04 else { return nil }
        let dcdLaenge = laenge()
        let dcdEnde = l.i + dcdLaenge
        let objekt = l.u8()
        l.ueberspringe(12)
        var asc: Data?
        if l.i < dcdEnde, l.u8() == 0x05 {
            let n = laenge()
            if n > 0, l.i + n <= b.endIndex { asc = Data(b[l.i..<(l.i + n)]) }
        }
        return l.ueberlauf && asc == nil ? (objekt, nil) : (objekt, asc)
    }

    // MARK: - stbl

    /// Gleiche Dauer aller Proben (stts mit einem Eintrag, oder der weit ueberwiegende): Bildrate
    static func gleicheDauer(_ stbl: ArraySlice<UInt8>) -> UInt32? {
        guard let stts = MP4Boxen.kind(stbl, "stts") else { return nil }
        var l = MP4Leser(stts)
        _ = l.vollKopf()
        let n = l.u32()
        var best: (UInt32, UInt32) = (0, 0)
        var summe: UInt64 = 0
        for _ in 0..<min(n, 1_000_000) {
            let anzahl = l.u32(), delta = l.u32()
            if l.ueberlauf { break }
            summe += UInt64(anzahl)
            if anzahl > best.0 { best = (anzahl, delta) }
        }
        guard best.1 > 0, summe > 0, Double(best.0) / Double(summe) > 0.9 else { return nil }
        return best.1
    }

    /// Probentabelle aus stsz/stz2, stco/co64, stsc, stts, ctts, stss
    static func probentabelle(_ stbl: ArraySlice<UInt8>) throws -> [MP4Probe] {
        // Groessen
        var groessen: [UInt32] = []
        if let stsz = MP4Boxen.kind(stbl, "stsz") {
            var l = MP4Leser(stsz)
            _ = l.vollKopf()
            let fest = l.u32(), n = Int(l.u32())
            guard n <= 50_000_000 else { throw MP4Boxen.Fehler.kaputt("stsz mit \(n) Proben") }
            if fest != 0 { groessen = Array(repeating: fest, count: n) }
            else {
                guard l.rest >= n * 4 else { throw MP4Boxen.Fehler.kaputt("stsz abgeschnitten") }
                groessen.reserveCapacity(n)
                for _ in 0..<n { groessen.append(l.u32()) }
            }
        } else if let stz2 = MP4Boxen.kind(stbl, "stz2") {
            var l = MP4Leser(stz2)
            _ = l.vollKopf()
            l.ueberspringe(3)
            let bits = l.u8(), n = Int(l.u32())
            guard n <= 50_000_000 else { throw MP4Boxen.Fehler.kaputt("stz2 mit \(n) Proben") }
            groessen.reserveCapacity(n)
            var halb: UInt8?
            for _ in 0..<n {
                switch bits {
                case 4:
                    if let h = halb { groessen.append(UInt32(h & 0x0F)); halb = nil }
                    else { let x = l.u8(); groessen.append(UInt32(x >> 4)); halb = x }
                case 8: groessen.append(UInt32(l.u8()))
                default: groessen.append(UInt32(l.u16()))
                }
            }
        }
        guard !groessen.isEmpty else { return [] }

        // Chunk-Offsets
        var chunks: [Int64] = []
        if let stco = MP4Boxen.kind(stbl, "stco") {
            var l = MP4Leser(stco)
            _ = l.vollKopf()
            let n = Int(l.u32())
            guard l.rest >= n * 4 else { throw MP4Boxen.Fehler.kaputt("stco abgeschnitten") }
            chunks.reserveCapacity(n)
            for _ in 0..<n { chunks.append(Int64(l.u32())) }
        } else if let co64 = MP4Boxen.kind(stbl, "co64") {
            var l = MP4Leser(co64)
            _ = l.vollKopf()
            let n = Int(l.u32())
            guard l.rest >= n * 8 else { throw MP4Boxen.Fehler.kaputt("co64 abgeschnitten") }
            chunks.reserveCapacity(n)
            for _ in 0..<n { chunks.append(Int64(clamping: l.u64())) }
        }
        guard !chunks.isEmpty else { throw MP4Boxen.Fehler.kaputt("Spur ohne stco/co64") }

        // Proben je Chunk (stsc: erster Chunk 1-basiert, Proben je Chunk)
        var stsc: [(erster: Int, proben: Int)] = []
        if let b = MP4Boxen.kind(stbl, "stsc") {
            var l = MP4Leser(b)
            _ = l.vollKopf()
            let n = Int(l.u32())
            for _ in 0..<min(n, chunks.count + 1) {
                let erster = Int(l.u32()), proben = Int(l.u32())
                l.ueberspringe(4)
                if l.ueberlauf { break }
                stsc.append((erster, proben))
            }
        }
        if stsc.isEmpty { stsc = [(1, 1)] }

        var r: [MP4Probe] = []
        r.reserveCapacity(groessen.count)
        var probe = 0
        for (ci, start) in chunks.enumerated() {
            let c = ci + 1
            let eintrag = stsc.last { $0.erster <= c } ?? stsc[0]
            var off = start
            for _ in 0..<eintrag.proben {
                guard probe < groessen.count else { break }
                r.append(MP4Probe(offset: off, groesse: groessen[probe], dts: 0, cto: 0, dauer: 0, sync: true))
                off += Int64(groessen[probe])
                probe += 1
            }
            if probe >= groessen.count { break }
        }

        // Zeiten (stts)
        if let stts = MP4Boxen.kind(stbl, "stts") {
            var l = MP4Leser(stts)
            _ = l.vollKopf()
            let n = l.u32()
            var i = 0
            var t: Int64 = 0
            for _ in 0..<n {
                let anzahl = Int(l.u32()), delta = l.u32()
                if l.ueberlauf { break }
                for _ in 0..<anzahl where i < r.count {
                    r[i].dts = t
                    r[i].dauer = delta
                    t += Int64(delta)
                    i += 1
                }
                if i >= r.count { break }
            }
            // Fehlende Eintraege: letzte Dauer fortschreiben
            let letzte = i > 0 ? r[i - 1].dauer : 0
            while i < r.count { r[i].dts = t; r[i].dauer = letzte; t += Int64(letzte); i += 1 }
        }
        // Darstellungsversatz (ctts; Version 0 vorzeichenlos, in der Praxis auch vorzeichenbehaftet geschrieben)
        if let ctts = MP4Boxen.kind(stbl, "ctts") {
            var l = MP4Leser(ctts)
            _ = l.vollKopf()
            let n = l.u32()
            var i = 0
            for _ in 0..<n {
                let anzahl = Int(l.u32()), versatz = l.s32()
                if l.ueberlauf { break }
                for _ in 0..<anzahl where i < r.count {
                    r[i].cto = versatz
                    i += 1
                }
                if i >= r.count { break }
            }
        }
        // Einstiegspunkte (stss fehlt: alle)
        if let stss = MP4Boxen.kind(stbl, "stss") {
            for i in r.indices { r[i].sync = false }
            var l = MP4Leser(stss)
            _ = l.vollKopf()
            let n = l.u32()
            for _ in 0..<n {
                let k = Int(l.u32())
                if l.ueberlauf { break }
                if k >= 1, k <= r.count { r[k - 1].sync = true }
            }
        }
        return r
    }

    // MARK: - Fragmente (moof)

    /// Liest ein `moof` (Inhalt ab `moofStart` + Kopf) und gibt je Spur die Proben des Fragments.
    /// `letzteDTS`: Ende der vorigen Fragmente je Spur, falls `tfdt` fehlt.
    static func fragment(_ moof: ArraySlice<UInt8>, moofStart: Int64, spuren: [UInt32: MP4SpurInfo],
                         letzteDTS: [UInt32: Int64]) throws -> [UInt32: [MP4Probe]] {
        var r: [UInt32: [MP4Probe]] = [:]
        var naechsteBasis = moofStart
        for traf in try MP4Boxen.kinder(moof) where traf.typ == "traf" {
            guard let tfhd = MP4Boxen.kind(traf.inhalt, "tfhd") else { continue }
            var l = MP4Leser(tfhd)
            let (_, f) = l.vollKopf()
            let id = l.u32()
            guard let spur = spuren[id] else { continue }
            var basis = naechsteBasis
            if f & 0x01 != 0 { basis = Int64(clamping: l.u64()) }
            else if f & 0x020000 != 0 { basis = moofStart }
            if f & 0x02 != 0 { l.ueberspringe(4) }
            let vorgabeDauer = f & 0x08 != 0 ? l.u32() : spur.trexDauer
            let vorgabeGroesse = f & 0x10 != 0 ? l.u32() : spur.trexGroesse
            let vorgabeFlags = f & 0x20 != 0 ? l.u32() : spur.trexFlags

            var dts = letzteDTS[id] ?? 0
            if let tfdt = MP4Boxen.kind(traf.inhalt, "tfdt") {
                var t = MP4Leser(tfdt)
                let (v, _) = t.vollKopf()
                dts = v == 1 ? Int64(clamping: t.u64()) : Int64(t.u32())
            }
            var proben = r[id] ?? []
            var datenEnde = basis
            var erster = true
            for trun in try MP4Boxen.kinder(traf.inhalt) where trun.typ == "trun" {
                var t = MP4Leser(trun.inhalt)
                let (v, tf) = t.vollKopf()
                let n = Int(t.u32())
                guard n <= 10_000_000 else { throw MP4Boxen.Fehler.kaputt("trun mit \(n) Proben") }
                var pos = erster ? basis : datenEnde
                if tf & 0x01 != 0 { pos = basis + Int64(t.s32()) }
                let ersteFlags: UInt32? = tf & 0x04 != 0 ? t.u32() : nil
                proben.reserveCapacity(proben.count + n)
                for k in 0..<n {
                    let dauer = tf & 0x100 != 0 ? t.u32() : vorgabeDauer
                    let groesse = tf & 0x200 != 0 ? t.u32() : vorgabeGroesse
                    var flags = tf & 0x400 != 0 ? t.u32() : vorgabeFlags
                    if k == 0, let ersteFlags { flags = ersteFlags }
                    let cto: Int32 = tf & 0x800 != 0 ? (v == 0 ? Int32(truncatingIfNeeded: t.u32()) : t.s32()) : 0
                    if t.ueberlauf { throw MP4Boxen.Fehler.kaputt("trun abgeschnitten") }
                    // sample_is_non_sync_sample (Bit 16); Ton und Text ohne Flags sind immer Einstiegspunkte
                    let sync = spur.track.kind == .video ? flags & 0x0001_0000 == 0 : true
                    proben.append(MP4Probe(offset: pos, groesse: groesse, dts: dts, cto: cto, dauer: dauer, sync: sync))
                    pos += Int64(groesse)
                    dts += Int64(dauer)
                }
                datenEnde = pos
                erster = false
            }
            naechsteBasis = datenEnde
            r[id] = proben
        }
        return r
    }
}
