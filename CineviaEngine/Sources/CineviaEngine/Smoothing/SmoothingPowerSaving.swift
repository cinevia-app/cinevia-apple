import Foundation

/// Resting without fallback (task Engine 24, item 2): reasons for which the running converter rests without the
/// safety net counting a fallback, and from which it starts again without a restart as soon as all are gone.
///
/// - **Display:** window occluded, screen off or app in the background (Mac: `occlusionState`, display asleep;
///   iPad/iPhone: scene not active; Apple TV: app in the background). Nobody sees the interpolated frames, the renderer
///   drops them anyway (finding 556e014-4: 5-8 per second); the processor would only cost power and heat.
/// - **Thermals:** `ProcessInfo.thermalState` serious or critical -> resting, nominal or fair -> restart. The
///   system throttles itself from serious on; the processor (GPU/ANE, 25-30 ms per 41.7 ms) is then the largest item
///   the app can give up. No oscillation: there is no step between fair and serious, and the system itself changes
///   the state only sluggishly.
/// - **Power:** as before `SmoothingPower` (iPhone/iPad).
///
/// The resting itself is the converter's (`FrameRateConverter.idle`): source frames at their time, no processor call,
/// the display rate stays (no HDMI switch).
public struct SmoothingPowerSaving: Sendable, Equatable, Codable {
    /// Display reason ("window occluded", "app in the background" ...), nil: visible or unknown
    public var display: String?
    /// nominal, fair, serious, critical
    public var thermal: String
    /// Reason from `SmoothingPower.reason`, nil: power plays no role
    public var stream: String?

    public init(display: String? = nil, thermal: String = "nominal", stream: String? = nil) {
        self.display = display; self.thermal = thermal; self.stream = stream
    }

    /// Thermal state from which the converter rests
    public static func isThermalTooHot(_ t: String) -> Bool { t == "serious" || t == "critical" }

    /// All reasons now, in fixed order (display, thermals, power); empty: nothing holds smoothing
    public var reasons: [String] {
        var g: [String] = []
        if let a = display { g.append(a) }
        if Self.isThermalTooHot(thermal) { g.append("thermals \(thermal)") }
        if let s = stream { g.append(s) }
        return g
    }

    /// One sentence for problem, HUD and log, nil: no reason
    public var reason: String? { reasons.isEmpty ? nil : reasons.joined(separator: ", ") }

    /// What the engine does (testable without a device). `isIdle`: converter already rests for one of these reasons;
    /// `converter`: smoothing is running (or resting); `offDueToPower`: the choice for this file was "aus" due to power
    /// (only choose again once no reason remains, otherwise the new converter would rest immediately)
    public func step(isIdle: Bool, converter: Bool, offDueToPower: Bool) -> SmoothingPower.Step {
        SmoothingPower.step(reason: reason, isIdle: isIdle, converter: converter, offDueToPower: offDueToPower)
    }

    /// For testing: `SMOOTHING_THERMAL` (nominal, fair, serious, critical) instead of the device
    public static func currentThermal() -> String {
        if let t = ProcessInfo.processInfo.environment["SMOOTHING_THERMAL"], !t.isEmpty { return t }
        return SmoothingLoad.Meter.thermal()
    }
}
