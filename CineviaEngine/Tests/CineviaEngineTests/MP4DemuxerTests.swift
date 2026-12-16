import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// MP4/M4V/MOV-Leser (Auftrag Engine 36, Punkt 2). Dateien aus werkzeuge/testdateien-mp4.sh; ohne sie uebersprungen.
enum MP4Testdaten {
    static var vorhanden: Bool { FileManager.default.fileExists(atPath: Testdaten.url("h264_aac_frag_sidx.mp4").path) }
    static func oeffnen(_ name: String) async throws -> MP4Demuxer {
        try await MP4Demuxer.open(try FileByteSource(url: Testdaten.url(name)))
    }

    /// Alle Pakete einer Datei
    static func pakete(_ d: MP4Demuxer) async throws -> [MediaPacket] {
        var r: [MediaPacket] = []
        while let p = try await d.nextPacket() { r.append(p) }
        return r
    }
}

@Suite("MP4-Leser mit Testdateien", .enabled(if: MP4Testdaten.vorhanden, "Testdaten fehlen: werkzeuge/testdateien-mp4.sh"))
struct MP4DemuxerTests {
    @Test("Kopf: H.264 + AAC deutsch + tx3g, Kapitel, Dauer, Bildrate")
    func kopf() async throws {
        let d = try await MP4Testdaten.oeffnen("h264_aac.mp4")
        let t = await d.tracks
        #expect(t.map(\.codecID) == ["V_MPEG4/ISO/AVC", "A_AAC", "S_TEXT/UTF8"])
        #expect(t.map(\.kind) == [.video, .audio, .subtitle])
        #expect(t[1].language == "deu" && t[2].language == "deu")
        let v = try #require(t[0].video)
        #expect(v.pixelWidth == 1280 && v.pixelHeight == 720)
        #expect(abs((t[0].frameRate ?? 0) - 23.976) < 0.01)
        #expect(t[0].codecPrivate?.first == 1, "avcC")
        #expect((t[1].codecPrivate?.count ?? 0) >= 2, "AudioSpecificConfig aus esds")
        #expect(t[1].audio?.samplingFrequency == 48000)
        #expect(await d.chapters.map(\.title) == ["Anfang", "Schluss"])
        let dauer = try #require(await d.info.duration)
        #expect(abs(dauer.seconds - 10) < 0.1)
        #expect(await d.marke == "isom")
        #expect(await d.fragmentiert == false)
        #expect(await Demuxers.leser(d) == "MP4/MOV (ISO-BMFF, isom)")
    }

    @Test("Pakete: Dateireihenfolge, Zeiten ab 0, B-Bilder mit Decodierzeit, Untertitel als Text")
    func pakete() async throws {
        let d = try await MP4Testdaten.oeffnen("h264_aac.mp4")
        let p = try await MP4Testdaten.pakete(d)
        let video = p.filter { $0.track == 1 }, ton = p.filter { $0.track == 2 }, ut = p.filter { $0.track == 3 }
        #expect(video.count == 240)
        #expect(video.first?.isKeyframe == true)
        // Editliste: erstes Bild bei 0 (nicht beim Versatz der B-Bilder)
        let minPTS = video.map(\.timestamp).min() ?? -1
        #expect(abs(minPTS) < 1_000_000, "erstes Bild bei \(minPTS) ns")
        #expect(video.allSatisfy { ($0.decodeTimestamp ?? .max) <= $0.timestamp + 1_000 }, "DTS <= PTS")
        #expect(video.contains { $0.decodeTimestamp != $0.timestamp }, "B-Bilder: Darstellung nach Decodierung")
        #expect(zip(video, video.dropFirst()).allSatisfy { ($0.decodeTimestamp ?? 0) < ($1.decodeTimestamp ?? 0) })
        #expect(video.filter(\.isKeyframe).count == 5, "Schluesselbild alle 48 Bilder")
        // Ton: aufsteigend, ~10 s, AAC-Rahmen 1024 Abtastwerte
        #expect(zip(ton, ton.dropFirst()).allSatisfy { $0.timestamp < $1.timestamp })
        #expect(abs((ton.last?.timestamp ?? 0).seconds - 9.98) < 0.1)
        #expect(abs((ton.first?.duration ?? 0).seconds - 1024.0 / 48000) < 0.0001)
        // Untertitel als UTF-8-Text ohne Laengenfeld, leere Luecken weggelassen
        #expect(ut.map { String(decoding: $0.frames[0], as: UTF8.self) } == ["Erster Untertitel", "Zweiter Untertitel"])
        #expect(abs((ut.first?.timestamp ?? 0).seconds - 1) < 0.01 && abs((ut.first?.duration ?? 0).seconds - 2) < 0.01)
        // Dateireihenfolge
        #expect(zip(p, p.dropFirst()).allSatisfy { $0.offset <= $1.offset })
        let io = await d.ioStatistics
        #expect(io.bytes < 2 * 3_300_000, "hoechstens zweimal gelesen: \(io.bytes)")
    }

