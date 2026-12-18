import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Regular path without converter (task Engine 19 item 2, offen.md 0v (7)): if a compressed frame carries a duration
/// that does not match the PTS spacing (like the idle path before 092ca32: 16.7 ms at 41.7 ms spacing), the renderer
/// shows early and discards. Here every video frame is built as in the feeder (`SampleBufferFactory.video` with the
/// track's `defaultDuration`) and the duration is checked against the spacing to the next frame in PTS order, with
/// and without `DefaultDuration` (then block duration or invalid; for invalid the renderer takes the spacing itself).
@Suite("Frame duration on the regular path", .enabled(if: TestData.present, "TestData/ missing: run scripts/test-files.sh"))
struct FrameDurationRegularPathTests {
    struct Outcome { var images = 0, withDuration = 0, deviating = 0, gapList = 0, largestDeviationMs = 0.0, meanGapMs = 0.0 }

    static func check(_ d: any MediaDemuxer, withoutDefaultDuration: Bool, atMost: Int = 400) async throws -> Outcome {
        let tracks = await d.tracks
        var track = try #require(tracks.first { $0.video != nil })
        if withoutDefaultDuration { track.defaultDuration = nil }
        let format = try VideoFormatFactory.make(for: track)
        var images: [(pts: Double, duration: Double?)] = []
        while images.count < atMost, let p = try await d.nextPacket() {
            guard p.track == track.number else { continue }
            let pkt = withoutDefaultDuration && p.duration != nil && !p.fromBlockGroup ? MediaPacket(
                track: p.track, timestamp: p.timestamp, duration: nil, isKeyframe: p.isKeyframe, isInvisible: p.isInvisible,
                isDiscardable: p.isDiscardable, frames: p.frames, additions: p.additions, offset: p.offset,
                fromBlockGroup: p.fromBlockGroup) : p
            let sb = try SampleBufferFactory.video(pkt, format: format.formatDescription, frameDuration: track.defaultDuration)
            let dur = CMSampleBufferGetDuration(sb)
            images.append((sb.presentationTimeStamp.seconds, dur.isValid && dur.seconds > 0 ? dur.seconds : nil))
        }
        images.sort { $0.pts < $1.pts }
        var e = Outcome(images: images.count)
        var distances = 0.0
        for (a, b) in zip(images, images.dropFirst()) {
            let distance = b.pts - a.pts
            distances += distance
            guard let duration = a.duration else { continue }
            e.withDuration += 1
            // Gap in the stream (a frame is missing; cadence_30p has one in 400 frames): no duration fits, the renderer holds
            // the frame until the next one. The bug of the old idle path would look different: every frame affected.
            if distance >= duration * 1.5 { e.gapList += 1; continue }
            let ms = abs(duration - distance) * 1000
            e.largestDeviationMs = max(e.largestDeviationMs, ms)
            if ms > 1.5 { e.deviating += 1 }
        }
        e.meanGapMs = distances / Double(max(1, images.count - 1)) * 1000
        return e
    }

    /// MKV with DefaultDuration (ffmpeg writes it) and without: 23.976 (HEVC), 25 (H.264), 30 (cadence file)
    @Test(arguments: ["hevc10_hdr10_ac3_aac_eac3.mkv", "h264_aac.mkv", "cadence_25p.mkv", "cadence_30p.mkv"])
    func matroska(_ name: String) async throws {
        for without in [false, true] {
            let d = try await MatroskaDemuxer.open(try FileByteSource(url: TestData.url(name)))
            let e = try await Self.check(d, withoutDefaultDuration: without)
            print("\(name) \(without ? "without" : "with") DefaultDuration: \(e.images) frames, \(e.withDuration) with duration, \(e.gapList) gaps, spacing \(String(format: "%.3f", e.meanGapMs)) ms, largest deviation \(String(format: "%.2f", e.largestDeviationMs)) ms")
            #expect(e.images > 100)
            #expect(e.deviating == 0 && e.gapList <= 2, "\(name) without=\(without): \(e.deviating) frames with duration unequal to spacing (up to \(e.largestDeviationMs) ms)")
            if !without { #expect(e.withDuration > 0, "\(name): DefaultDuration expected") }
        }
    }

    /// MPEG-TS (Blu-ray case): the duration comes from the locked-in PTS spacing
    @Test func transportStream() async throws {
        let d = try await TransportStreamDemuxer.open(try FileByteSource(url: TestData.url("h264_ac3.m2ts")))
        let e = try await Self.check(d, withoutDefaultDuration: false)
        print("h264_ac3.m2ts: \(e.images) frames, \(e.withDuration) with duration, spacing \(String(format: "%.3f", e.meanGapMs)) ms, largest deviation \(String(format: "%.2f", e.largestDeviationMs)) ms")
        #expect(e.images > 100 && e.deviating == 0, "\(e)")
    }
}
