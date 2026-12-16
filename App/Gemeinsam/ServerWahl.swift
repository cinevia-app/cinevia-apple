import CineviaEngine
import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import SwiftUI

// Stufe A der Serverwahl (Auftrag Engine 13, docs/spike-12-mehrere-server.md): mehrere gekoppelte Server, die Mediathek
// zeigt einen. Zwischenspeicher und Einstellungen liegen je Server unter seiner `server_id` (Schluessel), gewechselt wird
// auf dem Bildschirm "Server" (tvOS oben in der Mediathek, iOS und macOS in den Einstellungen), entfernt nur nach
// Bestaetigung auf dem Bildschirm.

/// Was je Server auf dem Geraet liegt, und der Umzug von der Adresse auf die `server_id`
@MainActor
enum ServerSchluessel {
    /// Schluessel des eingetragenen Servers (setzt `ServerVerbindung`); Versatz und eigene Auftraege lesen ihn
    static var aktiv: String?

    /// Dateiname wie in KatalogPlatte, AntwortPlatte und PosterPlatte
    nonisolated static func bereinigt(_ s: String) -> String { String(s.map { $0.isLetter || $0.isNumber ? $0 : "_" }) }

    nonisolated private static var caches: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0] }

    /// Ordner und Dateien eines Servers in den Zwischenspeichern: Katalog/<s>[_<profil>].json, Katalog/antworten/<s>[_<profil>],
    /// Poster/<s>, Hintergrund/<s>
    nonisolated static func eintraege(_ schluessel: String) -> [URL] {
        let s = bereinigt(schluessel)
        var l: [URL] = []
        let fm = FileManager.default
        for ordner in [caches.appending(path: "Katalog"), caches.appending(path: "Katalog").appending(path: "antworten")] {
            for n in (try? fm.contentsOfDirectory(atPath: ordner.path)) ?? [] {
                let stamm = n.hasSuffix(".json") ? String(n.dropLast(5)) : n
                if stamm == s || stamm.hasPrefix(s + "_") { l.append(ordner.appending(path: n)) }
            }
        }
        for o in ["Poster", "Hintergrund"] {
            let u = caches.appending(path: o).appending(path: s)
            if fm.fileExists(atPath: u.path) { l.append(u) }
        }
        return l
    }

    /// Erfaehrt die App die `server_id` eines Servers, der bisher nach Adresse lag: Zwischenspeicher, Profilwahl und
    /// liegengebliebener Fortschritt ziehen um. Mit `altbestand` (der Server, der vor der Serverwahl eingetragen war)
    /// auch Versatz je Fassung und eigene Auftraege, die bis dahin ohne Server gespeichert waren (einmal je Geraet).
    static func umziehen(von alt: String, nach neu: String, altbestand: Bool = true, defaults: UserDefaults = .standard) {
        guard alt != neu else { return }
        let fm = FileManager.default
        let a = bereinigt(alt), n = bereinigt(neu)
        var zahl = 0
        for u in eintraege(alt) {
            let name = u.lastPathComponent
            let ziel = u.deletingLastPathComponent().appending(path: n + name.dropFirst(a.count))
            try? fm.removeItem(at: ziel)
            if (try? fm.moveItem(at: u, to: ziel)) != nil { zahl += 1 }
        }
        if let p = defaults.string(forKey: "app.profil." + alt) {
            defaults.set(p, forKey: "app.profil." + neu)
            defaults.removeObject(forKey: "app.profil." + alt)
        }
        FortschrittMelder.umziehen(von: alt, nach: neu, defaults: defaults)
        if altbestand, !defaults.bool(forKey: "server.altbestand_zugeordnet") {
            defaults.set(true, forKey: "server.altbestand_zugeordnet")
            VersatzLager.altbestand(server: neu, defaults: defaults)
            if let e = defaults.stringArray(forKey: AuftragsLager.schluesselEigene) {
                defaults.set(e, forKey: AuftragsLager.schluesselEigene + "." + neu)
                defaults.removeObject(forKey: AuftragsLager.schluesselEigene)
            }
        }
        if aktiv == alt { aktiv = neu }
        Audit.app("Server-Schluessel umgezogen: \(alt) -> \(neu) (\(zahl) Zwischenspeicher)")
    }

    /// Server entfernt: seine Zwischenspeicher und Einstellungen loeschen
    static func loeschen(_ schluessel: String, adresse: String, defaults: UserDefaults = .standard) {
        for k in Set([schluessel, adresse]) {
            for u in eintraege(k) { try? FileManager.default.removeItem(at: u) }
            defaults.removeObject(forKey: "app.profil." + k)
            defaults.removeObject(forKey: AuftragsLager.schluesselEigene + "." + k)
            FortschrittMelder.vergessen(k, defaults: defaults)
        }
        VersatzLager.vergessen(server: schluessel, defaults: defaults)
    }

    /// Groesse der Zwischenspeicher eines Servers in Byte (Vorschau beim Entfernen)
    nonisolated static func groesse(_ schluessel: String) -> Int {
        let fm = FileManager.default
        var summe = 0
        for u in eintraege(schluessel) {
            if let e = fm.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let d as URL in e { summe += (try? d.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
            }
            summe += (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return summe
    }
}

/// Erreichbarkeit der gekoppelten Server fuer die Ampel der Serverwahl. Der eingetragene folgt dem VerbindungsWaechter,
/// die geparkten probt die Seite beim Oeffnen einmal (`GET /gesundheit`, sonst `GET /server`, ohne Token, Frist 5 s).
@Observable @MainActor
final class ServerWahlLager {
    enum Ampel: String, Sendable {
        /// erreichbar
        case gruen
        /// eine Probe laeuft bzw. der Waechter probt gerade
        case gelb
        /// nicht erreichbar
        case rot
        /// noch nicht geprobt
        case grau
    }

    /// Ampel je geparktem Server (Schluessel)
    private(set) var ampel: [String: Ampel] = [:]
    /// Fehlertext der letzten Probe je Server
    private(set) var fehler: [String: String] = [:]
    /// Meldung nach Wechseln oder Entfernen (Seite und `ansicht_lesen`)
    var meldung: String?
    /// Server, dessen Entfernen gerade bestaetigt werden soll (Dialog auf dem Bildschirm)
    var entfernenFrage: String?
    var offen = false

    /// Ampel eines Servers: der eingetragene aus dem Waechter, die anderen aus der letzten Probe
    func ampel(_ e: ServerVerbindung.Eingetragen, server: ServerVerbindung, waechter: VerbindungsWaechter) -> Ampel {
        if e.schluessel == server.schluessel {
            switch waechter.zustand {
            case .verbunden: return .gruen
            case .pruefe: return .gelb
            case .getrennt: return .rot
            }
        }
        return ampel[e.schluessel] ?? .grau
    }

    static func text(_ a: Ampel) -> String {
        switch a {
        case .gruen: String(localized: "erreichbar")
        case .gelb: String(localized: "wird geprüft")
        case .rot: String(localized: "nicht erreichbar")
        case .grau: String(localized: "unbekannt")
        }
    }

    /// Alle geparkten Server einmal proben (parallel)
    func pruefe(_ server: ServerVerbindung) async {
        let liste = server.weitere
        for w in liste { ampel[w.schluessel] = .gelb }
        // Parallel: je Server ein Task (auf dem MainActor, die Proben selbst warten im Netz)
        let laeufe = liste.map { w in (w.schluessel, Task { await Self.probe(w) }) }
        for (k, t) in laeufe {
            let f = await t.value
            ampel[k] = f == nil ? .gruen : .rot
            fehler[k] = f
        }
    }

    /// Eine Probe ohne Token mit dem Weg des Waechters (/gesundheit, aeltere Server /server): nil = erreichbar, sonst der Fehler
    static func probe(_ w: ServerVerbindung.Eingetragen) async -> String? {
        do {
            guard let v = VerbindungsWaechter.geteilt else { return "kein Waechter" }
            try await v.probe(w)
            return nil
        } catch {
            return (error as? SteuerFehler)?.meldung ?? "\(error)"
        }
    }

    /// Fuer `server_liste` und den Bildschirm
    func json(_ server: ServerVerbindung, waechter: VerbindungsWaechter) -> [JSONWert] {
        server.gekoppelte.map { e in
            let a = ampel(e, server: server, waechter: waechter)
            var o: [String: JSONWert] = ["name": .text(e.name), "adresse": .text(e.adresse), "schluessel": .text(e.schluessel),
                                         "aktiv": .bool(e.schluessel == server.schluessel), "ampel": .text(a.rawValue)]
            o["server_id"] = e.serverID.map(JSONWert.text) ?? .null
            if let f = fehler[e.schluessel], e.schluessel != server.schluessel { o["fehler"] = .text(f) }
            return .objekt(o)
        }
    }
}

/// Bildschirm "Server" (`server_wahl`): alle gekoppelten Server mit Name, Adresse und Ampel, "Wechseln", "Entfernen …"
/// (mit Bestaetigung) und "Weiteren Server koppeln …". Kennungen: `server_wahl:<schluessel>`, `server_umschalten:<schluessel>`,
/// `server_entfernen:<schluessel>`, `server_hinzufuegen`, `server_entfernen_bestaetigen`.
struct ServerWahlAnsicht: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    @Environment(Sitzung.self) private var sitzung
    @Environment(PlaybackEngine.self) private var engine
    @FocusState private var fokus: String?

    var body: some View {
        let lager = oberflaeche.serverWahl
        Form {
            Section {
                ForEach(server.gekoppelte, id: \.schluessel) { e in
                    zeile(e, lager: lager)
                }
                if server.gekoppelte.isEmpty { Text("Kein Server gekoppelt.").foregroundStyle(.nebentext) }
            } header: {
                Text("Gekoppelte Server")
            } footer: {
                Text("Die Mediathek zeigt immer einen Server. Fortschritt, Merkliste und Zwischenspeicher bleiben je Server getrennt.")
            }
            Section {
                Button("Weiteren Server koppeln …") {
                    oberflaeche.serverHinzufuegen(server)
                }
                .kennung("server_hinzufuegen")
            }
            if let m = lager.meldung {
                Section { Text(m).foregroundStyle(.nebentext) }
                    .kennung("server_wahl_meldung")
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("Server")
        .task { await lager.pruefe(server) }
        .confirmationDialog(Self.frage(server, lager), isPresented: Binding(get: { lager.entfernenFrage != nil },
                                                                          set: { if !$0 { lager.entfernenFrage = nil } }),
                            titleVisibility: .visible) {
            Button("Entfernen", role: .destructive) {
                guard let k = lager.entfernenFrage else { return }
                lager.entfernenFrage = nil
                Task { await oberflaeche.serverEntfernen(k, server: server, sitzung: sitzung, engine: engine) }
            }
            .kennung("server_entfernen_bestaetigen")
            Button("Abbrechen", role: .cancel) { lager.entfernenFrage = nil }
                .kennung("server_entfernen_abbrechen")
        } message: {
            Text(Self.hinweis(server, lager, melder: oberflaeche.fortschritt))
        }
        .fokusAbgleich($fokus)
    }

    @ViewBuilder
    private func zeile(_ e: ServerVerbindung.Eingetragen, lager: ServerWahlLager) -> some View {
        let aktiv = e.schluessel == server.schluessel
        let a = lager.ampel(e, server: server, waechter: oberflaeche.verbindung)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: a == .gruen ? "circle.fill" : a == .rot ? "exclamationmark.circle.fill" : "circle.dotted")
                    .foregroundStyle(a == .gruen ? Color.akzent : a == .rot ? Color.fehler : Color.nebentext)
                    .accessibilityHidden(true)
                Text(e.name).font(.headline)
                if aktiv { Text("aktiv").font(.caption).foregroundStyle(.nebentext) }
            }
            Text(e.adresse).font(.caption).monospaced().foregroundStyle(.nebentext)
            Text(ServerWahlLager.text(a)).font(.caption).foregroundStyle(a == .rot ? Color.fehler : Color.nebentext)
        }
        .accessibilityElement(children: .combine)
        .kennung("server_wahl:" + e.schluessel)
        if !aktiv {
            Button("Wechseln zu \(e.name)") {
                Task { await oberflaeche.serverUmschalten(e.schluessel, server: server, sitzung: sitzung, engine: engine) }
            }
            .steuerbar("server_umschalten:" + e.schluessel, fokus: $fokus)
        }
        Button("\(e.name) entfernen …", role: .destructive) { lager.entfernenFrage = e.schluessel }
            .steuerbar("server_entfernen:" + e.schluessel, fokus: $fokus)
    }

    static func frage(_ server: ServerVerbindung, _ lager: ServerWahlLager) -> String {
        let name = lager.entfernenFrage.flatMap { server.gekoppelter($0)?.name } ?? ""
        return String(localized: "\(name) entfernen?")
    }

    static func hinweis(_ server: ServerVerbindung, _ lager: ServerWahlLager, melder: FortschrittMelder?) -> String {
        guard let k = lager.entfernenFrage, let v = try? server.entfernenVorschau(k, ausstehend: melder?.ausstehend(k) ?? 0) else { return "" }
        return text(v)
    }

    /// Satz zur Vorschau (Dialog und Steuerung `server_entfernen`)
    static func text(_ v: ServerVerbindung.EntfernenVorschau) -> String {
        var s = String(localized: "Die Kopplung und alles Zwischengespeicherte dieses Servers werden auf diesem Gerät gelöscht. Am Server bleibt das Gerät eingetragen.")
        if v.ausstehend > 0 { s += " " + String(localized: "\(v.ausstehend) noch nicht gemeldete Fortschritte gehen verloren.") }
        if v.aktiv {
            s += " " + (v.danach.map { String(localized: "Danach zeigt die Mediathek \($0.name).") }
                        ?? String(localized: "Danach ist kein Server mehr eingetragen."))
        }
        return s
    }
}

/// Ausgabe der Vorschau fuer die Steuerung (`server_entfernen`)
@MainActor
enum ServerFassadeText {
    static func vorschau(_ v: ServerVerbindung.EntfernenVorschau) -> JSONWert {
        var o: [String: JSONWert] = ["probe": true, "name": .text(v.server.name), "adresse": .text(v.server.adresse),
                                     "schluessel": .text(v.server.schluessel), "aktiv": .bool(v.aktiv), "ausstehend": .ganz(v.ausstehend),
                                     "zwischenspeicher_bytes": .ganz(ServerSchluessel.groesse(v.server.schluessel)),
                                     "text": .text(ServerWahlAnsicht.text(v))]
        o["server_id"] = v.server.serverID.map(JSONWert.text) ?? .null
        if let d = v.danach { o["danach"] = ["name": .text(d.name), "adresse": .text(d.adresse), "schluessel": .text(d.schluessel)] }
        return .objekt(o)
    }
}
