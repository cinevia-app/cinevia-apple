import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import SwiftUI

// Einstellungen ▸ Server-Stand ▸ Aktualisierung (Auftrag Engine 19, Punkt 3; Server-Sitzung 32, Submodul e460019):
// - `aktualisierung_verfuegbar` aus `GET /server` sieht jeder Zugang (Zeile "Aktualisierung: Fassung … verfügbar").
// - Mit Recht `verwalten`: `GET /aktualisierung` (Kanal, zuletzt geprüft, verfügbare Fassung mit Datum und Hinweis, Weg),
//   "Jetzt nachsehen" (`POST /aktualisierung/pruefen`) und "Einspielen …" nach Rückfrage (`POST /aktualisierung/einspielen`
//   mit der angebotenen Fassung). Den Fortgang liest die Seite alle 2 s aus `GET /aktualisierung` (die App hat keinen
//   Ereignisstrom; `aktualisierung.geaendert` meldet dasselbe); während des Neustarts ist der Server kurz weg, die Seite
//   wartet bis zu 15 Minuten und liest danach `GET /server` neu (neue Version).
// - Ruecksicht auf Zuschauer (Server-Sitzung 42, Auftrag Engine 26 Punkt 3): laeuft eine Wiedergabe, wartet der Server
//   bis zu 10 Minuten (Schritt `warten` mit `wartet_bis`) und gibt dann auf (`grund: stream_laeuft`, weitere Versuche
//   `409 stream_laeuft`). Die Seite bietet dann "Trotz laufender Wiedergabe einspielen …" an, nur nach Rückfrage
//   (`trotz_stream`); den Neustart kündigt der Server allen Zuschauern an (Neustart.swift).
// - `einrichtung: offen`: Hinweis mit der Adresse der Web-Einrichtung (`<adresse>/#/einrichtung`).

extension ServerSeiteLager {
    static let aktualisierungTakt: Duration = .seconds(2)
    static let aktualisierungFrist: TimeInterval = 15 * 60

    func ladeAktualisierung(_ server: ServerVerbindung) async {
        guard let c = server.client else { return }
        // Server ohne Selbstaktualisierung (Faehigkeiten): gar nicht erst fragen
        guard faehigkeiten.kann(.aktualisierung) else { aktualisierung = nil; aktualisierungStand = .nicht_unterstuetzt; return }
        guard server.darfVerwalten != false else { aktualisierungStand = .kein_zugriff; return }
        do {
            let a = try await c.json(Aktualisierung.self, "GET", "/aktualisierung")
            aktualisierung = a
            aktualisierungStand = .da
            aktualisierungMeldung = nil
            if a.zustand == .laeuft, aktualisierungVerfolgen == nil { verfolgeAktualisierung(server) }
        } catch let f as SteuerFehler where f.status == 403 {
            server.merkeRechte(ohne: "verwalten")
            aktualisierungStand = .kein_zugriff
        } catch let f as SteuerFehler where ServerFaehigkeiten.routeUnbekannt(f) {
            nichtVorhanden(.aktualisierung)
            aktualisierung = nil
            aktualisierungStand = .nicht_unterstuetzt
        } catch {
            if aktualisierung == nil { aktualisierungStand = .fehler }
            aktualisierungMeldung = Fehlertext.anzeige(error)
        }
    }

    /// Freigabeliste jetzt lesen (`POST /aktualisierung/pruefen`)
    func aktualisierungPruefen(_ server: ServerVerbindung) async {
        guard let c = server.client, !aktualisierungArbeitet, faehigkeiten.kann(.aktualisierung) else { return }
        aktualisierungArbeitet = true
        defer { aktualisierungArbeitet = false }
        do {
            aktualisierung = try await c.json(Aktualisierung.self, "POST", "/aktualisierung/pruefen")
            aktualisierungStand = .da
            aktualisierungMeldung = nil
            await ladeServer(server)
        } catch let f as SteuerFehler where f.status == 403 {
            server.merkeRechte(ohne: "verwalten")
            aktualisierungStand = .kein_zugriff
        } catch {
            aktualisierungMeldung = Fehlertext.anzeige(error)
        }
    }

