import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// UHD-Blu-ray: Dolby Vision Profil 7 mit zweiter PID (BL 0x1011, EL 0x1015). Ein echtes Muster gibt es nicht frei;
/// der Test baut den M2TS aus den P8.1-Bildern (Jellyfin) und der MEL-RPU von dovi_tool: BL ohne NAL 62, die RPU in
/// einer eigenen EL-Zugriffseinheit mit demselben PTS, dazu eine EL-Slice-NAL, die wegfallen muss.
@Suite("Dolby Vision in M2TS (zwei PIDs)")
struct DolbyVisionTSTests {
    /// Minimaler M2TS-Schreiber (192-Byte-Pakete, TP_extra_header 0)
    struct TSWriter {
        var out: [UInt8] = []
        var cc: [UInt16: UInt8] = [:]

        mutating func packet(_ pid: UInt16, pusi: Bool, _ payload: ArraySlice<UInt8>) {
            precondition(payload.count <= 184)
            let c = cc[pid, default: 0]
            cc[pid] = (c + 1) & 0x0F
            out += [0, 0, 0, 0, 0x47, (pusi ? 0x40 : 0) | UInt8(pid >> 8), UInt8(pid & 0xFF)]
            if payload.count == 184 {
                out += [0x10 | c] + payload
            } else {
                let af = 183 - payload.count
                out += [0x30 | c, UInt8(af)]
                if af > 0 { out += [0x00] + [UInt8](repeating: 0xFF, count: af - 1) }
                out += payload
            }
        }

        mutating func section(_ pid: UInt16, _ s: [UInt8]) {
            var p = [0] + s + [0, 0, 0, 0]   // Pointer-Feld, CRC (der Demuxer prueft sie nicht)
            p += [UInt8](repeating: 0xFF, count: 184 - p.count)
            packet(pid, pusi: true, p[...])
        }

        mutating func pes(_ pid: UInt16, _ au: [UInt8], pts: Int64, dts: Int64) {
            func ts(_ v: Int64, _ marker: UInt8) -> [UInt8] {
                [marker << 4 | UInt8((v >> 29) & 0x0E) | 1, UInt8((v >> 22) & 0xFF), UInt8(((v >> 14) & 0xFE) | 1),
                 UInt8((v >> 7) & 0xFF), UInt8(((v << 1) & 0xFE) | 1)]
            }
            let pes = [0, 0, 1, 0xE0, 0, 0, 0x80, 0xC0, 10] + ts(pts, 3) + ts(dts, 1) + au
            var i = 0
            while i < pes.count {
                let n = min(184, pes.count - i)
                packet(pid, pusi: i == 0, pes[i..<(i + n)])
                i += n
            }
        }
    }

    static func lengthPrefixedNALs(_ d: Data) -> [[UInt8]] {
        let a = [UInt8](d)
        var out: [[UInt8]] = [], o = 0
        while o + 4 <= a.count {
            let n = Int(a[o]) << 24 | Int(a[o + 1]) << 16 | Int(a[o + 2]) << 8 | Int(a[o + 3])
            out.append(Array(a[(o + 4)..<(o + 4 + n)]))
            o += 4 + n
        }
        return out
    }

    @Test func deskriptorLesen() throws {
        // Profil 7, Level 6, RPU+EL, ohne BL, Basisschicht auf PID 0x1011, Kompatibilitaet 6
        let d: [UInt8] = [1, 0, 0x0E, 0x36, UInt8(0x1011 >> 5), UInt8((0x1011 & 0x1F) << 3 | 7), 0x6F]
        let r = try #require(TransportStreamDemuxer.doviDescriptor(d[...]))
        #expect(r.config.profile == 7 && r.config.level == 6 && r.config.rpuPresent && r.config.elPresent && !r.config.blPresent)
        #expect(r.dependency == 0x1011 && r.config.blSignalCompatibilityID == 6)
    }

