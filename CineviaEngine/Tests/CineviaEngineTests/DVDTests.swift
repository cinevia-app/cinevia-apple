import Foundation
import Testing
@testable import CineviaEngine

/// Program Stream aus Bytes zusammengesetzt: Zeiten aus temporal_reference, Rahmen ueber PES-Grenzen.
@Suite("MPEG-PS synthetisch")
struct ProgramStreamSynthTests {
    struct Bytes: ByteSource {
        let data: Data
        func length() async throws -> Int64? { Int64(data.count) }
        func read(at offset: Int64, count: Int) async throws -> Data {
            guard offset < Int64(data.count) else { return Data() }
            return data.subdata(in: Int(offset)..<min(data.count, Int(offset) + count))
        }
        var description: String { "Bytes" }
    }

    func pts(_ v: Int64) -> [UInt8] {
        [0x21 | UInt8((v >> 29) & 0x0E), UInt8((v >> 22) & 0xFF), UInt8(((v >> 14) & 0xFE) | 1), UInt8((v >> 7) & 0xFF),
         UInt8(((v << 1) & 0xFE) | 1)]
    }

    let pack: [UInt8] = [0, 0, 1, 0xBA, 0x44, 0, 4, 0, 4, 1, 1, 0x89, 0xC3, 0xF8]

    func pes(_ id: UInt8, _ payload: [UInt8], pts p: Int64?) -> [UInt8] {
        let header: [UInt8] = p.map { [0x81, 0x80, 5] + pts($0) } ?? [0x81, 0x00, 0]
        let len = header.count + payload.count
        return pack + [0, 0, 1, id, UInt8(len >> 8), UInt8(len & 0xFF)] + header + payload
    }

    func picture(tr: Int, type: Int) -> [UInt8] {
        [0, 0, 1, 0, UInt8(tr >> 2), UInt8((tr & 3) << 6 | type << 3), 0xFF, 0xF8] + [0, 0, 1, 1] + [UInt8](repeating: 0x11, count: 40)
    }

    // 720×576, 16:9, 25 Bilder/s
    let sequence: [UInt8] = [0, 0, 1, 0xB3, 0x2D, 0x02, 0x40, 0x33, 0xFF, 0xFF, 0xE0, 0x18]
    let gopHeader: [UInt8] = [0, 0, 1, 0xB8, 0, 8, 0, 0]

    @Test func gopZeitenUndAC3UeberPESGrenzen() async throws {
        let t0: Int64 = 90_000
        // GOP 1: I2 B0 B1 P5 B3 B4, nur das I-Bild mit PTS; GOP 2 ebenso, I2 sechs Bilder spaeter
        var s: [UInt8] = []
        s += pes(0xE0, sequence + gopHeader + picture(tr: 2, type: 1), pts: t0)
        for (tr, ty) in [(0, 3), (1, 3), (5, 2), (3, 3), (4, 3)] { s += pes(0xE0, picture(tr: tr, type: ty), pts: nil) }
        s += pes(0xE0, gopHeader + picture(tr: 2, type: 1), pts: t0 + 6 * 3600)
        for (tr, ty) in [(0, 3), (1, 3), (5, 2)] { s += pes(0xE0, picture(tr: tr, type: ty), pts: nil) }

        // AC-3 48 kHz 64 kbit/s, Stereo: drei Rahmen, der zweite geht ueber zwei PES
        var frame: [UInt8] = [0x0B, 0x77, 0, 0, 0x08, 0x40, 0x40, 0]
        let size = try #require(AC3Header.parse(Data(frame + [UInt8](repeating: 0, count: 8)))).frameSize
        frame += [UInt8](repeating: 0x55, count: size - frame.count)
        let ac3 = frame + frame + frame
        let cut = size + 100
        s += pes(0xBD, [0x80, 1, 0, 1] + Array(ac3[0..<cut]), pts: t0)
        s += pes(0xBD, [0x80, 1, 0, 1] + Array(ac3[cut...]), pts: t0 + 2 * 2880)   // erster Rahmen, der hier beginnt: Nr. 3

        let d = try await ProgramStreamDemuxer.open(Bytes(data: Data(s)))
        let tracks = await d.tracks
        #expect(tracks.map(\.codecID) == ["V_MPEG2", "A_AC3"])
        #expect(tracks[0].video?.pixelWidth == 720 && tracks[0].video?.displayWidth == 1024 && tracks[0].defaultDuration == 40_000_000)

        var video: [(Nanoseconds, Bool)] = [], audio: [Nanoseconds] = []
        while let p = try await d.nextPacket() {
            if p.track == 0xE0 { video.append((p.timestamp, p.isKeyframe)) } else { audio.append(p.timestamp) }
        }
        let ms = 1_000_000 as Nanoseconds
        // fuehrende B-Bilder der ersten GOP (verweisen auf eine vorige GOP) fallen weg
        #expect(video.map(\.0) == [0, 120 * ms, 40 * ms, 80 * ms, 240 * ms, 160 * ms, 200 * ms, 360 * ms])
        #expect(video.map(\.1) == [true, false, false, false, true, false, false, false])
        #expect(audio == [0, 32 * ms, 64 * ms])
    }

