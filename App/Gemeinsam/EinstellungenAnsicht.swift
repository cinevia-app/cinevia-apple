import CoreImage.CIFilterBuiltins
import CineviaEngine
import FilmhortSteuerung
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Einstellungen der App und "API & MCP" (Steuerung). Gleich auf macOS, iOS und tvOS; tvOS zeigt die
/// Kopplung gross mit QR-Code (URL mit Fingerabdruck), weil dort niemand Text abschreibt.
struct EinstellungenAnsicht: View {
    @Environment(Oberflaeche.self) private var oberflaeche
    @Environment(AppEinstellungen.self) private var einstellungen
    @Environment(SteuerZentrale.self) private var zentrale

    var body: some View {
        NavigationStack(path: Binding(get: { EinstellungenZiel.pfad(oberflaeche) }, set: { EinstellungenZiel.setze($0, oberflaeche) })) {
            Form {
                ProfilZeile()
                WiedergabeTeil()
                EinrichtungTeil()
                AltersfreigabeTeil()
                UntertitelEinstellungen()
                SteuerungTeil()
                ServerTeil()
                ZugaengeTeil()
                NeuerZugangTeil()
                ZertifikatTeil()
                if Dienste.feedbackVerfuegbar {
                    Section { FeedbackZeile() }
                }
                Section("Hilfe") { HilfeLinks() }
                UeberTeil()
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Einstellungen")
            // Wertbasiert: ein Pfad aus den Schaltern der Oberflaeche statt vier `navigationDestination(isPresented:)`.
            // Mit diesen hing die App beim ersten Oeffnen eines Ziels im Blatt unter Last 5 bis 57 s: die Layout-Runde
            // stellte die Navigationsanfrage immer wieder neu und setzte das Ziel jedes Mal neu ein (offen.md 1m)
            .navigationDestination(for: EinstellungenZiel.self) { z in
                switch z {
                case .auftraege: AuftraegeAnsicht()
                case .nichtAbspielbar: NichtAbspielbarAnsicht()
                case .serverSeite: ServerSeiteAnsicht()
                case .serverWahl: ServerWahlAnsicht()
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { oberflaeche.einstellungen = false }
                }
            }
        }
        // "Anleitung zeigen": die Karte ueber den Einstellungen (die HauptAnsicht praesentiert gerade sie)
        .einrichtungsKarte(aktiv: oberflaeche.einstellungen)
        .task { oberflaeche.einrichtung.pruefe() }
    }
}

/// Seiten unter den Einstellungen. Offen ist, was die Schalter der Oberflaeche sagen (`auftraegeOffen`, `nichtAbspielbar.offen`,
/// `serverSeite.offen`, `serverWahl.offen`; Steuerung und Knoepfe setzen weiter nur diese); der Pfad wird daraus gebildet,
/// und Zurueck (Wischen, Pfeil) setzt den Schalter zurueck.
enum EinstellungenZiel: Hashable {
    case auftraege, nichtAbspielbar, serverSeite, serverWahl

    @MainActor static func pfad(_ o: Oberflaeche) -> [EinstellungenZiel] {
        var p: [EinstellungenZiel] = []
        if o.serverWahl.offen { p.append(.serverWahl) }
        if o.serverSeite.offen { p.append(.serverSeite) }
        if o.auftraegeOffen { p.append(.auftraege) }
        if o.nichtAbspielbar.offen { p.append(.nichtAbspielbar) }
        return p
    }

    @MainActor static func setze(_ p: [EinstellungenZiel], _ o: Oberflaeche) {
        if o.auftraegeOffen != p.contains(.auftraege) { o.auftraegeOffen = p.contains(.auftraege) }
        if o.nichtAbspielbar.offen != p.contains(.nichtAbspielbar) { o.nichtAbspielbar.offen = p.contains(.nichtAbspielbar) }
        if o.serverSeite.offen != p.contains(.serverSeite) { o.serverSeite.offen = p.contains(.serverSeite) }
        if o.serverWahl.offen != p.contains(.serverWahl) { o.serverWahl.offen = p.contains(.serverWahl) }
    }
}

/// Ueber: Version der App und des Servers (GET /server, einmal je Oeffnen, ohne Token abrufbar)
struct UeberTeil: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche

