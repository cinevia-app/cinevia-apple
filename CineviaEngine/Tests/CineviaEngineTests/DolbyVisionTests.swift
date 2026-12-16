import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Dolby Vision (Spike 4). Die Dateien kommen aus werkzeuge/testdateien-dv.sh; ohne sie laufen nur die Tests ohne Dateien.
enum DVTestdaten {
    static func url(_ name: String) -> URL { Testdaten.url("dv/\(name)") }
    static var vorhanden: Bool { FileManager.default.fileExists(atPath: url("rpu/mel_to_81.bin").path) }
    /// RPU-Datei von dovi_tool: Startcode 00 00 00 01, dann die RPU ab 0x19 mit Emulationsschutz.
    static func rpu(_ name: String) throws -> [UInt8] {
        let b = [UInt8](try Data(contentsOf: url("rpu/\(name).bin")))
        return Array(b.dropFirst(4))
    }
}

@Suite("Dolby Vision")
struct DolbyVisionTests {
    @Test func konfigurationLesenUndSchreiben() throws {
        // Aus den Jellyfin-Mustern (AVFoundation zeigt dieselben Bytes)
        let p5 = try #require(DolbyVisionConfiguration(Data([0x01, 0x00, 0x0A, 0x2D, 0x00] + [UInt8](repeating: 0, count: 19))))
        #expect(p5.profile == 5 && p5.level == 5 && p5.rpuPresent && !p5.elPresent && p5.blPresent)
        #expect(p5.blSignalCompatibilityID == 0 && p5.atomName == "dvcC" && p5.name == "5")
        let p81 = try #require(DolbyVisionConfiguration(Data([0x01, 0x00, 0x10, 0x2D, 0x10] + [UInt8](repeating: 0, count: 19))))
        #expect(p81.profile == 8 && p81.blSignalCompatibilityID == 1 && p81.atomName == "dvvC" && p81.name == "8.1")
        #expect(p81.data == Data([0x01, 0x00, 0x10, 0x2D, 0x10] + [UInt8](repeating: 0, count: 19)))
        let p7 = DolbyVisionConfiguration(profile: 7, level: 6, elPresent: true, blSignalCompatibilityID: 6)
        #expect(DolbyVisionConfiguration(p7.data) == p7)
        let info = DolbyVisionInfo(source: p7)
        #expect(info.mode == .profile7To81 && info.output?.data == DolbyVisionConfiguration(profile: 8, level: 6, blSignalCompatibilityID: 1).data)
        #expect(info.description == "Dolby Vision 7.6 -> 8.1")
        #expect(DolbyVisionInfo(source: .init(profile: 4, level: 5, elPresent: true, blSignalCompatibilityID: 2)).mode == .baseLayerOnly)
    }

    @Test func emulationsschutzHinUndZurueck() {
        let roh: [UInt8] = [0x19, 0, 0, 1, 0, 0, 0, 0, 3, 0, 0, 2, 0x80]
        let geschuetzt = DolbyVisionRPU.addEmulationPrevention(roh)
        #expect(geschuetzt == [0x19, 0, 0, 3, 1, 0, 0, 3, 0, 0, 3, 3, 0, 0, 3, 2, 0x80])
        #expect(DolbyVisionRPU.removeEmulationPrevention(geschuetzt) == roh)
    }

    @Test(.enabled(if: DVTestdaten.vorhanden), arguments: [("mel_orig", "mel_to_81"), ("fel_orig", "fel_to_81")])
    func profil7Nach81WieDoviTool(_ fall: (String, String)) throws {
        let orig = DolbyVisionRPU.removeEmulationPrevention(try DVTestdaten.rpu(fall.0))
        let soll = try DVTestdaten.rpu(fall.1)
        let L = try DolbyVisionRPU.layout(rbsp: orig)
        #expect(L.crcStored == L.crcComputed)
        #expect(L.nlqMethodIDC == 0 && !L.disableResidual)
        let neu = try DolbyVisionRPU.convertToProfile81(rbsp: orig)
        #expect(DolbyVisionRPU.addEmulationPrevention(neu) == soll)
        // Die umgesetzte RPU ist selbst gueltig und hat keine Restschicht mehr
        let L2 = try DolbyVisionRPU.layout(rbsp: neu)
        #expect(L2.disableResidual && L2.nlqMethodIDC == nil && L2.crcStored == L2.crcComputed)
        // Zweimal umsetzen aendert nichts
        #expect(try DolbyVisionRPU.convertToProfile81(rbsp: neu) == neu)
    }

