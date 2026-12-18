@testable import CineviaEngine
import Foundation
import Testing

/// Finding testmac 11.11.2026: `ms_laufend` 103.3 ms from an unhealthy night (window covered, audio broken) kept the
/// automatic mode permanently off, the probe says 30.9 ms. Unhealthy runs do not count, the measurement ages, and a
/// measurement run heals the automatic mode.
@Suite("Running measurement of smoothing: unhealthy, age, measurement run")
struct SmoothingMeasurementRunTests {
    typealias E = SmoothingProbeResult.Entry
    static let t0 = Date(timeIntervalSince1970: 1_794_000_000)
    static let boot = Date(timeIntervalSince1970: 1_793_990_000)
    static let movie = SmoothingSource(width: 1920, height: 1080, fps: 23.976)

    /// testmac: only highQuality 1080p probed (30.9 ms), running measurement 103.3 ms
    static func testmac(running: Double? = 103.3, date: Date? = nil, boot: Date? = nil) -> SmoothingProbeResult {
        var e = E(mode: "highQuality", resolutionClass: "1080p", isRunnable: true, realtime24: true, msMean: 30.9, msMax: 40,
                  calls: 30, pixelFormat: "RGhA", tenBit: true)
        e.msRunning = running
        e.msRunningDate = date
        e.msRunningBoot = boot
        return SmoothingProbeResult(device: "Mac16,1", system: "27.1", items: [e])
    }

    static func autoSmoothing(_ p: SmoothingProbeResult, now: Date) -> AutoSmoothing {
        var a = AutoSmoothing(platform: .macOS, probe: p)
        a.now = now
        return a
    }

    @Test func healthyRun() {
        var m = SmoothingMeasurementRun()
        for _ in 0 ..< 100 { m.second(loadCause: nil) }
        m.second(loadCause: "foreign load: system 95 % busy")
        #expect(m.unhealthy(overdue: 0, emergencyPairs: 0, idleFrames: 100, emitted: 1000) == nil)
    }

    @Test func unhealthyRuns() {
        var m = SmoothingMeasurementRun()
        m.remember("Display: Window occluded")
        m.remember("Display: Window occluded")
        #expect(m.unhealthy(overdue: 0, emergencyPairs: 0, idleFrames: 0, emitted: 1000) == "Display: Window occluded")
        m = SmoothingMeasurementRun()
        m.remember("Audio problem: not_responding")
        #expect(m.unhealthy(overdue: 0, emergencyPairs: 0, idleFrames: 0, emitted: 1000)?.hasPrefix("Audio problem") == true)
        m = SmoothingMeasurementRun()
        #expect(m.unhealthy(overdue: 1, emergencyPairs: 12, idleFrames: 0, emitted: 1000)?.hasPrefix("emergency mode") == true)
        #expect(m.unhealthy(overdue: 0, emergencyPairs: 0, idleFrames: 300, emitted: 1000) == "idle share 30 %")
        for i in 0 ..< 100 { m.second(loadCause: i < 20 ? "foreign load: system 100 % busy, of that other programs 96 %" : nil) }
        #expect(m.unhealthy(overdue: 0, emergencyPairs: 0, idleFrames: 0, emitted: 1000)?.hasPrefix("load in 20 of 100 s") == true)
    }

    /// Without a date (recorded before the rule, as on testmac) discarded; fresh and same boot stays
    @Test func aging() {
        var p = Self.testmac()
        #expect(p.ageRunning(now: Self.t0, boot: Self.boot) == ["highQuality 1080p 103.3 ms: without date"])
        #expect(p.items[0].msRunning == nil && p.items[0].msRunningDiscarded == "103.3 ms: without date")
        #expect(Self.autoSmoothing(p, now: Self.t0).choice(Self.movie).mode == .highQuality)

        p = Self.testmac(running: 33, date: Self.t0, boot: Self.boot)
        #expect(p.ageRunning(now: Self.t0 + 3600, boot: Self.boot + 20).isEmpty)
        #expect(p.items[0].msRunning == 33)
        // Device restart
        #expect(p.ageRunning(now: Self.t0 + 3600, boot: Self.t0 + 1800).first?.hasSuffix("device restarted") == true)
        // Older than 7 days
        p = Self.testmac(running: 33, date: Self.t0, boot: Self.boot)
        #expect(p.ageRunning(now: Self.t0 + 8 * 86400, boot: Self.boot).first?.hasSuffix("older than 7 days") == true)
    }

    /// If only the running measurement blocks the mode, the automatic mode tries a measurement run with the probe after 12 hours
    @Test func measurementRunHeals() {
        let p = Self.testmac(running: 103.3, date: Self.t0, boot: Self.boot)
        let fresh = Self.autoSmoothing(p, now: Self.t0 + 3600).choice(Self.movie)
        #expect(fresh.mode == .off && fresh.reason.contains("103.3 ms per pair, limit 37.5 ms"), "\(fresh.reason)")
        let later = Self.autoSmoothing(p, now: Self.t0 + 13 * 3600).choice(Self.movie)
        #expect(later.mode == .highQuality && later.reason.contains("measurement run: running measurement 103.3 ms"), "\(later.reason)")
        #expect(later.reason.hasPrefix("highQuality 1080p: 30.9 ms per pair"), "\(later.reason)")
        // A playback with the mode recently (even an unhealthy one): no new measurement run yet
        var q = p
        q.items[0].msRunningChecked = Self.t0 + 12 * 3600
        #expect(Self.autoSmoothing(q, now: Self.t0 + 13 * 3600).choice(Self.movie).mode == .off)
        // Probe itself above the limit: no measurement run
        q = p
        q.items[0].msMean = 40
        #expect(Self.autoSmoothing(q, now: Self.t0 + 13 * 3600).choice(Self.movie).mode == .off)
    }

    /// Old stored probes (without the new fields) can be read
    @Test func oldProbeReadable() throws {
        let old = #"{"device":"Mac16,1","system":"27.1","version":3,"date":0,"durationS":20,"complete":true,"items":[{"mode":"highQuality","resolutionClass":"1080p","isRunnable":true,"realtime24":true,"msMean":30.9,"calls":30,"failure":0,"tenBit":true,"msRunning":103.3}]}"#
        let p = try JSONDecoder().decode(SmoothingProbeResult.self, from: Data(old.utf8))
        #expect(p.items[0].msRunning == 103.3 && p.items[0].msRunningDate == nil)
    }

    @Test func deviceBoot() {
        let b = try? #require(SmoothingMeasurementRun.deviceBoot)
        #expect(b.map { $0 < Date() && $0 > Date(timeIntervalSince1970: 1_600_000_000) } == true)
    }
}