    @Test(.enabled(if: DVTestdaten.vorhanden && FileManager.default.fileExists(atPath: DVTestdaten.url("dv_P8.1.mkv").path)))
    func rpuAusZweiterPIDSpieltAls81() async throws {
        let mkv = try await MatroskaDemuxer.open(try FileByteSource(url: DVTestdaten.url("dv_P8.1.mkv")))
        let quelle = try #require(await mkv.tracks.first { $0.kind == .video })
        let ps = try DecoderConfiguration.parseHVCC(try #require(quelle.codecPrivate)).parameterSets.map { [UInt8]($0) }
        let mel = try DVTestdaten.rpu("mel_orig"), soll = try DVTestdaten.rpu("mel_to_81")
        let rpuNAL: [UInt8] = [0x7C, 0x01] + mel
        let start: [UInt8] = [0, 0, 0, 1]

        var w = TSWriter()
        w.section(0, [0x00, 0xB0, 13, 0, 1, 0xC1, 0, 0, 0, 1, 0xE1, 0x00])
        let dovi: [UInt8] = [0xB0, 7, 1, 0, 0x0E, 0x36, UInt8(0x1011 >> 5), UInt8((0x1011 & 0x1F) << 3 | 7), 0x6F]
        let es: [UInt8] = [0x24, 0xF0, 0x11, 0xF0, 0x00] + [0x24, 0xF0, 0x15, 0xF0, UInt8(dovi.count)] + dovi
        w.section(0x100, [0x02, 0xB0, UInt8(9 + es.count + 4), 0, 1, 0xC1, 0, 0, 0xF0, 0x11, 0xF0, 0x00] + es)
        var n = 0
        while n < 30, let p = try await mkv.nextPacket() {
            guard p.track == quelle.number else { continue }
            let pts = 90_000 + p.timestamp * 9 / 100_000, dts = 90_000 - 4500 + Int64(n) * 1500
            var bl: [UInt8] = n == 0 ? ps.flatMap { start + $0 } : []
            for nal in Self.lengthPrefixedNALs(p.frames[0]) where (nal[0] >> 1) & 0x3F != 62 { bl += start + nal }
            let el = start + [0x02, 0x01, 0xAA, 0xBB, 0xCC] + start + rpuNAL
            // EL mal vor, mal nach der BL: der Demuxer muss beides zusammenfinden
            if n % 2 == 0 { w.pes(0x1011, bl, pts: pts, dts: dts); w.pes(0x1015, el, pts: pts, dts: dts) } else {
                w.pes(0x1015, el, pts: pts, dts: dts); w.pes(0x1011, bl, pts: pts, dts: dts)
            }
            n += 1
        }

        let d = try await TransportStreamDemuxer.open(ProgramStreamSynthTests.Bytes(data: Data(w.out)), packetSize: 192)
        let tracks = await d.tracks
        #expect(tracks.filter { $0.kind == .video }.count == 1)   // die EL ist keine eigene Spur
        let t = try #require(tracks.first { $0.kind == .video })
        #expect(t.number == 0x1011 && t.dolbyVisionConfiguration?.profile == 7 && t.dolbyVisionConfiguration?.elPresent == true)
        #expect(await d.enhancementLayerPID == 0x1015)

        let f = try VideoFormatFactory.make(for: t)
        #expect(f.dolbyVision?.mode == .profile7To81)
        let rw = try #require(f.sampleRewriter)
        var samples: [CMSampleBuffer] = []
        var mitRPU = 0
        while let p0 = try await d.nextPacket() {
            guard p0.track == t.number else { continue }
            var p = p0
            if Self.lengthPrefixedNALs(p.frames[0]).last == rpuNAL { mitRPU += 1 }
            p.frames = p.frames.map(rw.rewrite)
            #expect(Self.lengthPrefixedNALs(p.frames[0]).last.map { Array($0.dropFirst(2)) } == soll)
            samples.append(try SampleBufferFactory.video(p, format: f.formatDescription, frameDuration: t.defaultDuration))
        }
        #expect(samples.count == 30 && mitRPU == 30)
        let stat = await d.rpuStatistik
        #expect(stat.angehaengt == 30 && stat.fehlend == 0)
        #expect(rw.statistik.rpuUmgesetzt == 30 && rw.statistik.rpuVerworfen == 0)
        let r = DecoderProbe.run(format: f.formatDescription, samples: samples, codecName: "dv7-ts", tenBitOutput: true)
        #expect(r.accepted && r.framesDecoded == 30 && r.callbackErrors.isEmpty)
        #expect(r.attachmentKeys.contains("DolbyVisionRPUData") && r.attachmentKeys.contains("DolbyCompatibilityID"))
    }
}
