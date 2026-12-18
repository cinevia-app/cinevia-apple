import Darwin
import Foundation

/// Measurement helpers for checks against a time (task Engine 48, CI 34090: red twice on a busy runner, load 22 to
/// 64). Like the server session (`FuzzRequestsTests.threadTime`):
/// - CPU time of a synchronous, single-threaded call: `threadTime()` measures work, not waiting for a core.
/// - Where the statement needs the wall clock (processor calls, cold start after a gap, switching under the lock), the
///   load is printed as well; whether the clock interfered is told by the converter's own statistics.
enum Timing {
    /// CPU time of this thread in seconds (`CLOCK_THREAD_CPUTIME_ID`)
    static func threadTime() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }

    /// Wall clock in seconds (monotonic)
    static func clock() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    /// CPU time and wall clock of a call on this thread, each in microseconds
    static func measure(_ f: () -> Void) -> (computeUs: Double, clockUs: Double) {
        let u0 = clock(), r0 = threadTime()
        f()
        return ((threadTime() - r0) * 1e6, (clock() - u0) * 1e6)
    }

    /// Load of the last minute (`getloadavg`) and cores
    static func last() -> (oneMinute: Double, cores: Int) {
        var l = [0.0, 0.0, 0.0]
        let n = getloadavg(&l, 3)
        return (n > 0 ? l[0] : -1, ProcessInfo.processInfo.activeProcessorCount)
    }

    /// Busy: more runnable work than cores (load of the last minute) or the cores were at least 90 % occupied in the last
    /// 20 s (`LoadObserver`). The minute load alone lags behind: the parallel suite occupies all cores within seconds
    /// while `getloadavg` still showed 4 to 5 on 6 cores. Then a thread waits for a core, and wall-clock times say
    /// nothing about the code
    static var isBusy: Bool {
        let l = last()
        return l.oneMinute >= Double(l.cores) || LoadObserver.shared.highest(last: 20) >= 0.9
    }

    /// Starts the observer (at the beginning of a test so that its duration lies within the window)
    static func observe() { _ = LoadObserver.shared }

    /// Limit for a check that needs the wall clock (such as "does not wait for the hanging call": only the clock sees a
    /// block, not the CPU time). On a busy machine the wider limit; it must always stay below the duration of the
    /// artificial stall so that the statement holds
    static func limit(_ normal: Double, underLoad: Double) -> Double { isBusy ? underLoad : normal }

    static var loadText: String {
        let l = last()
        return String(format: "load %.1f on %d cores, cores up to %.0f %% busy%@", l.oneMinute, l.cores,
                      LoadObserver.shared.highest(last: 20) * 100, isBusy ? " (busy)" : "")
    }
}

/// Occupancy of all cores (`HOST_CPU_LOAD_INFO`), every 100 ms; `highest` is the highest occupancy over roughly 0.5 s
/// each within the window. Runs from the first access until the end of the test process
final class LoadObserver: @unchecked Sendable {
    static let shared = LoadObserver()
    private let lock = NSLock()
    private var samples: [(t: Double, used: UInt64, total: UInt64)] = []
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInteractive))

    private init() {
        record()
        // First sample over 200 ms so that a value is available right away
        usleep(200_000)
        record()
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self] in self?.record() }
        timer.resume()
    }

    static func ticks() -> (used: UInt64, total: UInt64)? {
        var info = host_cpu_load_info()
        var n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &n) }
        }
        guard r == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        let user = UInt64(t.0), system = UInt64(t.1), idle = UInt64(t.2), nice = UInt64(t.3)
        return (user + system + nice, user + system + idle + nice)
    }

    private func record() {
        guard let k = Self.ticks() else { return }
        let now = Timing.clock()
        lock.withLock {
            samples.append((now, k.used, k.total))
            samples.removeAll { now - $0.t > 60 }
        }
    }

    /// Highest occupancy (0 to 1) over at least 0.5 s each in the last `s` seconds
    func highest(last s: Double) -> Double {
        let now = Timing.clock()
        let p = lock.withLock { samples.filter { now - $0.t <= s } }
        var best = 0.0
        var j = 0
        for i in p.indices {
            while j < i, p[i].t - p[j + 1].t >= 0.5 { j += 1 }
            guard i > j, p[i].t - p[j].t >= 0.15, p[i].total > p[j].total else { continue }
            best = max(best, Double(p[i].used - p[j].used) / Double(p[i].total - p[j].total))
        }
        return best
    }
}
