import FilmhortSteuerung
import Foundation

/// Start der App gestaffelt (Auftrag Engine 11, Punkt 3; Anfragegrenze des Servers, abgleich.md 16): zuerst der Kern,
/// die erste Katalogseite und Weiterschauen, danach der Rest (Rechte, Profile, Genres, Merkliste, Altersfreigabe,
/// Kennung, Fortschritt nachmelden). Vorher gingen rund zehn verschiedene Abfragen in der ersten Sekunde hinaus, mehrere
/// doppelt; gegen einen Server mit 2 Anfragen je Sekunde gab das 15 mal 429 und eine aufgegebene Abfrage.
///
/// Engine 21 (Befund 74f4bb5 am Mac: die nachrangigen liefen je 300 ms versetzt nacheinander bis +3639 ms): nach dem
/// Kern gehen sie zusammen hinaus, ohne Plaetze. Sie warten nur noch auf den Kern und auf einen laufenden
/// Wiedergabestart (`wiedergabeStartet`, hoechstens `wiedergabeVorrang`), denn die Wiedergabe braucht keine von ihnen
/// (Altersfreigabe sperrt der Server selbst mit 403, die Stelle kommt aus Weiterschauen im Kern). Sieben Abfragen auf
/// einmal liegen weit unter der Grenze des Servers (20 je Sekunde, Spitze 60); trifft ein Server mit kleinerer Grenze
/// trotzdem, wartet `Anfragegrenze` `Retry-After` ab und schaltet fuer 10 s in den Takt (0,4 s), und `nochmal` holt nach.
///
/// Scheitert eine Abfrage beim Start trotz der Wiederholungen an der Grenze (429), laedt `nochmal` sie einmal spaeter
/// nach, damit keine Reihe leer bleibt.
@MainActor
enum Startfolge {
    /// Kern geladen (oder kein gekoppelter Server); danach warten nachrangige Abfragen nicht mehr
    private(set) static var kernFertig = false
    /// So lange warten nachrangige Abfragen hoechstens auf den Kern
    static let hoechstensWarten: Duration = .seconds(6)
    /// Abstand der Abfragen nach der Rueckkehr des Servers (`serverWiederDa`); beim Start gibt es keine Plaetze mehr
    static let abstand: Duration = .milliseconds(300)
    /// Laeuft ein Wiedergabestart (Oeffnen bis Takt), warten nachrangige Abfragen darauf, hoechstens so lange
    static let wiedergabeVorrang: Duration = .seconds(3)
    /// Ob gerade eine Wiedergabe startet (`Sitzung.startLaeuft`); die App setzt es beim Start
    static var wiedergabeStartet: @MainActor () -> Bool = { false }
    private static var beginn = ContinuousClock.now
    /// Nachgeholte Abfragen je Name (hoechstens einmal)
    private static var nachgeholt = Set<String>()
    /// Fuer die Diagnose: Reihenfolge der nachrangigen ("genres +0,6 s")
    private(set) static var protokoll: [String] = []

    static func kernIstFertig() {
        guard !kernFertig else { return }
        kernFertig = true
        let ms = Int((ContinuousClock.now - beginn) / .milliseconds(1))
        protokoll.append("kern +\(ms) ms")
        Startargumente.log("STARTFOLGE Kern nach \(ms) ms")
    }

    /// Nachrangige Abfrage beim Start: wartet auf den Kern (hoechstens `hoechstensWarten`) und auf einen laufenden
    /// Wiedergabestart (hoechstens `wiedergabeVorrang`), dann sofort, gleichzeitig mit den anderen. Nach dem Start (Kern
    /// fertig, keine Wiedergabe startet) kehrt sie sofort zurueck.
    static func nachrangig(_ name: String) async {
        let ende = beginn + hoechstensWarten
        while !kernFertig, ContinuousClock.now < ende { try? await Task.sleep(for: .milliseconds(50)) }
        var gewartet = false
        let vorrangBis = ContinuousClock.now + wiedergabeVorrang
        while wiedergabeStartet(), ContinuousClock.now < vorrangBis {
            gewartet = true
            try? await Task.sleep(for: .milliseconds(50))
        }
        // Nur der Start wird protokolliert (spaeter: Rueckweg, Steuerung)
        guard protokoll.count < 16 else { return }
        let ms = Int((ContinuousClock.now - beginn) / .milliseconds(1))
        protokoll.append("\(name) +\(ms) ms" + (gewartet ? " (nach Wiedergabestart)" : ""))
    }

    /// Nach einem Fehler beim Laden: war es die Anfragegrenze (429, nach den Wiederholungen aufgegeben), `laden` einmal
    /// nach `warten` neu anstossen. Andere Fehler bleiben, wie sie sind.
    static func nochmal(_ name: String, nach fehler: Error, warten: Duration = .seconds(3), _ laden: @escaping @MainActor () async -> Void) {
        guard let f = fehler as? SteuerFehler, f.status == 429 || f.code == "zu_viele_anfragen" else { return }
        guard nachgeholt.insert(name).inserted else { return }
        Startargumente.log("STARTFOLGE \(name): 429, in \(warten) erneut")
        protokoll.append("\(name) nach 429 nachgeholt")
        Task { @MainActor in
            try? await Task.sleep(for: warten)
            await laden()
        }
    }

    /// Fuer Tests: wie beim Start
    static func zuruecksetzen() {
        kernFertig = false
        beginn = .now
        nachgeholt = []
        protokoll = []
    }
}
