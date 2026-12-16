import CineviaEngine
import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import SwiftUI

// Datei in Bewegung (Auftrag Engine 26, Punkt 2; Server ab 1f8de26). Wird eine Datei am Server waehrend der Wiedergabe
// verschoben oder umbenannt, antworten Stream, Kapitel, Untertitel und Disc-Inhalt `503 datei_in_bewegung` mit
// `Retry-After`, bis das Einlesen geklaert hat, wo sie liegt. Die Engine wartet die Zeit ab und liest denselben Bereich
// erneut (`DateiBewegung`, bis 5 min); die Wiedergabe haelt die Stelle, zeigt "Datei wird verschoben" statt abzubrechen
// und spielt mit derselben `dat-` weiter. Kommt danach `404`, ist die Datei endgueltig weg: Meldung, zurueck in die
// Mediathek. HLS spielt die App nicht (eigene Engine), der Weg entfaellt hier.

/// Stand der Bewegung fuer Oberflaeche und Steuerung (der Stand der Engine wird nicht beobachtet)
@Observable @MainActor
final class BewegungsAnzeige {
    private(set) var stand = DateiBewegung.Stand()
    @ObservationIgnored private var beobachter: UUID?

    func starte() {
        guard beobachter == nil else { return }
        stand = DateiBewegung.geteilt.aktuell
        beobachter = DateiBewegung.geteilt.beobachte { [weak self] s in
            Task { @MainActor in self?.stand = s }
        }
    }

    /// Wartet die laufende Wiedergabe auf diese Datei? (Kapitel einer anderen Detailseite zaehlen nicht)
    func wartet(datei: String?) -> Bool {
        stand.wartet && (stand.datei == nil || datei == nil || stand.datei == datei)
    }

    /// Sekunden bis zum naechsten Versuch, aufgerundet; nil ohne Termin
    func rest(_ jetzt: Date = Date()) -> Int? {
        stand.naechsterVersuch.map { max(0, Int($0.timeIntervalSince(jetzt).rounded(.up))) }
    }

    static func text(rest: Int?) -> String {
        if let r = rest, r > 0 { return String(localized: "Datei wird verschoben … weiter in \(r) s") }
        return String(localized: "Datei wird verschoben …")
    }

    /// Die Engine ist an einem `404` gescheitert, nachdem sie auf diese Datei gewartet hat (hoechstens 20 s her)
    func endgueltigWeg(datei: String?, fehler: String) -> Bool {
        let s = DateiBewegung.geteilt.aktuell
        guard s.letzterAusgang == .weg, let ende = s.letztesEnde, Date().timeIntervalSince(ende) < 20 else { return false }
        guard fehler.contains("HTTP 404") || fehler.contains("HTTP 410") else { return false }
        return s.datei == nil || datei == nil || s.datei == datei
    }

    /// Fuer die Steuerung (`verbindung_lesen`, Feld `bewegung`)
    static func json(_ s: DateiBewegung.Stand) -> JSONWert {
        var o: [String: JSONWert] = [
            "wartet": .bool(s.wartet),
            "antworten": .ganz(s.antworten),
            "weiter": .ganz(s.weiter),
            "weg": .ganz(s.weg),
            "aufgegeben": .ganz(s.aufgegeben),
            "frist": .zahl(DateiBewegung.geteilt.frist),
            "wege": .objekt(s.wege.mapValues { .ganz($0) }),
        ]
        o["datei"] = s.datei.map(JSONWert.text) ?? .null
        o["seit"] = s.seit.map { .text(VerbindungsWaechter.iso($0)) } ?? .null
        o["naechster_versuch_in"] = s.naechsterVersuch.map { .zahl(max(0, ($0.timeIntervalSinceNow * 10).rounded() / 10)) } ?? .null
        o["letzter_ausgang"] = s.letzterAusgang.map { .text($0.rawValue) } ?? .null
        o["letzte_dauer"] = s.letzteDauer.map { .zahl(($0 * 10).rounded() / 10) } ?? .null
        return .objekt(o)
    }
}

