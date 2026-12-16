import Foundation
import Testing
@testable import CineviaEngine

/// Begleitton (Auftrag Engine 54): Bild aus dem Abbild, Ton aus einer Tondatei (MKA, E-AC-3 mit Encoder-Verzoegerung).
/// Die Tondatei erzeugt ffmpeg beim ersten Lauf in einen Ordner unter /tmp (ohne ffmpeg uebersprungen).
@Suite("Begleitton")
struct BegleittonTests {
    /// Bild wie aus einer Playlist mit zwei Clips: Zeit 0 bis 10 s durchgehend (die Engine legt die PlayItems
    /// hintereinander), Schluesselbild jede Sekunde, Clip-Wechsel bei 6 s. Dazu eine DTS-Spur, die nie gelesen wird.
    actor Bild: MediaDemuxer {
        let info: MediaInfo
        let tracks: [MediaTrack]
        let chapters: [Chapter] = []
        var ioStatistics: (reads: Int, bytes: Int64) { (0, 0) }
        private var naechstes: Nanoseconds = 0
        static let bilddauer: Nanoseconds = 40_000_000
        static let dauer: Nanoseconds = 10_000_000_000
        let dauer: Nanoseconds

        init(dauer: Nanoseconds = Bild.dauer) {
            self.dauer = dauer
            var v = MediaTrack(); v.number = 4113; v.kind = .video; v.codecID = "V_TEST"; v.defaultDuration = Self.bilddauer
            var d = MediaTrack(); d.number = 4352; d.kind = .audio; d.codecID = "A_DTS"; d.language = "ger"; d.name = "Deutsch"
            d.audio = AudioSettings(samplingFrequency: 48000, channels: 6)
            tracks = [v, d]
            var i = MediaInfo(); i.duration = dauer
            info = i
        }

        func nextPacket() async throws -> MediaPacket? {
            guard naechstes < dauer else { return nil }
            let t = naechstes
            naechstes += Self.bilddauer
            return MediaPacket(track: 4113, timestamp: t, decodeTimestamp: t, duration: Self.bilddauer,
                               isKeyframe: t % 1_000_000_000 == 0, isInvisible: false, isDiscardable: false,
                               frames: [Data([0, 0, 0, 1])], offset: 0, fromBlockGroup: false)
        }

        func seek(to time: Nanoseconds, track: UInt64?) async throws -> Nanoseconds {
            naechstes = time / 1_000_000_000 * 1_000_000_000
            return naechstes
        }
    }

    /// Ein Bereich der Datei ist nicht lesbar (Tonquelle faellt mitten im Film aus; Kopf und Cues am Ende bleiben lesbar)
    struct Abbrechend: ByteSource {
        let innen: any ByteSource
        let kaputt: Range<Int64>
        var description: String { "abbrechend" }
        var isRemote: Bool { false }
        func length() async throws -> Int64? { try await innen.length() }
        func read(at offset: Int64, count: Int) async throws -> Data {
            if kaputt.overlaps(offset..<(offset + Int64(count))) { throw URLError(.networkConnectionLost) }
            return try await innen.read(at: offset, count: count)
        }
    }