    /// Angebotene Fassung einspielen (nach der Rueckfrage der Oberflaeche); danach verfolgen. Wirft fuer die Steuerung.
    @discardableResult
    func aktualisierungEinspielen(_ server: ServerVerbindung, version: String? = nil, trotzStream: Bool = false) async throws -> Aktualisierung {
        guard let c = server.client else { throw SteuerFehler("nicht_gekoppelt", "Kein Server gekoppelt.", status: 409) }
        guard let v = version ?? aktualisierung?.verfuegbar?.version else {
            throw SteuerFehler("keine_aktualisierung", "Der Server bietet keine neuere Fassung an.", status: 409,
                               anzeige: String(localized: "Der Server bietet keine neuere Fassung an."))
        }
        aktualisierungArbeitet = true
        defer { aktualisierungArbeitet = false }
        do {
            let a = try await c.json(Aktualisierung.self, "POST", "/aktualisierung/einspielen",
                                     koerper: AktualisierungEinspielen(version: v, trotzStream: trotzStream ? true : nil))
            aktualisierung = a
            aktualisierungMeldung = nil
            aktualisierungStreamRueckfrage = false
            Startargumente.log("AKTUALISIERUNG einspielen \(v)\(trotzStream ? " trotz Stream" : ""): \(a.zustand.rawValue) \(a.schritt ?? "")")
            verfolgeAktualisierung(server)
            return a
        } catch let f as SteuerFehler where f.status == 409 && (f.code == "stream_laeuft" || f.serverMeldung?.code == "stream_laeuft") {
            // Es laeuft noch eine Wiedergabe und der Server hat schon vergeblich gewartet: nur nach Rueckfrage trotzdem
            aktualisierungStreamRueckfrage = true
            aktualisierungMeldung = String(localized: "Nicht eingespielt: Es läuft noch eine Wiedergabe.")
            Startargumente.log("AKTUALISIERUNG einspielen \(v): 409 stream_laeuft")
            throw f
        } catch let f as SteuerFehler where f.status == 409 && f.serverMeldung?.code == "aktualisierung_laeuft" {
            // Schon ein Lauf (anderes Geraet, Web-Client): den verfolgen
            await ladeAktualisierung(server)
            verfolgeAktualisierung(server)
            if let a = aktualisierung { return a }
            throw f
        } catch let f as SteuerFehler where f.status == 403 {
            server.merkeRechte(ohne: "verwalten")
            aktualisierungStand = .kein_zugriff
            aktualisierungMeldung = String(localized: "Einspielen braucht das Recht verwalten.")
            throw f
        } catch {
            aktualisierungMeldung = Fehlertext.anzeige(error)
            throw error
        }
    }