    @Test("moov hinten, MOV, M4V, fragmentiert (mfra) und fragmentiert (sidx) liefern dieselben Bilder und Toene",
          arguments: ["h264_aac_moov_hinten.mp4", "h264_aac.mov", "h264_aac.m4v", "h264_aac_frag.mp4", "h264_aac_frag_sidx.mp4"])
    func varianten(_ name: String) async throws {
        let bezug = try await MP4Testdaten.pakete(try await MP4Testdaten.oeffnen("h264_aac.mp4"))
        let d = try await MP4Testdaten.oeffnen(name)
        let p = try await MP4Testdaten.pakete(d)
        // Relativ zum ersten Paket der Spur: fragmentiert schreibt ffmpeg (empty_moov) keine Editliste, dort beginnen die
        // Bilder auch laut ffprobe beim Versatz der B-Bilder (0,083 s) und der Ton ohne Vorlauf-Abzug
        func zeiten(_ l: [MediaPacket], _ track: UInt64) -> [Int64] {
            let x = l.filter { $0.track == track }
            let erste = x.map(\.timestamp).min() ?? 0
            return x.map { ($0.timestamp - erste + 500_000) / 1_000_000 }
        }
        #expect(zeiten(p, 1) == zeiten(bezug, 1), "\(name): Bilder")
        // Ton ab dem zweiten Paket: fragmentiert legt ffmpeg nach dem ersten eine Luecke (ffprobe: 0, 0,083, ...)
        #expect(zeiten(Array(p.filter { $0.track == 2 }.dropFirst()), 2) == zeiten(Array(bezug.filter { $0.track == 2 }.dropFirst()), 2),
                "\(name): Ton")
        #expect(p.filter { $0.track == 1 }.map(\.byteCount) == bezug.filter { $0.track == 1 }.map(\.byteCount))
        #expect(p.filter { $0.track == 1 && $0.isKeyframe }.count == 5, "\(name): Schluesselbilder")
        let frag = name.contains("frag")
        #expect(await d.fragmentiert == frag)
        if frag {
            let n = await d.fragmentListe.count
            #expect(n >= 5, "\(name): Fragmente bekannt \(n)")
            #expect(await Demuxers.leser(d).contains("fragmentiert"))
        }
        if name.hasSuffix(".mov") { #expect(await d.marke == "qt  ") }
    }

