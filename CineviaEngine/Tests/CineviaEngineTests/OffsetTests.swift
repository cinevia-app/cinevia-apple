import Foundation
import Testing
@testable import CineviaEngine

@Suite("Audio and subtitle offset")
struct OffsetTests {
    @Test("Offset: 10 ms grid, at most 5 s")
    func normalized() {
        #expect(PlaybackEngine.normalizedOffset(0.123) == 0.12)
        #expect(PlaybackEngine.normalizedOffset(-0.125) == -0.13)
        #expect(PlaybackEngine.normalizedOffset(7) == 5)
        #expect(PlaybackEngine.normalizedOffset(-9) == -5)
        #expect(PlaybackEngine.normalizedOffset(.nan) == 0)
    }

    /// The engine shifts the timestamps of the audio packets: the audio read reaches further (or less far) than the
    /// video by the offset, at the same read position in the file.
    @Test("Audio offset shifts the timestamps of the audio packets", .enabled(if: TestData.present))
    @MainActor
    func timestamp() async throws {
        var distance: [Double: Double] = [:]
        for offset in [0.0, 1.5, -1.0] {
            let e = PlaybackEngine()
            e.open(url: TestData.url("h264_aac.mkv"), audioOffset: offset)
            for _ in 0..<200 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
            try await Task.sleep(for: .milliseconds(600))
            let d = await e.diagnostics()
            #expect(d.audioOffset == offset)
            let a = try #require(d.audioReadUntil), v = try #require(d.videoReadUntil)
            distance[offset] = a - v
            e.close()
        }
        let null = try #require(distance[0])
        #expect(abs(try #require(distance[1.5]) - null - 1.5) < 0.15, "\(distance)")
        #expect(abs(try #require(distance[-1.0]) - null + 1.0) < 0.15, "\(distance)")
    }

    /// After a jump with a positive audio offset the audio starts at the target (read from target minus offset), not
    /// only one offset later; likewise with a negative offset (there reading from the target is enough).
    @Test("Jump with audio offset: audio from the target, without a gap", .enabled(if: TestData.present))
    @MainActor
    func jumpWithoutGap() async throws {
        Timing.observe()
        for offset in [0.0, 1.5, 3.0, -1.0] {
            let e = PlaybackEngine()
            e.open(url: TestData.url("h264_aac.mkv"), audioOffset: offset)
            for _ in 0..<200 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
            let target = min(4.0, max(0, e.duration - 2))
            e.seek(to: target)
            for _ in 0..<200 where e.isSeeking { try await Task.sleep(for: .milliseconds(20)) }
            // Until the audio is set up after the jump: formerly a fixed 300 ms, too short in the parallel suite (the start
            // from before the jump was still there, 3.0 at target 4.0). It waits until the start no longer lies before the
            // target; audio that starts too late (the bug the test looks for) stays red
            try await Task.sleep(for: .milliseconds(300))
            var d = await e.diagnostics()
            for _ in 0..<250 where (d.audioStart ?? -1) < target - 0.1 { try await Task.sleep(for: .milliseconds(20)); d = await e.diagnostics() }
            let start = try #require(d.audioStart, "Offset \(offset): no audio (\(Timing.loadText))")
            #expect(start <= target + 0.05 && start >= target - 0.1, "Offset \(offset): audio from \(start), target \(target)")
            e.close()
        }
    }

    @Test("A change restarts, the same value does not", .enabled(if: TestData.present))
    @MainActor
    func change() async throws {
        let e = PlaybackEngine()
        e.open(url: TestData.url("h264_aac.mkv"))
        for _ in 0..<200 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
        e.setAudioOffset(0.254)
        #expect(e.audioOffset == 0.25)
        e.setSubtitleOffset(-0.3)
        #expect(e.subtitleOffset == -0.3)
        try await Task.sleep(for: .milliseconds(800))
        let d = await e.diagnostics()
        #expect(d.audioOffset == 0.25 && d.subtitleOffset == -0.3)
        e.close()
    }
}
