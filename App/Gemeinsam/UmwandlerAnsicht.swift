import FilmhortProtokoll
import FilmhortSteuerung
import SwiftUI

/// Abschnitt "Warteschlange" in Einstellungen > Auftraege: `GET /auftraege/uebersicht` in Zeilen.
/// Kennungen: umwandler_uebersicht (Ueberschrift), umwandler_uebersicht:<n>, umwandler_ohne_werkzeug (Hinweis).
struct UmwandlerUebersichtTeil: View {
    @Environment(Oberflaeche.self) private var oberflaeche

    var body: some View {
        let l = oberflaeche.umwandler
        if l.uebersichtStand == .da, let u = l.uebersicht {
            Section {
                // Server-Sitzung 33: einem Umwandler fehlt ffmpeg, darum bleibt die Warteschlange stehen
                if let h = UmwandlerText.ohneWerkzeugHinweis(u.umwandler) {
                    Label(h, systemImage: "exclamationmark.triangle").foregroundStyle(Color.warnung)
                        .kennung("umwandler_ohne_werkzeug")
                }
                ForEach(Array(UmwandlerText.uebersichtZeilen(u).enumerated()), id: \.offset) { i, z in
                    Text(z).kennung("umwandler_uebersicht:\(i + 1)")
                }
            } header: {
                Text("Warteschlange").accessibilityAddTraits(.isHeader).kennung("umwandler_uebersicht")
            }
        }
    }
}

/// Abschnitt "Umwandler": Nachtfenster, Reihenfolge, gleichzeitig, je Tag. Mit `verwalten` aenderbar (jede Aenderung
/// sofort `PATCH /einstellungen`), sonst nur lesend aus der Uebersicht. Kennungen: umwandler_einstellungen,
/// umwandler_nachtfenster, umwandler_fenster_von, umwandler_fenster_bis, umwandler_reihenfolge, umwandler_gleichzeitig,
/// umwandler_je_tag, umwandler_meldung.
struct UmwandlerEinstellungenTeil: View {
    @Environment(Oberflaeche.self) private var oberflaeche
    @Environment(ServerVerbindung.self) private var server
    let fokus: FocusState<String?>.Binding

    static let fensterStandard = "23:00-06:30"
    static let gleichzeitigWahl = [1, 2, 3, 4, 6, 8]
    static let jeTagWahl = [1, 2, 3, 4, 5, 6, 8, 10, 15, 20, 30, 50]

    var body: some View {
        let l = oberflaeche.umwandler
        if l.einstellungenStand == .da, let e = l.einstellungen {
            Section {
                aenderbar(e)
                if let f = l.einstellungenFehler {
                    Text(f).foregroundStyle(Color.warnung).kennung("umwandler_meldung")
                }
            } header: {
                Text("Umwandler").accessibilityAddTraits(.isHeader).kennung("umwandler_einstellungen")
            } footer: {
                Text("Gilt am Server für alle Geräte, ab dem nächsten Auftrag. Laufende Umwandlungen rechnen zu Ende.")
            }
        } else if l.uebersichtStand == .da, let u = l.uebersicht {
            Section {
                LabeledContent("Nachtfenster", value: UmwandlerText.fenster(u.nachtfenster).map { "\($0.von) – \($0.bis)" }
                               ?? String(localized: "jederzeit"))
                    .kennung("umwandler_nachtfenster")
                LabeledContent("Gleichzeitig", value: u.gleichzeitig.map(String.init) ?? String(localized: "ohne Grenze"))
                    .kennung("umwandler_gleichzeitig")
                LabeledContent("Höchstens je Tag", value: u.jeTag.map(String.init) ?? String(localized: "ohne Grenze"))
                    .kennung("umwandler_je_tag")
            } header: {
                Text("Umwandler").accessibilityAddTraits(.isHeader).kennung("umwandler_einstellungen")
            } footer: {
                Text("Ändern braucht einen Zugang mit dem Recht verwalten.")
            }
        }
    }

