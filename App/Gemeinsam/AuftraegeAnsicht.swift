import FilmhortProtokoll
import FilmhortSteuerung
import SwiftUI

/// Einstellungen > Auftraege: alle Auftraege des Servers (GET /auftraege, neueste zuerst) mit Art, Titel, Status,
/// Fortschritt, Platz in der Warteschlange, Restzeit und Meldung; eigene wartende oder laufende lassen sich abbrechen
/// (DELETE /auftraege/{id}, Recht `pflegen`). Fragt nach, solange die Liste offen ist (5 s bei offenen Auftraegen).
/// Kennungen wie in ansicht_lesen (bildschirm auftraege): auftrag:<id>, auftrag_abbrechen:<id>, auftrag_wiederholen:<id>.
/// Fehlgeschlagene zeigen die Meldung des Servers in der Sprache der App (ergebnis_unstimmig mit den Einzelheiten der
/// Selbstpruefung, platz_knapp, dvd_unlesbar …) und lassen sich nach Fehler oder Abbruch wiederholen (Recht `pflegen`).
/// Auf Geraeten ohne MPEG-2 oben die DVDs, die fuer dieses Geraet noch umgewandelt werden muessen
/// (`GET /titel?umwandlung=moeglich`, mit Anzahl); ein Eintrag oeffnet die Detailseite mit der Karte "Umwandeln lassen".
/// Kennungen: umzuwandeln (Ueberschrift), umzuwandeln:<titel>; darueber "Alle DVDs fuer dieses Geraet umwandeln"
/// (dvds_einreihen, Blatt `EinreihenBlatt`) und das Ergebnis des letzten Einreihens (einreihen_ergebnis).
/// Oben Warteschlange (`GET /auftraege/uebersicht`) und Einstellungen des Umwandlers (`UmwandlerAnsicht.swift`).
struct AuftraegeAnsicht: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    @State private var abbrechen: Auftrag?
    @State private var fehler: String?
    @FocusState private var fokus: String?

    var body: some View {
        let lager = oberflaeche.auftraege
        let _ = AuftraegeMessung.body()
        List {
            if let m = lager.meldung ?? fehler {
                Text(m).foregroundStyle(Color.warnung).kennung("auftraege_meldung")
            }
            UmwandlerUebersichtTeil()
            if let t = oberflaeche.umwandler.einreihenText {
                Text(t).kennung("einreihen_ergebnis")
            }
            if let n = lager.umzuwandelnAnzahl, n > 0 {
                Section {
                    if server.darfPflegen != false {
                        Button("Alle DVDs für dieses Gerät umwandeln …") { vorschau() }
                            .steuerbar("dvds_einreihen", fokus: $fokus)
                    }
                    ForEach(lager.umzuwandeln, id: \.id) { t in
                        Button { oeffne(t.id) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Self.name(t))
                                if let j = t.jahr { Text(String(j)).font(.caption).foregroundStyle(.nebentext) }
                            }
                        }
                        .steuerbar("umzuwandeln:\(t.id)", fokus: $fokus)
                    }
                    if n > lager.umzuwandeln.count {
                        Text("und \(n - lager.umzuwandeln.count) weitere").font(.callout).foregroundStyle(.nebentext)
                    }
                } header: {
                    Text("DVDs, die für dieses Gerät umgewandelt werden müssen (\(n))")
                        .font(.headline).foregroundStyle(.nebentext)
                        .accessibilityAddTraits(.isHeader)
                        .kennung("umzuwandeln")
                } footer: {
                    Text("Jede lässt sich auf ihrer Detailseite umwandeln, eine Staffel in der Serienansicht.")
                        .font(.caption).foregroundStyle(.nebentext)
                }
            }
            // Unter den DVDs: tvOS fokussiert nur sichtbare Zeilen, der Knopf "Alle DVDs" soll ohne Rollen erreichbar sein
            UmwandlerEinstellungenTeil(fokus: $fokus)
            switch lager.stand {
            case .unbekannt where lager.liste.isEmpty:
                ProgressView()
            case .nicht_unterstuetzt:
                Text("Der Server kennt keine Aufträge.").foregroundStyle(.nebentext)
            default:
                if lager.liste.isEmpty, lager.stand == .da {
                    Text("Keine Aufträge.").foregroundStyle(.nebentext).kennung("auftraege_leer")
                }
                ForEach(lager.liste, id: \.id) { a in
                    AuftragZeile(auftrag: a, name: a.titelId.map { lager.namen[$0] ?? $0 }, eigen: lager.istEigen(a),
                                 darfAbbrechen: lager.istEigen(a) && server.darfPflegen != false,
                                 darfWiederholen: server.darfPflegen != false && AuftragText.wiederholbar(a), fokus: $fokus,
                                 abbrechen: { abbrechen = a }, wiederholen: { wiederhole(a) })
                }
            }
        }
        .navigationTitle("Aufträge")
        .task { await lager.ladeUmzuwandeln(server) }
        .task {
            await oberflaeche.umwandler.ladeUebersicht(server)
            await oberflaeche.umwandler.ladeEinstellungen(server)
        }
        .task { await lager.beobachte(server) { await oberflaeche.umwandler.ladeUebersichtWennAlt(server) } }
        .sheet(isPresented: Binding(get: { oberflaeche.umwandler.vorschauOffen }, set: { if !$0 { oberflaeche.umwandler.vorschauSchliessen() } })) {
            EinreihenBlatt()
        }
        .onAppear { AuftraegeMessung.erschienen() }
        .onDisappear { oberflaeche.auftraegeOffen = false; AuftraegeMessung.verschwunden() }
        .confirmationDialog(Text("Auftrag abbrechen?"), isPresented: Binding(get: { abbrechen != nil }, set: { if !$0 { abbrechen = nil } }),
                            titleVisibility: .visible, presenting: abbrechen) { a in
            Button("Auftrag abbrechen", role: .destructive) { breche(a) }.kennung("auftrag_abbrechen_ja")
            Button("Weiterlaufen lassen", role: .cancel) {}
        } message: { a in
            Text("\(AuftragText.art(a.art)): \(a.titelId.map { lager.namen[$0] ?? $0 } ?? a.id)")
        }
        .fokusAbgleich($fokus)
    }

    /// Vorschau laden und das Blatt zeigen (der Server zaehlt nur, legt nichts an)
    private func vorschau() {
        oberflaeche.umwandler.vorschauOffen = true
        Task { try? await oberflaeche.umwandler.ladeVorschau(server) }
    }

    /// Folge mit Serie und SxxEyy, sonst der Titel
    static func name(_ t: TitelKurz) -> String {
        guard let s = t.serie else { return t.titel }
        return "\(s.titel) \(Serie.kurz(s))"
    }

    /// Detailseite des Titels (dort die Karte "Umwandeln lassen"); die Einstellungen schliessen sich
    private func oeffne(_ id: String) {
        oberflaeche.auftraegeOffen = false
        oberflaeche.einstellungen = false
        oberflaeche.zeigeTitel(id)
    }

    private func wiederhole(_ a: Auftrag) {
        Task {
            do {
                try await oberflaeche.auftraege.wiederholen(a.id, server: server)
                fehler = nil
            } catch {
                fehler = Fehlertext.anzeige(error)
            }
        }
    }

    private func breche(_ a: Auftrag) {
        Task {
            do {
                try await oberflaeche.auftraege.abbrechen(a.id, server: server)
                fehler = nil
            } catch {
                fehler = Fehlertext.anzeige(error)
            }
        }
    }
}