    @Test("Spulen: letztes Schluesselbild davor, Ton ab dort; auch fragmentiert",
          arguments: ["h264_aac.mp4", "h264_aac_moov_hinten.mp4", "h264_aac_frag.mp4", "h264_aac_frag_sidx.mp4"])
    func spulen(_ name: String) async throws {
        // Schluesselbilder der Datei (alle 48 Bilder; fragmentiert ohne Editliste um 0,083 s spaeter)
        let alle = try await MP4Testdaten.pakete(try await MP4Testdaten.oeffnen(name))
        let schluessel = alle.filter { $0.track == 1 && $0.isKeyframe }.map(\.timestamp.seconds).sorted()
        #expect(schluessel.count == 5)
        let d = try await MP4Testdaten.oeffnen(name)
        for ziel in [5.0, 0.5, 8.5, schluessel[1], 3.0, 0.0] {
            let erwartet = schluessel.last { $0 <= ziel + 0.000_001 } ?? schluessel[0]
            let t = try await d.seek(to: Nanoseconds.from(seconds: ziel), track: nil)
            #expect(abs(t.seconds - erwartet) < 0.002, "\(name): \(ziel) -> \(t.seconds), erwartet \(erwartet)")
            var erstesBild: MediaPacket?, ersterTon: MediaPacket?
            for _ in 0..<400 {
                guard let p = try await d.nextPacket() else { break }
                if p.track == 1, erstesBild == nil { erstesBild = p }
                if p.track == 2, ersterTon == nil { ersterTon = p }
                if erstesBild != nil, ersterTon != nil { break }
            }
            #expect(erstesBild?.isKeyframe == true && abs((erstesBild?.timestamp ?? 0).seconds - erwartet) < 0.002,
                    "\(name) \(ziel): erstes Bild \((erstesBild?.timestamp ?? 0).seconds)")
            let ton = (ersterTon?.timestamp ?? 0).seconds
            #expect(ton > erwartet - 0.05 && ton < erwartet + 0.05, "\(name) \(ziel): Ton ab \(ton)")
        }
        // Zurueck an den Anfang und alles lesen
        _ = try await d.seek(to: 0, track: nil)
        let p = try await MP4Testdaten.pakete(d)
        #expect(p.filter { $0.track == 1 }.count == 240, "\(name)")
    }

    @Test("HEVC 10 Bit (hvc1) + AC-3 5.1 + E-AC-3: Formate fuer Renderer und Ton")
    func hevcAC3() async throws {
        let d = try await MP4Testdaten.oeffnen("hevc_ac3_eac3.mp4")
        let t = await d.tracks
        #expect(t.map(\.codecID) == ["V_MPEGH/ISO/HEVC", "A_AC3", "A_EAC3"])
        let f = try VideoFormatFactory.make(for: t[0])
        #expect(f.codecType == kCMVideoCodecType_HEVC)
        #expect(f.configuration?.bitDepthLuma == 10)
        let p = try await MP4Testdaten.pakete(d)
        let ac3 = try #require(p.first { $0.track == 2 })
        let eac3 = try #require(p.first { $0.track == 3 })
        let a = try AudioFormatFactory.make(for: t[1], firstFrame: ac3.frames[0], ac3SelbstDekodieren: false)
        #expect(a.channels == 6 && a.sampleRate == 48000 && a.codecName == "AC-3")
        let e = try AudioFormatFactory.make(for: t[2], firstFrame: eac3.frames[0], ac3SelbstDekodieren: false)
        #expect(e.channels == 2 && e.codecName == "E-AC-3")
        #expect(p.filter { $0.track == 1 }.count == 144)
    }

    @Test("Ton wie tit-1170: MP3 (Spur 1) und AC-3 (Spur 2) spielbar; die Engine waehlt die erste, also MP3", .enabled(if: FileManager.default.fileExists(atPath: Testdaten.url("h264_mp3_ac3.mp4").path)))
    func mp3UndAC3() async throws {
        let d = try await MP4Testdaten.oeffnen("h264_mp3_ac3.mp4")
        let t = await d.tracks
        #expect(t.map(\.codecID) == ["V_MPEG4/ISO/AVC", "A_MPEG/L3", "A_AC3"])
        #expect(AudioTrackChoice.isPlayable(t[1]) && AudioTrackChoice.note(t[1]) == nil)
        #expect(AudioTrackChoice.isPlayable(t[2]))
        let w = AudioTrackChoice.choose(t, preferredLanguages: ["de-DE"])
        #expect(w.track == t[1].number)
        let w2 = AudioTrackChoice.choose(t, preferredLanguages: ["en-US"])
        #expect(w2.track == t[1].number && w2.reason == "Systemsprache en")
        let p = try await MP4Testdaten.pakete(d)
        let mp3 = try #require(p.first { $0.track == t[1].number })
        let a = try AudioFormatFactory.make(for: t[1], firstFrame: mp3.frames[0])
        #expect(a.codecName == "MP3" && a.sampleRate == 48000 && a.channels == 1 && a.framesPerPacket == 1152, "\(a.codecName) \(a.sampleRate) \(a.channels)")
    }

    @Test("2160p60 H.264 wie Big Buck Bunny (tit-1170): Kopf und Format")
    func vierK60() async throws {
        let d = try await MP4Testdaten.oeffnen("h264_2160p60.mp4")
        let t = await d.tracks
        let v = try #require(t.first?.video)
        #expect(v.pixelWidth == 3840 && v.pixelHeight == 2160)
        #expect(abs((t[0].frameRate ?? 0) - 60) < 0.01)
        let f = try VideoFormatFactory.make(for: t[0])
        #expect(f.codecType == kCMVideoCodecType_H264)
        #expect(f.dimensions.width == 3840 && f.dimensions.height == 2160)
        let a = try AudioFormatFactory.make(for: t[1])
        #expect(a.codecName == "AAC" && a.sampleRate == 48000)
    }

    @Test("Erkennen und Oeffnen ueber Demuxers wie MKV")
    func erkennen() async throws {
        for name in ["h264_aac.mp4", "h264_aac_moov_hinten.mp4", "h264_aac.mov", "h264_aac.m4v", "h264_aac_frag.mp4", "hevc_ac3_eac3.mp4"] {
            let q = try FileByteSource(url: Testdaten.url(name))
            let kopf = try await q.read(at: 0, count: 1024)
            #expect(Demuxers.sniff([UInt8](kopf)) == .isoBMFF, "\(name)")
            #expect(try await Demuxers.open(q) is MP4Demuxer, "\(name)")
        }
        #expect(Demuxers.sniff([UInt8](try await FileByteSource(url: Testdaten.url("h264_aac.mkv")).read(at: 0, count: 1024))) == .matroska)
    }

    @Test("Wiedergabe ueber die Engine: Bilder und Ton laufen, Diagnose nennt den Leser", .enabled(if: Testdaten.vorhanden))
    @MainActor
    func wiedergabe() async throws {
        for name in ["h264_aac.mp4", "h264_aac_frag.mp4"] {
            let e = PlaybackEngine(tonAus: false)
            e.open(url: Testdaten.url(name))
            try await Task.sleep(for: .milliseconds(50))
            for _ in 0..<250 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
            #expect(e.state == .paused || e.state == .ready, "\(name): \(e.state)")
            e.play()
            // "Takt laeuft" ueber ein Fenster von 1 s, nachdem er angelaufen ist. Vorher fest "ueber 0,5 nach 1,5 s": unter
            // Last stand er dort bei 0,28 ohne Puffern (pruefung-52, nachweis2-engine-3, Last 32): die Rate kommt ueber die
            // Takt-Queue, mit Ton laeuft die Uhr erst ab dem ersten IO-Zyklus. Der Anlauf ist nicht die Aussage.
            try await Task.sleep(for: .milliseconds(500))
            var d = await e.diagnostics()
            let bisAnlauf = Date().addingTimeInterval(10)
            while d.time <= 0.05, Date() < bisAnlauf { try await Task.sleep(for: .milliseconds(50)); d = await e.diagnostics() }
            let t1 = d.time, stalls1 = d.stalls
            try await Task.sleep(for: .milliseconds(1000))
            d = await e.diagnostics()
            // Puffern haelt den Takt an (Vorrat reicht nicht): dann bis zu 10 s weiter, bis er 0,5 s weiter ist
            let bis = Date().addingTimeInterval(d.stalls > stalls1 ? 10 : 0)
            while d.time - t1 <= 0.5, Date() < bis { try await Task.sleep(for: .milliseconds(100)); d = await e.diagnostics() }
            print("MP4 \(name): Takt von \(t1) auf \(d.time) s, gepuffert \(d.stalls)x, \(Zeitmessung.lastText)")
            #expect(d.leser?.hasPrefix("MP4/MOV") == true, "\(name): \(d.leser ?? "-")")
            #expect(d.videoEnqueued > 20, "\(name): Bilder \(d.videoEnqueued)")
            #expect(d.audioEnqueued > 20, "\(name): Ton \(d.audioEnqueued)")
            #expect(d.feederFailure == nil, "\(name): \(d.feederFailure ?? "")")
            #expect(t1 > 0.05 && d.time - t1 > 0.5, "\(name): Takt von \(t1) auf \(d.time), gepuffert \(d.stalls)x")
            #expect(e.chapters.map(\.title) == (name == "h264_aac.mp4" ? ["Anfang", "Schluss"] : ["Anfang", "Schluss"]))
            e.close()
        }
    }
}