    @Test func pesKopfMPEG1() {
        // MPEG-1: zwei Fuellbytes, STD-Puffer, PTS
        let b: ArraySlice<UInt8> = ArraySlice([0xFF, 0xFF, 0x40, 0x10] + pts(123_456) + [9, 9])
        let h = ProgramStreamDemuxer.pesHeader(b)
        #expect(h?.headerLength == 9 && h?.pts == 123_456)
    }
}

@Suite("DVD-Abbild", .enabled(if: Abbilder.da(Abbilder.dvd)))
struct DVDAbbildTests {
    @Test func ifo() async throws {
        let p = try await AbbildFileProvider.open(try FileByteSource(url: Abbilder.dvd))
        let disc = try await DVDDisc.open(p)
        #expect(disc.titles.count == 1)
        let t = try #require(disc.mainTitle)
        #expect(t.kapitel == 28 && abs(t.dauer - 6130) < 0.001 && t.ketten.count == 1)
        let satz = try #require(disc.kern.titelsaetze[t.titelsatz])
        let k = try #require(satz.ketten[t.ketten[0]])
        #expect(k.zellen.count == 28 && DVDWinkel.gespielt(k.zellen, winkel: 1).count == 28)
        // Zellen lueckenlos, Summe der Zellzeiten = PGC-Zeit
        #expect(zip(k.zellen, k.zellen.dropFirst()).allSatisfy { $0.letzterSektor + 1 == $1.ersterSektor })
        #expect(abs(k.zellen.reduce(0) { $0 + $1.dauer } - t.dauer) < 0.001)
        #expect(t.video.norm == .pal && t.video.seitenverhaeltnis == "16:9" && t.video.breite == 720)
        #expect(t.audio.map(\.format) == [.ac3, .ac3, .ac3] && t.audio.map(\.kanaele) == [2, 6, 6])
        #expect(t.audio.compactMap(\.sprache) == ["en", "en", "de"])
        #expect(t.audio.map(\.kennung) == [0x80, 0x81, 0x82])
        #expect(t.untertitel.count == 14 && k.farbtabelle.count == 16)
        #expect(satz.zeitkarten[t.ketten[0]]?.einheit == 3 && satz.vobuAdressen.first == 0)
    }

