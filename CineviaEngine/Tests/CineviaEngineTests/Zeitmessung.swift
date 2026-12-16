import Darwin
import Foundation

/// Messhilfen fuer Pruefungen, die gegen eine Zeit pruefen (Auftrag Engine 48, CI 34090: zweimal rot auf einem
/// ausgelasteten Runner, Last 22 bis 64). Wie die Server-Sitzung (`FuzzAnfragenTests.threadZeit`):
/// - Rechenzeit eines synchronen, einfaedigen Aufrufs: `threadZeit()` misst Arbeit, nicht das Warten auf einen Kern.
/// - Wo die Aussage die Uhr braucht (Prozessor-Aufrufe, Kaltstart nach einer Luecke, Umschalten unter dem Lock), wird
///   die Last mit ausgegeben; ob die Uhr eingegriffen hat, sagt die Statistik des Wandlers selbst.
enum Zeitmessung {
    /// Rechenzeit dieses Threads in Sekunden (`CLOCK_THREAD_CPUTIME_ID`)
    static func threadZeit() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }

    /// Wanduhr in Sekunden (monoton)
    static func uhr() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    /// Rechenzeit und Wanduhr eines Aufrufs auf diesem Thread, je in Mikrosekunden
    static func messen(_ f: () -> Void) -> (rechenUs: Double, uhrUs: Double) {
        let u0 = uhr(), r0 = threadZeit()
        f()
        return ((threadZeit() - r0) * 1e6, (uhr() - u0) * 1e6)
    }

    /// Last der letzten Minute (`getloadavg`) und Kerne
    static func last() -> (eineMinute: Double, kerne: Int) {
        var l = [0.0, 0.0, 0.0]
        let n = getloadavg(&l, 3)
        return (n > 0 ? l[0] : -1, ProcessInfo.processInfo.activeProcessorCount)
    }

    /// Ausgelastet: mehr lauffaehige Arbeit als Kerne (Last der letzten Minute) oder die Kerne waren in den letzten 20 s
    /// zu mindestens 90 % belegt (`LastBeobachter`). Die Minutenlast allein hinkt nach: die parallele Suite belegt alle
    /// Kerne binnen Sekunden, waehrend `getloadavg` noch 4 bis 5 bei 6 Kernen zeigte. Dann wartet ein Thread auf einen
    /// Kern, und Uhrzeiten sagen nichts ueber den Code
    static var ausgelastet: Bool {
        let l = last()
        return l.eineMinute >= Double(l.kerne) || LastBeobachter.geteilt.hoechste(letzte: 20) >= 0.9
    }

    /// Startet den Beobachter (am Anfang eines Tests, damit seine Dauer im Fenster liegt)
    static func beobachten() { _ = LastBeobachter.geteilt }

    /// Grenze fuer eine Pruefung, die die Uhr braucht (etwa "wartet nicht auf den haengenden Aufruf": ein Blockieren
    /// sieht nur die Uhr, nicht die Rechenzeit). Auf einem ausgelasteten Rechner die weitere Grenze; die muss jeweils
    /// unter der Dauer des kuenstlichen Haengers liegen, damit die Aussage bleibt
    static func grenze(_ normal: Double, unterLast: Double) -> Double { ausgelastet ? unterLast : normal }

    static var lastText: String {
        let l = last()
        return String(format: "Last %.1f bei %d Kernen, Kerne bis %.0f %% belegt%@", l.eineMinute, l.kerne,
                      LastBeobachter.geteilt.hoechste(letzte: 20) * 100, ausgelastet ? " (ausgelastet)" : "")
    }
}

/// Belegung aller Kerne (`HOST_CPU_LOAD_INFO`), alle 100 ms; `hoechste` ist die hoechste Belegung ueber je rund 0,5 s
/// im Fenster. Laeuft ab dem ersten Zugriff bis zum Ende des Testprozesses
final class LastBeobachter: @unchecked Sendable {
    static let geteilt = LastBeobachter()
    private let lock = NSLock()
    private var proben: [(t: Double, belegt: UInt64, gesamt: UInt64)] = []
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInteractive))

    private init() {
        aufnehmen()
        // Erste Probe ueber 200 ms, damit gleich ein Wert da ist
        usleep(200_000)
        aufnehmen()
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self] in self?.aufnehmen() }
        timer.resume()
    }

    static func ticks() -> (belegt: UInt64, gesamt: UInt64)? {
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

    private func aufnehmen() {
        guard let k = Self.ticks() else { return }
        let jetzt = Zeitmessung.uhr()
        lock.withLock {
            proben.append((jetzt, k.belegt, k.gesamt))
            proben.removeAll { jetzt - $0.t > 60 }
        }
    }

    /// Hoechste Belegung (0 bis 1) ueber je mindestens 0,5 s in den letzten `s` Sekunden
    func hoechste(letzte s: Double) -> Double {
        let jetzt = Zeitmessung.uhr()
        let p = lock.withLock { proben.filter { jetzt - $0.t <= s } }
        var best = 0.0
        var j = 0
        for i in p.indices {
            while j < i, p[i].t - p[j + 1].t >= 0.5 { j += 1 }
            guard i > j, p[i].t - p[j].t >= 0.15, p[i].gesamt > p[j].gesamt else { continue }
            best = max(best, Double(p[i].belegt - p[j].belegt) / Double(p[i].gesamt - p[j].gesamt))
        }
        return best
    }
}