/// Befund Apple TV 17: nach dem Wechsel auf einen anderen Titel nannte die Diagnose bis zum ersten neuen Bild die
/// Geometrie des vorigen ("gezeigt 720x576" bei tit-1170). `open` mit anderer Quelle leert das gezeigte Bild, dieselbe
/// Quelle behaelt es. (Ohne Fenster zeigt der Renderer im Test kein Bild; die Wirkung prueft der Simulator, siehe
/// docs/offen.md 1p.)
@Suite("Titelwechsel leert das gezeigte Bild")
struct TitelwechselGezeigtTests {
    @Test func regel() {
        #expect(!PlaybackEngine.bildEntfernenBeimOeffnen(zuletzt: nil, neu: "a.mkv"), "erste Quelle: nichts zu leeren")
        #expect(!PlaybackEngine.bildEntfernenBeimOeffnen(zuletzt: "a.mkv", neu: "a.mkv"), "dieselbe Quelle")
        #expect(PlaybackEngine.bildEntfernenBeimOeffnen(zuletzt: "a.mkv", neu: "b.mp4"), "andere Quelle")
        #expect(PlaybackEngine.bildEntfernenBeimOeffnen(zuletzt: "https://s/api/v1/dateien/dat-1/inhalt",
                                                         neu: "https://s/api/v1/dateien/dat-2/inhalt"))
    }
}