    var body: some View {
        Section("Über") {
            LabeledContent(Produkt.name, value: Produkt.version)
                .kennung("ueber_app_version")
            if let e = server.eingetragen {
                LabeledContent(e.name, value: ServerSeiteLager.ueberText(oberflaeche.serverSeite.auskunft) ?? "–")
                    .kennung("ueber_server_version")
            }
        }
        .task(id: server.eingetragen?.adresse) {
            if server.gekoppelt, oberflaeche.serverSeite.auskunft == nil { await oberflaeche.serverSeite.ladeServer(server) }
        }
    }
}

private struct WiedergabeTeil: View {
    @Environment(AppEinstellungen.self) private var einstellungen
    @Environment(PlaybackEngine.self) private var engine

    var body: some View {
        @Bindable var e = einstellungen
        Section("Wiedergabe") {
            Toggle("Sofort abspielen", isOn: $e.autoplay)
                .kennung("app.autoplay")
            Toggle("Nächste Folge automatisch", isOn: $e.naechsteFolge)
                .kennung("app.naechste_folge")
            Picker("Spulschritt", selection: $e.spulschritt) {
                ForEach(Array(Set([5, 10, 15, 30, 60, einstellungen.spulschritt])).sorted(), id: \.self) { Text("\($0) s").tag($0) }
            }
            .kennung("app.spulschritt")
            Toggle("Bildrate anpassen", isOn: $e.bildrateAnpassen)
                .kennung("app.bildrate_anpassen")
            Text("Die Anzeige fährt während der Wiedergabe ein Vielfaches der Bildrate des Films (etwa 100 Hz für 25 Bilder/s), damit jedes Bild gleich lange steht. Auf dem Apple TV muss dafür auch in den Systemeinstellungen „Bildrate anpassen“ an sein.")
                .font(.caption).foregroundStyle(.nebentext)
            #if os(macOS)
            if e.bildrateAnpassen {
                Toggle("Im Vollbild Anzeige umschalten", isOn: $e.anzeigeUmschalten)
                    .kennung("app.anzeige_umschalten")
                Text("Im Fenster bleibt das Display des Mac bei seiner Rate. Im Vollbild schaltet die App auf eine passende feste Rate (etwa 50 Hz für 25 Bilder/s) und beim Verlassen zurück.")
                    .font(.caption).foregroundStyle(.nebentext)
            }
            #endif
            if e.bildrateAnpassen, engine.videoFormat != nil {
                // Diagnose-Anzeige: was die laufende Wiedergabe gerade wuenscht
                Text(BildrateAnpassen.geteilt.zeile(gemessenHz: HUDMessung.geteilt.displayHz))
                    .font(.caption).foregroundStyle(.nebentext)
                    .kennung("app.bildrate_anpassen.stand")
            }
            Picker("Tonsprache", selection: $e.audiosprache) {
                ForEach(Self.sprachen(einstellungen.audiosprache), id: \.self) {
                    Text($0.isEmpty ? Self.wieSystem : Sprachname.text($0)).tag($0)
                }
            }
            .kennung("app.audiosprache")
            Picker("Untertitel", selection: $e.untertitelsprache) {
                Text("Aus (nur erzwungene)").tag("")
                Text("In der Systemsprache, wenn der Ton anders ist").tag(AppEinstellungen.systemUntertitel)
                ForEach(Self.sprachen(einstellungen.untertitelsprache).filter { !$0.isEmpty && $0 != AppEinstellungen.systemUntertitel },
                        id: \.self) { Text(Sprachname.text($0)).tag($0) }
            }
            .kennung("app.untertitelsprache")
        }
        Section {
            Picker("Startseite", selection: $e.startseite) {
                // "weiterschauen" (bis Build 12) gilt als Start
                Text("Start").tag(e.startseite == "weiterschauen" ? "weiterschauen" : "start")
                Text("Filme").tag("filme")
                Text("Serien").tag("serien")
                Text("Bibliothek").tag("bibliothek")
            }
            .kennung("app.startseite")
            Toggle("Diagnose", isOn: $e.diagnose)
                .kennung("app.diagnose")
            if e.diagnose || e.tonSelbstDekodieren {
                Toggle("Dolby Digital selbst dekodieren", isOn: $e.tonSelbstDekodieren)
                    .kennung("app.ton_pcm")
            }
        } header: {
            Text("Allgemein")
        } footer: {
            Text("Diagnose blendet in der Wiedergabe technische Angaben ein (Format, Decoder, Puffer) und schreibt sie ins Protokoll der App.")
            if e.diagnose || e.tonSelbstDekodieren {
                Text("Dolby Digital selbst dekodieren gibt dem System fertigen Ton statt der Dolby-Rahmen. Zum Vergleich, wenn der Ton knackt; gilt ab der nächsten Wiedergabe.")
            }
        }
        if e.diagnose {
            GlaettungTeil()
            Section {
                Toggle("Bildränder prüfen", isOn: Bindable(BildraenderPruefung.geteilt).aktiv)
                    .kennung("app.bildraender")
                Toggle("Wiedergabe-Messwerte", isOn: $e.messwerte)
                    .kennung("app.messwerte")
            } header: {
                Text("Diagnose")
            } footer: {
                Text("Zeigt in der Wiedergabe einen Rahmen genau an den Kanten des Bildes, Pfeile an allen vier Rändern und die Maße. Das Bild lässt sich verschieben, verkleinern und vergrößern; „Speichern“ behält die Korrektur für alle Wiedergaben auf diesem Gerät, falls der Bildschirm Ränder abschneidet.")
                Text("Wiedergabe-Messwerte blendet oben rechts Netz, Puffer, Demuxer, Stocker und verworfene Bilder ein, jede Sekunde neu.")
            }
        }
        // Overscan-Ausgleich je Geraet (Auftrag Engine 36): sichtbar und zuruecksetzbar, solange einer gespeichert ist,
        // auch ohne Diagnose
        if !BildraenderPruefung.geteilt.gespeichert.istStandard {
            BildAusgleichTeil()
        }
    }

