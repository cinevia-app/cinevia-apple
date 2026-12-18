import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// DVD versions from the converter (scripts/test-files.sh 4b/4c): anamorphic aspect ratio and broken segment seams
/// in the AC-3 (finding dat-995 "Running Man", Owner on the iPad, 9.11.2026).
@Suite("Converted DVD", .enabled(if: TestData.present && FileManager.default.fileExists(atPath: TestData.url("dvd_broken_seam.mkv").path),
                                   "TestData/ without dvd_*.mkv: run scripts/test-files.sh"))
struct TranscodedTests {
    private func format(_ name: String) async throws -> VideoFormat {
        let d = try await MatroskaDemuxer.open(try FileByteSource(url: TestData.url(name)))
        let v = try #require(await d.tracks.first { $0.kind == .video })
        return try VideoFormatFactory.make(for: v)
    }

    @Test("Aspect ratio from Matroska DisplayUnit 3 and from the VUI")
    func aspectRatio() async throws {
        let wide = try await format("dvd_transcoded_169.mkv")
        #expect(wide.pixelAspect?.h == 64 && wide.pixelAspect?.v == 45)
        #expect(wide.displayAspectText == "16:9")
        let narrow = try await format("dvd_transcoded_43.mkv")
        #expect(narrow.pixelAspect?.h == 16 && narrow.pixelAspect?.v == 15)
        #expect(narrow.displayAspectText == "4:3")
        // Container square (without display specification), SAR 64:45 only in the VUI of the avcC
        let vui = try await format("dvd_only_vui_169.mkv")
        #expect(vui.pixelAspect?.h == 64 && vui.pixelAspect?.v == 45)
        #expect(vui.displayAspectText == "16:9")
        #expect(VideoFormat.aspectText(width: 720, height: 576) == "5:4")
        #expect(VideoFormat.aspectText(width: 1920, height: 800) == "2.39:1")
        #expect(VideoFormat.aspectText(width: 2000, height: 800) == "2.50:1")
    }

    @Test("Broken seam: truncated frame and remainder without sync are detected")
    func seamDetected() async throws {
        let d = try await MatroskaDemuxer.open(try FileByteSource(url: TestData.url("dvd_broken_seam.mkv")))
        let audio = try #require(await d.tracks.first { $0.kind == .audio }).number
        _ = try await d.seek(to: .from(seconds: 19), track: 1)
        var broken: [Double] = [], intact = 0
        while let p = try await d.nextPacket(), p.timestamp.seconds < 21 {
            guard p.track == audio else { continue }
            if p.frames.allSatisfy(AC3Header.isComplete) { intact += 1 } else { broken.append(p.timestamp.seconds) }
        }
        #expect(broken.count == 2, "broken at \(broken)")
        #expect(broken.allSatisfy { abs($0 - 20) < 0.05 })
        #expect(intact > 50)
    }

    @Test("Playback across the broken seam: clock keeps running, frames discarded, no restart")
    @MainActor
    func playbackAcrossSeam() async throws {
        Timing.observe()
        let e = PlaybackEngine()
        e.open(url: TestData.url("dvd_broken_seam.mkv"))
        for _ in 0..<200 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
        e.volume = 0
        e.seek(to: 18.5)
        for _ in 0..<200 where e.isSeeking { try await Task.sleep(for: .milliseconds(20)) }
        e.play()
        // Across the seam at 20 s: 3.5 s of playback; under load up to 10 s (startup gets going later there), what
        // counts is that the clock runs past 21 s
        let to = Timing.clock() + Timing.limit(3.5, underLoad: 10)
        var d = await e.diagnostics()
        while d.time <= 21, Timing.clock() < to { try await Task.sleep(for: .milliseconds(100)); d = await e.diagnostics() }
        #expect(d.time > 21, "Clock at \(d.time), restarts \(d.restartReasons), \(Timing.loadText)")
        #expect(d.audioBroken == 2)
        #expect(d.stallCount == 0)
        #expect(d.restartReasons.allSatisfy { !$0.contains("Audio output") }, "\(d.restartReasons)")
        #expect(d.displayedAspect == "16:9" && d.pixelAspect == "64:45")
        e.close()
    }
}