    @ViewBuilder private func aenderbar(_ e: Einstellungen) -> some View {
        let f = UmwandlerText.fenster(e.umwandlungNachtfenster)
        Toggle("Nur nachts umwandeln", isOn: Binding(get: { f != nil }, set: { an in
            setze(EinstellungenAenderung(umwandlungNachtfenster: an ? .setzen(Self.fensterStandard) : .loeschen))
        }))
        .steuerbar("umwandler_nachtfenster", fokus: fokus)
        .disabled(oberflaeche.umwandler.speichert)
        if let f {
            let von = UmwandlerText.minuten(f.von) ?? 0, bis = UmwandlerText.minuten(f.bis) ?? 0
            Picker("Beginn", selection: Binding(get: { von }, set: { neu in
                setze(EinstellungenAenderung(umwandlungNachtfenster: .setzen("\(UmwandlerText.uhrzeit(neu))-\(f.bis)")))
            })) {
                ForEach(Self.halbeStunden(mit: von), id: \.self) { Text(UmwandlerText.uhrzeit($0)).tag($0) }
            }
            .steuerbar("umwandler_fenster_von", fokus: fokus)
            Picker("Ende", selection: Binding(get: { bis }, set: { neu in
                setze(EinstellungenAenderung(umwandlungNachtfenster: .setzen("\(f.von)-\(UmwandlerText.uhrzeit(neu))")))
            })) {
                ForEach(Self.halbeStunden(mit: bis), id: \.self) { Text(UmwandlerText.uhrzeit($0)).tag($0) }
            }
            .steuerbar("umwandler_fenster_bis", fokus: fokus)
        }
        Picker("Reihenfolge", selection: Binding(get: { e.umwandlungReihenfolge }, set: { neu in
            setze(EinstellungenAenderung(umwandlungReihenfolge: neu))
        })) {
            ForEach(["weiterschauen", "angelegt"], id: \.self) { Text(UmwandlerText.reihenfolge($0)).tag($0) }
        }
        .steuerbar("umwandler_reihenfolge", fokus: fokus)
        Picker("Gleichzeitig", selection: Binding(get: { e.umwandlungGleichzeitig ?? 0 }, set: { neu in
            setze(EinstellungenAenderung(umwandlungGleichzeitig: neu == 0 ? .loeschen : .setzen(neu)))
        })) {
            Text("ohne Grenze").tag(0)
            ForEach(Self.wahl(Self.gleichzeitigWahl, mit: e.umwandlungGleichzeitig), id: \.self) { Text(String($0)).tag($0) }
        }
        .steuerbar("umwandler_gleichzeitig", fokus: fokus)
        Picker("Höchstens je Tag", selection: Binding(get: { e.umwandlungenJeTag ?? 0 }, set: { neu in
            setze(EinstellungenAenderung(umwandlungenJeTag: neu == 0 ? .loeschen : .setzen(neu)))
        })) {
            Text("ohne Grenze").tag(0)
            ForEach(Self.wahl(Self.jeTagWahl, mit: e.umwandlungenJeTag), id: \.self) { Text(String($0)).tag($0) }
        }
        .steuerbar("umwandler_je_tag", fokus: fokus)
    }

    /// 00:00 bis 23:30 in halben Stunden, dazu der aktuelle Wert, wenn er dazwischen liegt
    static func halbeStunden(mit aktuell: Int) -> [Int] {
        var l = Array(stride(from: 0, to: 24 * 60, by: 30))
        if !l.contains(aktuell) { l.append(aktuell); l.sort() }
        return l
    }

    static func wahl(_ l: [Int], mit aktuell: Int?) -> [Int] {
        guard let a = aktuell, !l.contains(a) else { return l }
        return (l + [a]).sorted()
    }

    private func setze(_ a: EinstellungenAenderung) {
        Task { try? await oberflaeche.umwandler.setze(a, server: server) }
    }
}