/// Ohne Testdateien: Boxen, Text, Sprache, Editliste, Fragment
@Suite("MP4-Leser synthetisch")
struct MP4SynthetischTests {
    static func box(_ typ: String, _ inhalt: [UInt8]) -> [UInt8] {
        let n = UInt32(inhalt.count + 8)
        return [UInt8(n >> 24), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] + Array(typ.utf8) + inhalt
    }
    static func u32(_ x: UInt32) -> [UInt8] { [UInt8(x >> 24), UInt8(x >> 16 & 0xFF), UInt8(x >> 8 & 0xFF), UInt8(x & 0xFF)] }

    @Test func erkennen() {
        #expect(MP4Boxen.erkennen(Self.box("ftyp", Array("isom".utf8) + [0, 0, 2, 0])))
        #expect(MP4Boxen.erkennen(Self.box("free", [0, 0]) + Self.box("moov", [])))
        #expect(!MP4Boxen.erkennen([0x1A, 0x45, 0xDF, 0xA3, 0, 0, 0, 0]))
        #expect(!MP4Boxen.erkennen(Array(repeating: 0x47, count: 188 * 3)))
        #expect(!MP4Boxen.erkennen(Self.box("abcd", [1, 2, 3])))
    }

    @Test func textProben() {
        #expect(MP4Demuxer.text(Data([0, 5] + Array("Hallo".utf8))) == "Hallo")
        // Stil-Boxen hinter dem Text bleiben draussen
        #expect(MP4Demuxer.text(Data([0, 2] + Array("Ja".utf8) + Self.box("styl", [0, 0]))) == "Ja")
        #expect(MP4Demuxer.text(Data([0, 0])) == nil, "leere Probe: Luecke")
        #expect(MP4Demuxer.text(Data([0, 6, 0xFE, 0xFF, 0, 0x48, 0, 0x69])) == "Hi", "UTF-16 mit BOM")
        #expect(MP4Demuxer.text(Data([0, 9])) == nil, "Laenge ueber das Ende")
    }

