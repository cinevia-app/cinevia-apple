import CineviaEngine
import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import SwiftUI

// Neustart mit Ansage (Auftrag Engine 26, Punkt 3; Server-Sitzung 42, Erweiterung `neustart_ankuendigung`). Vor jedem
// Neustart (bisher: Einspielen einer Aktualisierung) schickt der Server `server.neustart_angekuendigt` mit `sekunden`
// (10, mit laufendem Stream 30) an jeden Ereignisstrom, auch gleich nach dem Oeffnen mit der Restzeit; scheitert das
// Einspielen, folgt `server.neustart_abgesagt`. Die App zeigt "Server startet in n s neu" ueber der Wiedergabe und in der
// Mediathek, die Wiedergabe haelt die Stelle und verbindet neu (die Engine wartet statt 60 s bis 5 min), die Mediathek
// laedt nach der Rueckkehr frisch (VerbindungsWaechter).
//
// Woher die Ereignisse kommen: ist die App als Geraet gekoppelt, aus dem Strom des Server-Wegs (`GeraeteWeg`, Filter um
// `server.` erweitert; kein zweiter Strom zum Pi). Ohne Geraete-Konto (Token von Hand, Tests) haelt die App einen eigenen
// Strom mit `typen=server.,zuordnung.geaendert`, aber nur, wenn der Server die Erweiterung nennt. Derselbe Strom bringt
// `zuordnung.geaendert` (Zuordnung.swift, `Oberflaeche.zuordnungGeaendert`).

@Observable @MainActor
final class NeustartAnzeige {
    enum Zustand: String {
        case keiner
        /// Angekuendigt, die Zeit laeuft
        case angekuendigt
        /// Die Zeit ist um: der Server spielt ein und startet neu, bis er wieder antwortet
        case laeuft
    }

    private(set) var zustand: Zustand = .keiner
    /// Fruehester Zeitpunkt des Neustarts (Uhr dieses Geraets: Empfang + `sekunden`)
    private(set) var um: Date?
    private(set) var version: String?
    private(set) var grund: String?
    private(set) var angekuendigt = 0
    private(set) var abgesagt = 0
    /// Neustarts, nach denen der Server wieder antwortete
    private(set) var wiederDa = 0
    /// Dauer von der Ansage bis zur Rueckkehr (Sekunden)
    private(set) var letzteDauer: Double?
    private(set) var letztesEnde: Date?
    /// Woher die Ereignisse kommen: geraet (Server-Weg), eigen (eigener Strom), aus
    private(set) var strom = "aus"
    /// Nach diesem Neustart schon einmal von selbst neu geoeffnet (hoechstens einmal je Ansage)
    @ObservationIgnored var wiederaufgenommen = false

    /// So lange wartet die Engine waehrend eines angekuendigten Neustarts auf den Server (sonst 60 s): Einspielen und
    /// Start am Pi dauern laenger als ein gewoehnlicher Neustart, und er ist angesagt, kommt also wieder.
    static let ueberbrueckung: TimeInterval = 300
    /// Ohne Rueckkehr gilt die Ansage nach dieser Zeit als erledigt (der Hinweis soll nicht ewig stehen)
    static let hoechstens: TimeInterval = 900
    /// Der Server ging nach der Ansage nie weg: nach dieser Zeit ist der Hinweis erledigt
    static let ohneAusfall: TimeInterval = 90

    @ObservationIgnored private weak var server: ServerVerbindung?
    @ObservationIgnored private weak var oberflaeche: Oberflaeche?
    @ObservationIgnored private weak var weg: GeraeteWeg?
    @ObservationIgnored private weak var sitzung: Sitzung?
    @ObservationIgnored private var ablauf: Task<Void, Never>?
    @ObservationIgnored private var eigenerStrom: Task<Void, Never>?
    @ObservationIgnored private var fristVorher: TimeInterval?
    @ObservationIgnored private var beginn: Date?
    @ObservationIgnored private var stromRiss = false
    /// Fuer Tests (`-neustart-takt`): Abstand der Proben nach der Ansage
    @ObservationIgnored var takt: Double = 2