    @Test func titelSpurenKapitelUndSpulen() async throws {
        let d = try await MediaOpener.open(url: Abbilder.dvd)
        let ps = try #require(d as? ProgramStreamDemuxer)
        let tracks = await ps.tracks
        #expect(tracks.first?.codecID == "V_MPEG2" && tracks.first?.video?.pixelHeight == 576)
        #expect(tracks.filter { $0.kind == .audio }.map(\.language) == ["eng", "eng", "ger"])
        #expect(tracks.filter { $0.kind == .subtitle }.count == 14)
        #expect(tracks.first { $0.kind == .subtitle }?.codecPrivate.map { String(decoding: $0, as: UTF8.self) }?.hasPrefix("size: 720x576") == true)
        let chapters = await ps.chapters
        #expect(chapters.count == 28 && abs(chapters[1].start.seconds - 236.64) < 0.001)
        #expect(await ps.info.duration == 6130 * 1_000_000_000)

        // Anfang: Bild und Ton bei 0, Bildabstand 40 ms in Anzeigereihenfolge
        var v: [Nanoseconds] = [], a: [Nanoseconds] = []
        while v.count < 250, let p = try await ps.nextPacket() {
            if p.track == 0xE0 { v.append(p.timestamp) } else if p.track == 0xBD80 { a.append(p.timestamp) }
        }
        // die letzten Bilder fehlen teils noch (Decodier- statt Anzeigereihenfolge)
        let sorted = Array(v.sorted().dropLast(4))
        #expect(sorted.first == 0 && a.first.map { abs($0) < 50_000_000 } == true)
        let gaps = Set(zip(sorted, sorted.dropFirst()).map { $1 - $0 })
        #expect(gaps == [40_000_000])

        // Spulen ueber die Zeitkarte: hoechstens eine VOBU vor dem Ziel, erstes Bild ein I-Bild
        let landed = try await ps.seek(to: .from(seconds: 2700), track: nil)
        #expect(landed <= .from(seconds: 2700) && landed > .from(seconds: 2699))
        var first: MediaPacket?
        while first == nil, let p = try await ps.nextPacket() { if p.track == 0xE0 { first = p } }
        // vobu_s_ptm ist das erste angezeigte Bild der VOBU, bei offener GOP ein B-Bild vor dem I-Bild (das wegfaellt)
        let erstes = first?.timestamp ?? 0
        #expect(first?.isKeyframe == true && erstes >= landed && erstes - landed <= 120_000_000,
                "gelandet \(landed.seconds), erstes Bild \((first?.timestamp ?? 0).seconds)")
    }
}

@Suite("VobSub")
struct VobSubTests {
    @Test func spuMitStartStoppFarbenUndHalbbildern() throws {
        // 4×2 Punkte: oberes Halbbild 4 × Farbe 1 (Muster), unteres Halbbild "Rest der Zeile" in Farbe 2
        let pixels: [UInt8] = [0x11, 0x00, 0x02]
        var b: [UInt8] = [0, 0, 0, 0] + pixels
        let first = b.count
        let second = first + 4 + 3 + 3 + 7 + 5 + 1 + 1
        b += [0, 0, UInt8(second >> 8), UInt8(second & 0xFF)]
        b += [0x03, 0x32, 0x10]                          // Farben: e2=3 e1=2 Muster=1 Hintergrund=0
        b += [0x04, 0xFF, 0xF0]                          // Deckkraft: Hintergrund durchsichtig
        b += [0x05, 0x00, 0xA0, 0x0D, 0x01, 0x40, 0x15] // x 10-13, y 20-21
        b += [0x06, 0x00, 0x04, 0x00, 0x05]              // Halbbilder ab Byte 4 und 5
        b += [0x01, 0xFF]                                // anzeigen
        #expect(b.count == second)
        b += [0, 100, UInt8(second >> 8), UInt8(second & 0xFF), 0x02, 0xFF]   // nach 100 × 1024/90000 s ausblenden
        b[0] = UInt8(b.count >> 8); b[1] = UInt8(b.count & 0xFF); b[2] = UInt8(first >> 8); b[3] = UInt8(first & 0xFF)

        var setup = VobSub.Setup()
        setup.palette[0] = 0x123456; setup.palette[1] = 0xFFFFFF; setup.palette[2] = 0x000000
        let sets = try VobSub.decode(Data(b), time: 1_000_000_000, setup: setup)
        #expect(sets.count == 2 && sets[1].isClear && sets[1].time == 1_000_000_000 + 100 * 1024 * 1_000_000_000 / 90_000)
        let bm = try #require(sets[0].bitmaps.first)
        #expect(sets[0].time == 1_000_000_000 && bm.x == 10 && bm.y == 20 && bm.width == 4 && bm.height == 2 && bm.rleBadLines == 0)
        let px = [UInt8](bm.rgba)
        #expect(Array(px[0..<4]) == [255, 255, 255, 255])        // Zeile 0: Muster weiss, deckend
        #expect(Array(px[16..<20]) == [0, 0, 0, 255])            // Zeile 1: Betonung 1 schwarz
    }

