import Foundation
import Testing
@testable import CineviaEngine

/// A jump cancels the read of the companion audio that is still running; that is no failure of the audio file.
@Suite("Companion audio: jumps in quick succession")
struct CompanionAudioJumpTests {
    /// Audio source whose reads take `delay`; like URLSession it reports a cancelled read as `URLError(.cancelled)`
    actor SlowAudio: MediaDemuxer {
        let info = MediaInfo()
        let tracks: [MediaTrack] = []
        let chapters: [Chapter] = []
        var ioStatistics: (reads: Int, bytes: Int64) { (0, 0) }
        let delay: Double
        private var next: Nanoseconds = 0
        init(delay: Double) { self.delay = delay }

        private func network() async throws {
            let before = DispatchTime.now().uptimeNanoseconds
            while DispatchTime.now().uptimeNanoseconds - before < UInt64(delay * 1e9) {
                await withCheckedContinuation { c in DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { c.resume() } }
            }
            if Task.isCancelled { throw URLError(.cancelled) }
        }

        func nextPacket() async throws -> MediaPacket? {
            try await network()
            let t = next
            next += 32_000_000
            return MediaPacket(track: 1, timestamp: t, decodeTimestamp: t, duration: 32_000_000, isKeyframe: true, isInvisible: false,
                               isDiscardable: false, frames: [Data([1])], offset: 0, fromBlockGroup: false)
        }

        func seek(to time: Nanoseconds, track: UInt64?) async throws -> Nanoseconds {
            try await network()
            next = time
            return time
        }
    }

    /// The cancelled read of the previous position ends after the new one has started: it must not mark the new one as failed
    @Test func cancelledReadOfPreviousPosition() async throws {
        let r = AudioReadAhead()
        r.start(SlowAudio(delay: 0.2), track: 1, number: 9, codecDelay: 0)
        try await Task.sleep(for: .milliseconds(50))
        r.start(SlowAudio(delay: 0.4), track: 1, number: 9, codecDelay: 0)
        guard case .packet? = await r.inspect(deadline: 3) else {
            Issue.record("new position reported as failed")
            return
        }
        r.stop()
    }

    /// The next jump cancels the running seek
    @Test func cancelledSeek() async throws {
        let n = CompanionAudioNumber.number(source: 0, track: 1)
        let d = CompanionAudioDemuxer(main: CompanionAudioTests.Frame(), sources: [.init(url: URL(fileURLWithPath: "/x"), demuxer: SlowAudio(delay: 0.2),
                                      tracks: [n: (track: 1, codecDelay: 0)])], tracks: [], info: MediaInfo(), chapters: [])
        await d.selectAudio(n)
        let t = Task { _ = try await d.seek(to: 5_000_000_000, track: 4113) }
        try await Task.sleep(for: .milliseconds(50))
        t.cancel()
        _ = await t.result
        #expect(await d.outage == nil)
    }
}