    @Test(.enabled(if: DVTestdaten.vorhanden), arguments: ["profile5", "profile8"])
    func profil5Und8BleibenGleich(_ name: String) throws {
        let orig = DolbyVisionRPU.removeEmulationPrevention(try DVTestdaten.rpu(name))
        let L = try DolbyVisionRPU.layout(rbsp: orig)
        #expect(L.crcStored == L.crcComputed && L.disableResidual)
        #expect(try DolbyVisionRPU.convertToProfile81(rbsp: orig) == orig)
    }

    @Test func kaputteRPU() {
        #expect(throws: DolbyVisionError.notAnRPU) { try DolbyVisionRPU.layout(rbsp: [0x20, 0x80]) }
        #expect(throws: DolbyVisionError.self) { try DolbyVisionRPU.convertToProfile81(rbsp: [0x19, 0x08, 0x09, 0, 0, 0, 0, 0x80]) }
    }

    @Test func umschreiberEntferntErweiterungsschicht() throws {
        // Laengenpraefix 4: VPS-artige NAL (Typ 1), NAL 63, RPU (kaputt) -> Bild bleibt, 63 weg, RPU weg
        let nal1: [UInt8] = [0x02, 0x01, 0xAA, 0xBB]
        let el: [UInt8] = [0x7E, 0x01, 0x40, 0x01]
        let rpu: [UInt8] = [0x7C, 0x01, 0x19, 0x00, 0x80]
        func lp(_ n: [UInt8]) -> [UInt8] { [0, 0, 0, UInt8(n.count)] + n }
        let rw = try #require(DolbyVisionSampleRewriter(mode: .profile7To81, nalLengthSize: 4))
        let aus = rw.rewrite(Data(lp(nal1) + lp(el) + lp(rpu)))
        #expect([UInt8](aus) == lp(nal1))
        #expect(rw.statistik.erweiterungVerworfen == 1 && rw.statistik.rpuVerworfen == 1 && rw.statistik.letzterFehler != nil)
        #expect(DolbyVisionSampleRewriter(mode: .profile8, nalLengthSize: 4) == nil)
    }
}

@Suite("Dolby Vision mit Dateien", .enabled(if: FileManager.default.fileExists(atPath: DVTestdaten.url("dv_P8.1.mkv").path)))
struct DolbyVisionDateiTests {
    func spur(_ name: String) async throws -> (MatroskaDemuxer, MediaTrack) {
        let d = try await MatroskaDemuxer.open(try FileByteSource(url: DVTestdaten.url(name)))
        let t = try #require(await d.tracks.first { $0.kind == .video })
        return (d, t)
    }

    @Test func profil5WirdDvh1() async throws {
        let (d, t) = try await spur("dv_P5.mkv")
        #expect(t.dolbyVisionConfiguration?.profile == 5)
        let (f, r) = try await DecoderProbe.run(demuxer: d, track: t, count: 30)
        #expect(f.codecType == kCMVideoCodecType_DolbyVisionHEVC)
        #expect(f.dolbyVision?.mode == .profile5 && f.sampleRewriter == nil)
        let atoms = try #require(f.extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Data])
        #expect(Set(atoms.keys) == ["hvcC", "dvcC"])
        #expect(atoms["dvcC"]?.prefix(5) == Data([0x01, 0x00, 0x0A, 0x2D, 0x00]))
        #expect(r.accepted && r.framesDecoded == 30)
        #expect(r.attachmentKeys.contains("DolbyVisionRPUData"))
    }

    @Test func profil81WirdHvc1MitDvvC() async throws {
        let (d, t) = try await spur("dv_P8.1.mkv")
        let (f, r) = try await DecoderProbe.run(demuxer: d, track: t, count: 30)
        #expect(f.codecType == kCMVideoCodecType_HEVC && f.dolbyVision?.mode == .profile8 && f.isHDR)
        let atoms = try #require(f.extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Data])
        #expect(atoms["dvvC"]?.prefix(5) == Data([0x01, 0x00, 0x10, 0x2D, 0x10]))
        #expect(r.accepted && r.framesDecoded == 30)
        // VideoToolbox nimmt den Dolby-Vision-Weg: RPU und Kompatibilitaet haengen am dekodierten Bild
        #expect(r.attachmentKeys.contains("DolbyVisionRPUData") && r.attachmentKeys.contains("DolbyCompatibilityID"))
    }

