import CineviaProtocol
import QuartzCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// UI fluidity: stutters while scrolling the library, measured with a CADisplayLink on the main thread.
///
/// The link only runs while the library scrolls (`onScrollPhaseChange`, on tvOS also the scrolling triggered by
/// focus) and half a second after. Per tick: interval since the previous call against the link's tick duration.
/// - missed: ticks in which the main thread could not serve the link (interval / tick duration − 1, rounded)
/// - longest stutter: largest interval between two calls in ms
/// - stutter time (hitch time): sum of the delays (interval − tick duration) above 1.5 ticks, per second of scrolling in ms/s
///   (Apple's yardstick: below 5 ms/s good, from 10 ms/s noticeable)
/// What is measured is what holds up the main thread (layout, image decoding, data model); stutters that only the
/// render server has are not seen by the link. Values since app launch and for the last scroll gesture.
@Observable @MainActor final class Fluidity {
    static let shared = Fluidity()

    struct Values: Equatable {
        var seconds = 0.0
        var ticks = 0
        var missed = 0
        var longestMs = 0.0
        var stutterMs = 0.0
        var stutters = 0

        var missedPerSecond: Double { seconds > 0 ? Double(missed) / seconds : 0 }
        var stutterMsPerSecond: Double { seconds > 0 ? stutterMs / seconds : 0 }

        mutating func tick(_ distance: Double, _ duration: Double) {
            seconds += distance
            ticks += 1
            missed += max(0, Int((distance / duration).rounded()) - 1)
            longestMs = max(longestMs, distance * 1000)
            if distance > duration * 1.5 {
                stutters += 1
                stutterMs += (distance - duration) * 1000
            }
        }

        func json() -> JSONValue {
            func r(_ x: Double, _ n: Double = 10) -> JSONValue { .number((x * n).rounded() / n) }
            return ["seconds": r(seconds, 100), "ticks": .whole(ticks), "missed": .whole(missed),
                    "missed_per_second": r(missedPerSecond, 100), "longest_stutter_ms": r(longestMs),
                    "stutter": .whole(stutters), "stutter_time_ms_per_s": r(stutterMsPerSecond)]
        }
    }

    /// Since app launch (only time spent scrolling)
    private(set) var total = Values()
    /// The last (or current) scroll gesture
    private(set) var last = Values()
    private(set) var scrollGestures = 0
    private(set) var isScrolling = false
    /// Tick duration of the link (1/Hz), last seen
    private(set) var tickHz: Double?

    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var target: NSObject?
    @ObservationIgnored private var before: CFTimeInterval?
    @ObservationIgnored private var tail: Task<Void, Never>?
    /// Location of the stutters (finding 12): per stutter, what happened in the delayed tick. Events report focus,
    /// control, grid and posters with `event`; those of the last 3 s are kept (at most 64), also outside
    /// scrolling, because a focus change is what triggers the scrolling in the first place.
    struct Stutter: Equatable {
        var flow: Int
        /// Seconds since the start of the scroll gesture
        var t: Double
        var ms: Double
        var focus: String?
        var sinceFocusMs: Double?
        /// Events between the previous and this call of the link (the main thread was stuck there)
        var during: [String]
    }
    @ObservationIgnored private(set) var stutterList: [Stutter] = []
    @ObservationIgnored private var events: [(t: CFTimeInterval, text: String)] = []
    @ObservationIgnored private var focus: String?
    @ObservationIgnored private var focusTime: CFTimeInterval?
    @ObservationIgnored private var operationStart: CFTimeInterval = 0
    @ObservationIgnored private var previousCall: CFTimeInterval?
    /// How often the body of the grid was recomputed (since app launch)
    @ObservationIgnored private(set) var gridBodyCount = 0
    /// Events per kind since launch (focus, control, grid, poster …)
    @ObservationIgnored private(set) var eventCounters: [String: Int] = [:]

    /// An event for the location of stutters; `kind` is the first word (counted per kind)
    func event(_ kind: String, _ detail: String? = nil) {
        let now = CACurrentMediaTime()
        eventCounters[kind, default: 0] += 1
        events.append((now, detail.map { "\(kind) \($0)" } ?? kind))
        if events.count > 64 || (events.first.map { now - $0.t > 3 } ?? false) {
            events.removeAll { now - $0.t > 3 }
            if events.count > 64 { events.removeFirst(events.count - 64) }
        }
    }

    /// Focus of the library (for the location of stutters)
    func focusChanged(_ id: String) {
        focus = id
        focusTime = CACurrentMediaTime()
        event("focus", id)
    }

    /// Body of the grid recomputed (from `TileGrid.body`; changes nothing observed)
    func refreshGrid() {
        gridBodyCount += 1
        event("raster")
    }

    /// Do not touch observed values on every tick (otherwise SwiftUI recomputes the HUD 60 times per second)
    @ObservationIgnored private var running = Values()
    @ObservationIgnored private var runningTotal = Values()
    @ObservationIgnored private var lastPublished: CFTimeInterval = 0