    /// Auswahl: Systemsprache (leer), die haeufigsten Sprachen und die eingestellte, als ISO 639-2/B
    static func sprachen(_ gewaehlt: String) -> [String] {
        var l = ["", "ger", "eng", "fre", "spa", "ita"]
        if !gewaehlt.isEmpty, !l.contains(gewaehlt) { l.append(gewaehlt) }
        return l
    }

    /// "Wie das System (Deutsch)"
    static var wieSystem: String {
        let s = AppEinstellungen.systemsprache()
        let n = Locale.current.localizedString(forLanguageCode: Sprache.kurz(s)) ?? s
        return s.isEmpty ? String(localized: "Wie das System") : String(localized: "Wie das System (\(n))")
    }

    static func name(_ w: GlaettungsWunsch) -> String {
        switch w {
        case .automatisch: String(localized: "Automatisch")
        default: name(w.fest ?? .aus)
        }
    }

    static func name(_ g: Glaettung) -> String {
        switch g {
        case .aus: String(localized: "Aus")
        case .niedrigeLatenz: String(localized: "Zwischenbilder (schnell)")
        case .hoheQualitaet: String(localized: "Zwischenbilder (hohe Qualität)")
        }
    }
}

/// Gespeicherter Overscan-Ausgleich dieses Geraets (Auftrag Engine 36): was gilt, und "Zurücksetzen" jederzeit
private struct BildAusgleichTeil: View {
    private var p: BildraenderPruefung { .geteilt }

    var body: some View {
        Section {
            LabeledContent("Bildausgleich", value: BildraenderPruefung.text(p.gespeichert))
                .kennung("app.bild_ausgleich")
            Button("Bildausgleich zurücksetzen") { p.zuruecksetzen() }
                .kennung("app.bild_ausgleich_zuruecksetzen")
        } header: {
            Text("Bild")
        } footer: {
            Text("Gespeichert unter „Bildränder prüfen“. Gilt für alle Wiedergaben auf diesem Gerät; zurückgesetzt füllt das Bild wieder genau den Bildschirm.")
        }
    }
}

/// Bewegungsglaettung unter Diagnose (Auftrag Engine 18): kein Schalter in den Einstellungen, die App waehlt selbst.
/// Hier nur die Expertenwahl und was die Automatik gewaehlt hat, mit Grund und der Probe dieses Geraets.
private struct GlaettungTeil: View {
    @Environment(PlaybackEngine.self) private var engine
    private var dienst: GlaettungsDienst { .geteilt }

