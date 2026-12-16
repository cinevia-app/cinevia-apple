import CineviaEngine
import FilmhortProtokoll
import Foundation
import QuartzCore

/// Ruckel-Protokoll (Lauf AL, Befund 10.11.2026 am MacBook Pro: etwa alle 15 s ein Aussetzer von 130 bis 640 ms):
/// was in der letzten Minute geschah, mit Zeitpunkt, damit ein Aussetzer einer Ursache zugeordnet werden kann.
///
/// - `hauptthread`: Hauptthread blockiert (ein Waechter auf einer eigenen Warteschlange stellt alle 20 ms eine Marke
///   auf den Hauptthread; kommt sie mehr als 50 ms spaet dran, ist das ein Eintrag mit der Verspaetung)
/// - `verworfen`: der Renderer hat Bilder verworfen (Zaehler aus AVVideoPerformanceMetrics, alle 0,5 s im HUD), mit
///   der Warteschlange vor dem Renderer in dem Moment (leer: die Daten kamen nicht nach)
/// - `netz`: ein Leser hat mindestens 20 ms auf Daten der Quelle gewartet (IOMeter)
/// - `arbeiten`: regelmaessige Arbeiten der App (Fortschritt melden, Server-Last, Wiederherstellung, Diagnose,
///   Steuerung), mit Dauer auf dem Hauptthread, soweit sie dort laufen
///
/// Zeitpunkte in Sekunden seit dem Systemstart (`CACurrentMediaTime`), dazu `jetzt` und je Eintrag die Position der
/// Wiedergabe. Laeuft, solange das HUD misst (`HUDMessung`), also in Lauf AL mit `kadenz-pruefen.py`.
///
/// Zum Eingrenzen am Geraet: Startargument `-ruckel-ohne fortschritt,serverlast,wiederherstellung,protokoll,hudpixel`
/// schaltet die genannten Arbeiten waehrend der Wiedergabe ab (Fortschritt wird dann erst beim Schliessen gemeldet).
final class Ruckelprotokoll: @unchecked Sendable {
    static let geteilt = Ruckelprotokoll()

    struct Eintrag: Sendable {
        var t: Double
        var art: String
        var ms: Double?
        var position: Double?
        var detail: String?
    }

    private let lock = NSLock()
    private var eintraege: [Eintrag] = []
    private var waechter: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "app.ruckelwaechter", qos: .userInteractive)
    private var letzteVerworfen: Int?
    private var haengerEnde: CFTimeInterval = 0
    /// Position der Wiedergabe, vom Hauptthread nachgefuehrt (fuer Eintraege von anderen Threads)
    private var position: Double?

    /// Arbeiten, die per Startargument abgeschaltet sind
    static let abgeschaltet: Set<String> = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-ruckel-ohne"), i + 1 < a.count else { return [] }
        return Set(a[i + 1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }()

    static func aus(_ arbeit: String) -> Bool { abgeschaltet.contains(arbeit) }

    var laeuft: Bool { lock.withLock { waechter != nil } }

    func start() {
        lock.withLock {
            guard waechter == nil else { return }
            eintraege.removeAll()
            letzteVerworfen = nil
            let w = DispatchSource.makeTimerSource(queue: queue)
            w.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(2))
            w.setEventHandler { [weak self] in
                let gestellt = CACurrentMediaTime()
                DispatchQueue.main.async {
                    let dran = CACurrentMediaTime()
                    let spaet = (dran - gestellt) * 1000
                    guard spaet > 50, let self else { return }
                    // Marken, die waehrend desselben Haengers gestellt wurden, zaehlen nicht noch einmal
                    let neu = self.lock.withLock { () -> Bool in
                        defer { self.haengerEnde = max(self.haengerEnde, dran) }
                        return gestellt >= self.haengerEnde
                    }
                    if neu { self.merke(Eintrag(t: gestellt, art: "hauptthread", ms: (spaet * 10).rounded() / 10)) }
                }
            }
            w.resume()
            waechter = w
        }
    }

    func ende() {
        lock.withLock {
            waechter?.cancel()
            waechter = nil
        }
    }

    private func merke(_ e: Eintrag) {
        lock.withLock {
            var e = e
            if e.position == nil { e.position = position }
            eintraege.append(e)
            let grenze = CACurrentMediaTime() - 60
            if let i = eintraege.firstIndex(where: { $0.t >= grenze }), i > 0 { eintraege.removeFirst(i) }
            if eintraege.count > 600 { eintraege.removeFirst(eintraege.count - 600) }
        }
    }

    /// Eine regelmaessige Arbeit beginnt (Dauer unbekannt, etwa eine Netzabfrage)
    func arbeit(_ name: String, detail: String? = nil) {
        guard laeuft else { return }
        merke(Eintrag(t: CACurrentMediaTime(), art: "arbeit", detail: detail.map { "\(name): \($0)" } ?? name))
    }

    /// Eine regelmaessige Arbeit auf dem aufrufenden Thread, mit Dauer
    @discardableResult
    func arbeit<T>(_ name: String, _ f: () throws -> T) rethrows -> T {
        guard laeuft else { return try f() }
        let a = CACurrentMediaTime()
        defer {
            let ms = (CACurrentMediaTime() - a) * 1000
            merke(Eintrag(t: a, art: "arbeit", ms: (ms * 10).rounded() / 10, detail: name + (Thread.isMainThread ? " (Hauptthread)" : "")))
        }
        return try f()
    }

    /// Aus der Schleife des HUD (alle 0,5 s): Zaehler verworfener Bilder seit Beginn der Messung, Warteschlange vor dem
    /// Renderer und Position
    func renderer(verworfen: Int?, warteschlange: Int?, position p: Double) {
        lock.withLock { position = p }
        guard let v = verworfen else { return }
        let vorher = lock.withLock { () -> Int? in
            let l = letzteVerworfen
            letzteVerworfen = v
            return l
        }
        if let vorher, v > vorher {
            merke(Eintrag(t: CACurrentMediaTime(), art: "verworfen", ms: nil, position: p,
                          detail: "\(v - vorher) Bilder, Warteschlange \(warteschlange.map(String.init) ?? "?")"))
        }
    }

    /// Fuer `diagnose_lesen` unter `ruckeln`
    func json() -> JSONWert {
        let jetzt = CACurrentMediaTime()
        var liste = lock.withLock { eintraege }
        for w in IOMeter.shared.recentWaits(abMs: 20) where w.at >= jetzt - 60 {
            liste.append(Eintrag(t: w.at, art: "netz", ms: (w.ms * 10).rounded() / 10))
        }
        liste.sort { $0.t < $1.t }
        func zahl(_ x: Double) -> JSONWert { .zahl((x * 100).rounded() / 100) }
        let eintraegeJSON: [JSONWert] = liste.map { e in
            var o: [String: JSONWert] = ["t": zahl(e.t), "vor_s": zahl(jetzt - e.t), "art": .text(e.art)]
            if let ms = e.ms { o["ms"] = .zahl(ms) }
            if let p = e.position { o["position"] = zahl(p) }
            if let d = e.detail { o["detail"] = .text(d) }
            return .objekt(o)
        }
        let haupt = liste.filter { $0.art == "hauptthread" }
        return .objekt([
            "laeuft": .bool(laeuft), "jetzt": zahl(jetzt),
            "abgeschaltet": .liste(Self.abgeschaltet.sorted().map { .text($0) }),
            "hauptthread_haenger": .ganz(haupt.count),
            "hauptthread_max_ms": .zahl(haupt.compactMap(\.ms).max() ?? 0),
            "eintraege": .liste(eintraegeJSON),
        ])
    }
}
