import Foundation
import Testing
@testable import CineviaEngine

/// Task Engine 23, item 2: test mode without audio (`-audio off`, `app.audio_off`). No audio renderer in the synchronizer,
/// no AudioQueue; video runs on the synchronizer's clock so that smoothing runs can be measured on a device with a
/// broken audio system.
@Suite("Test mode without audio", .serialized)
struct AudioOffTestModeTests {
    @MainActor
    private func ready(_ e: PlaybackEngine) async throws {
        // open() works asynchronously: first wait until the state of the previous file is gone
        try await Task.sleep(for: .milliseconds(50))
        for _ in 0..<250 where e.state != .paused && e.state != .ready {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor
    private func waitForSettle(_ e: PlaybackEngine) async throws {
        try await Task.sleep(for: .milliseconds(100))
        for _ in 0..<250 where e.isSeeking { try await Task.sleep(for: .milliseconds(20)) }
    }

    @Test("Without audio from the start: clock runs, no audio read, diagnostics name the test mode", .enabled(if: TestData.present))
    @MainActor
    func fromStart() async throws {
        Timing.observe()
        let e = PlaybackEngine(audioOff: true)
        #expect(e.audioOffTestMode)
        e.open(url: TestData.url("h264_aac.mkv"))
        try await ready(e)
        e.play()
        try await Task.sleep(for: .milliseconds(1500))
        var d = await e.diagnostics()
        // Clock above 0.8 s after 1.5 s. Under load it stood lower (0.62): the engine holds it while the read-ahead
        // supply is not enough (buffering, `stalls`); only then keep waiting, under load up to 6 s as before
        let to = Timing.clock() + (d.stalls > 0 ? 10 : Timing.limit(0, underLoad: 4.5))
        while d.time <= 0.8, Timing.clock() < to { try await Task.sleep(for: .milliseconds(100)); d = await e.diagnostics() }
        #expect(d.audioOff == PlaybackEngine.audioOffTestModeText)
        #expect(d.audioOffTestMode == true)
        #expect(d.audioReadUntil == nil, "audio read until \(d.audioReadUntil ?? -1)")
        #expect(d.time > 0.8, "clock at \(d.time), \(Timing.loadText)")
        #expect(d.audioProblem == nil)
        #expect(d.audioDeviceChecks == nil, "no check of the audio system in test mode")
        #expect(e.audioProblem == nil)
        // Next file: still without audio
        e.open(url: TestData.url("h264_aac.mkv"))
        try await ready(e)
        e.play()
        try await Task.sleep(for: .milliseconds(800))
        var d2 = await e.diagnostics()
        // As above: in evidence3-engine-1/-2 (load 23 to 26) the clock was still below 0.3 here
        let until2 = Timing.clock() + (d2.stalls > 0 ? 10 : Timing.limit(0, underLoad: 4.5))
        while d2.time <= 0.3, Timing.clock() < until2 { try await Task.sleep(for: .milliseconds(100)); d2 = await e.diagnostics() }
        #expect(d2.audioOff == PlaybackEngine.audioOffTestModeText && d2.audioReadUntil == nil)
        #expect(d2.time > 0.3, "clock at \(d2.time), buffered \(d2.stalls)x, \(Timing.loadText)")
        e.close()
    }

    @Test("Switching during playback: off resumes without audio, on with audio again", .enabled(if: TestData.present))
    @MainActor
    func switchOver() async throws {
        let e = PlaybackEngine(audioOff: false)
        e.open(url: TestData.url("h264_aac.mkv"))
        try await ready(e)
        e.play()
        try await Task.sleep(for: .milliseconds(800))
        #expect(await e.diagnostics().audioReadUntil != nil)

        e.setAudioOffTestMode(true)
        try await waitForSettle(e)
        let before = await e.diagnostics().time
        try await Task.sleep(for: .milliseconds(1000))
        let d = await e.diagnostics()
        #expect(d.audioOff == PlaybackEngine.audioOffTestModeText && d.audioOffTestMode == true)
        #expect(d.audioReadUntil == nil, "no audio read after resuming without audio")
        #expect(d.time - before > 0.6, "clock without audio: \(before) -> \(d.time)")
        #expect(e.state == .playing)

        e.setAudioOffTestMode(false)
        try await waitForSettle(e)
        try await Task.sleep(for: .milliseconds(800))
        let d3 = await e.diagnostics()
        #expect(d3.audioOff == nil && d3.audioOffTestMode == nil)
        #expect(d3.audioReadUntil != nil, "audio back")
        #expect(e.state == .playing)
        e.close()
    }

    @Test("Same value changes nothing, no resume without a file")
    @MainActor
    func withoutFile() {
        let e = PlaybackEngine(audioOff: false)
        e.setAudioOffTestMode(false)
        #expect(!e.audioOffTestMode)
        e.setAudioOffTestMode(true)
        #expect(e.audioOffTestMode && !e.isSeeking)
        e.setAudioOffTestMode(false)
        #expect(!e.audioOffTestMode && !e.isSeeking)
    }
}
