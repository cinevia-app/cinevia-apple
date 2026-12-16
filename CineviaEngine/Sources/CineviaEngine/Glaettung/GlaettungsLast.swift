import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Last des Geraets fuer die Diagnose der Glaettung (zweiter Befund des Owners mit 68af257: unter Fremdlast, Unity-Build
/// mit 765 % CPU, Simulator, Emulator, zwei VMs, "zuckt und wackelt"; in der Diagnose soll stehen, warum).
/// System-CPU aus den Ticks aller Kerne (`host_statistics` HOST_CPU_LOAD_INFO), eigene CPU aus der Prozesszeit
/// (`getrusage`), Thermik aus `ProcessInfo.thermalState`, Stromsparmodus. Gemessen zwischen zwei Aufrufen von `messen`.
public struct GlaettungsLast: Sendable, Codable, Equatable {
    /// Auslastung aller Kerne zusammen (0 ... 100 %) und der App selbst (in % aller Kerne, also vergleichbar)
    public var systemProzent: Double
    public var eigeneProzent: Double
    /// Fremdlast = System minus eigene App
    public var fremdProzent: Double { max(0, systemProzent - eigeneProzent) }
    public var kerne: Int
    /// nominal, fair, serious, critical
    public var thermik: String
    public var stromsparen: Bool

    /// Grenzen fuer die Ursache: Fremdlast, wenn das System so ausgelastet ist und die App nur einen kleinen Teil davon
    /// ausmacht; im Befund war das System bei 100 % (0 % idle), die App bei 62 % eines Kerns (rund 4 % von 16 Kernen)
    public static let systemVoll = 85.0
    public static let fremdAnteil = 0.6

    /// Lesbare Ursache, wenn die Last eine ist (nil: Geraet ruhig, dann liegt es am Modus selbst)
    public var ursache: String? {
        var u: [String] = []
        if systemProzent >= Self.systemVoll, fremdProzent >= systemProzent * Self.fremdAnteil {
            u.append(String(format: "Fremdlast: System zu %.0f %% ausgelastet, davon andere Programme %.0f %%", systemProzent, fremdProzent))
        } else if systemProzent >= Self.systemVoll {
            u.append(String(format: "System zu %.0f %% ausgelastet (App %.0f %%)", systemProzent, eigeneProzent))
        }
        if thermik == "serious" || thermik == "critical" { u.append("Thermik \(thermik) (Geraet drosselt)") }
        if stromsparen { u.append("Stromsparmodus") }
        return u.isEmpty ? nil : u.joined(separator: "; ")
    }

    /// Ruhig genug fuer einen Wiederanlauf: keine Fremdlast-Ursache und Thermik hoechstens fair
    public var ruhig: Bool { ursache == nil }

    public init(systemProzent: Double, eigeneProzent: Double, kerne: Int, thermik: String = "nominal", stromsparen: Bool = false) {
        self.systemProzent = systemProzent; self.eigeneProzent = eigeneProzent; self.kerne = kerne
        self.thermik = thermik; self.stromsparen = stromsparen
    }

    /// Messer: merkt sich die Zaehler des letzten Aufrufs
    public struct Messer: Sendable {
        private var letzteTicks: (busy: UInt64, gesamt: UInt64)?
        private var letzteCPU: (zeit: Double, wand: Double)?
        public private(set) var letzte: GlaettungsLast?
        public init() {}

        /// Neue Messung seit dem letzten Aufruf (beim ersten Aufruf nil)
        public mutating func messen() -> GlaettungsLast? {
            let jetzt = ProcessInfo.processInfo.systemUptime
            let ticks = Self.cpuTicks()
            let cpu = Self.prozessZeit()
            defer { letzteTicks = ticks; letzteCPU = (cpu, jetzt) }
            guard let t = ticks, let lt = letzteTicks, let lc = letzteCPU, jetzt - lc.wand > 0.2, t.gesamt > lt.gesamt else { return letzte }
            let kerne = max(1, ProcessInfo.processInfo.activeProcessorCount)
            let system = Double(t.busy - lt.busy) / Double(t.gesamt - lt.gesamt) * 100
            let eigene = min(100, (cpu - lc.zeit) / (jetzt - lc.wand) / Double(kerne) * 100)
            let l = GlaettungsLast(systemProzent: (system * 10).rounded() / 10, eigeneProzent: (eigene * 10).rounded() / 10, kerne: kerne,
                                   thermik: Self.thermik(), stromsparen: Self.stromsparen())
            letzte = l
            return l
        }

        static func cpuTicks() -> (busy: UInt64, gesamt: UInt64)? {
            var info = host_cpu_load_info_data_t()
            var n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
            let r = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &n) }
            }
            guard r == KERN_SUCCESS else { return nil }
            let u = UInt64(info.cpu_ticks.0), s = UInt64(info.cpu_ticks.1), i = UInt64(info.cpu_ticks.2), ni = UInt64(info.cpu_ticks.3)
            return (u + s + ni, u + s + i + ni)
        }

        static func prozessZeit() -> Double {
            var r = rusage()
            getrusage(RUSAGE_SELF, &r)
            return Double(r.ru_utime.tv_sec) + Double(r.ru_utime.tv_usec) / 1e6 + Double(r.ru_stime.tv_sec) + Double(r.ru_stime.tv_usec) / 1e6
        }

        static func thermik() -> String {
            switch ProcessInfo.processInfo.thermalState {
            case .nominal: "nominal"
            case .fair: "fair"
            case .serious: "serious"
            case .critical: "critical"
            @unknown default: "?"
            }
        }

        static func stromsparen() -> Bool {
            #if os(iOS) || os(macOS)
            ProcessInfo.processInfo.isLowPowerModeEnabled
            #else
            false
            #endif
        }
    }
}
