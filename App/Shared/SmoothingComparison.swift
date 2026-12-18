import CineviaEngine
import Foundation

/// A/B comparison of smoothing for the visual check (task Engine 27, item 3; device test, visual check section).
/// Only in test mode (Debug, release test): Mac key G, iPad triple tap on the picture, Apple TV hold Play/Pause for 2 s,
/// control `toggle_smoothing`. Switches between interpolated frames and source frames without a restart (the display
/// stays as it is) and overlays state and numbers for 3 s. Texts deliberately not localized: a tool for
/// tests, not for customers.
@MainActor
enum SmoothingComparisonInput {
    static let overlayS = 3.0
    /// Apple TV: hold Play/Pause this long (shorter, from 0.8 s, toggles the diagnostics overlay as before)
    static let holdS = 2.0
    /// Set by the app at launch (engine and UI), for gestures outside SwiftUI (VideoEbene, tvOS)
    static var trigger: ((_ touchGesture: String) -> Void)?

    /// Switch and overlay; returns the overlaid text
    @discardableResult
    static func switchOver(_ engine: PlaybackEngine, _ o: AppUI, touchGesture: String) -> String {
        let v = engine.toggleSmoothingComparison()
        let t = text(v, problem: engine.smoothingProblem)
        o.showHint(t, duration: overlayS)
        LaunchArguments.log("SMOOTHING_COMPARISON \(touchGesture): \(t)")
        return t
    }

    static func number(_ x: Double, positions: Int = 1) -> String {
        x.formatted(.number.precision(.fractionLength(0...positions)).locale(Locale(identifier: "de_DE")))
    }

    /// "Interpolated frames OFF (comparison) · source 23,976/s" or
    /// "Interpolated frames ON · niedrigeLatenz · 1280x720 instead of 1920x1080 · 5,2 ms per pair · 59,94/s"
    static func text(_ v: PlaybackEngine.SmoothingComparison?, problem: String?) -> String {
        guard let v else { return "Smoothing not running" + (problem.map { " (\($0))" } ?? "") + ": nothing to compare" }
        var parts: [String] = []
        if v.off {
            parts.append("Interpolated frames OFF (comparison)")
            if let q = v.sourceFramesS { parts.append("source \(number(q, positions: 3))/s") }
        } else {
            parts.append("Interpolated frames ON")
            parts.append(v.mode)
            parts.append(v.workingSize ?? "full size")
            parts.append(v.processorMs > 0 ? "\(number(v.processorMs)) ms per pair" : "no call yet")
            if let a = v.outputFramesPerS { parts.append("\(number(a, positions: 2))/s") }
        }
        if v.isIdle { parts.append("idle" + (v.problem.map { ": \($0)" } ?? "")) }
        return parts.joined(separator: " · ")
    }
}
