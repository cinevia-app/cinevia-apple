import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Device load for smoothing diagnostics (Owner's second finding with 68af257: under foreign load, Unity build
/// at 765 % CPU, Simulator, emulator, two VMs, "twitches and wobbles"; the diagnostics should say why).
/// System CPU from the ticks of all cores (`host_statistics` HOST_CPU_LOAD_INFO), own CPU from the process time
/// (`getrusage`), thermals from `ProcessInfo.thermalState`, Low Power Mode. Measured between two calls of `measure`.
public struct SmoothingLoad: Sendable, Codable, Equatable {
    /// Utilization of all cores together (0 ... 100 %) and of the app itself (in % of all cores, so comparable)
    public var systemPercent: Double
    public var ownPercent: Double
    /// Foreign load = system minus own app
    public var foreignPercent: Double { max(0, systemPercent - ownPercent) }
    public var cores: Int
    /// nominal, fair, serious, critical
    public var thermal: String
    public var lowPowerMode: Bool

    /// Limits for the cause: foreign load if the system is this busy and the app accounts for only a small part of it;
    /// in the finding the system was at 100 % (0 % idle), the app at 62 % of one core (about 4 % of 16 cores)
    public static let systemSaturated = 85.0
    public static let foreignShare = 0.6

    /// Readable cause if the load is one (nil: device calm, then the mode itself is the cause)
    public var cause: String? {
        var u: [String] = []
        if systemPercent >= Self.systemSaturated, foreignPercent >= systemPercent * Self.foreignShare {
            u.append(String(format: "foreign load: system %.0f %% busy, of that other programs %.0f %%", systemPercent, foreignPercent))
        } else if systemPercent >= Self.systemSaturated {
            u.append(String(format: "system %.0f %% busy (app %.0f %%)", systemPercent, ownPercent))
        }
        if thermal == "serious" || thermal == "critical" { u.append("thermals \(thermal) (device throttling)") }
        if lowPowerMode { u.append("Low Power Mode") }
        return u.isEmpty ? nil : u.joined(separator: "; ")
    }

    /// Calm enough for a restart: no foreign-load cause and thermals at most fair
    public var quiet: Bool { cause == nil }

    public init(systemPercent: Double, ownPercent: Double, cores: Int, thermal: String = "nominal", lowPowerMode: Bool = false) {
        self.systemPercent = systemPercent; self.ownPercent = ownPercent; self.cores = cores
        self.thermal = thermal; self.lowPowerMode = lowPowerMode
    }

    /// Meter: remembers the counters of the last call
    public struct Meter: Sendable {
        private var lastTicks: (busy: UInt64, total: UInt64)?
        private var lastCPU: (time: Double, wall: Double)?
        public private(set) var last: SmoothingLoad?
        public init() {}

        /// New measurement since the last call (nil on the first call)
        public mutating func measure() -> SmoothingLoad? {
            let now = ProcessInfo.processInfo.systemUptime
            let ticks = Self.cpuTicks()
            let cpu = Self.processTime()
            defer { lastTicks = ticks; lastCPU = (cpu, now) }
            guard let t = ticks, let lt = lastTicks, let lc = lastCPU, now - lc.wall > 0.2, t.total > lt.total else { return last }
            let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
            let system = Double(t.busy - lt.busy) / Double(t.total - lt.total) * 100
            let own = min(100, (cpu - lc.time) / (now - lc.wall) / Double(cores) * 100)
            let l = SmoothingLoad(systemPercent: (system * 10).rounded() / 10, ownPercent: (own * 10).rounded() / 10, cores: cores,
                                   thermal: Self.thermal(), lowPowerMode: Self.lowPowerMode())
            last = l
            return l
        }

        static func cpuTicks() -> (busy: UInt64, total: UInt64)? {
            var info = host_cpu_load_info_data_t()
            var n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
            let r = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &n) }
            }
            guard r == KERN_SUCCESS else { return nil }
            let u = UInt64(info.cpu_ticks.0), s = UInt64(info.cpu_ticks.1), i = UInt64(info.cpu_ticks.2), ni = UInt64(info.cpu_ticks.3)
            return (u + s + ni, u + s + i + ni)
        }

        static func processTime() -> Double {
            var r = rusage()
            getrusage(RUSAGE_SELF, &r)
            return Double(r.ru_utime.tv_sec) + Double(r.ru_utime.tv_usec) / 1e6 + Double(r.ru_stime.tv_sec) + Double(r.ru_stime.tv_usec) / 1e6
        }

        static func thermal() -> String {
            switch ProcessInfo.processInfo.thermalState {
            case .nominal: "nominal"
            case .fair: "fair"
            case .serious: "serious"
            case .critical: "critical"
            @unknown default: "?"
            }
        }

        static func lowPowerMode() -> Bool {
            #if os(iOS) || os(macOS)
            ProcessInfo.processInfo.isLowPowerModeEnabled
            #else
            false
            #endif
        }
    }
}