    /// Scroll phase of the library: starts (true) or rests (false)
    func scroll(_ yes: Bool) {
        if yes {
            tail?.cancel()
            tail = nil
            if !isScrolling {
                isScrolling = true
                scrollGestures += 1
                running = Values()
                runningTotal = total
                operationStart = CACurrentMediaTime()
                event("scroll", "starts")
                start()
            }
        } else if isScrolling, tail == nil {
            event("scroll", "idle")
            // Measure a little longer: the last stutter often comes with snapping into place
            tail = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                self?.halt()
            }
        }
    }

    private func start() {
        guard link == nil else { return }
        let z = Tick { [weak self] l in self?.tick(l) }
        #if canImport(UIKit)
        let l = CADisplayLink(target: z, selector: #selector(Tick.fire(_:)))
        #else
        guard let l = NSScreen.main?.displayLink(target: z, selector: #selector(Tick.fire(_:))) else { return }
        #endif
        l.add(to: .main, forMode: .common)
        link = l
        target = z
        before = nil
        previousCall = nil
    }

    private func halt() {
        link?.invalidate()
        link = nil
        target = nil
        before = nil
        tail = nil
        isScrolling = false
        publish()
    }

    private func tick(_ l: CADisplayLink) {
        let t = l.timestamp
        let duration = l.targetTimestamp - l.timestamp
        let call = CACurrentMediaTime()
        defer { before = t; previousCall = call }
        guard let v = before, duration > 0.001 else { return }
        tickHz = 1 / duration
        let stuttersBefore = running.stutters
        running.tick(t - v, duration)
        runningTotal.tick(t - v, duration)
        if running.stutters > stuttersBefore {
            // What happened while the main thread could not serve the link (2 ms margin before)
            let from = (previousCall ?? v) - 0.002
            let during = events.filter { $0.t > from && $0.t <= call }.map {
                "\($0.text) (\(Int(((call - $0.t) * 1000).rounded())) ms before)"
            }
            stutterList.append(Stutter(flow: scrollGestures, t: t - operationStart, ms: (t - v) * 1000, focus: focus,
                                       sinceFocusMs: focusTime.map { (call - $0) * 1000 }, during: during))
            if stutterList.count > 60 { stutterList.removeFirst(stutterList.count - 60) }
        }
        if t - lastPublished >= 0.5 { publish(); lastPublished = t }
    }

    private func publish() {
        if last != running { last = running }
        if total != runningTotal { total = runningTotal }
    }

    /// For diagnose under "ui"
    func json() -> JSONValue {
        var o: [String: JSONValue] = ["scrolls": .whole(scrollGestures), "scrolling": .bool(isScrolling),
                                     "total": total.json(), "last": last.json(),
                                     "measurement": .text("CADisplayLink on the main thread while scrolling the library")]
        if let tickHz { o["clock_hz"] = .number((tickHz * 10).rounded() / 10) }
        func r(_ x: Double) -> JSONValue { .number((x * 10).rounded() / 10) }
        // Location of the stutters (last 60): scroll gesture, time within it, focus, distance to the focus change, events in the tick
        o["stutter_list"] = .list(stutterList.map { x in
            var e: [String: JSONValue] = ["operation": .whole(x.flow), "t_s": .number((x.t * 100).rounded() / 100), "ms": r(x.ms),
                                         "during": .list(x.during.map { .text($0) })]
            if let f = x.focus { e["focus"] = .text(f) }
            if let s = x.sinceFocusMs { e["since_focus_ms"] = r(s) }
            return .object(e)
        })
        o["raster_body"] = .whole(gridBodyCount)
        o["events"] = .object(eventCounters.mapValues { .whole($0) })
        return .object(o)
    }

    /// Line for the HUD; nil as long as there was never any scrolling
    func hudLine() -> String? {
        guard scrollGestures > 0 else { return nil }
        func k(_ x: Double, _ n: Int = 1) -> String { String(format: "%.\(n)f", x).replacingOccurrences(of: ".", with: ",") }
        let g = total, l = last
        return "Scrolling: \(k(g.missedPerSecond, 2)) missed/s, longest \(k(g.longestMs, 0)) ms, \(k(g.stutterMsPerSecond)) ms/s "
            + "(\(scrollGestures)×, \(k(g.seconds)) s) · last \(k(l.missedPerSecond, 2))/s, \(k(l.longestMs, 0)) ms"
    }

    /// Target for the display link (NSObject, holds the measurement only weakly)
    @MainActor private final class Tick: NSObject {
        let f: @MainActor (CADisplayLink) -> Void
        init(_ f: @escaping @MainActor (CADisplayLink) -> Void) { self.f = f }
        @objc func fire(_ l: CADisplayLink) { f(l) }
    }
}