    /// Farbwechsel (Befehl 07) wie bei Karaoke: dasselbe 4×2-Bild, nach 50 Einheiten faerbt eine zweite Steuerfolge das
    /// Muster ab Spalte 12 um (Zeilen 20-21), nach 100 Einheiten aus. Erwartet: drei Bildsaetze, im zweiten links weiss,
    /// rechts schwarz; ein 07 schon in der ersten Folge ergibt keinen eigenen Bildsatz.
    @Test func farbwechselKaraoke() throws {
        func spu(_ zweite: [UInt8], verzoegerung: UInt8 = 50, imErsten: [UInt8] = []) -> [UInt8] {
            let pixels: [UInt8] = [0x11, 0x00, 0x02]
            var b: [UInt8] = [0, 0, 0, 0] + pixels
            let first = b.count
            let koerper: [UInt8] = [0x03, 0x32, 0x10, 0x04, 0xFF, 0xF0, 0x05, 0x00, 0xA0, 0x0D, 0x01, 0x40, 0x15,
                                    0x06, 0x00, 0x04, 0x00, 0x05] + imErsten + [0x01, 0xFF]
            let second = first + 4 + koerper.count
            let third = second + 4 + zweite.count + 1
            b += [0, 0, UInt8(second >> 8), UInt8(second & 0xFF)] + koerper
            b += [0, verzoegerung, UInt8(third >> 8), UInt8(third & 0xFF)] + zweite + [0xFF]
            b += [0, 100, UInt8(third >> 8), UInt8(third & 0xFF), 0x02, 0xFF]
            b[0] = UInt8(b.count >> 8); b[1] = UInt8(b.count & 0xFF); b[2] = UInt8(first >> 8); b[3] = UInt8(first & 0xFF)
            return b
        }
        // 07: Laenge 16; Zeilen 20-21 mit einem Spaltenwechsel; ab Spalte 12 Muster = Farbe 2; Ende 0F FF FF FF
        let wechsel: [UInt8] = [0x07, 0x00, 0x10, 0x00, 0x14, 0x10, 0x15, 0x00, 0x0C, 0x32, 0x20, 0xFF, 0xF0, 0x0F, 0xFF, 0xFF, 0xFF]
        var setup = VobSub.Setup()
        setup.palette[1] = 0xFFFFFF; setup.palette[2] = 0x000000
        let t0: Nanoseconds = 1_000_000_000
        func einheiten(_ n: Nanoseconds) -> Nanoseconds { n * 1024 * 1_000_000_000 / 90_000 }
        let sets = try VobSub.decode(Data(spu(wechsel)), time: t0, setup: setup)
        #expect(sets.count == 3)
        #expect(sets.map(\.time) == [t0, t0 + einheiten(50), t0 + einheiten(100)] && sets[2].isClear)
        let vorher = [UInt8](try #require(sets[0].bitmaps.first).rgba), nachher = [UInt8](try #require(sets[1].bitmaps.first).rgba)
        #expect(Array(vorher[8..<12]) == [255, 255, 255, 255])        // Zeile 0, Spalte 12: vorher weiss
        #expect(Array(nachher[0..<4]) == [255, 255, 255, 255])        // Spalte 10 bleibt weiss
        #expect(Array(nachher[4..<8]) == [255, 255, 255, 255])        // Spalte 11 auch
        #expect(Array(nachher[8..<12]) == [0, 0, 0, 255])             // ab Spalte 12 schwarz
        #expect(Array(nachher[12..<16]) == [0, 0, 0, 255])
        // Steuerfolge ohne Aenderung (nur FF): kein eigener Bildsatz
        #expect(try VobSub.decode(Data(spu([])), time: t0, setup: setup).count == 2)
        // 07 schon beim Anzeigen: ein Bildsatz mit Wechsel, keiner danach
        let gleich = try VobSub.decode(Data(spu([], imErsten: wechsel)), time: t0, setup: setup)
        let erstes = [UInt8](try #require(gleich.first?.bitmaps.first).rgba)
        #expect(gleich.count == 2 && Array(erstes[8..<12]) == [0, 0, 0, 255])
        // Kaputte Laenge (laeuft ueber das Paket hinaus): Folge endet, kein Absturz
        var kaputt = wechsel; kaputt[1] = 0x7F
        #expect(try VobSub.decode(Data(spu(kaputt)), time: t0, setup: setup).count == 2)
    }

    @Test func idxKopf() {
        let s = VobSub.setup(Data("size: 720x480\npalette: 000000, ffffff, 808080, 101010, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0\n".utf8))
        #expect(s.width == 720 && s.height == 480 && s.palette[1] == 0xFFFFFF)
    }

    @Test(.enabled(if: Abbilder.da(Abbilder.dvd))) func gattacaDeutsch() async throws {
        let d = try await MediaOpener.open(url: Abbilder.dvd)
        let t = try #require(await d.tracks.first { $0.number == 0xBD21 })
        #expect(t.language == "ger")
        let setup = VobSub.setup(t.codecPrivate)
        var sets: [PGSDisplaySet] = []
        while sets.count < 2, let p = try await d.nextPacket() {
            if p.track == t.number { sets += try VobSub.decode(p.frames[0], time: p.timestamp, setup: setup) }
        }
        // erster Untertitel: Zitat am unteren Rand, etwa 24,6 s bis 27,5 s
        let b = try #require(sets.first?.bitmaps.first)
        #expect(abs(sets[0].time.seconds - 24.6) < 0.1 && sets[1].isClear && abs(sets[1].time.seconds - 27.48) < 0.1)
        #expect(b.y > 400 && b.rleBadLines == 0 && b.width > 300)
    }
}

/// NTSC-DVD: Film mit Soft-Telecine (Kopf 29,97, 23,976 progressive Bilder, repeat_first_field im 3:2-Takt) laeuft als
/// 24p; echtes 29,97-Video bleibt 29,97. Dateien von werkzeuge/testdateien-ntsc.sh.
@Suite("NTSC-Pulldown", .enabled(if: FileManager.default.fileExists(atPath: Testdaten.url("ntsc_pulldown.vob").path)))
struct NTSCPulldownTests {
    func bildzeiten(_ name: String) async throws -> (ProgramStreamDemuxer, MediaTrack, [Nanoseconds]) {
        let d = try await ProgramStreamDemuxer.open(try FileByteSource(url: Testdaten.url(name)))
        let v = try #require(await d.tracks.first { $0.kind == .video })
        var zeiten: [Nanoseconds] = []
        while let p = try await d.nextPacket() { if p.track == v.number { zeiten.append(p.timestamp) } }
        return (d, v, zeiten.sorted())
    }

    func abstaende(_ z: [Nanoseconds]) -> [Nanoseconds] { zip(z.dropFirst(), z).map { $0 - $1 } }

    @Test func filmAls24p() async throws {
        let (d, v, z) = try await bildzeiten("ntsc_pulldown.vob")
        #expect(await d.softTelecine)
        #expect(v.defaultDuration == 41_708_333)
        #expect(z.count == 480)
        let a = abstaende(z)
        #expect(a.allSatisfy { abs($0 - 41_708_333) < 1_000_000 }, "Abstaende \(Set(a.map { $0 / 1_000_000 }))")
        #expect(abs((z.last! - z.first!).seconds - 479 * 1001 / 24000) < 0.05)
    }

    @Test func echtes2997Bleibt() async throws {
        let (d, v, z) = try await bildzeiten("ntsc_2997.vob")
        #expect(await !d.softTelecine)
        #expect(v.defaultDuration == 33_366_667)
        let a = abstaende(z)
        #expect(z.count > 500 && a.allSatisfy { abs($0 - 33_366_667) < 1_000_000 }, "Abstaende \(Set(a.map { $0 / 1_000_000 }))")
    }
}
