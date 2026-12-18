import Foundation

/// Measuring energy (task Engine 26, item 4): during playback the engine records battery level, power, thermals and
/// whether the converter is computing every 30 s. From that: consumption in percent per minute with and without
/// smoothing (only when unplugged) and the thermals over time. Run AP of the device test guide reads the numbers from
/// `get_smoothing` (power).
public struct PowerSample: Sendable, Equatable, Codable {
    public var time: Date
    /// 0 … 1, nil: unknown (Simulator, Mac without battery, Apple TV)
    public var battery: Double?
    public var onPower: Bool?
    /// nominal, fair, serious, critical
    public var thermal: String
    /// The converter computes interpolated frames (not: off, not: resting)
    public var smooth: Bool

    public init(time: Date, battery: Double?, onPower: Bool?, thermal: String, smooth: Bool) {
        self.time = time; self.battery = battery; self.onPower = onPower; self.thermal = thermal; self.smooth = smooth
    }
}

public struct PowerHistory: Sendable, Equatable {
    /// Interval between samples; a change (smoothing, power, thermals, battery step) is recorded immediately
    public static let distance = 30.0
    /// At most this many samples (at 30 s about 6 hours of playback)
    public static let limit = 720
    /// A gap longer than this (pause, app in the background, another file) separates sections
    public static let gap = 120.0
    /// A section only counts if this much time lies between the first and the last battery step
    public static let minimumMeasurement = 300.0

    public private(set) var samples: [PowerSample] = []

    public init() {}

    /// Records a sample when `distance` has passed or something has changed
    public mutating func remember(_ p: PowerSample) {
        if let l = samples.last {
            let equal = l.battery == p.battery && l.onPower == p.onPower && l.thermal == p.thermal && l.smooth == p.smooth
            if equal, p.time.timeIntervalSince(l.time) < Self.distance { return }
        }
        samples.append(p)
        if samples.count > Self.limit { samples.removeFirst(samples.count - Self.limit) }
    }

    /// Continuous playback in the same situation (smoothing, power)
    public struct Segment: Sendable, Equatable {
        public var beginning: Date
        public var end: Date
        public var smooth: Bool
        public var onPower: Bool?
        public var batteryFrom: Double?
        public var batteryTo: Double?
        /// Consumption between the first and the last battery step (percent per minute); nil: plugged in, too short or
        /// not
        /// two steps
        public var percentPerMinute: Double?
        /// Duration between the first and the last step in minutes (0 without measurement)
        public var measuredMinutes: Double
        public var minutes: Double { end.timeIntervalSince(beginning) / 60 }
    }

    public var sections: [Segment] {
        var r: [Segment] = []
        var start = 0
        func closeHandle(_ to: Int) {
            guard to > start else { return }
            let part = Array(samples[start..<to])
            var a = Segment(beginning: part[0].time, end: part[part.count - 1].time, smooth: part[0].smooth, onPower: part[0].onPower,
                              batteryFrom: part[0].battery, batteryTo: part[part.count - 1].battery, percentPerMinute: nil, measuredMinutes: 0)
            // The battery level comes in steps (1 %): measure from the first to the last step, otherwise the partial
            // remainder of the first step would count too
            if part[0].onPower == false {
                var levels: [(Date, Double)] = []
                for i in 1..<part.count {
                    if let v = part[i - 1].battery, let n = part[i].battery, n != v { levels.append((part[i].time, n)) }
                }
                if let first = levels.first, let last = levels.last {
                    let duration = last.0.timeIntervalSince(first.0)
                    let caseItem = first.1 - last.1
                    if duration >= Self.minimumMeasurement, caseItem > 0 {
                        a.percentPerMinute = caseItem * 100 / (duration / 60)
                        a.measuredMinutes = duration / 60
                    }
                }
            }
            r.append(a)
        }
        for i in samples.indices.dropFirst() {
            let v = samples[i - 1], n = samples[i]
            if n.smooth != v.smooth || n.onPower != v.onPower || n.time.timeIntervalSince(v.time) > Self.gap {
                closeHandle(i)
                start = i
            }
        }
        closeHandle(samples.count)
        return r
    }

    /// Consumption over all measured sections of this situation: (percent per minute, measured minutes)
    public func consumption(smooth: Bool) -> (percentPerMinute: Double, minutes: Double)? {
        let a = sections.filter { $0.smooth == smooth && $0.percentPerMinute != nil }
        let minutes = a.reduce(0) { $0 + $1.measuredMinutes }
        guard minutes > 0 else { return nil }
        let caseItem = a.reduce(0) { $0 + ($1.percentPerMinute ?? 0) * $1.measuredMinutes }
        return (caseItem / minutes, minutes)
    }

    /// Thermals over time: every change
    public struct ThermalChange: Sendable, Equatable {
        public var time: Date
        public var thermal: String
        public var smooth: Bool
    }

    public var thermalChanges: [ThermalChange] {
        var r: [ThermalChange] = []
        for p in samples where r.last?.thermal != p.thermal { r.append(.init(time: p.time, thermal: p.thermal, smooth: p.smooth)) }
        return r
    }