    var body: some View {
        Section {
            Picker("Bewegungsglättung", selection: Binding(get: { dienst.wunsch }, set: { dienst.setzeWunsch($0) })) {
                ForEach(GlaettungsWunsch.allCases.filter { $0.fest.map(BildratenWandler.verfuegbar) ?? true }, id: \.self) { w in
                    Text(WiedergabeTeil.name(w)).tag(w)
                }
            }
            .kennung("app.glaettung")
            if let e = engine.glaettungEntscheidung {
                // Grund und Probe sind technische Angaben der Engine (deutsch, wie das Protokoll)
                LabeledContent("Gewählt", value: WiedergabeTeil.name(e.modus))
                    .kennung("app.glaettung.gewaehlt")
                Text(verbatim: e.grund).font(.caption).foregroundStyle(.nebentext)
                if engine.glaettungRuht {
                    Text("Ruht: das Gerät kam nicht nach, die Wiedergabe läuft in der Originalrate weiter.")
                        .font(.caption).foregroundStyle(Color.warnung)
                }
                if let p = engine.glaettungProblem {
                    Text(verbatim: p).font(.caption).foregroundStyle(Color.warnung)
                }
            }
            if dienst.laeuft {
                Text("Die Glättungsprobe läuft …").font(.caption).foregroundStyle(.nebentext)
            } else if let p = dienst.probe {
                ForEach(Array(p.eintraege.enumerated()), id: \.offset) { _, z in
                    Text(verbatim: "\(z.modus) \(z.klasse): " + (z.msMittel.map { String(format: "%.1f ms", $0) } ?? (z.grund ?? "-"))
                         + (z.msLaufend.map { String(format: " (Wiedergabe %.1f ms)", $0) } ?? ""))
                        .font(.caption.monospacedDigit()).foregroundStyle(.nebentext)
                }
            }
            Button("Glättungsprobe neu messen") { dienst.probeStarten() }
                .disabled(dienst.laeuft)
                .kennung("app.glaettung.probe")
        } header: {
            Text("Bewegungsglättung")
        } footer: {
            Text("Die App wählt die Glättung selbst: nach einer Probe dieses Geräts, der Auflösung und dem Format des Films. Hier lässt sie sich zum Vergleich festlegen.")
        }
    }
}

private struct SteuerungTeil: View {
    @Environment(SteuerZentrale.self) private var zentrale
    @State private var portText = ""

    var body: some View {
        @Bindable var z = zentrale
        Section {
            Toggle("Steuerung per API und MCP", isOn: $z.aktiv)
            Toggle("Im lokalen Netz (HTTPS, Bonjour)", isOn: $z.lan)
            #if os(tvOS)
            LabeledContent("Port", value: "\(zentrale.port) (HTTPS \(zentrale.port + 1))")
            #else
            LabeledContent("Port") {
                TextField("47811", text: $portText)
                    .onSubmit { if let p = UInt16(portText), p >= 1024 { zentrale.port = p } else { portText = "\(zentrale.port)" } }
                    .frame(maxWidth: 100)
                    .multilineTextAlignment(.trailing)
            }
            #endif
            LabeledContent("Status", value: status)
            if let f = zentrale.zustand.fehler { Text(f).foregroundStyle(Color.fehler) }
            ForEach(zentrale.mcpAdressen, id: \.self) { a in
                LabeledContent("MCP") { Text(a).waehlbar().monospaced() }
            }
            if zentrale.testbetrieb { Text("Testbetrieb (Startargumente): nichts wird gespeichert.").foregroundStyle(Color.warnung) }
        } header: {
            Text("API & MCP")
        } footer: {
            Text("REST unter /api/v1 (Beschreibung: /api/v1/docs), MCP unter /mcp. Neue Geräte koppeln per PIN; die PIN erscheint hier auf dem Bildschirm.")
        }
        .onAppear { portText = "\(zentrale.port)" }
        if let k = zentrale.offeneKopplung {
            Section("Kopplung") { KopplungsKarte(offen: k) }
        } else if zentrale.zustand.lanPort != nil, let url = zentrale.kopplungsURL {
            Section("Koppeln") {
                HStack(alignment: .top, spacing: 24) {
                    QRCode(text: url).frame(width: QRCode.groesse, height: QRCode.groesse)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Adresse und Fingerabdruck für ein neues Gerät. Die PIN erscheint, sobald es anfragt.")
                        Text(url).font(.caption).monospaced().waehlbar()
                    }
                }
            }
        }
    }

    private var status: String {
        guard zentrale.aktiv else { return String(localized: "aus") }
        let z = zentrale.zustand
        guard z.laeuft else { return String(localized: "startet nicht") }
        var teile: [String] = []
        if let p = z.loopbackPort { teile.append("HTTP 127.0.0.1:\(p)") }
        if let p = z.lanPort { teile.append("HTTPS :\(p)") }
        return teile.joined(separator: ", ")
    }
}