    @Test func spracheUndZeit() {
        // "deu" gepackt: d=4, e=5, u=21
        #expect(MP4Spuren.sprache(4 << 10 | 5 << 5 | 21) == "deu")
        #expect(MP4Spuren.sprache(0x7FFF) == "und")
        #expect(MP4Spuren.sprache(0) == "eng")
        #expect(MP4Spuren.ns(48000, 48000) == 1_000_000_000)
        #expect(MP4Spuren.ns(1001, 24000) == 41_708_333)
        #expect(MP4Spuren.ns(Int64(1) << 62, 1) > 0, "kein Ueberlauf")
    }

    @Test func editliste() {
        // Version 0: leerer Vorlauf 500, dann Medienzeit 1024
        let e = [0, 0, 0, 0] + Self.u32(2) + Self.u32(500) + Self.u32(0xFFFF_FFFF) + Self.u32(0x0001_0000)
            + Self.u32(9000) + Self.u32(1024) + Self.u32(0x0001_0000)
        let r = MP4Spuren.elst(e[...])
        #expect(r.start == 1024 && r.vorlauf == 500)
    }

    @Test("Fragment: tfhd-Vorgaben, tfdt, trun mit Datenversatz, Groessen und Flags")
    func fragment() throws {
        var spur = MP4SpurInfo(id: 1, track: MediaTrack(), zeitskala: 90000)
        spur.track.kind = .video
        spur.trexDauer = 3750
        // tfhd: Flags 0x020000 (Basis = moof) | 0x10 (Vorgabe Groesse) | 0x20 (Vorgabe Flags: nicht sync)
        let tfhd = Self.box("tfhd", [0, 0x02, 0x00, 0x30] + Self.u32(1) + Self.u32(100) + Self.u32(0x0001_0000))
        let tfdt = Self.box("tfdt", [1, 0, 0, 0] + Self.u32(0) + Self.u32(180_000))
        // trun: data_offset (0x01) | first_sample_flags (0x04) | Groessen (0x200); 3 Proben
        let trun = Self.box("trun", [0, 0, 0x02, 0x05] + Self.u32(3) + Self.u32(200) + Self.u32(0x0200_0000)
            + Self.u32(1000) + Self.u32(10) + Self.u32(20))
        let moof = Self.box("traf", tfhd + tfdt + trun)
        let f = try MP4Spuren.fragment(moof[...], moofStart: 5000, spuren: [1: spur], letzteDTS: [:])
        let p = try #require(f[1])
        #expect(p.map(\.offset) == [5200, 6200, 6210])
        #expect(p.map(\.groesse) == [1000, 10, 20])
        #expect(p.map(\.dts) == [180_000, 183_750, 187_500])
        #expect(p.map(\.sync) == [true, false, false])
    }

    @Test("Probentabelle: stsc mit wechselnden Proben je Chunk, ctts, stss")
    func probentabelle() throws {
        let stsz = Self.box("stsz", [0, 0, 0, 0] + Self.u32(0) + Self.u32(5) + [10, 20, 30, 40, 50].flatMap { Self.u32($0) })
        let stco = Self.box("stco", [0, 0, 0, 0] + Self.u32(2) + Self.u32(1000) + Self.u32(5000))
        let stsc = Self.box("stsc", [0, 0, 0, 0] + Self.u32(2) + Self.u32(1) + Self.u32(3) + Self.u32(1) + Self.u32(2) + Self.u32(2) + Self.u32(1))
        let stts = Self.box("stts", [0, 0, 0, 0] + Self.u32(1) + Self.u32(5) + Self.u32(100))
        let ctts = Self.box("ctts", [0, 0, 0, 0] + Self.u32(2) + Self.u32(1) + Self.u32(200) + Self.u32(4) + Self.u32(100))
        let stss = Self.box("stss", [0, 0, 0, 0] + Self.u32(1) + Self.u32(1))
        let p = try MP4Spuren.probentabelle((stsz + stco + stsc + stts + ctts + stss)[...])
        #expect(p.map(\.offset) == [1000, 1010, 1030, 5000, 5040])
        #expect(p.map(\.dts) == [0, 100, 200, 300, 400])
        #expect(p.map(\.cto) == [200, 100, 100, 100, 100])
        #expect(p.map(\.sync) == [true, false, false, false, false])
    }
}