/// Blatt "Alle DVDs fuer dieses Geraet umwandeln": Vorschau des Servers (probe) mit Zahlen, Schaetzung, Nachtfenster und
/// den uebersprungenen DVDs; "Umwandeln lassen" reiht ein. Kennungen: einreihen_vorschau, einreihen_zeile:<n>,
/// einreihen_uebersprungen:<code>, einreihen_bestaetigen, einreihen_abbrechen, einreihen_meldung.
struct EinreihenBlatt: View {
    @Environment(Oberflaeche.self) private var oberflaeche
    @Environment(ServerVerbindung.self) private var server
    @FocusState private var fokus: String?
    @State private var details = false

    var body: some View {
        let l = oberflaeche.umwandler
        NavigationStack {
            List {
                if l.vorschauLaedt && l.vorschau == nil {
                    ProgressView()
                }
                if let f = l.einreihenFehler {
                    Text(f).foregroundStyle(Color.warnung).kennung("einreihen_meldung")
                }
                if let e = l.vorschau {
                    Section {
                        ForEach(Array(UmwandlerText.vorschauZeilen(e, l.uebersicht).enumerated()), id: \.offset) { i, z in
                            Text(z).kennung("einreihen_zeile:\(i + 1)")
                        }
                    }
                    if e.neu > 0 {
                        Section {
                            Button { bestaetigen() } label: {
                                if l.einreihenLaeuft { ProgressView() } else { Text("\(e.neu) DVD-Titel umwandeln lassen") }
                            }
                            .disabled(l.einreihenLaeuft)
                            .steuerbar("einreihen_bestaetigen", fokus: $fokus)
                        } footer: {
                            Text("Der Server rechnet jede DVD einmal nach H.264; danach spielt dieses Gerät die umgewandelte Fassung. Einzelne Aufträge lassen sich in der Liste abbrechen.")
                        }
                    }
                    let gruppen = UmwandlerText.uebersprungenGruppen(e)
                    if !gruppen.isEmpty {
                        Section {
                            ForEach(gruppen, id: \.code) { g in
                                LabeledContent(g.text, value: g.folgen > 0 ? String(localized: "\(g.anzahl) (\(g.folgen) Folgen)") : String(g.anzahl))
                                    .kennung("einreihen_uebersprungen:\(g.code)")
                            }
                            Button(details ? "Einzeln ausblenden" : "Einzeln zeigen") { details.toggle() }
                                .steuerbar("einreihen_einzeln", fokus: $fokus)
                            if details {
                                ForEach(Array((e.uebersprungen ?? []).prefix(200).enumerated()), id: \.offset) { _, u in
                                    let z = UmwandlerText.uebersprungenZeile(u)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(z.name)
                                        Text(z.grund).font(.caption).foregroundStyle(.nebentext)
                                    }
                                    .accessibilityElement(children: .combine)
                                    #if os(tvOS)
                                    .focusable()
                                    #endif
                                }
                            }
                        } header: {
                            Text("Nicht dabei").accessibilityAddTraits(.isHeader)
                        } footer: {
                            Text("Das erklärt, warum weniger DVDs umgewandelt werden, als im Ordner liegen.")
                        }
                    }
                    if !e.abgelehnt.isEmpty {
                        Section {
                            ForEach(e.abgelehnt, id: \.titelId) { a in
                                LabeledContent(a.titelId, value: ServerMeldung.text(a.grundCode, a.grundWerte, sonst: a.grund))
                            }
                        } header: {
                            Text("Nicht möglich").accessibilityAddTraits(.isHeader)
                        }
                    }
                }
            }
            .navigationTitle("Alle DVDs umwandeln")
            .kennung("einreihen_vorschau")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { l.vorschauSchliessen() }
                        .kennung("einreihen_abbrechen")
                }
            }
            .fokusAbgleich($fokus)
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 460)
        #endif
    }

    private func bestaetigen() {
        Task {
            let l = oberflaeche.umwandler
            guard let e = try? await l.einreihen(server, auftraege: oberflaeche.auftraege) else { return }
            oberflaeche.titelListe.setzeUmwandlung(Set(e.titel.map(\.titelId)), .wartet)
            await oberflaeche.auftraege.lade(server)
            await oberflaeche.auftraege.ladeUmzuwandeln(server)
            await l.ladeUebersicht(server)
        }
    }
}