/// Mediathek-Server: eingetragen, gekoppelt, Server-Weg. Eintragen und koppeln gehen (noch) ueber
/// die Werkzeuge server_verbinden und server_koppeln.
private struct ServerTeil: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Sitzung.self) private var sitzung
    @Environment(PlaybackEngine.self) private var engine
    @Environment(Oberflaeche.self) private var oberflaeche
    @Environment(GeraeteWeg.self) private var weg

    var body: some View {
        Section {
            if let e = server.eingetragen {
                LabeledContent("Server", value: e.name)
                LabeledContent("Adresse") { Text(e.adresse).monospaced().waehlbar() }
                LabeledContent("Gekoppelt", value: server.gekoppelt
                               ? e.geraetID.map { String(localized: "ja (\($0))") } ?? String(localized: "ja") : String(localized: "nein"))
                LabeledContent("Befehle über den Server", value: weg.status.anzeige)
                if let f = weg.letzterFehler { Text(f).font(.caption).foregroundStyle(Color.warnung) }
                if let b = weg.letzterBefehl { LabeledContent("Letzter Befehl", value: b) }
                if let n = e.tokenName { LabeledContent("Zugang", value: n) }
                if let r = e.rechte {
                    LabeledContent("Rechte", value: server.rechteQuelle == .rueckfall
                                   ? String(localized: "\(r.joined(separator: ", ")) (laut Kopplung, der Server kennt GET /ich nicht)")
                                   : r.joined(separator: ", "))
                }
                if let f = e.fingerabdruck { LabeledContent("Schlüssel") { Text(f).font(.caption).monospaced().waehlbar() } }
                if server.gekoppelt {
                    Button("Server-Stand …") { oberflaeche.serverSeite.offen = true }
                        .kennung("server_stand_oeffnen")
                    Button("Aufträge …") { oberflaeche.auftraegeOffen = true }
                        .kennung("auftraege")
                    Button(oberflaeche.nichtAbspielbar.anzahl.map { String(localized: "Nicht abspielbar (\($0)) …") } ?? String(localized: "Nicht abspielbar …")) {
                        oberflaeche.nichtAbspielbar.offen = true
                    }
                    .kennung("nicht_abspielbar_oeffnen")
                    // Anzahl einmal je Start (eine Anfrage), danach beim Oeffnen der Seite
                    .task { if oberflaeche.nichtAbspielbar.stand == .unbekannt { await oberflaeche.nichtAbspielbar.lade(server) } }
                }
                if server.istDemo {
                    // Demo-Modus (DemoModus.swift): zurueck zum Erststart, eigenen Server verbinden
                    Button("Demo beenden") {
                        if sitzung.spielt { sitzung.schliessen(engine: engine) }
                        server.trennen()
                        oberflaeche.mediathekLeeren()
                        oberflaeche.einstellungen = false
                        oberflaeche.pfad = [.server]
                        server.starteSuche()
                    }
                    .kennung("demo_beenden")
                }
                // Serverwahl (Stufe A): alle gekoppelten Server mit Ampel, Wechseln, Entfernen, weiteren koppeln
                Button(server.weitere.isEmpty ? String(localized: "Server wählen …")
                       : String(localized: "Server wählen (\(server.gekoppelte.count)) …")) {
                    oberflaeche.serverWahl.offen = true
                }
                .kennung("server_wahl_oeffnen")
                if !server.gekoppelt {
                    Button("Anderen Server wählen …") {
                        oberflaeche.serverHinzufuegen(server)
                    }
                    .kennung("server_wechseln")
                }
            } else {
                Text("Kein Server eingetragen.").foregroundStyle(.nebentext)
                Button("Server suchen …") {
                    oberflaeche.einstellungen = false
                    oberflaeche.pfad = [.server]
                    server.starteSuche()
                }
                .kennung("server_wechseln")
            }
        } header: {
            Text("Mediathek-Server")
        } footer: {
            Text("Gekoppelt nimmt die App Befehle über den Server an, solange sie im Vordergrund ist.")
        }
    }
}