    /// Gegenprobe: dieselbe Spur ohne dvvC ist schlichtes HDR10, die RPU im Bild wird ignoriert.
    @Test func ohneKonfigurationKeinDolbyVision() async throws {
        let (d, t0) = try await spur("dv_P8.1.mkv")
        var t = t0
        t.blockAdditionMappings = []
        let (f, r) = try await DecoderProbe.run(demuxer: d, track: t, count: 10)
        #expect(f.dolbyVision == nil && r.framesDecoded == 10)
        #expect(!r.attachmentKeys.contains("DolbyVisionRPUData"))
    }

    /// Profil 7 gibt es nicht als freies Muster. Nachbau aus dem 8.1-Muster: jede RPU durch die MEL-RPU von dovi_tool
    /// ersetzt, dazu eine Erweiterungsschicht (NAL 63) je Bild, Konfiguration dvcC Profil 7.6.
    @Test(.enabled(if: DVTestdaten.vorhanden)) func profil7NachbauSpieltAls81() async throws {
        let (d, t0) = try await spur("dv_P8.1.mkv")
        var t = t0
        let p7 = DolbyVisionConfiguration(profile: 7, level: 5, elPresent: true, blSignalCompatibilityID: 6)
        t.blockAdditionMappings = [BlockAdditionMapping(idValue: 1, idType: DolbyVisionConfiguration.typeDVCC, extraData: p7.data)]
        let f = try VideoFormatFactory.make(for: t)
        #expect(f.codecType == kCMVideoCodecType_HEVC && f.dolbyVision?.mode == .profile7To81)
        let atoms = try #require(f.extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Data])
        #expect(atoms["dvvC"] == p7.asProfile81.data && atoms["dvcC"] == nil)
        let rw = try #require(f.sampleRewriter)

        let mel = try DVTestdaten.rpu("mel_orig"), soll = try DVTestdaten.rpu("mel_to_81")
        let el: [UInt8] = [0x7E, 0x01] + [0x40, 0x01, 0x0C, 0x01, 0xFF, 0xFF] // NAL 63 mit eingepackter EL-NAL
        func lp(_ n: [UInt8]) -> [UInt8] { withUnsafeBytes(of: UInt32(n.count).bigEndian) { Array($0) } + n }
        var samples: [CMSampleBuffer] = []
        var rpuGefunden = 0
        while samples.count < 30, let p0 = try await d.nextPacket() {
            guard p0.track == t.number else { continue }
            var p = p0
            p.frames = p.frames.map { fr in
                var b = [UInt8](), o = 0
                let a = [UInt8](fr)
                while o + 4 <= a.count {
                    let n = Int(a[o]) << 24 | Int(a[o + 1]) << 16 | Int(a[o + 2]) << 8 | Int(a[o + 3])
                    let nal = Array(a[(o + 4)..<(o + 4 + n)])
                    b += (nal[0] >> 1) & 0x3F == 62 ? lp(el) + lp([0x7C, 0x01] + mel) : lp(nal)
                    o += 4 + n
                }
                return Data(b)
            }
            p.frames = p.frames.map(rw.rewrite)
            for fr in p.frames {
                let a = [UInt8](fr)
                var o = 0
                while o + 4 <= a.count {
                    let n = Int(a[o]) << 24 | Int(a[o + 1]) << 16 | Int(a[o + 2]) << 8 | Int(a[o + 3])
                    let typ = (a[o + 4] >> 1) & 0x3F
                    #expect(typ != 63)
                    if typ == 62 { #expect(Array(a[(o + 6)..<(o + 4 + n)]) == soll); rpuGefunden += 1 }
                    o += 4 + n
                }
            }
            samples.append(try SampleBufferFactory.video(p, format: f.formatDescription, frameDuration: t.defaultDuration))
        }
        #expect(rpuGefunden == 30)
        let s = rw.statistik
        #expect(s.bilder == 30 && s.rpuUmgesetzt == 30 && s.erweiterungVerworfen == 30 && s.rpuVerworfen == 0)
        let r = DecoderProbe.run(format: f.formatDescription, samples: samples, codecName: "dv7", tenBitOutput: true)
        #expect(r.accepted && r.framesDecoded == 30 && r.callbackErrors.isEmpty)
        #expect(r.attachmentKeys.contains("DolbyVisionRPUData") && r.attachmentKeys.contains("DolbyCompatibilityID"))
    }
}
