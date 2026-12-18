import Foundation
import Testing
@testable import CineviaEngine

/// Audio device without IO cycle (task Engine 22, item 4) with a mock of the audio system
@Suite("Check audio device", .serialized)
struct AudioDeviceCheckTests {
    /// Mock: sample time runs at 48 kHz, stands still (no IO cycle) or is missing; accesses can block
    final class Mock: AudioDeviceAccess, @unchecked Sendable {
        enum TimeFormat { case running, isShown, none }
        let time: TimeFormat
        let aliveValue: Bool?
        let isDevicePresent: Bool
        let blockedS: Double
        let start = Date()
        init(time: TimeFormat = .running, isAlive: Bool? = true, isDevicePresent: Bool = true, blockedS: Double = 0) {
            self.time = time; aliveValue = isAlive; self.isDevicePresent = isDevicePresent; self.blockedS = blockedS
        }
        func defaultDevice() -> AudioDeviceInfo? {
            if blockedS > 0 { Thread.sleep(forTimeInterval: blockedS) }
            return isDevicePresent ? AudioDeviceInfo(id: 42, uid: "mock", name: "Mock device") : nil
        }
        func isAlive(_ g: AudioDeviceInfo) -> Bool? { aliveValue }
        func sampleTime(_ g: AudioDeviceInfo) -> Double? {
            switch time {
            case .running: return Date().timeIntervalSince(start) * 48000
            case .isShown: return 123_456
            case .none: return nil
            }
        }
    }

    /// Time limit for checks that do not test the hang: 1 s as in the app, 5 s on a busy machine
    /// (in the parallel suite the access to the queue only got its turn after 1.1 to 1.4 s there: "not responding")
    static var limit: Double { Timing.limit(AudioDeviceChecker.limitS, underLoad: 5) }

    @Test func runningDeviceIsOK() async {
        Timing.observe()
        let p = await AudioDeviceChecker(access: Mock(), limitS: Self.limit).check(occasion: "test")
        print("TONGERAET ok: \(p), \(Timing.loadText)")
        #expect(p.finding == .ok && (p.samples ?? 0) > 10_000 && p.device == "Mock device")
    }

    /// The device runs but delivers no IO cycle (testmac): detected after a window of 250 ms
    @Test func noIOCycle() async {
        Timing.observe()
        let p = await AudioDeviceChecker(access: Mock(time: .isShown), limitS: Self.limit).check(occasion: "test")
        print("TONGERAET stalled: \(p)")
        #expect(p.finding == .noIOCycle && p.samples == 0)
        // Window 250 ms; the limit leaves room for the whole suite in parallel (once 993 ms there), far below 15 s before
        #expect(p.durationMs < Timing.limit(1500, underLoad: 5000), "\(p.durationMs) ms, \(Timing.loadText)")
        let r = await AudioDeviceChecker(access: Mock(time: .none), limitS: Self.limit).check(occasion: "test")
        #expect(r.finding == .notRunning, "no sample time: not running for this process")
        #expect(r.finding.isImpaired)
    }

    @Test func deadOrMissingDevice() async {
        #expect(await AudioDeviceChecker(access: Mock(isAlive: false), limitS: Self.limit).check(occasion: "test").finding == .tot)
        #expect(await AudioDeviceChecker(access: Mock(isDevicePresent: false), limitS: Self.limit).check(occasion: "test").finding == .noDevice)
    }

    /// A hanging audio system also blocks the check: "not responding" after the limit, the next one immediately
    @Test func hangingAudioSystem() async {
        Timing.observe()
        let checker = AudioDeviceChecker(access: Mock(blockedS: 3))
        let t0 = Date()
        let p = await checker.check(occasion: "test")
        let first = Date().timeIntervalSince(t0)
        let t1 = Date()
        let q = await checker.check(occasion: "test")
        let second = Date().timeIntervalSince(t1)
        print(String(format: "TONGERAET hanging: %@ after %.2f s, second %@ after %.3f s", p.finding.rawValue, first, q.finding.rawValue, second))
        #expect(p.finding == .notResponding && q.finding == .notResponding)
        // Limit 1 s against 3 s of blocking; under load 2.5 s instead of 1.5 s
        #expect(first < AudioDeviceChecker.limitS + Timing.limit(0.5, underLoad: 1.5), "\(first) s, \(Timing.loadText)")
        // under load 0.5 s instead of 0.1 s (the access hangs for 3 s)
        #expect(second < Timing.limit(0.1, underLoad: 0.5), "if the earlier access still hangs, do not queue another one (\(Timing.loadText))")
    }

    @Test func watchdogStep() {
        #expect(AudioDeviceStep.forValue(.ok, alreadyReselected: false) == .unchanged)
        #expect(AudioDeviceStep.forValue(.unknown, alreadyReselected: true) == .unchanged)
        #expect(AudioDeviceStep.forValue(.noIOCycle, alreadyReselected: false) == .reselectDevice)
        #expect(AudioDeviceStep.forValue(.notResponding, alreadyReselected: false) == .reselectDevice)
        #expect(AudioDeviceStep.forValue(.noIOCycle, alreadyReselected: true) == .withoutAudioWithNotice)
        #expect(AudioDeviceStep.forValue(.notRunning, alreadyReselected: true) == .withoutAudioWithNotice)
    }
}