    var aktiv: Bool { zustand != .keiner }

    func starte(server: ServerVerbindung, oberflaeche: Oberflaeche, weg: GeraeteWeg, sitzung: Sitzung) {
        self.server = server
        self.oberflaeche = oberflaeche
        self.weg = weg
        self.sitzung = sitzung
        weg.serverEreignis = { [weak self] e in self?.ereignis(e) }
        stromPruefen()
    }

    // MARK: Ereignisstrom

    /// Beim Start, nach Koppeln oder Serverwechsel, im Vordergrund und nach einer Rueckkehr des Servers: braucht es den
    /// eigenen Strom?
    func stromPruefen() {
        guard let server else { return }
        if server.konto != nil {
            eigenerStrom?.cancel()
            eigenerStrom = nil
            strom = "geraet"
            return
        }
        guard server.gekoppelt, server.client != nil else {
            eigenerStrom?.cancel()
            eigenerStrom = nil
            strom = "aus"
            return
        }
        guard eigenerStrom == nil else { return }
        eigenerStrom = Task { [weak self] in await self?.halteStrom() }
    }

    /// Im Hintergrund schliessen iOS und tvOS die Verbindung ohnehin
    func anhalten() {
        eigenerStrom?.cancel()
        eigenerStrom = nil
        if strom == "eigen" { strom = "aus" }
    }

    private func halteStrom() async {
        let warten: [Double] = [5, 10, 30, 60]
        var versuch = 0
        while !Task.isCancelled {
            guard let server, server.konto == nil, server.gekoppelt, let c = server.client else { break }
            do {
                // Nur, wenn der Server die Erweiterung nennt (kein Strom zu aelteren Servern)
                let a = try await c.json(ServerAuskunft.self, "GET", "/server")
                guard a.erweiterungen.contains(where: { $0.rawValue == "neustart_ankuendigung" }) else {
                    strom = "aus"
                    Startargumente.log("NEUSTART kein Ereignisstrom: Server ohne neustart_ankuendigung")
                    break
                }
                strom = "eigen"
                // Dazu Aenderungen der Zuordnung (anderes Geraet, Abgleich): Titel, Bilder und Suche frisch (Zuordnung.swift)
                for try await e in c.ereignisse(typen: ["server.", "zuordnung.geaendert"], letzteID: nil) {
                    versuch = 0
                    ereignis(e)
                }
                if Task.isCancelled { return }
                stromRiss = true
            } catch {
                if Task.isCancelled { return }
                stromRiss = true
            }
            try? await Task.sleep(for: .seconds(warten[min(versuch, warten.count - 1)]))
            versuch += 1
        }
        if !Task.isCancelled { eigenerStrom = nil }
    }

    /// Ein Ereignis `server.…` oder `zuordnung.geaendert` (aus dem Server-Weg oder dem eigenen Strom)
    func ereignis(_ e: SSEEreignis) {
        guard let w = try? JSONWert.lies(Data(e.daten.utf8)) else { return }
        let daten = w["daten"] ?? w
        switch e.typ {
        case "server.neustart_angekuendigt":
            // `sekunden` ist die Restzeit bei der Zustellung (der Server nennt sie spaet geoeffneten Stroemen neu); die
            // absolute Zeit `um` haengt an der Uhr des Servers und dient nur als Ersatz
            var sek = daten["sekunden"]?.zahl
            if sek == nil, let um = daten["um"]?.text.flatMap(ServerVerbindung.zeitpunkt) { sek = um.timeIntervalSinceNow }
            ankuendigen(sekunden: sek ?? 10, version: daten["version"]?.text, grund: daten["grund"]?.text)
        case "server.neustart_abgesagt":
            absagen(grund: daten["grund"]?.text)
        case "zuordnung.geaendert":
            if let id = daten["titel_id"]?.text, let server { oberflaeche?.zuordnungGeaendert([id], server: server, von: "ereignis") }
        default:
            break
        }
    }

