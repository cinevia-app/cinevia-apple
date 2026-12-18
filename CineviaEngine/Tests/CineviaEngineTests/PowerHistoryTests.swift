import Foundation
import Testing
@testable import CineviaEngine

/// Measuring and saving energy (task Engine 26, item 4): consumption per minute from the battery history, thermal state
/// over time, and the rule "range instead of threshold"
@Suite("Power: history, consumption, range")
struct PowerHistoryTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// `minutes` of playback from `fromPoint` (minutes), one sample every 30 s; the battery drops by 1 % every `levelStepMin` minutes
    static func fill(_ v: inout PowerHistory, fromPoint: Double, minutes: Double, battery: Double, levelStepMin: Double?, network: Bool = false,
                       smooth: Bool, thermal: (Double) -> String = { _ in "nominal" }) -> Double {
        var a = battery
        var next = levelStepMin
        var t = 0.0
        while t <= minutes {
            if let s = levelStepMin, let n = next, t >= n { a -= 0.01; next = n + s }
            v.remember(PowerSample(time: t0.addingTimeInterval((fromPoint + t) * 60), battery: (a * 100).rounded() / 100, onPower: network,
                               thermal: thermal(t), smooth: smooth))
            t += 0.5
        }
        return a
    }

    @Test("Consumption per section: from the first to the last battery step, separately with and without smoothing")
    func consumption() {
        var v = PowerHistory()
        // 20 min with smoothing, 1 % per 4 min (0.25 %/min); then 30 min without, 1 % per 6 min (0.167 %/min)
        let a = Self.fill(&v, fromPoint: 0, minutes: 20, battery: 0.80, levelStepMin: 4, smooth: true)
        _ = Self.fill(&v, fromPoint: 20.5, minutes: 30, battery: a, levelStepMin: 6, smooth: false)
        let fromPoint = v.sections
        #expect(fromPoint.count == 2)
        #expect(fromPoint[0].smooth && !fromPoint[1].smooth)
        #expect(abs((fromPoint[0].percentPerMinute ?? 0) - 0.25) < 0.005, "\(String(describing: fromPoint[0].percentPerMinute))")
        #expect(abs((fromPoint[1].percentPerMinute ?? 0) - 1.0 / 6) < 0.005, "\(String(describing: fromPoint[1].percentPerMinute))")
        // measured between the steps: 4 … 20 min and 6 … 30 min respectively
        #expect(abs(fromPoint[0].measuredMinutes - 16) < 0.01 && abs(fromPoint[1].measuredMinutes - 24) < 0.01)
        #expect(abs((v.consumption(smooth: true)?.percentPerMinute ?? 0) - 0.25) < 0.005)
        #expect(abs((v.consumption(smooth: false)?.minutes ?? 0) - 24) < 0.01)
    }

    @Test("On power, too short or only one step: no number; a gap separates sections")
    func noNumber() {
        var v = PowerHistory()
        // on power: the battery rises, no consumption
        _ = Self.fill(&v, fromPoint: 0, minutes: 20, battery: 0.50, levelStepMin: nil, network: true, smooth: true)
        // off power, but only 4 min between two steps (under 5 min)
        _ = Self.fill(&v, fromPoint: 21, minutes: 7, battery: 0.50, levelStepMin: 2.5, smooth: true)
        // pause of 10 min, then a single step
        _ = Self.fill(&v, fromPoint: 40, minutes: 9, battery: 0.47, levelStepMin: 5, smooth: true)
        let fromPoint = v.sections
        #expect(fromPoint.count == 3)
        #expect(fromPoint.allSatisfy { $0.percentPerMinute == nil })
        #expect(fromPoint[0].onPower == true)
        #expect(v.consumption(smooth: true) == nil)
    }

    @Test("Samples: at most every 30 s, a change immediately; thermal state over time")
    func probesAndThermal() {
        var v = PowerHistory()
        func p(_ s: Double, _ thermal: String = "nominal", smooth: Bool = true, battery: Double = 0.7) -> PowerSample {
            PowerSample(time: Self.t0.addingTimeInterval(s), battery: battery, onPower: false, thermal: thermal, smooth: smooth)
        }
        v.remember(p(0)); v.remember(p(5)); v.remember(p(10))
        #expect(v.samples.count == 1)
        v.remember(p(30))
        #expect(v.samples.count == 2)
        v.remember(p(35, "fair"))                 // thermal state changes: immediately
        v.remember(p(40, "fair", smooth: false))   // smoothing idles: immediately
        v.remember(p(45, "fair", smooth: false, battery: 0.69))   // battery step: immediately
        #expect(v.samples.count == 5)
        var w = PowerHistory()
        _ = Self.fill(&w, fromPoint: 0, minutes: 30, battery: 0.9, levelStepMin: 5, smooth: true) { $0 < 12 ? "nominal" : $0 < 25 ? "fair" : "serious" }
        #expect(w.thermalChanges.map(\.thermal) == ["nominal", "fair", "serious"])
        let m = w.thermalMinutes(smooth: true)
        #expect(abs((m["nominal"] ?? 0) - 12) < 0.6 && abs((m["fair"] ?? 0) - 13) < 0.6 && abs((m["serious"] ?? 0) - 5) < 0.6, "\(m)")
        #expect(w.thermalMinutes(smooth: false).isEmpty)
    }

    @Test("Learned consumption: mean weighted by minutes, valid only with 15 min per state and when smoothing costs more")
    func learned() {
        let now = Self.t0
        var v = PowerConsumption()
        #expect(!v.applies)
        v = v.with(measurement: (0.30, 10), smooth: true, now: now)
        v = v.with(measurement: (0.18, 20), smooth: false, now: now)
        #expect(!v.applies, "with smoothing only 10 min so far")
        v = v.with(measurement: (0.36, 10), smooth: true, now: now)
        #expect(abs((v.with?.percentPerMinute ?? 0) - 0.33) < 0.001 && v.with?.minutes == 20)
        #expect(v.applies)
        #expect(abs((v.more ?? 0) - 0.15) < 0.001)
        // no or nonsensical measurement changes nothing
        #expect(v.with(measurement: nil, smooth: true, now: now) == v)
        #expect(v.with(measurement: (0, 30), smooth: true, now: now) == v)
        // old data counts at most 120 min: a new hour still moves the number
        var old = PowerConsumption(with: .init(percentPerMinute: 0.30, minutes: 600, asOf: now))
        old = old.with(measurement: (0.48, 60), smooth: true, now: now)
        #expect(abs((old.with?.percentPerMinute ?? 0) - 0.36) < 0.001)
        // smoothing does not cost more (e.g. with smoothing measured at night in the dark, without during the day in bright light): no rule
        let equal = PowerConsumption(with: .init(percentPerMinute: 0.2, minutes: 60, asOf: now), without: .init(percentPerMinute: 0.25, minutes: 60, asOf: now))
        #expect(!equal.applies)
    }

    @Test("Range instead of threshold: idle when the battery with smoothing does not last until the end")
    func rangeAvailable() {
        let now = Self.t0
        let v = PowerConsumption(with: .init(percentPerMinute: 0.4, minutes: 60, asOf: now), without: .init(percentPerMinute: 0.2, minutes: 60, asOf: now))
        // 50 %: down to 20 % with smoothing 75 min, then down to 5 % without 75 min
        #expect(BatteryRange.minutesWithSmoothing(battery: 0.5, consumption: v) == 150)
        #expect(BatteryRange.minutesWithoutSmoothing(battery: 0.5, consumption: v) == 225)
        func g(_ battery: Double?, rest: Double, network: Bool? = false, isIdle: Bool = false, _ w: PowerConsumption? = v) -> String? {
            BatteryRange.reason(battery: battery, onPower: network, consumption: w, remainingMinutes: rest, isIdle: isIdle)
        }
        // 120 min remaining (with margin 132): enough
        #expect(g(0.5, rest: 120) == nil)
        // 140 min remaining (154): not enough
        #expect(g(0.5, rest: 140)?.contains("does not last until the end with smoothing") == true)
        // at the limit: 135 min (148.5) is enough; if it already idles, it needs 3 min of headroom
        #expect(g(0.5, rest: 135) == nil)
        #expect(g(0.5, rest: 135, isIdle: true) != nil)
        #expect(g(0.5, rest: 130, isIdle: true) == nil)
        // full battery and an ordinary movie: never
        #expect(g(1.0, rest: 180) == nil)
        // on power, without battery level, without measurement, almost at the end: no rule
        #expect(g(0.5, rest: 140, network: true) == nil)
        #expect(g(0.5, rest: 140, network: nil) == nil)
        #expect(g(nil, rest: 140) == nil)
        #expect(g(0.5, rest: 140, nil) == nil)
        #expect(g(0.5, rest: 140, PowerConsumption(with: v.with)) == nil)
        #expect(g(0.21, rest: 0.5) == nil)
        // over a run: while it idles, the battery drops more slowly than the remaining time; later it resumes and stays on
        var battery = 0.5, rest = 140.0, isIdle = false, change = 0
        while rest > 1, battery > 0.2 {
            let idleNow = g(battery, rest: rest, isIdle: isIdle) != nil
            if idleNow != isIdle { change += 1; isIdle = idleNow }
            battery -= (isIdle ? 0.2 : 0.4) / 100
            rest -= 1
        }
        #expect(change == 2, "idle once, resume once: \(change)")
        #expect(!isIdle && rest < 100)
    }
}
