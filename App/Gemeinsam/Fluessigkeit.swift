import FilmhortProtokoll
import QuartzCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Fluessigkeit der Oberflaeche: Ruckler beim Rollen der Mediathek, gemessen mit einem CADisplayLink auf dem Hauptthread.
///
/// Der Link laeuft nur, solange die Mediathek rollt (`onScrollPhaseChange`, auf tvOS auch das Rollen, das der Fokus
/// ausloest) und eine halbe Sekunde danach. Je Takt: Abstand zum vorigen Aufruf gegen die Taktdauer des Links.
/// - verpasst: Takte, in denen der Hauptthread den Link nicht bedienen konnte (Abstand / Taktdauer − 1, gerundet)
/// - laengster Ruckler: groesster Abstand zweier Aufrufe in ms
/// - Ruckelzeit (Hitch-Zeit): Summe der Verspaetungen (Abstand − Taktdauer) ueber 1,5 Takte, je Sekunde Rollen in ms/s
///   (Apples Massstab: unter 5 ms/s gut, ab 10 ms/s spuerbar)
/// Gemessen wird, was den Hauptthread aufhaelt (Layout, Bilder dekodieren, Datenmodell); Ruckler, die nur der
/// Render-Server hat, sieht der Link nicht. Werte seit dem Start der App und fuer den letzten Rollvorgang.
@Observable @MainActor final class Fluessigkeit {
    static let geteilt = Fluessigkeit()

    struct Werte: Equatable {
        var sekunden = 0.0
        var takte = 0
        var verpasst = 0
        var laengsterMs = 0.0
        var ruckelMs = 0.0
        var ruckler = 0

        var verpasstJeSekunde: Double { sekunden > 0 ? Double(verpasst) / sekunden : 0 }
        var ruckelMsJeSekunde: Double { sekunden > 0 ? ruckelMs / sekunden : 0 }

        mutating func takt(_ abstand: Double, _ dauer: Double) {
            sekunden += abstand
            takte += 1
            verpasst += max(0, Int((abstand / dauer).rounded()) - 1)
            laengsterMs = max(laengsterMs, abstand * 1000)
            if abstand > dauer * 1.5 {
                ruckler += 1
                ruckelMs += (abstand - dauer) * 1000
            }
        }

        func json() -> JSONWert {
            func r(_ x: Double, _ n: Double = 10) -> JSONWert { .zahl((x * n).rounded() / n) }
            return ["sekunden": r(sekunden, 100), "takte": .ganz(takte), "verpasst": .ganz(verpasst),
                    "verpasst_je_sekunde": r(verpasstJeSekunde, 100), "laengster_ruckler_ms": r(laengsterMs),
                    "ruckler": .ganz(ruckler), "ruckelzeit_ms_je_s": r(ruckelMsJeSekunde)]
        }
    }

    /// Seit dem Start der App (nur Zeit beim Rollen)
    private(set) var gesamt = Werte()
    /// Der letzte (bzw. laufende) Rollvorgang
    private(set) var letzter = Werte()
    private(set) var rollvorgaenge = 0
    private(set) var rollt = false
    /// Taktdauer des Links (1/Hz), zuletzt gesehen
    private(set) var taktHz: Double?

    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var ziel: NSObject?
    @ObservationIgnored private var vorher: CFTimeInterval?
    @ObservationIgnored private var nachlauf: Task<Void, Never>?
    /// Lage der Ruckler (Befund 12): je Ruckler, was in dem verspaeteten Takt geschah. Ereignisse melden Fokus,
    /// Steuerung, Raster und Poster mit `ereignis`; gehalten werden die der letzten 3 s (hoechstens 64), auch ausserhalb
    /// des Rollens, weil ein Fokuswechsel das Rollen erst ausloest.
    struct Ruckler: Equatable {
        var vorgang: Int
        /// Sekunden seit Beginn des Rollvorgangs
        var t: Double
        var ms: Double
        var fokus: String?
        var seitFokusMs: Double?
        /// Ereignisse zwischen dem vorigen und diesem Aufruf des Links (dort lag der Hauptthread fest)
        var waehrend: [String]
    }
    @ObservationIgnored private(set) var ruckelListe: [Ruckler] = []
    @ObservationIgnored private var ereignisse: [(t: CFTimeInterval, text: String)] = []
    @ObservationIgnored private var fokus: String?
    @ObservationIgnored private var fokusZeit: CFTimeInterval?
    @ObservationIgnored private var vorgangBeginn: CFTimeInterval = 0
    @ObservationIgnored private var vorherAufruf: CFTimeInterval?
    /// Wie oft der Rumpf des Rasters neu gerechnet wurde (seit dem Start der App)
    @ObservationIgnored private(set) var rasterRumpf = 0
    /// Ereignisse je Art seit dem Start (Fokus, Steuerung, Raster, Poster …)
    @ObservationIgnored private(set) var ereignisZaehler: [String: Int] = [:]