    /// Minutes per thermal state, split by with and without smoothing (gaps do not count)
    public func thermalMinutes(smooth: Bool) -> [String: Double] {
        var r: [String: Double] = [:]
        for i in samples.indices.dropFirst() {
            let v = samples[i - 1], d = samples[i].time.timeIntervalSince(v.time)
            if v.smooth == smooth, d <= Self.gap { r[v.thermal, default: 0] += d / 60 }
        }
        return r
    }
}

/// What playback costs in battery on this device, learned from the histories (the app stores it per device)
public struct PowerConsumption: Sendable, Equatable, Codable {
    public struct Rate: Sendable, Equatable, Codable {
        public var percentPerMinute: Double
        /// Measured minutes the number is based on
        public var minutes: Double
        public var asOf: Date

        public init(percentPerMinute: Double, minutes: Double, asOf: Date) {
            self.percentPerMinute = percentPerMinute; self.minutes = minutes; self.asOf = asOf
        }
    }

    public var with: Rate?
    public var without: Rate?

    public init(with: Rate? = nil, without: Rate? = nil) { self.with = with; self.without = without }

    /// The number only applies from this many measured minutes per situation (two to three battery steps are still
    /// chance)
    public static let minimumMinutes = 15.0
    /// Older measurements count for at most this many minutes (brightness and content change; new data should get
    /// through)
    public static let memorySpan = 120.0

    /// Both situations measured and smoothing costs more: then the range can be computed
    public var applies: Bool {
        guard let m = with, let o = without, m.minutes >= Self.minimumMinutes, o.minutes >= Self.minimumMinutes else { return false }
        return o.percentPerMinute > 0 && m.percentPerMinute > o.percentPerMinute
    }

    /// Extra consumption of smoothing in percent per minute (nil without both measurements)
    public var more: Double? {
        guard let m = with, let o = without else { return nil }
        return m.percentPerMinute - o.percentPerMinute
    }

    /// Adds a new measurement: mean weighted by minutes, the old one at most with `memorySpan`
    public func with(measurement: (percentPerMinute: Double, minutes: Double)?, smooth: Bool, now: Date) -> PowerConsumption {
        guard let n = measurement, n.minutes > 0, n.percentPerMinute > 0 else { return self }
        var r = self
        let old = smooth ? with : without
        let weight = min(old?.minutes ?? 0, Self.memorySpan)
        let sum = weight + n.minutes
        let rate = ((old?.percentPerMinute ?? 0) * weight + n.percentPerMinute * n.minutes) / sum
        let new = Rate(percentPerMinute: rate, minutes: sum, asOf: now)
        if smooth { r.with = new } else { r.without = new }
        return r
    }
}

/// Range instead of threshold (task Engine 26, item 4, decision in docs/offen.md 1d): when unplugged, smoothing does not
/// rest from a fixed battery level but when the battery does not last until the end of the movie with smoothing.
/// Computed
/// with the consumption measured on this device; without a measurement only the old rule applies (below 20 %, Low Power
/// Mode).
public enum BatteryRange {
    /// This much should be left at the end of the movie
    public static let reserve = 0.05
    /// Safety factor on the remaining duration (seeking, credits, measurement error)
    public static let surcharge = 1.1
    /// After resting, only start again when there are this many minutes of headroom (no oscillation at the limit)
    public static let marginMinutes = 3.0

    /// Minutes the battery still lasts with smoothing: with it down to the 20 % limit, after that (where it rests
    /// anyway)
    /// without it, down to the reserve
    public static func minutesWithSmoothing(battery: Double, consumption v: PowerConsumption) -> Double? {
        guard let m = v.with?.percentPerMinute, let o = v.without?.percentPerMinute, m > 0, o > 0 else { return nil }
        let limit = SmoothingPower.batteryLimit
        let up = max(0, battery - limit) * 100 / m
        let down = max(0, min(battery, limit) - reserve) * 100 / o
        return up + down
    }

    public static func minutesWithoutSmoothing(battery: Double, consumption v: PowerConsumption) -> Double? {
        guard let o = v.without?.percentPerMinute, o > 0 else { return nil }
        return max(0, battery - reserve) * 100 / o
    }

    /// Reason to let smoothing rest, nil: the battery lasts (or it cannot be computed). `isIdle`: it already rests for
    /// this reason (then only start again with `marginMinutes` of headroom).
    public static func reason(battery: Double?, onPower: Bool?, consumption: PowerConsumption?, remainingMinutes: Double, isIdle: Bool) -> String? {
        guard let battery, battery >= 0, onPower == false, let v = consumption, v.applies, remainingMinutes > 1,
              let lastsMinutes = minutesWithSmoothing(battery: battery, consumption: v) else { return nil }
        let needed = remainingMinutes * surcharge + (isIdle ? marginMinutes : 0)
        guard lastsMinutes < needed else { return nil }
        return String(format: "battery %.0f %% does not last until the end with smoothing (%.0f min left, battery for %.0f min)",
                      battery * 100, remainingMinutes, lastsMinutes)
    }
}