    func ankuendigen(sekunden: Double, version: String?, grund: String?) {
        let s = max(0, min(sekunden, 3600))
        let neu = Date().addingTimeInterval(s)
        if zustand == .keiner {
            angekuendigt += 1
            beginn = Date()
            wiederaufgenommen = false
            stromRiss = false
            // Die Wiedergabe soll den Neustart ueberbruecken: Frist der Engine verlaengern, bis er vorbei ist
            let netz = NetzWiederverbindung.geteilt
            if fristVorher == nil { fristVorher = netz.frist }
            netz.frist = max(netz.frist, s + Self.ueberbrueckung)
        } else if zustand == .laeuft {
            // Der Server ist schon dabei; eine spaete Wiederholung aendert nichts
            return
        }
        zustand = .angekuendigt
        um = neu
        self.version = version
        self.grund = grund
        Startargumente.log("NEUSTART angekuendigt in \(Int(s.rounded())) s (\(grund ?? "-")\(version.map { ", Fassung \($0)" } ?? ""))")
        ablauf?.cancel()
        ablauf = Task { [weak self] in await self?.verlauf(bis: neu) }
    }

    func absagen(grund: String?) {
        guard zustand != .keiner else { return }
        abgesagt += 1
        ablauf?.cancel()
        ablauf = nil
        Startargumente.log("NEUSTART abgesagt (\(grund ?? "-"))")
        beenden(wiederDa: false)
        if sitzung?.spielt != true {
            oberflaeche?.zeigeMeldung(String(localized: "Der Server startet doch nicht neu."), kennung: "neustart_abgesagt", sekunden: 6)
        }
    }

    /// Bis zur genannten Zeit warten, dann proben, bis der Server weg war und wieder antwortet
    private func verlauf(bis: Date) async {
        let rest = bis.timeIntervalSinceNow
        if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
        guard !Task.isCancelled else { return }
        zustand = .laeuft
        let start = Date()
        var warWeg = false
        while !Task.isCancelled, Date().timeIntervalSince(start) < Self.hoechstens {
            await oberflaeche?.verbindung.jetztVersuchen()
            if Task.isCancelled { return }
            let getrennt = oberflaeche?.verbindung.getrennt ?? false
            // Auch ein gerissener Ereignisstrom zeigt den Neustart (ein Neustart zwischen zwei Proben)
            let riss = stromRiss || (strom == "geraet" && weg.map { $0.laeuft && $0.status != .verbunden } == true)
            if getrennt || riss { warWeg = true }
            if warWeg, !getrennt { break }
            if !warWeg, Date().timeIntervalSince(start) > Self.ohneAusfall { break }
            try? await Task.sleep(for: .seconds(takt))
        }
        guard !Task.isCancelled else { return }
        Startargumente.log("NEUSTART \(warWeg ? "vorbei, Server wieder da" : "kam nicht") nach \(Int(Date().timeIntervalSince(beginn ?? start))) s")
        ablauf = nil
        beenden(wiederDa: warWeg)
        if warWeg, sitzung?.spielt != true {
            oberflaeche?.zeigeMeldung(String(localized: "Der Server läuft wieder."), kennung: "neustart_fertig", sekunden: 6)
        }
    }

