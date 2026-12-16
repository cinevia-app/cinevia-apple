import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Observation

/// Der Server-Weg: Die App ist beim Mediathek-Server als Geraet gekoppelt (geraet_id + Token aus der
/// Kopplung), haelt `/ereignisse` offen und fuehrt `geraet.befehl` mit demselben Katalog aus wie die
/// direkte Steuerung. Den Zustand meldet sie per `PUT /geraete/{id}/zustand`: bei einem Wechsel des
/// Status sofort, sonst hoechstens einmal je Sekunde.
///
/// Solange die SSE-Verbindung steht, gilt das Geraet beim Server als `verbunden`. `anhalten` meldet
/// den letzten Zustand und schliesst sie; der Server sieht das Geraet dann als nicht erreichbar
/// (`geraet.getrennt`, Befehle an es bekommen 409).
@MainActor @Observable
public final class GeraeteWeg {
    public enum Status: Equatable, Sendable {
        case aus
        case verbindet
        case verbunden
        /// Verbindung verloren, naechster Versuch in `sekunden`.
        case wartet(sekunden: Int, grund: String)
        /// Bewusst angehalten (Hintergrund, Nutzer).
        case angehalten(String)
        /// Token oder Geraet unbekannt: neu koppeln.
        case abgelehnt(String)

        public var text: String {
            switch self {
            case .aus: "aus"
            case .verbindet: "verbindet"
            case .verbunden: "verbunden"
            case .wartet(let s, let g): "getrennt (\(g)), neuer Versuch in \(s) s"
            case .angehalten(let g): "angehalten (\(g))"
            case .abgelehnt(let g): "abgelehnt (\(g))"
            }
        }
    }

    /// Geraete-Zugang beim Server.
    public struct Konto: Sendable, Equatable {
        public var adresse: String
        public var fingerabdruck: String?
        public var token: String
        public var geraetID: String

        public init(adresse: String, fingerabdruck: String?, token: String, geraetID: String) {
            self.adresse = adresse
            self.fingerabdruck = fingerabdruck
            self.token = token
            self.geraetID = geraetID
        }

        var client: MediathekClient { MediathekClient(adresse: adresse, fingerabdruck: fingerabdruck, token: token) }
    }

    public private(set) var status: Status = .aus
    /// Zuletzt ausgefuehrter Befehl (Anzeige, Tests).
    public private(set) var letzterBefehl: String?
    public private(set) var letzterFehler: String?
    /// Zahl der Zustandsmeldungen an den Server.
    public private(set) var meldungen = 0

    @ObservationIgnored private let app: any AppSteuerung
    @ObservationIgnored private let katalog: @MainActor () -> SteuerKatalog
    @ObservationIgnored private var konto: Konto?
    @ObservationIgnored private var verbindung: Task<Void, Never>?
    @ObservationIgnored private var melder: Task<Void, Never>?
    @ObservationIgnored private var letzteID: String?
    @ObservationIgnored private var gemeldet: Wiedergabezustand?
    @ObservationIgnored private var gemeldetUm: ContinuousClock.Instant?
    /// Abstand der Zustandspruefung; der Server bekommt trotzdem hoechstens eine Meldung je `mindestabstand`.
    @ObservationIgnored var takt: Duration = .milliseconds(250)
    @ObservationIgnored var mindestabstand: Duration = .seconds(1)
    /// Ereignisse `server.…` aus demselben Strom (Neustart-Ankuendigung, Erweiterung `neustart_ankuendigung`): die App
    /// zeigt "Server startet in n s neu". Der Server schickt sie an jeden Strom; der Filter nimmt `server.` dazu.
    /// Ebenso `zuordnung.geaendert` (ein anderes Geraet oder der Abgleich hat eine Zuordnung geaendert): die App laedt
    /// Titel, Pruefliste, Bilder und Mediathek nach, ohne Neustart.
    @ObservationIgnored public var serverEreignis: (@MainActor (SSEEreignis) -> Void)?
    /// Filter des Ereignisstroms (Praefix erlaubt)
    static let ereignisTypen = ["geraet.befehl", "server.", "zuordnung.geaendert"]
    /// Wie die Proben der App bei "Server weg" (VerbindungsWaechter): 2, 4, 8 … 60 s
    @ObservationIgnored var wartezeiten: [Int] = [2, 4, 8, 16, 32, 60]

