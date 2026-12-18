import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Task Engine 24, item 2: idle without fallback when nobody sees the picture (window hidden, screen off,
/// background), the device is too hot (thermal serious/critical) or power is short; resume without restart.
@Suite("Power saving: hidden, thermal, power", .serialized)
struct PowerSavingTests {
    typealias S = SmoothingPowerSaving

    @Test func reasonsInFixedOrder() {
        #expect(S().reasons.isEmpty)
        #expect(S().reason == nil)
        #expect(S(thermal: "fair").reason == nil, "fair: the system does not throttle yet")
        #expect(S(thermal: "serious").reasons == ["thermals serious"])
        #expect(S(thermal: "critical").reasons == ["thermals critical"])
        #expect(S(display: "Window occluded", thermal: "serious", stream: "Low Power Mode").reason
                == "Window occluded, thermals serious, Low Power Mode")
    }

    /// Sequence as in the engine: one step every second (and on every display notification)
    @Test func hiddenIdlesVisibleResumes() {
        var isIdle = false
        func step(_ s: S) -> SmoothingPower.Step {
            let r = s.step(isIdle: isIdle, converter: true, offDueToPower: false)
            if r == .resting { isIdle = true }
            if r == .warmRestart { isIdle = false }
            return r
        }
        #expect(step(S()) == .none)
        #expect(step(S(display: "Window occluded")) == .resting)
        #expect(step(S(display: "Window occluded")) == .none, "no second idle")
        // reason changes (hidden -> hot), idle stays without a resume in between
        #expect(step(S(display: "Window occluded", thermal: "serious")) == .none)
        #expect(step(S(thermal: "serious")) == .none)
        #expect(step(S(thermal: "critical")) == .none)
        #expect(step(S(thermal: "fair")) == .warmRestart, "fair: resume")
        #expect(isIdle == false)
        #expect(step(S(display: "App in background")) == .resting)
        #expect(step(S()) == .warmRestart)
        #expect(step(S(thermal: "nominal")) == .none)
    }

    @Test func withoutConverterReselectOnlyWhenNoReasonLeft() {
        // choice was "off" because of power; power fine again but hidden: do not reselect yet (the new converter would idle at once)
        #expect(S(display: "Window occluded").step(isIdle: false, converter: false, offDueToPower: true) == .none)
        #expect(S().step(isIdle: false, converter: false, offDueToPower: true) == .reselect)
        #expect(S().step(isIdle: false, converter: false, offDueToPower: false) == .none)
        #expect(S(thermal: "serious").step(isIdle: false, converter: false, offDueToPower: false) == .none)
    }

    @Test func textNamesPurpose() {
        #expect(PlaybackEngine.powerSavingText(S(stream: "Low Power Mode"), "Low Power Mode") == "Low Power Mode: smoothing idle (save battery)")
        #expect(PlaybackEngine.powerSavingText(S(thermal: "serious"), "Thermik serious") == "Thermik serious: smoothing idle (cool device)")
        #expect(PlaybackEngine.powerSavingText(S(display: "Window occluded"), "Window occluded")
                == "Window occluded: smoothing idle (not visible)")
    }

    @Test func thermalFromEnvironmentOrDevice() {
        let t = S.currentThermal()
        #expect(["nominal", "fair", "serious", "critical", "?"].contains(t), "\(t)")
    }

    /// With the processor mock: no call while idle, source frames keep flowing; afterwards the same converter without reset
    /// again with interpolated frames
    @Test func idleWithoutCallAndResumeWithoutRestart() async throws {
        let images = try StallTests.h264(count: 120)
        let mock = StallTests.Mock(hangAt: nil)
        let w = try StallTests.converter(images, mock)
        var output: [CMSampleBuffer] = []
        // Until the processor has had 10 calls, in groups of six (at most 48 frames). Previously a fixed 24 frames: under load
        // (check run 52, evidence3-engine-3, load 37) the startup passed source frames through for longer until the warm-up
        // was back, and fewer than 10 calls remained
        var driven = 0
        while driven < 48 {
            try await StallTests.drive(w, images[driven..<driven + 6], output: &output)
            driven += 6
            if driven >= 24 {
                _ = try await ConcurrencyTests.waitFor(w, 1) { mock.count >= 10 }
                if mock.count >= 10 { break }
            }
        }
        // let running calls finish, then idle (like the engine when hidden)
        try await Task.sleep(for: .milliseconds(200))
        while let o = w.dequeue() { output.append(o) }
        let before = mock.count
        w.idle = true
        try await StallTests.drive(w, images[driven..<driven + 36], output: &output)
        try await Task.sleep(for: .milliseconds(200))
        while let o = w.dequeue() { output.append(o) }
        let whileIdle = mock.count - before
        let idleFrames = w.statsSnapshot.idleFrames
        // visible: resume without reset and without a new converter
        w.idle = false
        try await StallTests.drive(w, images[(driven + 36)...], output: &output)
        try await StallTests.complete(w, output: &output)
        let following = mock.count - before - whileIdle
        print("POWER SAVING: before \(before) calls, while idle \(whileIdle) (\(idleFrames) source frames), after \(following), "
              + "output \(output.count)")
        #expect(before >= 10, "the processor computed before idling")
        #expect(whileIdle <= 2, "no processor call while idle (at most one already scheduled)")
        #expect(idleFrames >= 30, "source frames on time")
        #expect(following >= 20, "after the resume the same converter computes again")
        #expect(StallTests.isMonotonic(output))
    }
}
