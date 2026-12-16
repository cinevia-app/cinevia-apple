import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import SwiftUI

// Nicht verfuegbare Titel (Server: `verfuegbar: false` mit `verfuegbar_grund`, Liste 22 Punkt 6): Grund in Kachel,
// Detailseite und Steuerung, klare Meldung statt 404 beim Abspielen, Ansicht "Nicht abspielbar" in den Einstellungen
// (`GET /titel?verfuegbar=false`). Der Server haelt einen verschobenen Titel mit seiner Kennung, Fortschritt und
// Merkliste fest; die App wiederholt nichts von sich aus (openapi `verfuegbar_grund`).

enum Verfuegbarkeit {
    /// Werte von `verfuegbar_grund` (FilmhortProtokoll `TitelKurz.verfuegbarGruende`)
    static let gruende = TitelKurz.verfuegbarGruende

    /// Satz fuer Detailseite, Meldung beim Abspielen und die Ansicht "Nicht abspielbar"
    static func text(_ grund: String?) -> String {
        switch grund {
        case "abbild_fehlt": String(localized: "Abbild nicht mehr da, Fortschritt bleibt")
        case "wird_kopiert": String(localized: "Wird gerade kopiert, später erneut")
        case "quelle_nicht_erreichbar": String(localized: "Quelle nicht erreichbar")
        default: String(localized: "Nicht erreichbar")
        }
    }

    /// Kurz fuer die Kachel (wenig Platz unter dem Poster)
    static func kurz(_ grund: String?) -> String {
        switch grund {
        case "abbild_fehlt": String(localized: "Abbild fehlt")
        case "wird_kopiert": String(localized: "Wird kopiert")
        case "quelle_nicht_erreichbar": String(localized: "Quelle weg")
        default: String(localized: "Nicht erreichbar")
        }
    }

    static func symbol(_ grund: String?) -> String {
        switch grund {
        case "abbild_fehlt": "externaldrive.badge.questionmark"
        case "wird_kopiert": "doc.on.doc"
        default: "externaldrive.badge.xmark"
        }
    }

    /// Grund je Titel aus allen gelesenen Listen (Titelseiten, Folgen, "Nicht abspielbar"); die Detailseite
    /// (`GET /titel/{id}`) nennt keinen, nur `erreichbar` je Speicherort. Verfuegbare Titel fallen heraus.
    @MainActor private(set) static var bekannt: [String: String] = [:]

    @MainActor static func merke(_ titel: [TitelKurz]) {
        for t in titel {
            if t.verfuegbar { bekannt[t.id] = nil } else { bekannt[t.id] = t.verfuegbarGrund ?? "" }
        }
    }

    @MainActor static func vergiss() { bekannt = [:] }

    /// Gruende nachladen (`GET /titel?verfuegbar=false`, eine Seite zu 100), etwa fuer eine direkt geoeffnete Detailseite
    @MainActor static func grundNachladen(_ server: ServerVerbindung) async {
        guard let c = server.client else { return }
        let abfrage = [URLQueryItem(name: "verfuegbar", value: "false"), URLQueryItem(name: "limit", value: "100")]
        guard let e = try? await c.json(Suchergebnis.self, "GET", "/titel", abfrage: abfrage) else { return }
        merke(e.eintraege.filter { !$0.verfuegbar })
    }

    /// Vollstaendige Liste `?verfuegbar=false` (ohne weitere Seite): wer nicht mehr darin steht, ist wieder da
    @MainActor static func ersetze(_ nichtVerfuegbar: [TitelKurz]) {
        bekannt = Dictionary(nichtVerfuegbar.map { ($0.id, $0.verfuegbarGrund ?? "") }) { a, _ in a }
    }

    /// Nicht verfuegbar laut letzter Liste: Grund ("" = ohne Grund), sonst nil
    @MainActor static func grund(_ id: String) -> String? { bekannt[id] }