private struct ZugaengeTeil: View {
    @Environment(SteuerZentrale.self) private var zentrale

    var body: some View {
        Section("Gekoppelte Clients und Zugänge") {
            if zentrale.zugaenge.isEmpty { Text("Noch keine.").foregroundStyle(.nebentext) }
            ForEach(zentrale.zugaenge) { z in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(z.name).font(.headline)
                        Spacer()
                        Picker("Rolle", selection: Binding(get: { z.rolle }, set: { zentrale.setzeRolle(z.id, $0) })) {
                            ForEach(Rolle.allCases, id: \.self) { Text($0.anzeige).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .disabled(z.herkunft == "start")
                        Button("Widerrufen", role: .destructive) { widerrufen = z }
                            .disabled(z.herkunft == "start")
                    }
                    Text(zeile(z)).font(.caption).foregroundStyle(ablaufBald(z) ? Color.warnung : Color.nebentext)
                }
            }
        }
        .confirmationDialog("Zugang widerrufen?", isPresented: Binding(get: { widerrufen != nil }, set: { if !$0 { widerrufen = nil } }),
                            presenting: widerrufen) { z in
            Button("\(z.name) widerrufen", role: .destructive) { zentrale.widerrufe(z.id) }
        } message: { z in
            Text("Das Token von \(z.name) gilt sofort nicht mehr; der Client muss neu koppeln.")
        }
    }

    @State private var widerrufen: Zugang?

    private static func herkunft(_ h: String) -> String {
        switch h {
        case "kopplung": String(localized: "gekoppelt")
        case "app": String(localized: "in der App erzeugt")
        case "start": String(localized: "Startargument")
        default: h
        }
    }

    /// Laeuft in den naechsten 14 Tagen ab oder ist abgelaufen (Client sollte token_erneuern rufen).
    private func ablaufBald(_ z: Zugang) -> Bool {
        z.ablauf.map { $0.timeIntervalSinceNow < 14 * 86_400 } ?? false
    }

    private func zeile(_ z: Zugang) -> String {
        var teile = [Self.herkunft(z.herkunft), String(localized: "seit \(z.erstellt.formatted(date: .abbreviated, time: .omitted))")]
        if let a = z.ablauf {
            teile.append(a < Date() ? String(localized: "abgelaufen") : String(localized: "bis \(a.formatted(date: .abbreviated, time: .omitted))"))
        }
        if let n = zentrale.nutzung(z.id) {
            let um = n.zuletzt.formatted(date: .omitted, time: .shortened)
            teile.append(n.adresse.map { String(localized: "zuletzt \(um) von \($0)") } ?? String(localized: "zuletzt \(um)"))
        }
        return teile.joined(separator: " · ")
    }
}

private struct NeuerZugangTeil: View {
    @Environment(SteuerZentrale.self) private var zentrale
    @State private var name = "Claude Code"
    @State private var rolle = Rolle.steuern
    @State private var token: String?
    @State private var fehler: String?

    var body: some View {
        Section {
            TextField("Name", text: $name)
            Picker("Rolle", selection: $rolle) {
                ForEach(Rolle.allCases, id: \.self) { Text($0.anzeige).tag($0) }
            }
            Button("Token erzeugen") {
                do {
                    token = try zentrale.erzeugeToken(name: name.isEmpty ? String(localized: "Zugang") : name, rolle: rolle, tage: 365)
                    fehler = nil
                } catch {
                    fehler = Fehlertext.anzeige(error)
                }
            }
            if let fehler { Text(fehler).foregroundStyle(Color.fehler) }
            if let token {
                Text("Nur jetzt sichtbar:").font(.caption)
                Text(token).monospaced().waehlbar()
                Text("Befehl für Claude Code").font(.caption)
                ForEach(zentrale.claudeBefehle(token: token), id: \.self) { befehl in
                    Text(befehl).font(.caption).monospaced().waehlbar()
                    #if !os(tvOS)
                    Button("Kopieren") { kopiere(befehl) }
                    #endif
                }
                if zentrale.claudeHinweis != nil, let f = zentrale.fingerabdruckAnzeige {
                    Text("HTTPS: Das Zertifikat ist selbst signiert. Unter „Zertifikat“ als \(Produkt.dienstName).pem sichern und den Fingerabdruck vergleichen (SHA-256 \(f), auch unter /api/v1/gesundheit). Ohne die Datei meldet Claude Code DEPTH_ZERO_SELF_SIGNED_CERT.").font(.caption).foregroundStyle(.nebentext) }
            }
        } header: {
            Text("Neuer Zugang")
        } footer: {
            Text("lesen: nur abfragen · steuern: Wiedergabe und Oberfläche · verwalten: auch Server, Einstellungen, Zugänge.")
        }
    }