extension ServerVerbindung {
    /// Eine Anfrage an den Server zu einer Datei (Kapitel, Untertitelliste): `503 datei_in_bewegung` wartet die Zeit des
    /// Servers ab (`detail_werte.sekunden`; den Kopf `Retry-After` reicht der Client nicht durch) und fragt erneut, wie
    /// die Engine beim Stream. Nach der Frist kommt der Fehler an.
    nonisolated static func mitBewegung<T: Sendable>(weg: String, datei: String,
                                                     _ arbeit: @Sendable () async throws -> T) async throws -> T {
        try await DateiBewegung.geteilt.warte(weg: weg, datei: datei, nichtGefunden: { ($0 as? SteuerFehler)?.status == 404 }) {
            do {
                return try await arbeit()
            } catch let f as SteuerFehler where f.code == DateiInBewegung.code || f.serverMeldung?.code == DateiInBewegung.code {
                let sek = f.serverMeldung?.werte["sekunden"]?.zahl ?? DateiInBewegung.ohneAngabe
                throw DateiInBewegung(wiederholenNach: min(DateiInBewegung.grenzen.upperBound, max(DateiInBewegung.grenzen.lowerBound, sek)),
                                      dateiID: f.serverMeldung?.werte["datei_id"]?.text ?? datei)
            }
        }
    }
}

/// Hinweis ueber der Wiedergabe, solange die Engine auf eine Datei in Bewegung wartet (statt "Puffere …")
struct BewegungsHinweis: View {
    let anzeige: BewegungsAnzeige

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { z in
            HStack(spacing: 10) {
                ProgressView()
                Text(BewegungsAnzeige.text(rest: anzeige.rest(z.date)))
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .combine)
            .kennung("datei_in_bewegung")
        }
    }
}

/// Kurze Meldung ueber der Mediathek (etwa nach einer Wiedergabe, deren Datei endgueltig weg ist): nicht fokussierbar,
/// verschwindet von selbst
struct MeldungsLeiste: View {
    let text: String
    var symbol = "exclamationmark.triangle"
    var kennung = "meldung-leiste"

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
        .kennung(kennung)
        .allowsHitTesting(false)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

@MainActor
enum BewegungsEnde {
    /// Die Wiedergabe ist gescheitert und kein anderer Speicherort half: war es ein `404` nach dem Warten auf die Datei,
    /// die Wiedergabe schliessen und in der Mediathek sagen, warum. Der Fortschritt bleibt am Server (der Titel behaelt
    /// seine Kennung); die Listen holen sich den neuen Stand (nicht verfuegbar).
    @discardableResult
    static func pruefe(server: ServerVerbindung, sitzung: Sitzung, engine: PlaybackEngine, oberflaeche: Oberflaeche) async -> Bool {
        guard case .failed(let m) = engine.state, let t = sitzung.titelID,
              oberflaeche.bewegung.endgueltigWeg(datei: sitzung.dateiID, fehler: m) else { return false }
        let name = oberflaeche.titelStand(t).ueberschrift
        Startargumente.log("BEWEGUNG \(sitzung.dateiID ?? "?") endgueltig weg (\(m)): zurueck zur Mediathek")
        sitzung.schliessen(engine: engine)
        oberflaeche.zeigeMeldung(String(localized: "„\(name)“: Die Datei ist am Server nicht mehr da."), kennung: "datei_weg")
        // Der Titel ist jetzt nicht verfuegbar: Grund fuer Kachel und Detailseite nachladen, Detailseite frisch
        await Verfuegbarkeit.grundNachladen(server)
        oberflaeche.titelStand(t).veraltet()
        await oberflaeche.titelStand(t).ladeWennNoetig(server)
        oberflaeche.weiterschauen.veraltet()
        return true
    }
}