    /// Der Server ist ein Aufrufer mit Rolle `steuern`: er reicht nur Steuerbefehle und Starts durch.
    static let serverZugang = Zugang(id: "server", name: "Mediathek-Server", rolle: .steuern, erstellt: Date(), ablauf: nil,
                                     herkunft: "server", salz: Data(), pruefsumme: Data())

    public init(app: any AppSteuerung, katalog: @escaping @MainActor () -> SteuerKatalog) {
        self.app = app
        self.katalog = katalog
    }

    public var laeuft: Bool { verbindung != nil }

    /// Verbindet (oder verbindet neu) mit diesem Konto. Kehrt sofort zurueck; der Zustand steht in `status`.
    public func starte(_ k: Konto) {
        if konto != k { letzteID = nil }
        konto = k
        verbindung?.cancel()
        melder?.cancel()
        letzterFehler = nil
        status = .verbindet
        verbindung = Task { [weak self] in await self?.halteVerbindung(k) }
        melder = Task { [weak self] in await self?.meldeSchleife(k) }
    }

    /// Meldet den letzten Zustand und schliesst die Verbindung. Der Server sieht das Geraet danach als
    /// getrennt. `starte` mit demselben Konto setzt fort (mit Last-Event-ID).
    public func anhalten(_ grund: String) async {
        guard let k = konto, verbindung != nil else {
            status = konto == nil ? .aus : .angehalten(grund)
            return
        }
        verbindung?.cancel()
        melder?.cancel()
        verbindung = nil
        melder = nil
        status = .angehalten(grund)
        await melde(k, erzwungen: true)
        Audit.info("Server-Weg angehalten: \(grund)")
    }

    /// Vergisst das Konto (Server getrennt).
    public func beenden() {
        verbindung?.cancel()
        melder?.cancel()
        verbindung = nil
        melder = nil
        konto = nil
        letzteID = nil
        gemeldet = nil
        status = .aus
    }

    // MARK: Verbindung

    private func halteVerbindung(_ k: Konto) async {
        var versuch = 0
        while !Task.isCancelled {
            status = .verbindet
            do {
                try await faehigkeitenMelden(k)
                let strom = k.client.ereignisse(typen: Self.ereignisTypen, letzteID: letzteID) { [weak self] in
                    Task { @MainActor in
                        guard let self, !Task.isCancelled, self.konto == k, self.verbindung != nil else { return }
                        self.status = .verbunden
                        Audit.info("Server-Weg verbunden: \(k.adresse) als \(k.geraetID)")
                        await self.melde(k, erzwungen: true)
                    }
                }
                for try await e in strom {
                    versuch = 0
                    if let id = e.id { letzteID = id }
                    await verarbeite(e, k)
                }
                if Task.isCancelled { return }
                throw SteuerFehler("server_fehler", "Ereignisstrom beendet", status: 502)
            } catch {
                if Task.isCancelled { return }
                let f = error as? SteuerFehler
                letzterFehler = f?.meldung ?? "\(error)"
                if let f, [401, 403, 404].contains(f.status) {
                    status = .abgelehnt(f.meldung)
                    Audit.warnung("Server-Weg abgelehnt: \(f.meldung)")
                    verbindung = nil
                    melder?.cancel()
                    return
                }
                let s = wartezeiten[min(versuch, wartezeiten.count - 1)]
                versuch += 1
                status = .wartet(sekunden: s, grund: f?.meldung ?? "\(error)")
                try? await Task.sleep(for: .seconds(s))
            }
        }
    }

    /// Faehigkeiten aus der Engine an das Geraet beim Server (`PATCH /geraete/{id}`). 401/403 heisst neu
    /// koppeln. Alles andere blockiert die Verbindung nicht, auch 404: Server ohne `/geraete`-Routen (der
    /// Pi-Server, Stand 08.11.2026) liefern dort "Unbekannter Pfad". Ein geloeschtes Geraet erkennt der
    /// Weg an der SSE-Verbindung (401/403/404 dort). Die Faehigkeiten hat der Server aus der Kopplung.
    private func faehigkeitenMelden(_ k: Konto) async throws {
        guard let f = app.geraet().faehigkeiten else { return }
        do {
            _ = try await k.client.sende("PATCH", "/geraete/\(k.geraetID)", koerper: try JSONEncoder().encode(GeraetAenderung(faehigkeiten: f)))
        } catch let e as SteuerFehler where ![401, 403].contains(e.status) {
            letzterFehler = "Faehigkeiten nicht gemeldet: \(e.meldung)"
            Audit.warnung("Faehigkeiten nicht gemeldet: \(e.meldung)")
        }
    }

