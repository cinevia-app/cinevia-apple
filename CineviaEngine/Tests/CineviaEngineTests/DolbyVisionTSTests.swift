import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// UHD Blu-ray: Dolby Vision profile 7 with a second PID (BL 0x1011, EL 0x1015). No real sample is freely available;
/// the test builds the M2TS from the P8.1 frames (Jellyfin) and the MEL RPU from dovi_tool: BL without NAL 62, the RPU in
/// its own EL access unit with the same PTS, plus an EL slice NAL that has to be dropped.
@Suite("Dolby Vision in M2TS (two PIDs)")
struct DolbyVisionTSTests {
    /// Minimal M2TS writer (192-byte packets, TP_extra_header 0)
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
            var p = [0] + s + [0, 0, 0, 0]   // Pointer field, CRC (the demuxer does not check it)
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

    @Test func readDescriptor() throws {
        // Profile 7, level 6, RPU+EL, without BL, base layer on PID 0x1011, compatibility 6
        let d: [UInt8] = [1, 0, 0x0E, 0x36, UInt8(0x1011 >> 5), UInt8((0x1011 & 0x1F) << 3 | 7), 0x6F]
        let r = try #require(TransportStreamDemuxer.doviDescriptor(d[...]))
        #expect(r.config.profile == 7 && r.config.level == 6 && r.config.rpuPresent && r.config.elPresent && !r.config.blPresent)
        #expect(r.dependency == 0x1011 && r.config.blSignalCompatibilityID == 6)
    }

    @Test(.enabled(if: DVTestData.present && FileManager.default.fileExists(atPath: DVTestData.url("dv_P8.1.mkv").path)))
    func rpuFromSecondPIDPlaysAs81() async throws {
        let mkv = try await MatroskaDemuxer.open(try FileByteSource(url: DVTestData.url("dv_P8.1.mkv")))
        let source = try #require(await mkv.tracks.first { $0.kind == .video })
        let ps = try DecoderConfiguration.parseHVCC(try #require(source.codecPrivate)).parameterSets.map { [UInt8]($0) }
        let mel = try DVTestData.rpu("mel_orig"), expected = try DVTestData.rpu("mel_to_81")
        let rpuNAL: [UInt8] = [0x7C, 0x01] + mel
        let start: [UInt8] = [0, 0, 0, 1]

        var w = TSWriter()
        w.section(0, [0x00, 0xB0, 13, 0, 1, 0xC1, 0, 0, 0, 1, 0xE1, 0x00])
        let dovi: [UInt8] = [0xB0, 7, 1, 0, 0x0E, 0x36, UInt8(0x1011 >> 5), UInt8((0x1011 & 0x1F) << 3 | 7), 0x6F]
        let it: [UInt8] = [0x24, 0xF0, 0x11, 0xF0, 0x00] + [0x24, 0xF0, 0x15, 0xF0, UInt8(dovi.count)] + dovi
        w.section(0x100, [0x02, 0xB0, UInt8(9 + it.count + 4), 0, 1, 0xC1, 0, 0, 0xF0, 0x11, 0xF0, 0x00] + it)
        var n = 0
        while n < 30, let p = try await mkv.nextPacket() {
            guard p.track == source.number else { continue }
            let pts = 90_000 + p.timestamp * 9 / 100_000, dts = 90_000 - 4500 + Int64(n) * 1500
            var bl: [UInt8] = n == 0 ? ps.flatMap { start + $0 } : []
            for nal in Self.lengthPrefixedNALs(p.frames[0]) where (nal[0] >> 1) & 0x3F != 62 { bl += start + nal }
            let el = start + [0x02, 0x01, 0xAA, 0xBB, 0xCC] + start + rpuNAL
            // EL sometimes before, sometimes after the BL: the demuxer has to match both
            if n % 2 == 0 { w.pes(0x1011, bl, pts: pts, dts: dts); w.pes(0x1015, el, pts: pts, dts: dts) } else {
                w.pes(0x1015, el, pts: pts, dts: dts); w.pes(0x1011, bl, pts: pts, dts: dts)
            }
            n += 1
        }

        let d = try await TransportStreamDemuxer.open(ProgramStreamSynthTests.Bytes(data: Data(w.out)), packetSize: 192)
        let tracks = await d.tracks
        #expect(tracks.filter { $0.kind == .video }.count == 1)   // the EL is not a separate track
        let t = try #require(tracks.first { $0.kind == .video })
        #expect(t.number == 0x1011 && t.dolbyVisionConfiguration?.profile == 7 && t.dolbyVisionConfiguration?.elPresent == true)
        #expect(await d.enhancementLayerPID == 0x1015)

        let f = try VideoFormatFactory.make(for: t)
        #expect(f.dolbyVision?.mode == .profile7To81)
        let rw = try #require(f.sampleRewriter)
        var samples: [CMSampleBuffer] = []
        var withRPU = 0
        while let p0 = try await d.nextPacket() {
            guard p0.track == t.number else { continue }
            var p = p0
            if Self.lengthPrefixedNALs(p.frames[0]).last == rpuNAL { withRPU += 1 }
            p.frames = p.frames.map(rw.rewrite)
            #expect(Self.lengthPrefixedNALs(p.frames[0]).last.map { Array($0.dropFirst(2)) } == expected)
            samples.append(try SampleBufferFactory.video(p, format: f.formatDescription, frameDuration: t.defaultDuration))
        }
        #expect(samples.count == 30 && withRPU == 30)
        let stat = await d.rpuStatistics
        #expect(stat.isAttached == 30 && stat.missing == 0)
        #expect(rw.statsSnapshot.rpuConverted == 30 && rw.statsSnapshot.rpuDropped == 0)
        let r = DecoderProbe.run(format: f.formatDescription, samples: samples, codecName: "dv7-ts", tenBitOutput: true)
        #expect(r.accepted && r.framesDecoded == 30 && r.callbackErrors.isEmpty)
        #expect(r.attachmentKeys.contains("DolbyVisionRPUData") && r.attachmentKeys.contains("DolbyCompatibilityID"))
    }
}
