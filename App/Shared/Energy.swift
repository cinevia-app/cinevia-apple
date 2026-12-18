import CineviaEngine
import CineviaProtocol
import Foundation

// Measuring and saving energy on the iPad (task Engine 26, item 4). During playback the engine records battery, power,
// thermals and whether smoothing is computing (`PowerHistory`); from that the consumption in percent per minute with and without
// smoothing. The app remembers it per device (`app.smoothing.verbrauch`) and gives it back to the engine: on battery
// smoothing rests if the battery would not last to the end of the movie with it (`BatteryRange`, decision in docs/offen.md
// 1d). Run AP of the device test reads the numbers from `diagnose` (`stream`, also under `smoothing_numbers.stream`).

extension SmoothingService {
    static let consumptionKey = "app.smoothing.consumption"

    /// Load the remembered consumption and give it to the engine; then learn every minute from the history of the current playback
    func connectConsumption(engine: PlaybackEngine, defaults: UserDefaults) {
        if let d = defaults.data(forKey: Self.consumptionKey), let v = try? JSONDecoder().decode(PowerConsumption.self, from: d) {
            baseConsumption = v
        }
        if let t = LaunchArguments.value("-power-consumption") { baseConsumption = Self.consumptionFrom(t) ?? baseConsumption }
        consumption = baseConsumption
        engine.powerConsumption = consumption
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                self?.learnConsumption(defaults: defaults)
            }
        }
    }

    /// For testing: `-stream-verbrauch with=0.4,without=0.2` (percent per minute, counts as measured for a long time)
    static func consumptionFrom(_ t: String) -> PowerConsumption? {
        var v = PowerConsumption()
        for part in t.split(separator: ",") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2, let x = Double(kv[1]), x > 0 else { continue }
            let r = PowerConsumption.Rate(percentPerMinute: x, minutes: 60, asOf: Date())
            if kv[0] == "with" { v.with = r } else if kv[0] == "without" { v.without = r }
        }
        return v.with == nil && v.without == nil ? nil : v
    }

    /// Combine the consumption of this app session (engine history) with the remembered one; remember it if something changed
    func learnConsumption(defaults: UserDefaults = .standard, now: Date = Date()) {
        guard let engine = consumptionEngine else { return }
        let run = engine.powerHistory
        let new = baseConsumption.with(measurement: run.consumption(smooth: true), smooth: true, now: now)
            .with(measurement: run.consumption(smooth: false), smooth: false, now: now)
        func numbers(_ v: PowerConsumption) -> [Double?] { [v.with?.percentPerMinute, v.with?.minutes, v.without?.percentPerMinute, v.without?.minutes] }
        guard numbers(new) != numbers(consumption) else { return }
        consumption = new
        engine.powerConsumption = new
        if let d = try? JSONEncoder().encode(new) { defaults.set(d, forKey: Self.consumptionKey) }
        LaunchArguments.log(String(format: "STROM consumption learned: with %@ %%/min (%.0f min), without %@ %%/min (%.0f min), valid %@",
                                  new.with.map { String(format: "%.3f", $0.percentPerMinute) } ?? "-", new.with?.minutes ?? 0,
                                  new.without.map { String(format: "%.3f", $0.percentPerMinute) } ?? "-", new.without?.minutes ?? 0,
                                  new.applies ? "yes" : "no"))
    }
}

@MainActor
enum Energy {
    private static func r(_ x: Double, _ positions: Double = 1000) -> JSONValue { .number((x * positions).rounded() / positions) }

    private static func rate(_ x: PowerConsumption.Rate?) -> JSONValue {
        guard let x else { return .null }
        return ["percent_per_minute": r(x.percentPerMinute), "minutes": r(x.minutes, 10), "by": .text(ConnectionWatchdog.iso(x.asOf))]
    }

    /// For `diagnose` (`power`): current state, learned consumption, range, segments, thermals, history
    static func json(_ engine: PlaybackEngine, service: SmoothingService) -> JSONValue {
        let now = SmoothingPower.now()
        let run = engine.powerHistory
        let v = service.consumption
        let beginning = run.samples.first?.time ?? Date()
        func t(_ d: Date) -> JSONValue { .number(d.timeIntervalSince(beginning).rounded()) }
        func percent(_ a: Double?) -> JSONValue { a.map { .whole(Int(($0 * 100).rounded())) } ?? .null }
        var o: [String: JSONValue] = [
            "now": ["battery_percent": percent(now.battery), "at_network": now.onPower.map(JSONValue.bool) ?? .null,
                      "power_saving": .bool(now.lowPowerMode), "thermal": .text(SmoothingPowerSaving.currentThermal())],
            // Learned on this device (remembered across app launches); valid from 15 min per state and if smoothing costs more
            "consumption": ["with": rate(v.with), "without": rate(v.without), "more_percent_per_minute": v.more.map { r($0) } ?? .null,
                          "valid": .bool(v.applies), "min_minutes": .number(PowerConsumption.minimumMinutes)],
            "samples": .whole(run.samples.count),
        ]
        // This app session alone (run AP: two segments, with and without smoothing)
        func measured(_ smooth: Bool) -> JSONValue {
            guard let m = run.consumption(smooth: smooth) else { return .null }
            return ["percent_per_minute": r(m.percentPerMinute), "minutes": r(m.minutes, 10)]
        }
        o["run"] = ["with": measured(true), "without": measured(false)]
        // Range: what the battery still lasts now, and whether smoothing rests because of it
        var rangeInfo: [String: JSONValue] = ["idle": .bool(engine.smoothingRangeIdle), "reserve_percent": .number(BatteryRange.reserve * 100)]
        if let a = now.battery {
            rangeInfo["with_smoothing_min"] = BatteryRange.minutesWithSmoothing(battery: a, consumption: v).map { r($0, 1) } ?? .null
            rangeInfo["without_smoothing_min"] = BatteryRange.minutesWithoutSmoothing(battery: a, consumption: v).map { r($0, 1) } ?? .null
        }
        if engine.duration > 0 { rangeInfo["rest_min"] = r(max(0, engine.duration - engine.currentTime) / 60, 10) }
        o["reach"] = .object(rangeInfo)
        o["sections"] = .list(run.sections.map { a in
            ["start_s": t(a.beginning), "minutes": r(a.minutes, 10), "smooth": .bool(a.smooth), "at_network": a.onPower.map(JSONValue.bool) ?? .null,
             "battery_from": percent(a.batteryFrom), "battery_until": percent(a.batteryTo),
             "percent_per_minute": a.percentPerMinute.map { r($0) } ?? .null, "measure_minutes": r(a.measuredMinutes, 10)]
        })
        o["thermal"] = ["switch": .list(run.thermalChanges.map { ["t_s": t($0.time), "thermal": .text($0.thermal), "smooth": .bool($0.smooth)] }),
                        "minutes_with": .object(run.thermalMinutes(smooth: true).mapValues { r($0, 10) }),
                        "minutes_without": .object(run.thermalMinutes(smooth: false).mapValues { r($0, 10) })]
        // The last 120 samples (one hour at 30 s intervals)
        o["history"] = .list(run.samples.suffix(120).map { p in
            ["t_s": t(p.time), "battery_percent": percent(p.battery), "at_network": p.onPower.map(JSONValue.bool) ?? .null,
             "thermal": .text(p.thermal), "smooth": .bool(p.smooth)]
        })
        return .object(o)
    }
}
