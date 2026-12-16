import Foundation

/// Zaehlt laufende (auch eingereihte) Prozessor-Aufrufe eines Wandlers, unabhaengig vom Wandler selbst: der Abbau nach
/// `invalidate` (und aus `deinit`) wartet darauf, ohne einen Thread zu blockieren und ohne den Wandler festzuhalten
/// (docs/engine-nebenlaeufigkeit.md, V2). Eigener Lock, ruft nie etwas unter ihm.
final class AufrufZaehler: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    private var beiNull: [@Sendable () -> Void] = []

    var anzahl: Int { lock.withLock { n } }

    func beginn() { lock.withLock { n += 1 } }

    func ende() {
        let tun = lock.withLock { () -> [@Sendable () -> Void] in
            n = max(0, n - 1)
            guard n == 0 else { return [] }
            defer { beiNull = [] }
            return beiNull
        }
        for t in tun { t() }
    }

    /// `tun` genau einmal: sobald kein Aufruf mehr laeuft, spaetestens nach `fristS` Sekunden
    func wennFrei(fristS: Double, _ tun: @escaping @Sendable () -> Void) {
        let einmal = Einmal(tun)
        let sofort = lock.withLock { () -> Bool in
            if n == 0 { return true }
            beiNull.append { einmal.ausfuehren() }
            return false
        }
        if sofort { einmal.ausfuehren(); return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + fristS) { einmal.ausfuehren() }
    }

    private final class Einmal: @unchecked Sendable {
        private let lock = NSLock()
        private var tun: (@Sendable () -> Void)?
        init(_ t: @escaping @Sendable () -> Void) { tun = t }
        func ausfuehren() {
            guard let t = lock.withLock({ () -> (@Sendable () -> Void)? in defer { tun = nil }; return tun }) else { return }
            t()
        }
    }
}