    #if !os(tvOS)
    private func kopiere(_ s: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        #else
        UIPasteboard.general.string = s
        #endif
    }
    #endif
}

private struct ZertifikatTeil: View {
    @Environment(SteuerZentrale.self) private var zentrale

    var body: some View {
        if let f = zentrale.fingerabdruckAnzeige {
            Section {
                Text(f).font(.caption).monospaced().waehlbar()
                #if !os(tvOS)
                if let pem = zentrale.zertifikatPEM {
                    ShareLink("Zertifikat (PEM) teilen", item: pem)
                }
                #endif
                Button("Zertifikat erneuern") { Task { await zentrale.zertifikatErneuern() } }
            } header: {
                Text("Zertifikat (SHA-256)")
            } footer: {
                Text("Nach dem Erneuern müssen gekoppelte Geräte den neuen Fingerabdruck annehmen.")
            }
        }
    }
}

/// PIN gross auf dem Bildschirm, solange eine Kopplung offen ist; ueberall in der App.
struct KopplungsHinweis: View {
    let offen: Kopplung.Offen

    var body: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea()
            KopplungsKarte(offen: offen)
                .padding(40)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
                .padding()
        }
    }
}

struct KopplungsKarte: View {
    @Environment(SteuerZentrale.self) private var zentrale
    let offen: Kopplung.Offen

    var body: some View {
        VStack(spacing: 16) {
            Text("\(offen.geraetName) (\(offen.plattform)) möchte dieses Gerät steuern.")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(offen.pin.map { String($0) }.joined(separator: " "))
                .font(.system(size: pinGroesse, weight: .bold, design: .monospaced))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .accessibilityLabel("PIN \(offen.pin.map { String($0) }.joined(separator: " "))")
            TimelineView(.periodic(from: .now, by: 1)) { kontext in
                let rest = max(0, Int(offen.gueltigBis.timeIntervalSince(kontext.date)))
                Text("Gültig noch \(Zeit.text(Double(rest))) · Fehlversuche \(offen.fehlversuche) von \(Kopplung.maxFehlversuche)")
                    .font(.caption)
                    .monospacedDigit()
            }
            if let f = zentrale.fingerabdruckAnzeige {
                Text("Fingerabdruck \(f)").font(.caption2).monospaced().multilineTextAlignment(.center)
            }
            Button("Abbrechen", role: .cancel) { zentrale.kopplungAbbrechen() }
        }
    }

    @ScaledMetric(relativeTo: .largeTitle) private var pinGroesse: CGFloat = Self.pinGrundgroesse

    static var pinGrundgroesse: CGFloat {
        #if os(tvOS)
        120
        #else
        56
        #endif
    }
}

/// QR-Code per CoreImage (kein Paket).
struct QRCode: View {
    let text: String

    static var groesse: CGFloat {
        #if os(tvOS)
        320
        #else
        160
        #endif
    }

    var body: some View {
        if let bild = Self.bild(text) {
            Image(decorative: bild, scale: 1).interpolation(.none).resizable().scaledToFit()
        }
    }

    static func bild(_ text: String) -> CGImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let ci = f.outputImage else { return nil }
        return CIContext().createCGImage(ci, from: ci.extent)
    }
}

extension View {
    /// Text markierbar, wo es das gibt (nicht tvOS).
    @ViewBuilder func waehlbar() -> some View {
        #if os(tvOS)
        self
        #else
        textSelection(.enabled)
        #endif
    }
}