    /// Ein Ereignis fuer die Lage der Ruckler; `art` ist das erste Wort (zaehlt je Art)
    func ereignis(_ art: String, _ detail: String? = nil) {
        let jetzt = CACurrentMediaTime()
        ereignisZaehler[art, default: 0] += 1
        ereignisse.append((jetzt, detail.map { "\(art) \($0)" } ?? art))
        if ereignisse.count > 64 || (ereignisse.first.map { jetzt - $0.t > 3 } ?? false) {
            ereignisse.removeAll { jetzt - $0.t > 3 }
            if ereignisse.count > 64 { ereignisse.removeFirst(ereignisse.count - 64) }
        }
    }

    /// Fokus der Mediathek (fuer die Lage der Ruckler)
    func fokusGewechselt(_ id: String) {
        fokus = id
        fokusZeit = CACurrentMediaTime()
        ereignis("fokus", id)
    }

    /// Rumpf des Rasters neu gerechnet (aus `KachelRaster.body`; aendert nichts Beobachtetes)
    func rasterNeu() {
        rasterRumpf += 1
        ereignis("raster")
    }

    /// Beobachtete Werte nicht bei jedem Takt anfassen (sonst rechnet SwiftUI das HUD 60-mal je Sekunde neu)
    @ObservationIgnored private var laufend = Werte()
    @ObservationIgnored private var laufendGesamt = Werte()
    @ObservationIgnored private var veroeffentlicht: CFTimeInterval = 0