    /// Fortgang lesen, bis der Lauf endet; den Neustart (Server kurz weg) uebersteht es
    func verfolgeAktualisierung(_ server: ServerVerbindung) {
        aktualisierungVerfolgen?.cancel()
        aktualisierungVerfolgen = Task { [weak self] in
            let ende = Date().addingTimeInterval(Self.aktualisierungFrist)
            while Date() < ende {
                try? await Task.sleep(for: Self.aktualisierungTakt)
                guard let self, !Task.isCancelled, let c = server.client else { return }
                do {
                    let a = try await c.json(Aktualisierung.self, "GET", "/aktualisierung")
                    let warWeg = self.aktualisierungNeustartSeit != nil
                    self.aktualisierungNeustartSeit = nil
                    self.aktualisierung = a
                    self.aktualisierungMeldung = nil
                    if a.zustand != .laeuft {
                        Startargumente.log("AKTUALISIERUNG \(a.zustand.rawValue) \(a.version) \(a.grund?.rawValue ?? "")\(warWeg ? " nach Neustart" : "")")
                        // Vergeblich auf das Ende der Wiedergabe gewartet: die Seite bietet "trotzdem" an
                        if a.zustand == .fehlgeschlagen, a.grund == .streamLaeuft { self.aktualisierungStreamRueckfrage = true }
                        break
                    }
                } catch let f as SteuerFehler where f.status == 403 || f.status == 404 {
                    self.aktualisierungMeldung = Fehlertext.anzeige(f)
                    break
                } catch {
                    // Neustart: nicht erreichbar, weiter warten
                    if self.aktualisierungNeustartSeit == nil { self.aktualisierungNeustartSeit = Date() }
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.aktualisierungVerfolgen = nil
            self.aktualisierungNeustartSeit = nil
            await self.ladeServer(server)
        }
    }

    // MARK: Texte

    static func aktualisierungZustandText(_ a: Aktualisierung) -> String {
        switch a.zustand {
        case .keine: String(localized: "Aktuell")
        case .verfuegbar: String(localized: "Fassung \(a.verfuegbar?.version ?? "?") verfügbar")
        case .laeuft: schrittText(a)
        case .fertig: String(localized: "Eingespielt, Server läuft mit \(a.version)")
        case .fehlgeschlagen: String(localized: "Fehlgeschlagen")
        default: a.zustand.rawValue
        }
    }

    static func schrittText(_ a: Aktualisierung) -> String {
        switch a.schritt {
        case "laden": a.prozent.map { String(localized: "Lädt … \($0) %") } ?? String(localized: "Lädt …")
        case "pruefen": String(localized: "Prüft die Signatur …")
        case "warten":
            a.wartetBis.flatMap(ServerVerbindung.zeitpunkt)
                .map { String(localized: "Wartet auf das Ende der Wiedergabe (bis \($0.formatted(date: .omitted, time: .shortened))) …") }
                ?? String(localized: "Wartet auf das Ende der Wiedergabe …")
        case "ankuendigung": String(localized: "Neustart angekündigt …")
        case "einspielen": String(localized: "Spielt ein …")
        case "neustart": String(localized: "Startet neu …")
        default: String(localized: "Läuft …")
        }
    }

    static func grundText(_ g: AktualisierungGrund) -> String {
        switch g {
        case .kanalNichtErreichbar: String(localized: "Die Freigabeliste war nicht erreichbar.")
        case .freigabeUngueltig: String(localized: "Die Freigabeliste ist ungültig.")
        case .ladenAbgebrochen: String(localized: "Das Laden brach ab.")
        case .pruefsummeFalsch: String(localized: "Die Prüfsumme stimmte nicht; nichts wurde eingespielt.")
        case .signaturFalsch: String(localized: "Die Signatur stimmte nicht; nichts wurde eingespielt.")
        case .einspielenNichtMoeglich: String(localized: "Der Server kann sich hier nicht selbst ersetzen.")
        case .einspielenFehlgeschlagen: String(localized: "Das Einspielen schlug fehl, die vorige Fassung läuft.")
        case .neueFassungStartetNicht: String(localized: "Die neue Fassung startete nicht, die vorige läuft wieder.")
        case .platzKnapp: String(localized: "Auf dem Server ist zu wenig Platz.")
        case .streamLaeuft: String(localized: "Nicht eingespielt: Es lief noch eine Wiedergabe.")
        default: g.rawValue
        }
    }

    static func wegText(_ w: AktualisierungWeg) -> String {
        switch w {
        case .automatisch: String(localized: "automatisch (mit Neustart)")
        case .selbst: String(localized: "selbst (Neustart von Hand, wenn nötig)")
        case .vonHand: String(localized: "von Hand (der Server lädt und prüft nur)")
        default: w.rawValue
        }
    }

    /// Adresse der Web-Einrichtung (`#/einrichtung` des Web-Clients)
    static func einrichtungsAdresse(_ server: ServerVerbindung) -> String? {
        guard var a = server.eingetragen?.adresse, !a.isEmpty else { return nil }
        while a.hasSuffix("/") { a.removeLast() }
        return a + "/#/einrichtung"
    }

    // MARK: Steuerung

    func aktualisierungJSON(_ server: ServerVerbindung) -> JSONWert {
        var o: [String: JSONWert] = ["stand": .text(aktualisierungStand.rawValue), "darf_einspielen": .bool(server.darfVerwalten == true),
                                     "verfuegbar_laut_server": auskunft?.aktualisierungVerfuegbar.map(JSONWert.text) ?? .null,
                                     "verfolgt": .bool(aktualisierungVerfolgen != nil),
                                     "neustart_wartet": .bool(aktualisierungNeustartSeit != nil),
                                     "stream_rueckfrage": .bool(aktualisierungStreamRueckfrage)]
        if let a = aktualisierung {
            o["version"] = .text(a.version)
            o["kanal"] = a.kanal.map(JSONWert.text) ?? .null
            o["zuletzt_geprueft"] = a.zuletztGeprueft.map(JSONWert.text) ?? .null
            o["zustand"] = .text(a.zustand.rawValue)
            o["weg"] = .text(a.weg.rawValue)
            o["text"] = .text(Self.aktualisierungZustandText(a))
            if let v = a.verfuegbar {
                var f: [String: JSONWert] = ["version": .text(v.version)]
                if let d = v.datum { f["datum"] = .text(d) }
                if let h = v.hinweis { f["hinweis"] = .text(h) }
                o["verfuegbar"] = .objekt(f)
            }
            if let s = a.schritt { o["schritt"] = .text(s) }
            if let p = a.prozent { o["prozent"] = .ganz(p) }
            if let g = a.grund { o["grund"] = .text(g.rawValue); o["grund_text"] = .text(Self.grundText(g)) }
            if let d = a.detail { o["detail"] = .text(d) }
            if let n = a.neustartNoetig { o["neustart_noetig"] = .bool(n) }
            if let w = a.wartetBis { o["wartet_bis"] = .text(w) }
            if let n = a.neustartUm { o["neustart_um"] = .text(n) }
            if let h = a.hinweis { o["hinweis"] = .text(h) }
        }
        if auskunft?.einrichtung == .offen, let e = Self.einrichtungsAdresse(server) { o["einrichtung_adresse"] = .text(e) }
        if let m = aktualisierungMeldung { o["meldung"] = .text(m) }
        return .objekt(o)
    }
}

/// Abschnitt "Aktualisierung" (und Hinweis auf die offene Einrichtung) der Server-Seite
struct ServerAktualisierungAbschnitt: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    var fokus: FocusState<String?>.Binding
    @State private var bestaetigen = false
    @State private var trotzBestaetigen = false

    var body: some View {
        let l = oberflaeche.serverSeite
        if l.auskunft?.einrichtung == .offen {
            Section {
                Text("Der Server ist noch nicht eingerichtet. Die Einrichtung läuft im Browser auf einem Computer oder Telefon im selben Netz.")
                    .kennung("einrichtung_offen")
                if let e = ServerSeiteLager.einrichtungsAdresse(server) {
                    #if os(tvOS)
                    LabeledContent("Adresse", value: e).kennung("einrichtung_adresse")
                    #else
                    if let url = URL(string: e) {
                        Link(destination: url) { Label("Einrichtung öffnen", systemImage: "safari") }
                            .kennung("einrichtung_adresse")
                    }
                    Text(e).font(.caption).foregroundStyle(.nebentext).textSelection(.enabled)
                    #endif
                }
            } header: {
                Text("Einrichtung")
            }
        }
        if l.aktualisierungStand != .nicht_unterstuetzt || l.auskunft?.aktualisierungVerfuegbar != nil {
            Section {
                inhalt(l)
            } header: {
                Text("Aktualisierung")
            } footer: {
                if l.aktualisierungStand == .kein_zugriff || server.darfVerwalten == false {
                    Text("Einspielen braucht einen Zugang mit dem Recht verwalten.")
                }
            }
            .confirmationDialog("Server aktualisieren?", isPresented: $bestaetigen, titleVisibility: .visible) {
                Button("Einspielen") {
                    Task { _ = try? await l.aktualisierungEinspielen(server) }
                }
                .kennung("aktualisierung_bestaetigen")
                Button("Abbrechen", role: .cancel) {}
            } message: {
                if let a = l.aktualisierung, let v = a.verfuegbar {
                    Text("Der Server lädt Fassung \(v.version), prüft die Signatur und spielt sie ein (\(ServerSeiteLager.wegText(a.weg))). Während des Neustarts ist er kurz nicht erreichbar.")
                }
            }
            // Es laeuft noch eine Wiedergabe: nur nach dieser Rueckfrage mit trotz_stream
            .confirmationDialog("Trotz laufender Wiedergabe einspielen?", isPresented: $trotzBestaetigen, titleVisibility: .visible) {
                Button("Trotzdem einspielen", role: .destructive) {
                    Task { _ = try? await l.aktualisierungEinspielen(server, trotzStream: true) }
                }
                .kennung("aktualisierung_trotz_bestaetigen")
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text("Es läuft noch eine Wiedergabe. Der Server kündigt den Neustart allen Zuschauern 30 Sekunden vorher an; die Wiedergabe hält die Stelle und läuft danach weiter.")
            }
        }
    }

    @ViewBuilder private func inhalt(_ l: ServerSeiteLager) -> some View {
        if let a = l.aktualisierung {
            LabeledContent("Stand", value: ServerSeiteLager.aktualisierungZustandText(a))
                .kennung("aktualisierung_zustand")
            if a.zustand == .laeuft, let p = a.prozent, a.schritt == "laden" {
                ProgressView(value: Double(p), total: 100).kennung("aktualisierung_fortschritt")
            } else if a.zustand == .laeuft {
                ProgressView()
            }
            if l.aktualisierungNeustartSeit != nil {
                Text("Der Server startet neu und ist kurz nicht erreichbar.").foregroundStyle(.nebentext)
                    .kennung("aktualisierung_neustart")
            }
            if let v = a.verfuegbar {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fassung \(v.version)") + Text(verbatim: v.datum.map { " · \($0)" } ?? "")
                    if let h = v.hinweis, !h.isEmpty { Text(h).font(.caption).foregroundStyle(.nebentext) }
                }
                .accessibilityElement(children: .combine)
                .kennung("aktualisierung_verfuegbar")
            }
            if let g = a.grund, a.zustand == .fehlgeschlagen {
                Text(ServerSeiteLager.grundText(g)).foregroundStyle(Color.fehler).kennung("aktualisierung_grund")
            }
            if let h = a.hinweis, !h.isEmpty {
                Text(h).font(.caption).foregroundStyle(.nebentext).kennung("aktualisierung_hinweis")
            }
            LabeledContent("Weg", value: ServerSeiteLager.wegText(a.weg))
            LabeledContent("Zuletzt nachgesehen", value: a.zuletztGeprueft.flatMap(ServerVerbindung.zeitpunkt)
                .map { $0.formatted(date: .abbreviated, time: .shortened) } ?? (a.kanal == nil ? String(localized: "Kanal aus") : "–"))
                .kennung("aktualisierung_geprueft")
            if server.darfVerwalten == true {
                Button("Jetzt nachsehen") { Task { await l.aktualisierungPruefen(server) } }
                    .disabled(l.aktualisierungArbeitet || a.zustand == .laeuft || a.kanal == nil)
                    .steuerbar("aktualisierung_pruefen", fokus: fokus)
                if a.verfuegbar != nil, a.zustand != .laeuft {
                    Button("Einspielen …") { bestaetigen = true }
                        .disabled(l.aktualisierungArbeitet)
                        .steuerbar("aktualisierung_einspielen", fokus: fokus)
                    // Der Server hat wegen einer laufenden Wiedergabe nicht eingespielt: trotzdem, nach Rueckfrage
                    if l.aktualisierungStreamRueckfrage {
                        Button("Trotz laufender Wiedergabe einspielen …") { trotzBestaetigen = true }
                            .disabled(l.aktualisierungArbeitet)
                            .steuerbar("aktualisierung_trotz_stream", fokus: fokus)
                    }
                }
            }
        } else if let v = l.auskunft?.aktualisierungVerfuegbar {
            // Ohne verwalten: nur, was GET /server sagt
            LabeledContent("Stand", value: String(localized: "Fassung \(v) verfügbar"))
                .kennung("aktualisierung_zustand")
        } else if l.aktualisierungStand == .unbekannt {
            ProgressView()
        } else if l.aktualisierungStand == .kein_zugriff {
            LabeledContent("Stand", value: String(localized: "Keine neuere Fassung gemeldet")).kennung("aktualisierung_zustand")
        }
        if let m = l.aktualisierungMeldung { Text(m).foregroundStyle(Color.warnung).kennung("aktualisierung_meldung") }
    }
}