    /// Detailseite: kein Speicherort einer Fassung erreichbar (frisch vom Server) oder laut juengster Liste nicht
    /// verfuegbar. Die Kurzform der Seite (`kurz`) ist so alt wie die Mediathek; jede Liste geht durch `merke`, also gilt
    /// der Zwischenspeicher. Ein `abbild_fehlt`/`quelle_nicht_erreichbar` zaehlt nicht mehr, wenn der Titel jetzt
    /// erreichbare Orte hat (Datei wieder da); `wird_kopiert` sieht man den Orten nicht an, das bleibt bis zur naechsten Liste.
    /// Rueckgabe: nil = abspielbar, sonst der Grund ("" = unbekannt)
    @MainActor static func grund(titel: Titel?, kurz: TitelKurz?) -> String? {
        let ausListe = grund(kurz?.id ?? titel?.id ?? "")
        guard let t = titel else { return ausListe }
        let erreichbar = t.fassungen.contains { $0.speicherorte.contains(where: \.erreichbar) }
        if !erreichbar, !t.fassungen.isEmpty { return ausListe ?? "" }
        return ausListe == "wird_kopiert" ? ausListe : nil
    }

    /// Fehler beim Aushandeln eines Titels, der laut Liste nicht verfuegbar ist: dieselbe klare Meldung wie auf der
    /// Detailseite (Code `titel_nicht_verfuegbar`, 409) statt "keine Fassung passt" bzw. eines 404
    @MainActor static func meldung(_ fehler: Error, titel: String) -> Error {
        guard let g = grund(titel), let f = fehler as? SteuerFehler,
              ["format_nicht_verfuegbar", "nicht_gefunden", "datei_nicht_lesbar", "quelle_nicht_erreichbar"].contains(f.code) else { return fehler }
        return nichtVerfuegbar(titel: titel, grund: g)
    }

    static func nichtVerfuegbar(titel: String, grund: String) -> SteuerFehler {
        SteuerFehler("titel_nicht_verfuegbar", "\(titel) ist nicht abspielbar: \(grund.isEmpty ? "kein Speicherort erreichbar" : grund).",
                     status: 409, anzeige: text(grund.isEmpty ? nil : grund))
    }

    /// Fehler der Engine beim Lesen vom Server: 404 mit `datei_fehlt` (Abbild verschoben) bzw. ohne Speicherort.
    /// Die Engine wiederholt einen 404 nicht; die Oberflaeche zeigt dazu den Satz zum Grund.
    static func wiedergabeFehler(_ meldung: String) -> String? {
        if meldung.contains("datei_fehlt") { return text("abbild_fehlt") }
        if meldung.contains("quelle_nicht_erreichbar") { return text("quelle_nicht_erreichbar") }
        if meldung.contains("HTTP 404") { return String(localized: "Die Datei ist am Server nicht mehr da.") }
        return nil
    }
}

/// Einstellungen > Nicht abspielbar: Titel mit `verfuegbar: false` (`GET /titel?verfuegbar=false`) mit Anzahl und Grund.
/// Server ohne den Filter liefern alle Titel; dann bleiben nur die nicht verfuegbaren (`gesamt` unbekannt).
@Observable @MainActor
final class NichtAbspielbarLager {
    enum Stand: String { case unbekannt, da, fehler }
    private(set) var stand = Stand.unbekannt
    private(set) var eintraege: [TitelKurz] = []
    /// Anzahl laut Server (`gesamt`), sonst die geladenen
    private(set) var anzahl: Int?
    private(set) var weiter: Cursor?
    private(set) var meldung: String?
    /// Server kennt `?verfuegbar=` (nur nicht verfuegbare kamen zurueck)
    private(set) var filterBekannt = true
    var offen = false
    static let seite = 100

    func lade(_ server: ServerVerbindung, neu: Bool = true) async {
        guard server.gekoppelt, let c = server.client else { leeren(); return }
        if !neu, weiter == nil { return }
        do {
            var abfrage = [URLQueryItem(name: "verfuegbar", value: "false"), URLQueryItem(name: "limit", value: String(Self.seite)),
                           ServerVerbindung.sprachParameter]
            if !neu, let w = weiter { abfrage.append(URLQueryItem(name: "nach", value: w)) }
            let e = try await c.json(Suchergebnis.self, "GET", "/titel", abfrage: abfrage)
            Verfuegbarkeit.merke(e.eintraege)
            let passend = e.eintraege.filter { !$0.verfuegbar }
            filterBekannt = passend.count == e.eintraege.count
            if neu, filterBekannt, e.weiter == nil { Verfuegbarkeit.ersetze(passend) }
            eintraege = neu ? passend : eintraege + passend.filter { p in !eintraege.contains { $0.id == p.id } }
            weiter = e.weiter
            anzahl = filterBekannt ? (e.gesamt ?? eintraege.count) : (e.weiter == nil ? eintraege.count : nil)
            stand = .da
            meldung = nil
        } catch {
            stand = .fehler
            meldung = Fehlertext.anzeige(error)
        }
    }