    private func beenden(wiederDa da: Bool) {
        zustand = .keiner
        um = nil
        letztesEnde = Date()
        letzteDauer = beginn.map { Date().timeIntervalSince($0) }
        if da { wiederDa += 1 }
        // Die Engine verbindet vielleicht noch (naechster Versuch bis 16 s spaeter): die lange Frist erst danach zuruecknehmen
        if let vorher = fristVorher {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(da ? 60 : 0))
                // Inzwischen neu angekuendigt: die lange Frist bleibt, die urspruengliche bleibt gemerkt
                guard let self, self.zustand == .keiner else { return }
                NetzWiederverbindung.geteilt.frist = vorher
                self.fristVorher = nil
            }
        }
        stromPruefen()
    }

    // MARK: Anzeige

    func text(_ jetzt: Date = Date()) -> String? {
        switch zustand {
        case .keiner:
            return nil
        case .angekuendigt:
            let n = um.map { max(0, Int($0.timeIntervalSince(jetzt).rounded(.up))) } ?? 0
            return n > 0 ? String(localized: "Server startet in \(n) s neu") : String(localized: "Server startet neu …")
        case .laeuft:
            return String(localized: "Server startet neu …")
        }
    }

    /// Fuer die Steuerung (`verbindung_lesen`, Feld `neustart`)
    func json() -> JSONWert {
        var o: [String: JSONWert] = [
            "zustand": .text(zustand.rawValue),
            "angekuendigt": .ganz(angekuendigt),
            "abgesagt": .ganz(abgesagt),
            "wieder_da": .ganz(wiederDa),
            "strom": .text(strom),
            "frist_wiedergabe": .zahl(NetzWiederverbindung.geteilt.frist),
        ]
        o["in_sekunden"] = zustand == .angekuendigt ? um.map { .zahl(max(0, ($0.timeIntervalSinceNow * 10).rounded() / 10)) } ?? .null : .null
        o["um"] = um.map { .text(VerbindungsWaechter.iso($0)) } ?? .null
        o["version"] = version.map(JSONWert.text) ?? .null
        o["grund"] = grund.map(JSONWert.text) ?? .null
        o["letzte_dauer"] = letzteDauer.map { .zahl(($0 * 10).rounded() / 10) } ?? .null
        o["text"] = text().map(JSONWert.text) ?? .null
        return .objekt(o)
    }
}

/// Hinweis "Server startet in n s neu": ueber der Mediathek und ueber der Wiedergabe, nicht fokussierbar
struct NeustartLeiste: View {
    let anzeige: NeustartAnzeige
    var aufBild = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { z in
            if let t = anzeige.text(z.date) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath").accessibilityHidden(true)
                    Text(t).monospacedDigit()
                }
                .font(.callout)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(aufBild ? AnyShapeStyle(.black.opacity(0.6)) : AnyShapeStyle(.regularMaterial), in: Capsule())
                .foregroundStyle(aufBild ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .padding(.top, aufBild ? 44 : 8)
                .accessibilityElement(children: .combine)
                .kennung("neustart_angekuendigt")
            }
        }
        .allowsHitTesting(false)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

@MainActor
enum NeustartUeberbrueckung {
    /// Die Wiedergabe ist waehrend oder kurz nach einem angekuendigten Neustart gescheitert (die Engine hat aufgegeben,
    /// oder der neue Server nimmt den alten Zugang der Adresse nicht mehr): warten, bis der Server wieder da ist, und
    /// denselben Titel an derselben Stelle neu oeffnen. Hoechstens einmal je Ansage; scheitert auch das, bleibt der
    /// Fehler mit "Erneut versuchen" stehen.
    @discardableResult
    static func pruefe(server: ServerVerbindung, sitzung: Sitzung, engine: PlaybackEngine, einstellungen: AppEinstellungen,
                       oberflaeche: Oberflaeche) async -> Bool {
        let n = oberflaeche.neustart
        guard case .failed = engine.state, let t = sitzung.titelID, !n.wiederaufgenommen,
              n.aktiv || n.letztesEnde.map({ Date().timeIntervalSince($0) < 120 }) == true else { return false }
        n.wiederaufgenommen = true
        Startargumente.log("NEUSTART Wiedergabe \(t) gescheitert, oeffne nach der Rueckkehr neu")
        let ende = Date().addingTimeInterval(NeustartAnzeige.hoechstens)
        while n.aktiv, Date() < ende { try? await Task.sleep(for: .seconds(1)) }
        guard case .failed = engine.state, sitzung.titelID == t else { return false }
        WiedergabeErneut.versuchen(server: server, sitzung: sitzung, engine: engine, einstellungen: einstellungen,
                                   verbindung: oberflaeche.verbindung)
        return true
    }
}