    static let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"].first {
        FileManager.default.isExecutableFile(atPath: $0)
    }

    /// Tondatei wie die des Servers: E-AC-3 5.1 640 kbit/s, 10 s, Clip-Wechsel bei 6 s (anderer Ton), zwei Sprachen.
    /// ffmpeg schreibt CodecDelay 5,333 ms (256 Abtastwerte) und verschiebt die Blockzeiten um denselben Betrag.
    static let tondatei: URL? = erzeuge("abbild.p800.eac3.mka", sekunden: 10, sprachen: 2)
    /// 60 s, eine Sprache: rund 4,8 MB, mehrere Bloecke des Lesers (Ausfall mitten im Film)
    static let tondateiLang: URL? = erzeuge("lang.eac3.mka", sekunden: 60, sprachen: 1)

    static func erzeuge(_ name: String, sekunden: Int, sprachen: Int) -> URL? {
        guard let ffmpeg else { return nil }
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("filmhort-begleitton-test")
        let ziel = ordner.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: ziel.path) { return ziel }
        try? FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        // Gleitton ueber 10 s (Kreuzkorrelation eindeutig), ab 6 s doppelte Frequenz wie ein neuer Clip
        let ton = "aevalsrc=sin(2*PI*(220+40*t)*t)*if(lt(t\\,6)\\,0.5\\,0.3):s=48000:d=\(sekunden)"
        var args = ["-v", "error", "-y"]
        for _ in 0..<sprachen { args += ["-f", "lavfi", "-i", ton] }
        for i in 0..<sprachen { args += ["-map", "\(i):a"] }
        args += ["-ac", "6", "-c:a", "eac3", "-b:a", "640k", "-metadata:s:a:0", "language=ger"]
        if sprachen > 1 { args += ["-metadata:s:a:1", "language=eng"] }
        p.arguments = args + [ziel.path]
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? ziel : nil
    }

    func oeffne(_ url: URL, kaputt: Range<Int64>? = nil, dauer: Nanoseconds = Bild.dauer) async throws -> BegleittonDemuxer {
        let spuren = [BegleittonSpur(url: url, spur: 1, dateiID: "dat-9", sprache: "ger", abgeleitetVon: 4352),
                      BegleittonSpur(url: url, spur: 2, dateiID: "dat-9", sprache: "eng")]
        return try await BegleittonDemuxer.open(haupt: Bild(dauer: dauer), spuren: spuren, quelle: { u in
            let f = try FileByteSource(url: u)
            if let k = kaputt { return Abbrechend(innen: f, kaputt: k) }
            return f
        })
    }

    /// Nummern des Servers ab 20001 (k-te Tonspur der Tondatei) wie Matroska-Nummern
    @Test(.enabled(if: ffmpeg != nil)) func spurnummernDesServers() async throws {
        let url = try #require(Self.tondatei)
        let d = try await BegleittonDemuxer.open(haupt: Bild(), spuren: [BegleittonSpur(url: url, spur: 20002, sprache: "eng")])
        let t = try #require(await d.tracks.first { $0.begleitton })
        #expect(t.number == BegleittonNummer.nummer(quelle: 0, spur: 20002) && t.language == "eng")
        await d.waehleTon(t.number)
        _ = try await d.seek(to: 0, track: 4113)
        var ton = 0
        while let p = try await d.nextPacket() { if p.track == t.number { ton += 1 } }
        #expect(ton > 300)
    }

    /// Spuren: Abbild plus Tondatei mit eigenen Nummern; Sprache, Quellspur und Name kommen an
    @Test(.enabled(if: ffmpeg != nil)) func spurenDerTondatei() async throws {
        let d = try await oeffne(try #require(Self.tondatei))
        let t = await d.tracks
        #expect(t.count == 4)
        let ger = try #require(t.first { $0.number == BegleittonNummer.nummer(quelle: 0, spur: 1) })
        #expect(ger.begleitton && ger.abgeleitetVon == 4352 && ger.codecID == "A_EAC3" && ger.language == "ger")
        #expect(ger.name == "Deutsch" && ger.codecDelay == 0 && !ger.isDefault)
        #expect(AudioTrackChoice.choose(t, preferredLanguages: ["de"]).track == ger.number)
    }

    /// Ohne gewaehlten Begleitton liest der Demuxer nur das Abbild
    @Test(.enabled(if: ffmpeg != nil)) func ohneWahlNurBild() async throws {
        let d = try await oeffne(try #require(Self.tondatei))
        await d.waehleTon(4352)
        _ = try await d.seek(to: 0, track: 4113)
        var n = 0
        while let p = try await d.nextPacket() { #expect(p.track == 4113); n += 1 }
        #expect(n == 250)
    }

    /// Gemeinsame Uhr: Ton und Bild nach Zeit verschraenkt, Encoder-Verzoegerung abgezogen (erstes Sample bei
    /// -5,333 ms, dann laeuft der hoerbare Ton ab 0), Ton lueckenlos ueber den Clip-Wechsel bis zum Ende
    @Test(.enabled(if: ffmpeg != nil)) func gemeinsameUhrMitEncoderVerzoegerung() async throws {
        let d = try await oeffne(try #require(Self.tondatei))
        let ger = BegleittonNummer.nummer(quelle: 0, spur: 1)
        await d.waehleTon(ger)
        _ = try await d.seek(to: 0, track: 4113)
        var ton: [MediaPacket] = [], bild = 0
        var letzteBildzeit: Nanoseconds = -1
        while let p = try await d.nextPacket() {
            if p.track == ger {
                // nie nach einem spaeteren Bild geliefert
                #expect(p.timestamp + Nanoseconds(32_000_000) >= letzteBildzeit)
                ton.append(p)
            } else {
                #expect(p.track == 4113)
                letzteBildzeit = p.timestamp
                bild += 1
            }
        }
        #expect(bild == 250)
        let erstes = try #require(ton.first)
        #expect(abs(erstes.timestamp - (-5_333_333)) <= 1_000_000, "erstes Tonpaket \(erstes.timestamp) ns")
        // 1536 Abtastwerte je Rahmen = 32 ms, lueckenlos (auch am Clip-Wechsel bei 6 s)
        for (a, b) in zip(ton, ton.dropFirst()) { #expect(abs(b.timestamp - a.timestamp - 32_000_000) <= 1_000_000) }
        let ende = try #require(ton.last).timestamp + 32_000_000
        #expect(abs(ende - Bild.dauer) <= 40_000_000, "Ton endet bei \(ende) ns")
        #expect(await d.ausfall == nil)
    }

    /// Spulen ueber den Clip-Wechsel (vor und zurueck) und Sprachwechsel: der Ton beginnt nie hinter dem Bild
    @Test(.enabled(if: ffmpeg != nil)) func spulenUeberClipGrenzen() async throws {
        let d = try await oeffne(try #require(Self.tondatei))
        for (ziel, spur) in [(7.3, 1), (2.5, 1), (6.0, 2), (9.2, 2), (0.0, 1)] as [(Double, UInt64)] {
            let n = BegleittonNummer.nummer(quelle: 0, spur: spur)
            await d.waehleTon(n)
            let gelandet = try await d.seek(to: Nanoseconds.from(seconds: ziel), track: 4113)
            #expect(gelandet == Nanoseconds.from(seconds: floor(ziel)))
            var erstesBild: Nanoseconds?, erstesTon: Nanoseconds?, ton = 0
            for _ in 0..<200 {
                guard let p = try await d.nextPacket() else { break }
                if p.track == n { erstesTon = erstesTon ?? p.timestamp; ton += 1 } else { erstesBild = erstesBild ?? p.timestamp }
            }
            let b = try #require(erstesBild), a = try #require(erstesTon)
            #expect(b == gelandet)
            #expect(a <= b, "Ton ab \(a), Bild ab \(b) (Ziel \(ziel))")
            #expect(ton > 10)
        }
    }

    /// Tonquelle bricht ab: Ausfall gemeldet (einmal), das Bild laeuft bis zum Ende weiter
    @Test(.enabled(if: ffmpeg != nil)) func ausfallDerTonquelle() async throws {
        let url = try #require(Self.tondateiLang)
        // Block 2 (2-3 MiB, rund 26-39 s) nicht lesbar; das Bild dauert 60 s
        let d = try await oeffne(url, kaputt: (2 << 20)..<(3 << 20), dauer: 60_000_000_000)
        let gemeldet = Zaehler()
        await d.beiAusfallMelden { _, _ in gemeldet.plus() }
        let ger = BegleittonNummer.nummer(quelle: 0, spur: 1)
        await d.waehleTon(ger)
        _ = try await d.seek(to: 0, track: 4113)
        var bild = 0
        var tonBis: Nanoseconds = 0
        while let p = try await d.nextPacket() { if p.track == 4113 { bild += 1 } else { tonBis = p.timestamp } }
        #expect(bild == 1500)
        #expect(tonBis > 20_000_000_000 && tonBis < 40_000_000_000, "Ton bis \(tonBis)")
        let a = try #require(await d.ausfall)
        #expect(a.grund.hasPrefix("Tonquelle"))
        #expect(gemeldet.wert == 1)
    }

    final class Zaehler: @unchecked Sendable {
        private let l = NSLock()
        private var n = 0
        func plus() { l.withLock { n += 1 } }
        var wert: Int { l.withLock { n } }
    }
}

/// Tondatei, deren Server nicht antwortet: das Oeffnen endet nach der Frist, auch wenn die Quelle den Abbruch ignoriert
struct BegleittonFristTests {
    struct HaengendeQuelle: ByteSource {
        var description: String { "haengt" }
        func length() async throws -> Int64? { nil }
        func read(at offset: Int64, count: Int) async throws -> Data {
            // ignoriert Abbruch bewusst
            await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
            return Data()
        }
    }

    @Test func fristBeimOeffnen() async throws {
        let beginn = Date()
        await #expect(throws: BegleittonDemuxer.FristAbgelaufen.self) {
            _ = try await BegleittonDemuxer.mitFrist(0.5) { try await Demuxers.open(HaengendeQuelle()) }
        }
        // Endet trotz haengender Quelle (unter Volllast der Testlaeufe auch mal einige Sekunden spaeter)
        #expect(Date().timeIntervalSince(beginn) < 30)
        #expect(try await BegleittonDemuxer.mitFrist(1) { 42 } == 42)
    }
}