    func leeren() {
        stand = .unbekannt
        eintraege = []
        anzahl = nil
        weiter = nil
        meldung = nil
    }

    /// Anzahl je Grund (fuer die Ueberschrift und die Steuerung)
    var jeGrund: [(grund: String, anzahl: Int)] {
        var z: [String: Int] = [:]
        for t in eintraege { z[t.verfuegbarGrund ?? "", default: 0] += 1 }
        return z.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    /// Fuer die Steuerung (`nicht_verfuegbar_lesen`)
    func json(_ freigabe: Altersfreigabe) -> JSONWert {
        let sichtbar = eintraege.filter { freigabe.sichtbar($0.id) }
        var o: [String: JSONWert] = [
            "stand": .text(stand.rawValue),
            "anzahl": anzahl.map { .ganz($0) } ?? .null,
            "filter": .bool(filterBekannt),
            "weitere": .bool(weiter != nil),
            "je_grund": .objekt(Dictionary(uniqueKeysWithValues: jeGrund.map { ($0.grund.isEmpty ? "unbekannt" : $0.grund, JSONWert.ganz($0.anzahl)) })),
            "eintraege": .liste(sichtbar.map { t in
                var e: [String: JSONWert] = ["titel_id": .text(t.id), "titel": .text(AuftraegeAnsicht.name(t)),
                                             "grund": t.verfuegbarGrund.map { .text($0) } ?? .null,
                                             "text": .text(Verfuegbarkeit.text(t.verfuegbarGrund))]
                if let j = t.jahr { e["jahr"] = .ganz(j) }
                return .objekt(e)
            }),
        ]
        if sichtbar.count < eintraege.count { o["ausgeblendet"] = .ganz(eintraege.count - sichtbar.count) }
        if let m = meldung { o["meldung"] = .text(m) }
        return .objekt(o)
    }
}

/// Einstellungen > Nicht abspielbar. Kennungen: nicht_abspielbar (Ueberschrift), nicht_abspielbar:<titel>,
/// nicht_abspielbar_mehr (naechste Seite), nicht_abspielbar_leer.
struct NichtAbspielbarAnsicht: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    @FocusState private var fokus: String?

    var body: some View {
        let l = oberflaeche.nichtAbspielbar
        List {
            if let m = l.meldung { Text(m).foregroundStyle(Color.warnung) }
            if l.stand == .unbekannt { ProgressView() }
            if l.stand == .da, l.eintraege.isEmpty {
                Text("Alle Titel sind abspielbar.").foregroundStyle(.nebentext).kennung("nicht_abspielbar_leer")
            }
            if !l.eintraege.isEmpty {
                Section {
                    ForEach(l.eintraege.filter { oberflaeche.freigabe.sichtbar($0.id) }, id: \.id) { t in
                        Button { oeffne(t.id) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: Verfuegbarkeit.symbol(t.verfuegbarGrund)).foregroundStyle(Color.warnung)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(AuftraegeAnsicht.name(t))
                                    Text([t.jahr.map(String.init), Verfuegbarkeit.text(t.verfuegbarGrund)].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.nebentext)
                                }
                            }
                        }
                        .steuerbar("nicht_abspielbar:\(t.id)", fokus: $fokus)
                    }
                    if l.weiter != nil {
                        Button("Weitere laden") { Task { await l.lade(server, neu: false) } }
                            .steuerbar("nicht_abspielbar_mehr", fokus: $fokus)
                    }
                } header: {
                    Text(l.anzahl.map { String(localized: "Nicht abspielbar (\($0))") } ?? String(localized: "Nicht abspielbar"))
                        .font(.headline).foregroundStyle(.nebentext)
                        .accessibilityAddTraits(.isHeader)
                        .kennung("nicht_abspielbar")
                } footer: {
                    Text("Fortschritt und Merkliste bleiben erhalten. Kommt die Datei zurück, ist der Titel wieder abspielbar.")
                        .font(.caption).foregroundStyle(.nebentext)
                }
            }
        }
        .navigationTitle("Nicht abspielbar")
        .task { await l.lade(server) }
        .onDisappear { oberflaeche.nichtAbspielbar.offen = false }
        .fokusAbgleich($fokus)
    }

    private func oeffne(_ id: String) {
        oberflaeche.nichtAbspielbar.offen = false
        oberflaeche.einstellungen = false
        oberflaeche.zeigeTitel(id)
    }
}