/// Erstes Oeffnen der Auftraege messen (App-Sitzung 34: der erste Aufbau hielt den Hauptthread 21 bis 57 s, im Sample
/// eine Render-Runde, die `AuftraegeAnsicht.body` immer wieder auswertete; danach nicht mehr nachzustellen, offen.md 1m).
/// Je Oeffnen: Zeit von der ersten Auswertung von `body` bis `onAppear`, wie oft `body` bis dahin und in den 3 s danach lief. Steht in
/// `diagnose_lesen.auftraege_oeffnen`; ueber 1 s auch im Log ("AUFTRAEGE langsam"), damit ein erneutes Auftreten die
/// Zahl der Auswertungen (Schleife oder einmal teuer) gleich mitbringt.
@MainActor
enum AuftraegeMessung {
    private static var beginn: ContinuousClock.Instant?
    private static var erschienenAm: ContinuousClock.Instant?
    private static var auswertungen = 0
    /// Je Oeffnen: ms bis zum Erscheinen, Auswertungen von body bis dahin und in den 3 s danach (die ersten 20)
    private(set) static var oeffnungen: [(ms: Int, auswertungen: Int, danach: Int)] = []

    static func body() {
        let jetzt = ContinuousClock.now
        if let e = erschienenAm {
            // Nach dem Erscheinen: 3 s lang weiterzaehlen (eine Render-Schleife zeigt sich hier)
            if jetzt - e < .seconds(3), let i = oeffnungen.indices.last { oeffnungen[i].danach += 1 }
            return
        }
        if beginn == nil { beginn = jetzt; auswertungen = 0 }
        auswertungen += 1
    }

