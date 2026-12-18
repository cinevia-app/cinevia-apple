import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Spike AC-3 (task Engine 10, step 1): counter of the interventions and the comparison path "decode ourselves".
@Suite("Audio regulation and AC-3 decoded ourselves", .serialized)
struct AudioRegulationTests {
    @Test func countsPerKindAndMinute() {
        var z = AudioRegulationCounter()
        z.algorithm = "Spectral"
        z.count(.rate, near: 1, "0→1 play")
        z.count(.rate, near: 5, "1→0 buffer", forBuffering: true)
        z.count(.tick, near: 5, "0 resume")
        let s = z.snapshot
        #expect(s.total["rate"] == 2 && s.minute["rate"] == 2 && s.minute["tick"] == 1 && s.minute["volume"] == 0)
        #expect(s.bufferingPerMinute == 1 && s.last.count == 3)
        #expect(s.line.hasPrefix("Rate 2 · Clock 1 · Vol. 0 · Offset 0 per min (Buffering 1)"))
    }

    /// AC-3 of the test file via AudioToolbox: LPCM with 1536 samples per frame (after the first one, which carries the
    /// pre-roll), channel layout from the converter, no error
    @Test func ac3DecodedOurselves() async throws {
        guard TestData.present else { return }
        let d = try await Demuxers.open(ByteSources.make(for: TestData.url("hevc10_hdr10_ac3_aac_eac3.mkv")))
        let tracks = await d.tracks.filter { $0.kind == .audio }
        for codec in ["A_AC3", "A_EAC3"] {
            guard let t = tracks.first(where: { $0.playbackCodecID == codec }) else { Issue.record("no track \(codec)"); continue }
            let d = try await Demuxers.open(ByteSources.make(for: TestData.url("hevc10_hdr10_ac3_aac_eac3.mkv")))
            var format: AudioFormat?, decoder: (any AudioPacketDecoder)?, sizes: [Int: Int] = [:], n = 0
            while n < 60, let p = try await d.nextPacket() {
                guard p.track == t.number else { continue }
                if format == nil { format = try AudioFormatFactory.make(for: t, firstFrame: p.frames.first, ac3DecodeOurselves: true) }
                guard let f = format, let make = f.makeDecoder else { Issue.record("\(codec): no decoder"); return }
                #expect(f.formatID == kAudioFormatLinearPCM && f.codecName.contains("self-decoded"))
                if decoder == nil { decoder = make() }
                let pcm = decoder!.decode(p.frames)
                sizes[pcm.count / f.bytesPerFrame, default: 0] += 1
                n += 1
            }
            #expect((sizes[1536] ?? 0) >= 55, "\(codec): \(sizes)")
            #expect(decoder?.status.contains("errors") == false, "\(codec): \(decoder?.status ?? "-")")
        }
    }
}