    // MARK: Befehle

    private func verarbeite(_ e: SSEEreignis, _ k: Konto) async {
        if e.typ.hasPrefix("server.") || e.typ == Ereignistyp.zuordnungGeaendert.rawValue {
            serverEreignis?(e)
            return
        }
        guard e.typ == Ereignistyp.geraetBefehl.rawValue else { return }
        guard let w = try? JSONWert.lies(Data(e.daten.utf8)), case let daten = w["daten"] ?? w else {
            Audit.warnung("Server-Weg: Ereignis \(e.id ?? "?") unlesbar")
            return
        }
        guard daten["geraet_id"]?.text == k.geraetID, let befehl = daten["befehl"], befehl.objekt != nil else { return }
        let befehlID = daten["befehl_id"]?.text ?? e.id ?? "?"
        await fuehreAus(befehl, id: befehlID)
        await melde(k, erzwungen: true)
    }

    /// `starten` (WiedergabeStart) wird zu wiedergabe_starten (+ untertitel_waehlen), alles andere ist ein
    /// Steuerbefehl fuer wiedergabe_steuern. Ausgefuehrt mit Aufrufer "server", Rolle steuern.
    func fuehreAus(_ befehl: JSONWert, id: String) async {
        let art = befehl["befehl"]?.text ?? "?"
        letzterBefehl = "\(id) \(art)"
        var schritte: [(String, JSONWert)] = []
        if art == "starten" {
            var a: [String: JSONWert] = [:]
            for (von, nach) in [("titel_id", "titel_id"), ("datei_id", "datei_id"), ("position", "position"),
                                ("audio_spur", "audio_spur"), ("audio_sprache", "audio_sprache")] {
                if let v = befehl[von], !v.istNull { a[nach] = v }
            }
            schritte.append(("wiedergabe_starten", .objekt(a)))
            if let s = befehl["untertitel_spur"], !s.istNull {
                schritte.append(("untertitel_waehlen", ["spur": s]))
            } else if let s = befehl["untertitel_sprache"], !s.istNull {
                schritte.append(("untertitel_waehlen", ["sprache": s]))
            }
        } else {
            schritte.append(("wiedergabe_steuern", befehl))
        }
        let kat = katalog()
        let wer = Aufrufer(zugang: Self.serverZugang, adresse: konto?.adresse, weg: "server")
        for (name, argumente) in schritte {
            guard let w = kat.werkzeug(name) else {
                letzterFehler = "Werkzeug \(name) fehlt"
                return
            }
            do {
                let e = try await Aufrufer.$aktuell.withValue(wer) { try await w.fuehreAus(argumente) }
                if e.istFehler {
                    letzterFehler = "\(art): \(e.text)"
                    return
                }
            } catch {
                letzterFehler = "\(art): \((error as? WerkzeugFehler)?.meldung ?? "\(error)")"
                return
            }
        }
        letzterFehler = nil
    }

    // MARK: Zustand

    private func meldeSchleife(_ k: Konto) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: takt)
            if status == .verbunden { await melde(k, erzwungen: false) }
        }
    }

    /// Meldet den Zustand, wenn er sich geaendert hat: Statuswechsel sofort, sonst hoechstens einmal je
    /// `mindestabstand`. `erzwungen`: nach Befehlen, beim Verbinden und beim Anhalten.
    func melde(_ k: Konto, erzwungen: Bool) async {
        let z = app.zustand()
        let jetzt = ContinuousClock.now
        if !erzwungen, let g = gemeldet {
            if Self.gleich(g, z) { return }
            let wechsel = g.status != z.status
            if !wechsel, let u = gemeldetUm, jetzt - u < mindestabstand { return }
        }
        gemeldet = z
        gemeldetUm = jetzt
        do {
            _ = try await k.client.sende("PUT", "/geraete/\(k.geraetID)/zustand", koerper: try JSONEncoder().encode(z), frist: 5)
            meldungen += 1
        } catch {
            letzterFehler = "Zustand nicht gemeldet: \((error as? SteuerFehler)?.meldung ?? "\(error)")"
        }
    }

    /// Gleich bis auf die Zeit der Meldung.
    static func gleich(_ a: Wiedergabezustand, _ b: Wiedergabezustand) -> Bool {
        var x = a, y = b
        x.zeit = ""
        y.zeit = ""
        return x == y
    }
}
