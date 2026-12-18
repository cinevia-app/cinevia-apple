import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Audio timestamps from the frame count (task Engine 9, item 0: clicks in all movies on the Apple TV).
@Suite("Audio continuity")
struct AudioContinuityTests {
    /// DTS core: 512 samples at 48 kHz = 10.667 ms, container rounded to 1 ms (like Matroska)
    @Test func roundedTimestampsJoinWithoutGaps() throws {
        var a = AudioContinuity()
        let duration = CMTime(value: 512, timescale: 48000)
        var end: CMTime?
        for k in 0..<2000 {
            let trueTime = Double(k) * 512 / 48000 + 3.0
            let container = CMTime(value: Int64((trueTime * 1000).rounded()), timescale: 1000)
            let pts = a.pts(forValue: container)
            if let e = end { #expect(CMTimeCompare(pts, e) == 0, "packet \(k)") }
            end = CMTimeAdd(pts, duration)
            // like built(sb): next start = end
            a = AudioContinuity.after(a, end: end!)
        }
        #expect(a.jumps == 0 && a.retimed > 1300 && a.largestCorrectionMs <= 1)
    }

    /// A real jump (seam, cut) stays one: there the container PTS applies
    @Test func realJumpStays() {
        var a = AudioContinuity.after(AudioContinuity(), end: CMTime(value: 1000, timescale: 1000))
        let p = a.pts(forValue: CMTime(value: 1032, timescale: 1000))
        #expect(CMTimeCompare(p, CMTime(value: 1032, timescale: 1000)) == 0 && a.jumps == 1)
    }

    /// The AAC test file (Matroska, 21.333 ms per frame, rounded to 1 ms) as in the feeder: every buffer joins seamlessly
    @Test func aacTestFileWithoutGaps() async throws {
        guard TestData.present else { return }
        let d = try await Demuxers.open(ByteSources.make(for: TestData.url("h264_aac.mkv")))
        guard let t = await d.tracks.first(where: { $0.kind == .audio }) else { Issue.record("no audio track"); return }
        var a = AudioContinuity(), format: AudioFormat?, end: CMTime?, gapList = 0, n = 0
        while let p = try await d.nextPacket() {
            guard p.track == t.number else { continue }
            if format == nil { format = try AudioFormatFactory.make(for: t, firstFrame: p.frames.first) }
            let sb = try SampleBufferFactory.audio(p, format: format!, pts: a.pts(forValue: SampleBufferFactory.time(p.timestamp)))
            if let e = end, CMTimeCompare(sb.presentationTimeStamp, e) != 0 { gapList += 1 }
            a.built(sb)
            end = a.next
            n += 1
        }
        #expect(n > 1000 && gapList == 0 && a.retimed > 500, "\(n) packets, \(gapList) gaps, \(a.retimed) retimed")
    }
}
