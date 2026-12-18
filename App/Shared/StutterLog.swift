import CineviaEngine
import CineviaProtocol
import Foundation
import QuartzCore

/// Stutter log (run AL, finding 10.11.2026 on the MacBook Pro: a dropout of 130 to 640 ms about every 15 s):
/// what happened in the last minute, with timestamps, so a dropout can be attributed to a cause.
///
/// - `mainThread`: main thread blocked (a watchdog on its own queue posts a marker to the main thread every 20 ms;
///   if it runs more than 50 ms late, that is an entry with the delay)
/// - `discarded`: the renderer dropped frames (counter from AVVideoPerformanceMetrics, every 0.5 s in the HUD), with
///   the queue in front of the renderer at that moment (empty: the data did not arrive in time)
/// - `network`: a reader waited at least 20 ms for data from the source (IOMeter)
/// - `work`: periodic work of the app (reporting progress, server load, restoration, diagnostics,
///   control), with duration on the main thread, as far as it runs there
///
/// Timestamps in seconds since system start (`CACurrentMediaTime`), plus `now` and per entry the playback
/// position. Runs while the HUD measures (`HUDMeasurement`), i.e. in run AL with `cadence-check.py`.
///
/// To narrow things down on the device: launch argument `-stutter-without progress,server_load,restore,protocol,hud_pixel`
/// turns off the named work during playback (progress is then only reported on close).
final class StutterLog: @unchecked Sendable {
    static let shared = StutterLog()

    struct Entry: Sendable {
        var t: Double
        var kind: String
        var ms: Double?
        var position: Double?
        var detail: String?
    }

    private let lock = NSLock()
    private var items: [Entry] = []
    private var watchdog: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "app.stutter_watchdog", qos: .userInteractive)
    private var lastDropped: Int?
    private var stallEnd: CFTimeInterval = 0
    /// Playback position, kept up to date by the main thread (for entries from other threads)
    private var position: Double?

    /// Work turned off via launch argument
    static let disabled: Set<String> = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-stutter-without"), i + 1 < a.count else { return [] }
        return Set(a[i + 1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }()

    static func off(_ work: String) -> Bool { disabled.contains(work) }

    var running: Bool { lock.withLock { watchdog != nil } }

    func start() {
        lock.withLock {
            guard watchdog == nil else { return }
            items.removeAll()
            lastDropped = nil
            let w = DispatchSource.makeTimerSource(queue: queue)
            w.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(2))
            w.setEventHandler { [weak self] in
                let requestedAt = CACurrentMediaTime()
                DispatchQueue.main.async {
                    let dispatchedAt = CACurrentMediaTime()
                    let late = (dispatchedAt - requestedAt) * 1000
                    guard late > 50, let self else { return }
                    // Markers posted during the same stall do not count again
                    let new = self.lock.withLock { () -> Bool in
                        defer { self.stallEnd = max(self.stallEnd, dispatchedAt) }
                        return requestedAt >= self.stallEnd
                    }
                    if new { self.remember(Entry(t: requestedAt, kind: "main_thread", ms: (late * 10).rounded() / 10)) }
                }
            }
            w.resume()
            watchdog = w
        }
    }

    func end() {
        lock.withLock {
            watchdog?.cancel()
            watchdog = nil
        }
    }

    private func remember(_ e: Entry) {
        lock.withLock {
            var e = e
            if e.position == nil { e.position = position }
            items.append(e)
            let limit = CACurrentMediaTime() - 60
            if let i = items.firstIndex(where: { $0.t >= limit }), i > 0 { items.removeFirst(i) }
            if items.count > 600 { items.removeFirst(items.count - 600) }
        }
    }

    /// A periodic piece of work begins (duration unknown, such as a network query)
    func work(_ name: String, detail: String? = nil) {
        guard running else { return }
        remember(Entry(t: CACurrentMediaTime(), kind: "work", detail: detail.map { "\(name): \($0)" } ?? name))
    }

    /// A periodic piece of work on the calling thread, with duration
    @discardableResult
    func work<T>(_ name: String, _ f: () throws -> T) rethrows -> T {
        guard running else { return try f() }
        let a = CACurrentMediaTime()
        defer {
            let ms = (CACurrentMediaTime() - a) * 1000
            remember(Entry(t: a, kind: "work", ms: (ms * 10).rounded() / 10, detail: name + (Thread.isMainThread ? " (main thread)" : "")))
        }
        return try f()
    }

    /// From the HUD loop (every 0.5 s): counter of dropped frames since the measurement began, queue in front of the
    /// renderer and position
    func renderer(discarded: Int?, waitQueue: Int?, position p: Double) {
        lock.withLock { position = p }
        guard let v = discarded else { return }
        let before = lock.withLock { () -> Int? in
            let l = lastDropped
            lastDropped = v
            return l
        }
        if let before, v > before {
            remember(Entry(t: CACurrentMediaTime(), kind: "discarded", ms: nil, position: p,
                          detail: "\(v - before) frames, queue \(waitQueue.map(String.init) ?? "?")"))
        }
    }

    /// For `diagnose` under `stutter`
    func json() -> JSONValue {
        let now = CACurrentMediaTime()
        var list = lock.withLock { items }
        for w in IOMeter.shared.recentWaits(fromMs: 20) where w.at >= now - 60 {
            list.append(Entry(t: w.at, kind: "network", ms: (w.ms * 10).rounded() / 10))
        }
        list.sort { $0.t < $1.t }
        func number(_ x: Double) -> JSONValue { .number((x * 100).rounded() / 100) }
        let entriesJSON: [JSONValue] = list.map { e in
            var o: [String: JSONValue] = ["t": number(e.t), "forward_s": number(now - e.t), "kind": .text(e.kind)]
            if let ms = e.ms { o["ms"] = .number(ms) }
            if let p = e.position { o["position"] = number(p) }
            if let d = e.detail { o["detail"] = .text(d) }
            return .object(o)
        }
        let main = list.filter { $0.kind == "main_thread" }
        return .object([
            "running": .bool(running), "now": number(now),
            "disabled": .list(Self.disabled.sorted().map { .text($0) }),
            "main_thread_stall": .whole(main.count),
            "main_thread_max_ms": .number(main.compactMap(\.ms).max() ?? 0),
            "items": .list(entriesJSON),
        ])
    }
}