    /// Rollphase der Mediathek: beginnt (true) oder ruht (false)
    func rollen(_ ja: Bool) {
        if ja {
            nachlauf?.cancel()
            nachlauf = nil
            if !rollt {
                rollt = true
                rollvorgaenge += 1
                laufend = Werte()
                laufendGesamt = gesamt
                vorgangBeginn = CACurrentMediaTime()
                ereignis("rollen", "beginnt")
                starte()
            }
        } else if rollt, nachlauf == nil {
            ereignis("rollen", "ruht")
            // Kurz nachmessen: der letzte Ruckler kommt oft mit dem Einrasten
            nachlauf = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                self?.halt()
            }
        }
    }

    private func starte() {
        guard link == nil else { return }
        let z = Takt { [weak self] l in self?.takt(l) }
        #if canImport(UIKit)
        let l = CADisplayLink(target: z, selector: #selector(Takt.feuer(_:)))
        #else
        guard let l = NSScreen.main?.displayLink(target: z, selector: #selector(Takt.feuer(_:))) else { return }
        #endif
        l.add(to: .main, forMode: .common)
        link = l
        ziel = z
        vorher = nil
        vorherAufruf = nil
    }

    private func halt() {
        link?.invalidate()
        link = nil
        ziel = nil
        vorher = nil
        nachlauf = nil
        rollt = false
        veroeffentlichen()
    }

    private func takt(_ l: CADisplayLink) {
        let t = l.timestamp
        let dauer = l.targetTimestamp - l.timestamp
        let aufruf = CACurrentMediaTime()
        defer { vorher = t; vorherAufruf = aufruf }
        guard let v = vorher, dauer > 0.001 else { return }
        taktHz = 1 / dauer
        let rucklerVorher = laufend.ruckler
        laufend.takt(t - v, dauer)
        laufendGesamt.takt(t - v, dauer)
        if laufend.ruckler > rucklerVorher {
            // Was geschah, waehrend der Hauptthread den Link nicht bedienen konnte (2 ms Rand davor)
            let von = (vorherAufruf ?? v) - 0.002
            let waehrend = ereignisse.filter { $0.t > von && $0.t <= aufruf }.map {
                "\($0.text) (\(Int(((aufruf - $0.t) * 1000).rounded())) ms davor)"
            }
            ruckelListe.append(Ruckler(vorgang: rollvorgaenge, t: t - vorgangBeginn, ms: (t - v) * 1000, fokus: fokus,
                                       seitFokusMs: fokusZeit.map { (aufruf - $0) * 1000 }, waehrend: waehrend))
            if ruckelListe.count > 60 { ruckelListe.removeFirst(ruckelListe.count - 60) }
        }
        if t - veroeffentlicht >= 0.5 { veroeffentlichen(); veroeffentlicht = t }
    }

    private func veroeffentlichen() {
        if letzter != laufend { letzter = laufend }
        if gesamt != laufendGesamt { gesamt = laufendGesamt }
    }

    /// Fuer diagnose_lesen unter "oberflaeche"
    func json() -> JSONWert {
        var o: [String: JSONWert] = ["rollvorgaenge": .ganz(rollvorgaenge), "rollt": .bool(rollt),
                                     "gesamt": gesamt.json(), "letzter": letzter.json(),
                                     "messung": .text("CADisplayLink auf dem Hauptthread waehrend des Rollens der Mediathek")]
        if let taktHz { o["takt_hz"] = .zahl((taktHz * 10).rounded() / 10) }
        func r(_ x: Double) -> JSONWert { .zahl((x * 10).rounded() / 10) }
        // Lage der Ruckler (letzte 60): Rollvorgang, Zeit darin, Fokus, Abstand zum Fokuswechsel, Ereignisse im Takt
        o["ruckler_liste"] = .liste(ruckelListe.map { x in
            var e: [String: JSONWert] = ["vorgang": .ganz(x.vorgang), "t_s": .zahl((x.t * 100).rounded() / 100), "ms": r(x.ms),
                                         "waehrend": .liste(x.waehrend.map { .text($0) })]
            if let f = x.fokus { e["fokus"] = .text(f) }
            if let s = x.seitFokusMs { e["seit_fokus_ms"] = r(s) }
            return .objekt(e)
        })
        o["raster_rumpf"] = .ganz(rasterRumpf)
        o["ereignisse"] = .objekt(ereignisZaehler.mapValues { .ganz($0) })
        return .objekt(o)
    }

    /// Zeile fuer das HUD; nil, solange nie gerollt wurde
    func hudZeile() -> String? {
        guard rollvorgaenge > 0 else { return nil }
        func k(_ x: Double, _ n: Int = 1) -> String { String(format: "%.\(n)f", x).replacingOccurrences(of: ".", with: ",") }
        let g = gesamt, l = letzter
        return "Rollen: \(k(g.verpasstJeSekunde, 2)) verpasst/s, längster \(k(g.laengsterMs, 0)) ms, \(k(g.ruckelMsJeSekunde)) ms/s "
            + "(\(rollvorgaenge)×, \(k(g.sekunden)) s) · zuletzt \(k(l.verpasstJeSekunde, 2))/s, \(k(l.laengsterMs, 0)) ms"
    }

    /// Ziel fuer den Display-Link (NSObject, haelt die Messung nur schwach)
    @MainActor private final class Takt: NSObject {
        let f: @MainActor (CADisplayLink) -> Void
        init(_ f: @escaping @MainActor (CADisplayLink) -> Void) { self.f = f }
        @objc func feuer(_ l: CADisplayLink) { f(l) }
    }
}