    static func erschienen() {
        guard let b = beginn else { return }
        let ms = Int((ContinuousClock.now - b) / .milliseconds(1))
        if oeffnungen.count < 20 { oeffnungen.append((ms, auswertungen, 0)) }
        if ms > 1000 { Startargumente.log("AUFTRAEGE langsam: \(ms) ms bis zum Erscheinen, body \(auswertungen)-mal") }
        beginn = nil
        erschienenAm = .now
    }

    static func verschwunden() {
        erschienenAm = nil
        beginn = nil
    }

    static func json() -> JSONWert {
        .liste(oeffnungen.map { .objekt(["ms": .ganz($0.ms), "body": .ganz($0.auswertungen), "body_danach": .ganz($0.danach)]) })
    }
}

private struct AuftragZeile: View {
    let auftrag: Auftrag
    let name: String?
    let eigen: Bool
    let darfAbbrechen: Bool
    let darfWiederholen: Bool
    let fokus: FocusState<String?>.Binding
    let abbrechen: () -> Void
    let wiederholen: () -> Void

    var body: some View {
        let a = auftrag
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(name ?? AuftragText.art(a.art)).font(.headline)
                Text([AuftragText.art(a.art), AuftragText.status(a.status)].joined(separator: " · ")
                     + (eigen ? " · " + String(localized: "von diesem Gerät") : ""))
                    .font(.callout).foregroundStyle(.nebentext)
                if a.status == .wartet || a.status == .laeuft || a.status == .fehler {
                    Text(AuftragText.stand(a))
                        .foregroundStyle(a.status == .fehler ? Color.fehler : Color.primary)
                }
                // Selbstpruefung des Umwandlers: je Befund eine Zeile (Fuge, Spur, Zeit, Wert)
                ForEach(Array(AuftragText.einzelheiten(a).enumerated()), id: \.offset) { _, z in
                    Text("• " + z).font(.caption).foregroundStyle(.nebentext)
                }
                if a.status == .laeuft, let f = a.fortschritt {
                    ProgressView(value: min(max(f, 0), 1))
                        .accessibilityLabel(Text("Fortschritt"))
                        .accessibilityValue(Text(AuftragText.prozent(f)))
                }
                // Meldung des Umwandlers (Abschnitt, Zeit) bzw. des Servers; die Nachtfenster-Meldung steht schon im Stand
                if let m = AuftragText.zusatz(a) {
                    Text(m).font(.caption).foregroundStyle(.nebentext)
                }
            }
            .accessibilityElement(children: .combine)
            #if os(tvOS)
            // Ohne fokussierbare Zeilen liesse sich eine lange Liste mit der Fernbedienung nicht rollen
            .focusable()
            #endif
            .kennung("auftrag:\(a.id)")
            if darfAbbrechen, a.status == .wartet || a.status == .laeuft {
                // Rot des Systems erreicht auf iOS 4,5:1 nicht ganz (Audit "nearly passed"); Color.fehler schon
                Button("Auftrag abbrechen", role: .destructive, action: abbrechen)
                    .foregroundStyle(Color.fehler)
                    .steuerbar("auftrag_abbrechen:\(a.id)", fokus: fokus)
            }
            if darfWiederholen {
                Button("Wiederholen", action: wiederholen)
                    .steuerbar("auftrag_wiederholen:\(a.id)", fokus: fokus)
            }
        }
    }
}
