import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import CineviaEngine
import Network

/// Verbindung zum Mediathek-Server nach protokoll/openapi.yaml: finden (Bonjour `_cinevia._tcp` und `_filmhort._tcp`),
/// Selbstauskunft, Kopplung per Code, Suche, Aushandeln. TLS: Fingerabdruck aus Bonjour oder beim
/// ersten Kontakt festgenagelt (Trust on first use), danach nur noch dieses Zertifikat.
@Observable @MainActor
final class ServerVerbindung {
    struct Eingetragen: Codable, Equatable {
        var adresse: String
        var name: String
        /// Schluessel-Fingerabdruck (SHA-256 des SPKI, Base64), wie das Protokoll pinnt; aeltere Eintraege: Zertifikat (hex)
        var fingerabdruck: String?
        var geraetID: String?
        /// Rechte des Tokens: aus `GET /ich` (beim Start und nach dem Koppeln), sonst laut Kopplung bzw. `-server-rechte`;
        /// nil, solange nichts bekannt ist
        var rechte: [String]?
        /// Name des Tokens am Server (`GET /ich`)
        var tokenName: String?
        /// Kennung des Servers (`GET /server` `server_id`), stabil ueber Neustarts und Adresswechsel; Schluessel fuer
        /// Zwischenspeicher und Einstellungen je Server (Stufe A, docs/spike-12-mehrere-server.md). Aeltere Eintraege haben
        /// sie noch nicht: dann gilt die Adresse, bis die App sie erfaehrt (`merkeAuskunft`, Umzug der Schluessel).
        var serverID: String?

        /// Schluessel fuer alles, was je Server liegt: `server_id`, sonst die Adresse
        var schluessel: String { serverID ?? adresse }
    }

    /// Woher `eingetragen.rechte` stammen
    enum RechteQuelle: String, Sendable {
        /// noch nicht gefragt bzw. Antwort steht aus
        case unbekannt
        /// `GET /ich`
        case server
        /// Server kennt `/ich` nicht (oder nicht erreichbar): Kopplungsergebnis, `-server-rechte` oder nichts
        case rueckfall
    }

    /// Stand der Rechte; die Oberflaeche zeigt Pflege-Knoepfe erst, wenn er nicht mehr `unbekannt` ist
    private(set) var rechteQuelle: RechteQuelle = .unbekannt

    private(set) var gefunden: [ServerEintrag] = []
    private(set) var eingetragen: Eingetragen? { didSet { ServerSchluessel.aktiv = eingetragen?.schluessel } }
    private(set) var gekoppelt = false
    /// Weitere gekoppelte Server (Spike 12, Prototyp der Serverwahl): geparkt, jeder mit seinem Token im Schluesselbund
    /// (Konto "token.<adresse>"). `umschalten` macht einen davon zum eingetragenen; die Mediathek zeigt immer nur einen.
    private(set) var weitere: [Eingetragen] = []
    /// Versatz je Fassung am Server (Versatz.swift): nil unbekannt, false = Route fehlt; je Serveradresse
    var versatzAmServer: Bool?
    @ObservationIgnored var versatzGeprueft: String?
    /// ID der offenen Kopplungsanfrage beim Server (die Oberflaeche zeigt dann das Codefeld).
    private(set) var offeneKopplung: String?
    /// Ablauf der offenen Kopplungsanfrage (`gueltig_bis`), fuer die Restzeit unter dem Codefeld.
    private(set) var kopplungGueltigBis: Date?
    @ObservationIgnored private var browser: [NWBrowser] = []
    /// Letzte Ergebnisse je Bonjour-Dienst (`Produkt.serverBonjourDienste`)
    @ObservationIgnored private var ergebnisseJeDienst: [String: Set<NWBrowser.Result>] = [:]
    /// Bonjour-Suche angehalten (meist: Lokales Netzwerk nicht erlaubt); die Oberflaeche zeigt dann einen Hinweis.
    private(set) var sucheBlockiert: String?
    @ObservationIgnored private var sucheNeustartGeplant = false
    @ObservationIgnored private let tokenAblage: SchluesselbundAblage
    @ObservationIgnored private let defaults: UserDefaults
    /// Server-Weg (Befehle vom Server); setzt die App nach dem Start.
    @ObservationIgnored var weg: GeraeteWeg?
    /// Testbetrieb (nur Debug, Startargumente): Token nur im Speicher, nichts wird gespeichert.
    @ObservationIgnored private var testToken: String?
    /// Verbunden mit dem eingebauten Demo-Katalog (DemoModus.swift); Hinweis in der Oberflaeche
    private(set) var istDemo = false
    /// Testbetrieb: Tokens der weiteren Server, nur im Speicher
    @ObservationIgnored private var testTokens: [String: String] = [:]
    @ObservationIgnored private let schluesselbund: String

    init(schluesselbund: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.schluesselbund = schluesselbund
        tokenAblage = SchluesselbundAblage(dienst: schluesselbund + ".server", konto: "token")
        #if DEBUG || TESTBETRIEB
        // Testbetrieb (-server): Schluesselbund nicht anfassen. Ein neu gebautes, ad hoc signiertes Programm loest sonst
        // fuer das alte Token eine Rueckfrage des Systems aus, die im Testlauf niemand beantwortet.
        if ProcessInfo.processInfo.arguments.contains("-server") { return }
        // Erststart nachstellen (UI-Test): gespeicherte Kopplung nicht laden
        if ProcessInfo.processInfo.arguments.contains("-ohne-server") { return }
        #endif
        if let d = defaults.data(forKey: "server.eingetragen") { eingetragen = try? JSONDecoder().decode(Eingetragen.self, from: d) }
        if case .gefunden = tokenAblage.lies() { gekoppelt = eingetragen != nil }
        if let d = defaults.data(forKey: "server.weitere") { weitere = (try? JSONDecoder().decode([Eingetragen].self, from: d)) ?? [] }
        ServerSchluessel.aktiv = eingetragen?.schluessel
    }

    // MARK: Mehrere Server (Stufe A der Serverwahl, docs/spike-12-mehrere-server.md)

    /// Schluessel des eingetragenen Servers (`server_id`, sonst Adresse) fuer Zwischenspeicher und Einstellungen
    var schluessel: String? { eingetragen?.schluessel }

    /// Alle gekoppelten Server: der eingetragene zuerst, dann die geparkten
    var gekoppelte: [Eingetragen] {
        (gekoppelt ? eingetragen.map { [$0] } ?? [] : []) + weitere
    }

    /// Geparktes Token: Konto "token.<server_id>" (bzw. "token.<adresse>" fuer Eintraege ohne Kennung)
    private func ablage(_ schluessel: String) -> SchluesselbundAblage {
        SchluesselbundAblage(dienst: schluesselbund + ".server", konto: "token." + schluessel)
    }

    /// Geparktes Token lesen: unter dem Schluessel, sonst unter der Adresse (Prototyp aus Sitzung 12)
    private func geparktesToken(_ w: Eingetragen) -> String? {
        if testToken != nil { return testTokens[w.schluessel] ?? testTokens[w.adresse] }
        for k in [w.schluessel, w.adresse] {
            if case .gefunden(let d) = ablage(k).lies() { return String(decoding: d, as: UTF8.self) }
        }
        return nil
    }

    private func loescheGeparktesToken(_ w: Eingetragen) {
        if testToken != nil { testTokens[w.schluessel] = nil; testTokens[w.adresse] = nil; return }
        ablage(w.schluessel).loesche()
        if w.adresse != w.schluessel { ablage(w.adresse).loesche() }
    }

    /// Einen gekoppelten Server per Adresse oder `server_id` finden (Steuerung, Elemente `server_umschalten:<schluessel>`)
    func gekoppelter(_ kennung: String) -> Eingetragen? {
        let k = kennung.hasSuffix("/") ? String(kennung.dropLast()) : kennung
        return gekoppelte.first { $0.schluessel == k || $0.serverID == k || $0.adresse == k }
    }

    /// Den eingetragenen, gekoppelten Server samt Token zu den weiteren legen (vor dem Wechsel auf einen anderen)
    private func parken() {
        guard let e = eingetragen, gekoppelt, let t = token else { return }
        if testToken != nil {
            testTokens[e.schluessel] = t
        } else {
            guard ablage(e.schluessel).schreibe(Data(t.utf8)) else { return }
        }
        weitere.removeAll { $0.schluessel == e.schluessel || $0.adresse == e.adresse }
        weitere.append(e)
        merkeWeitere()
        Audit.app("Server geparkt: \(e.name) \(e.adresse)")
    }

    private func merkeWeitere() {
        guard testToken == nil else { return }
        defaults.set(try? JSONEncoder().encode(weitere), forKey: "server.weitere")
    }

    /// Auf einen weiteren gekoppelten Server umschalten (Adresse oder `server_id`): der bisherige wird geparkt (bleibt
    /// gekoppelt), der gewaehlte eingetragen. Klappt auch, wenn der gewaehlte gerade nicht erreichbar ist (dann steht die
    /// Leiste); die Mediathek leert und laedt die App (`Oberflaeche.serverGewechselt`).
    func umschalten(adresse roh: String) throws -> Eingetragen {
        let kennung = roh.hasSuffix("/") ? String(roh.dropLast()) : roh
        if let e = eingetragen, gekoppelt, e.adresse == kennung || e.serverID == kennung { return e }
        guard let ziel = weitere.first(where: { $0.adresse == kennung || $0.serverID == kennung }) else {
            throw SteuerFehler("nicht_gefunden", "Kein weiterer gekoppelter Server mit dieser Adresse oder Kennung.", status: 404)
        }
        guard let neuesToken = geparktesToken(ziel) else {
            throw SteuerFehler("ablage", "Kein Token fuer diesen Server im Schluesselbund; neu koppeln.", status: 409)
        }
        weg?.beenden()
        parken()
        weitere.removeAll { $0.schluessel == ziel.schluessel }
        if testToken != nil {
            testTokens[ziel.schluessel] = nil
            testTokens[ziel.adresse] = nil
            testToken = neuesToken
        } else {
            guard tokenAblage.schreibe(Data(neuesToken.utf8)) else { throw SteuerFehler("ablage", "Token nicht im Schluesselbund ablegbar.", status: 500) }
            loescheGeparktesToken(ziel)
        }
        eingetragen = ziel
        gekoppelt = true
        ichZuletzt = nil
        rechteQuelle = .unbekannt
        versatzAmServer = nil
        versatzGeprueft = nil
        offeneKopplung = nil
        kopplungGueltigBis = nil
        merke()
        merkeWeitere()
        Audit.app("Server umgeschaltet: \(ziel.name) \(ziel.adresse)")
        starteWeg()
        Task { await ladeRechte() }
        return ziel
    }

    /// Einen weiteren (geparkten) Server vergessen
    func vergessen(adresse: String) {
        guard let w = weitere.first(where: { $0.adresse == adresse || $0.serverID == adresse }) else { return }
        weitere.removeAll { $0.schluessel == w.schluessel }
        loescheGeparktesToken(w)
        merkeWeitere()
    }

    /// `server_id` und Name aus der Selbstauskunft merken (eingetragener oder geparkter Server mit dieser Adresse). Erfaehrt
    /// die App die Kennung zum ersten Mal, ziehen Zwischenspeicher, Profil, ausstehender Fortschritt und geparktes Token
    /// von der Adresse auf die Kennung um (`ServerSchluessel.umziehen`); eine neue IP verliert danach nichts mehr.
    func merkeAuskunft(_ a: ServerAuskunft, adresse: String) {
        let id = a.serverId
        guard !id.isEmpty else { return }
        if var e = eingetragen, e.adresse == adresse {
            guard e.serverID != id else { return }
            let alt = e.schluessel
            e.serverID = id
            eingetragen = e
            merke()
            if alt != id, gekoppelt { ServerSchluessel.umziehen(von: alt, nach: id) }
            Audit.app("Server-Kennung gemerkt: \(e.name) \(id)")
        } else if let i = weitere.firstIndex(where: { $0.adresse == adresse }), weitere[i].serverID != id {
            let alt = weitere[i]
            weitere[i].serverID = id
            if testToken != nil {
                if let t = testTokens[alt.schluessel] { testTokens[id] = t; testTokens[alt.schluessel] = nil }
            } else if let t = geparktesToken(alt), ablage(id).schreibe(Data(t.utf8)) {
                ablage(alt.schluessel).loesche()
            }
            merkeWeitere()
            ServerSchluessel.umziehen(von: alt.schluessel, nach: id)
        }
    }

    /// Kennung des eingetragenen Servers nachholen (aeltere Eintraege): einmal `GET /server` ohne Token
    func kennungNachholen() async {
        guard let e = eingetragen, e.serverID == nil else { return }
        let c = MediathekClient(adresse: e.adresse, fingerabdruck: e.fingerabdruck, pruefung: true)
        guard let a = try? await c.sende("GET", "/server", frist: 10),
              let auskunft = try? JSONDecoder().decode(ServerAuskunft.self, from: a.daten) else { return }
        merkeAuskunft(auskunft, adresse: e.adresse)
        if let k = schluessel { VerbindungsWaechter.merkeFaehigkeit(auskunft, schluessel: k) }
    }

    /// Was `entfernen` taete (Vorschau fuer Bildschirm und Steuerung `server_entfernen`): Name, ob er der eingetragene ist,
    /// liegengebliebener Fortschritt, wohin die Mediathek danach wechselt
    struct EntfernenVorschau {
        var server: Eingetragen
        var aktiv: Bool
        var danach: Eingetragen?
        var ausstehend: Int
    }

    func entfernenVorschau(_ kennung: String, ausstehend: Int) throws -> EntfernenVorschau {
        guard let e = gekoppelter(kennung) else {
            throw SteuerFehler("nicht_gefunden", "Kein gekoppelter Server mit dieser Adresse oder Kennung.", status: 404)
        }
        let aktiv = e.schluessel == eingetragen?.schluessel
        return EntfernenVorschau(server: e, aktiv: aktiv, danach: aktiv ? weitere.first : nil, ausstehend: ausstehend)
    }

    /// Einen gekoppelten Server entfernen (nur nach Bestaetigung auf dem Bildschirm): Token weg, Zwischenspeicher und
    /// Einstellungen dieses Servers weg. War es der eingetragene, wird der erste weitere eingetragen (Ergebnis); sonst
    /// bleibt die App ohne Server. Am Server selbst bleibt das Geraet eingetragen (abmelden geht dort).
    @discardableResult
    func entfernen(_ kennung: String) throws -> Eingetragen? {
        guard let e = gekoppelter(kennung) else {
            throw SteuerFehler("nicht_gefunden", "Kein gekoppelter Server mit dieser Adresse oder Kennung.", status: 404)
        }
        var neu: Eingetragen?
        if e.schluessel == eingetragen?.schluessel {
            if let w = weitere.first, geparktesToken(w) != nil {
                // Erst umschalten (parkt den zu entfernenden), dann den geparkten vergessen
                neu = try umschalten(adresse: w.serverID ?? w.adresse)
                vergessen(adresse: e.adresse)
            } else {
                trennen()
            }
        } else {
            vergessen(adresse: e.adresse)
        }
        ServerSchluessel.loeschen(e.schluessel, adresse: e.adresse)
        Audit.app("Server entfernt: \(e.name) \(e.adresse)")
        return neu
    }

    #if DEBUG || TESTBETRIEB
    /// Testbetrieb: einen zweiten gekoppelten Server mit Token im Speicher dazulegen (`-server2`, `-server2-token`)
    func testbetriebWeiterer(adresse roh: String, token t: String) async {
        let adresse = roh.hasSuffix("/") ? String(roh.dropLast()) : roh
        var name = defaults.string(forKey: "testbetrieb.name." + adresse) ?? adresse
        var id = defaults.string(forKey: "testbetrieb.id." + adresse)
        if let a = try? await MediathekClient(adresse: adresse, fingerabdruck: nil, pruefung: true).sende("GET", "/server"),
           let auskunft = try? JSONDecoder().decode(ServerAuskunft.self, from: a.daten) {
            name = auskunft.name
            id = auskunft.serverId
            defaults.set(name, forKey: "testbetrieb.name." + adresse)
            defaults.set(id, forKey: "testbetrieb.id." + adresse)
        }
        var w = Eingetragen(adresse: adresse, name: name, fingerabdruck: nil, geraetID: nil)
        w.serverID = id
        testTokens[w.schluessel] = t
        weitere.removeAll { $0.adresse == adresse }
        weitere.append(w)
    }
    #endif

    // MARK: Finden

    func starteSuche() {
        guard browser.isEmpty else { return }
        for dienst in Produkt.serverBonjourDienste {
            let b = NWBrowser(for: .bonjourWithTXTRecord(type: dienst, domain: nil), using: .tcp)
            b.browseResultsChangedHandler = { [weak self] ergebnisse, _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.ergebnisseJeDienst[dienst] = ergebnisse
                    await self.uebernimm(self.ergebnisseJeDienst.values.flatMap { $0 })
                }
            }
            // Vor der Erlaubnis "Lokales Netzwerk" (macOS 15+, iOS 14+) bleibt der Browser in .waiting(PolicyDenied)
            // haengen und erholt sich nach dem Erlauben nicht immer von selbst: dann neu starten (Befund Mac 15.12.).
            b.stateUpdateHandler = { [weak self] zustand in
                Task { @MainActor in self?.browserZustand(zustand, dienst: dienst) }
            }
            b.start(queue: .main)
            browser.append(b)
        }
    }

    private func browserZustand(_ zustand: NWBrowser.State, dienst: String) {
        switch zustand {
        case .ready:
            sucheBlockiert = nil
        case .waiting(let fehler), .failed(let fehler):
            sucheBlockiert = "\(dienst): \(fehler)"
            sucheNeuStarten(nach: .seconds(3))
        default:
            break
        }
    }

    /// Alle Browser verwerfen und neu anlegen, z. B. wenn die App wieder vorn ist (Erlaubnis evtl. inzwischen erteilt).
    func sucheNeuStarten(nach pause: Duration = .zero) {
        guard !sucheNeustartGeplant else { return }
        sucheNeustartGeplant = true
        Task { @MainActor in
            if pause > .zero { try? await Task.sleep(for: pause) }
            sucheNeustartGeplant = false
            let alt = browser
            browser = []
            alt.forEach { $0.cancel() }
            starteSuche()
        }
    }

    /// Ergebnisse aller Dienste; ein Server, der unter beiden Diensten antwortet, erscheint einmal (server_id, sonst Adresse).
    private func uebernimm(_ ergebnisse: [NWBrowser.Result]) async {
        var liste: [ServerEintrag] = []
        for e in ergebnisse {
            guard case .service(let name, _, _, _) = e.endpoint else { continue }
            var fp: String?, id: String?
            if case .bonjour(let txt) = e.metadata {
                fp = txt["schluessel_fingerabdruck"] ?? txt["fingerprint"]
                // Server ab 753438e: server_id im TXT (stabil ueber Adresswechsel); erkennt gekoppelte Server ohne Verbindung
                id = txt["server_id"].flatMap { $0.isEmpty ? nil : $0 }
            }
            guard let hostPort = await Self.aufloesen(e.endpoint) else { continue }
            let adresse = "https://\(hostPort)"
            let istEingetragen = eingetragen.map { $0.adresse == adresse || (id != nil && $0.serverID == id) } ?? false
            liste.append(ServerEintrag(name: name, adresse: adresse, herkunft: "bonjour", fingerabdruck: fp,
                                       verbunden: istEingetragen, gekoppelt: gekoppelt && istEingetragen, serverId: id,
                                       schluessel: id ?? adresse))
        }
        var ids = Set<String>(), adressen = Set<String>()
        liste = liste.filter { e in
            let s = e.schluessel ?? e.adresse
            let neu = !ids.contains(s) && !adressen.contains(e.adresse)
            ids.insert(s); adressen.insert(e.adresse)
            return neu
        }
        gefunden = liste.sorted { $0.name < $1.name }
    }

    /// Bonjour-Dienst zu host:port (kurz verbinden, Gegenstelle ablesen).
    nonisolated static func aufloesen(_ e: NWEndpoint) async -> String? {
        let c = NWConnection(to: e, using: .tcp)
        let einmal = Einmal()
        return await withCheckedContinuation { k in
            c.stateUpdateHandler = { z in
                switch z {
                case .ready:
                    var s: String?
                    // IPv4 ohne "%en0" (sonst ist die URL ungueltig), IPv6 mit Zone als %25
                    if case .hostPort(let h, let p) = c.currentPath?.remoteEndpoint { s = BonjourAdresse.hostPort(h, p) }
                    if einmal.einmal() { k.resume(returning: s) }
                    c.cancel()
                case .failed, .cancelled:
                    if einmal.einmal() { k.resume(returning: nil) }
                default: break
                }
            }
            c.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                if einmal.einmal() { k.resume(returning: nil) }
                c.cancel()
            }
        }
    }

    var liste: [ServerEintrag] {
        // Gleiche server_id wie ein gekoppelter Server: dessen Adresse (sonst zwei Eintraege, Befund Lauf AQ, offen.md 2a);
        // verbunden/gekoppelt hier neu, denn `gefunden` stammt evtl. von vor dem Koppeln
        let bekannte = ([eingetragen].compactMap { $0 } + weitere).map { (serverId: $0.serverID, adresse: $0.adresse) }
        var l = BonjourAdresse.zuordnen(gefunden, bekannte: bekannte).map { e -> ServerEintrag in
            var x = e
            if x.adresse == eingetragen?.adresse {
                x.geraetId = eingetragen?.geraetID; x.serverWeg = weg?.status.text
                x.verbunden = true; x.gekoppelt = gekoppelt
            }
            return x
        }
        if let e = eingetragen, !l.contains(where: { $0.adresse == e.adresse }) {
            l.insert(ServerEintrag(name: e.name, adresse: e.adresse, herkunft: "eingetragen", fingerabdruck: e.fingerabdruck,
                                   verbunden: true, gekoppelt: gekoppelt, geraetId: e.geraetID, serverWeg: weg?.status.text), at: 0)
        }
        for w in weitere {
            if let i = l.firstIndex(where: { $0.adresse == w.adresse }) {
                l[i].gekoppelt = true
                l[i].herkunft = "weiterer"
                l[i].geraetId = w.geraetID
            } else {
                l.append(ServerEintrag(name: w.name, adresse: w.adresse, herkunft: "weiterer", fingerabdruck: w.fingerabdruck,
                                       verbunden: false, gekoppelt: true, geraetId: w.geraetID))
            }
        }
        // Kennung und Schluessel der gekoppelten (eingetragen und geparkt)
        for e in ([eingetragen].compactMap { $0 } + weitere) {
            if let i = l.firstIndex(where: { $0.adresse == e.adresse }) {
                l[i].serverId = e.serverID
                if l[i].gekoppelt { l[i].schluessel = e.schluessel }
            }
        }
        return l
    }

    // MARK: Server-Weg

    /// Geraete-Zugang fuer den Server-Weg, wenn gekoppelt.
    var konto: GeraeteWeg.Konto? {
        guard let e = eingetragen, gekoppelt, let id = e.geraetID, let token else { return nil }
        return GeraeteWeg.Konto(adresse: e.adresse, fingerabdruck: e.fingerabdruck, token: token, geraetID: id)
    }

    /// Verbindet den Server-Weg, wenn ein Konto da ist (Start, nach dem Koppeln, Vordergrund).
    func starteWeg() {
        guard let weg, let k = konto else { return }
        weg.starte(k)
    }

    var client: MediathekClient? {
        eingetragen.map { MediathekClient(adresse: $0.adresse, fingerabdruck: $0.fingerabdruck, token: gekoppelt ? token : nil) }
    }

    // MARK: Verbinden, koppeln

    func verbinden(adresse roh: String, fingerabdruck: String?) async throws -> ServerEintrag {
        let adresse = roh.hasSuffix("/") ? String(roh.dropLast()) : roh
        let fp = fingerabdruck ?? gefunden.first { $0.adresse == adresse }?.fingerabdruck
            ?? (eingetragen?.adresse == adresse ? eingetragen?.fingerabdruck : nil)
            ?? weitere.first { $0.adresse == adresse }?.fingerabdruck
        let antwort = try await MediathekClient(adresse: adresse, fingerabdruck: fp, pruefung: true).sende("GET", "/server")
        let auskunft = try JSONDecoder().decode(ServerAuskunft.self, from: antwort.daten)
        // Schon gekoppelt (geparkt, gleiche Kennung oder Adresse): umschalten statt neu koppeln; eine neue Adresse desselben
        // Servers (gleiche `server_id`, gleicher Schluessel) uebernimmt der Eintrag
        if let i = weitere.firstIndex(where: { $0.serverID == auskunft.serverId || $0.adresse == adresse }) {
            let w = weitere[i]
            if let pin = w.fingerabdruck, let gesehen = antwort.gesehenSchluessel ?? antwort.gesehen,
               !SchluesselFingerabdruck.gleich(pin, gesehen) {
                throw SteuerFehler("fingerabdruck", "Der Server benutzt einen anderen Schluessel als beim Koppeln.", status: 409)
            }
            weitere[i].adresse = adresse
            weitere[i].name = auskunft.name
            weitere[i].serverID = auskunft.serverId
            merkeWeitere()
            _ = try umschalten(adresse: auskunft.serverId)
            Audit.app("Server gewaehlt (schon gekoppelt): \(auskunft.name) \(adresse)")
            return liste.first { $0.adresse == adresse }!
        }
        // Gepinnt wird der Schluessel (uebersteht die Erneuerung des Zertifikats). Meldet der Server einen anderen als
        // den, mit dem er spricht, stimmt etwas nicht.
        if let gemeldet = auskunft.schluesselFingerabdruck, let gesehen = antwort.gesehenSchluessel,
           !SchluesselFingerabdruck.gleich(gemeldet, gesehen) {
            throw SteuerFehler("fingerabdruck", "Server meldet einen anderen Schluessel, als er benutzt.", status: 409)
        }
        let pin = fp.flatMap { SchluesselFingerabdruck.istSchluessel($0) ? $0 : nil } ?? antwort.gesehenSchluessel ?? fp ?? antwort.gesehen
        var neu = Eingetragen(adresse: adresse, name: auskunft.name, fingerabdruck: pin, geraetID: nil)
        neu.serverID = auskunft.serverId
        if eingetragen?.serverID == auskunft.serverId, eingetragen?.adresse != adresse, gekoppelt {
            // Derselbe gekoppelte Server unter einer neuen Adresse: Adresse nachziehen, Kopplung bleibt
            eingetragen?.adresse = adresse
            eingetragen?.name = auskunft.name
            merke()
            Audit.app("Server-Adresse nachgezogen: \(auskunft.name) \(adresse)")
            starteWeg()
            return liste.first { $0.adresse == adresse }!
        }
        if neu.adresse != eingetragen?.adresse {
            weg?.beenden()
            // Der bisherige bleibt als weiterer gekoppelter Server (umschalten), statt sein Token zu loeschen
            parken()
            weitere.removeAll { $0.adresse == adresse }
            merkeWeitere()
            tokenAblage.loesche()
            gekoppelt = false
            eingetragen = neu
        } else {
            eingetragen?.name = neu.name
            eingetragen?.fingerabdruck = neu.fingerabdruck
            merke()
            merkeAuskunft(auskunft, adresse: adresse)
        }
        merke()
        Audit.app("Server eingetragen: \(auskunft.name) \(adresse)")
        return liste.first { $0.adresse == adresse }!
    }

    /// Die offene Anfrage gilt nicht mehr (abgelaufen, verworfen, Server neu gestartet): Oberflaeche zeigt "Neuen Code anfordern"
    func kopplungVergessen() {
        offeneKopplung = nil
        kopplungGueltigBis = nil
    }

    func koppeln(code: String?, geraet: Geraet) async throws -> JSONWert {
        guard let e = eingetragen else { throw SteuerFehler("kein_server", "Erst server_verbinden.") }
        let c = MediathekClient(adresse: e.adresse, fingerabdruck: e.fingerabdruck)
        if let code {
            guard let id = offeneKopplung else { throw SteuerFehler("ungueltige_anfrage", "Erst ohne code anfragen.", status: 409) }
            let r = try await c.kopplungBestaetigen(id, code: code)
            guard tokenAblage.schreibe(Data(r.token.utf8)) else { throw SteuerFehler("ablage", "Token nicht im Schluesselbund ablegbar.", status: 500) }
            eingetragen?.geraetID = r.geraetId
            eingetragen?.rechte = r.rechte.map(\.rawValue)
            gekoppelt = true
            offeneKopplung = nil
            kopplungGueltigBis = nil
            merke()
            Audit.app("Mit Server gekoppelt: \(e.name) als \(r.geraetId), Rechte \(r.rechte.map(\.rawValue).joined(separator: ","))")
            starteWeg()
            rechteQuelle = .unbekannt
            Task { await ladeRechte() }
            return ["status": "gekoppelt", "geraet_id": .text(r.geraetId), "rechte": .liste(r.rechte.map { .text($0.rawValue) })]
        }
        // Die Anfrage meldet das Geraet mit seinen Faehigkeiten an; der Server legt es beim Bestaetigen an.
        let a = PairingAnfrage(geraetName: geraet.name, geraetArt: geraet.art, plattform: geraet.plattform,
                               client: Programm(name: Produkt.name, version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"),
                               faehigkeiten: geraet.faehigkeiten)
        let (v, _) = try await c.kopplungAnfragen(a)
        offeneKopplung = v.id
        kopplungGueltigBis = Self.zeitpunkt(v.gueltigBis)
        return ["status": .text(v.status.rawValue), "id": .text(v.id), "gueltig_bis": .text(v.gueltigBis),
                "hinweis": "Der Server zeigt jetzt einen Code; server_koppeln mit code aufrufen."]
    }

    /// `GET /ich`, geteilt: eine laufende Abfrage wird abgewartet, eine Antwort gilt 5 s (Rechte und Profile fragen beim
    /// Start beide)
    func ich() async throws -> Ich {
        if let t = ichLaeuft { return try await t.value }
        if let (i, um) = ichZuletzt, Date().timeIntervalSince(um) < 5 { return i }
        guard let c = client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.") }
        let t = Task { @MainActor in try await c.json(Ich.self, "GET", "/ich") }
        ichLaeuft = t
        defer { ichLaeuft = nil }
        let i = try await t.value
        ichZuletzt = (i, Date())
        return i
    }
    @ObservationIgnored private var ichLaeuft: Task<Ich, Error>?
    @ObservationIgnored private var ichZuletzt: (Ich, Date)?

    /// `GET /ich`: Name und Rechte des eigenen Tokens. Ersetzt, was die Kopplung oder `-server-rechte` sagten; kennt der
    /// Server den Endpunkt nicht (aeltere Fassung) oder antwortet er nicht, bleiben diese als Rueckfall.
    @discardableResult
    func ladeRechte() async -> RechteQuelle {
        guard gekoppelt, let c = client else { return rechteQuelle }
        do {
            let ich = try await ich()
            eingetragen?.rechte = ich.rechte.map(\.rawValue)
            eingetragen?.tokenName = ich.name
            if let g = ich.geraetId, eingetragen?.geraetID == nil { eingetragen?.geraetID = g }
            merke()
            rechteQuelle = .server
        } catch {
            rechteQuelle = .rueckfall
        }
        return rechteQuelle
    }

    /// Demo-Modus: mit dem Beispielserver im Prozess verbinden (DemoModus.swift), nur im Speicher wie der Testbetrieb.
    /// Trennen beendet die Demo; nach einem Neustart steht die App wieder ohne Server da.
    func demo(adresse: String, token: String) async throws {
        _ = try await testbetrieb(adresse: adresse, token: token, pin: nil)
        istDemo = true
    }

    /// Server mit einem fertigen Token (`-server`, `-server-token` im Testbetrieb; Demo-Modus), nur im
    /// Speicher; Schluesselbund und gespeicherter Eintrag bleiben unberuehrt. Ohne `pin` gilt der erste gesehene Schluessel.
    /// Aus dem Testbetrieb (Startargumente) nur im Debug/Release-Test erreichbar. (`token anlegen` am Server), nur im
    func testbetrieb(adresse roh: String, token t: String, pin: String?, rechte: [String]? = nil) async throws -> ServerAuskunft {
        let adresse = roh.hasSuffix("/") ? String(roh.dropLast()) : roh
        let antwort: MediathekClient.Antwort
        do {
            antwort = try await MediathekClient(adresse: adresse, fingerabdruck: pin, pruefung: true).sende("GET", "/server")
        } catch let f as SteuerFehler where f.istVerbindungsfehler {
            // Server weg beim Start (Kaltstart ohne Server, VerbindungTests): wie ein gekoppeltes Geraet mit dem letzten
            // Stand weiter; der VerbindungsWaechter probt
            testToken = t
            eingetragen = Eingetragen(adresse: adresse, name: defaults.string(forKey: "testbetrieb.name." + adresse) ?? adresse,
                                      fingerabdruck: pin, geraetID: nil, rechte: rechte,
                                      serverID: defaults.string(forKey: "testbetrieb.id." + adresse))
            gekoppelt = true
            rechteQuelle = .unbekannt
            ServerErreichbarkeit.geteilt.erneutMelden(adresse)
            throw f
        }
        let auskunft = try JSONDecoder().decode(ServerAuskunft.self, from: antwort.daten)
        VerbindungsWaechter.merkeFaehigkeit(auskunft, schluessel: auskunft.serverId)
        defaults.set(auskunft.name, forKey: "testbetrieb.name." + adresse)
        defaults.set(auskunft.serverId, forKey: "testbetrieb.id." + adresse)
        testToken = t
        eingetragen = Eingetragen(adresse: adresse, name: auskunft.name, fingerabdruck: pin ?? antwort.gesehenSchluessel, geraetID: nil,
                                  rechte: rechte, serverID: auskunft.serverId)
        gekoppelt = true
        rechteQuelle = .unbekannt
        return auskunft
    }

    func trennen() {
        ichZuletzt = nil
        if testToken != nil {
            testToken = nil
            istDemo = false
            eingetragen = nil
            gekoppelt = false
            return
        }
        weg?.beenden()
        tokenAblage.loesche()
        eingetragen = nil
        gekoppelt = false
        merke()
    }

    nonisolated static func zeitpunkt(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    /// Der Server hat ein Recht verweigert (403): fuer die Oberflaeche merken
    func merkeRechte(ohne recht: String) {
        guard var e = eingetragen else { return }
        if rechteQuelle == .unbekannt { rechteQuelle = .rueckfall }
        // Erst lesen, dann schreiben: `eingetragen?.rechte = (eingetragen?.rechte …)` liest waehrend des Schreibzugriffs
        // (Exklusivitaetskonflikt, Absturz bei 403 auf PATCH /einstellungen im Vollstaendigkeitslauf)
        e.rechte = (e.rechte ?? ["lesen", "abspielen", "steuern", "pflegen"]).filter { $0 != recht }
        eingetragen = e
        merke()
    }

    private func merke() {
        guard testToken == nil else { return }
        defaults.set(eingetragen.flatMap { try? JSONEncoder().encode($0) }, forKey: "server.eingetragen")
    }

    var token: String? {
        if let testToken { return testToken }
        if case .gefunden(let d) = tokenAblage.lies() { return String(decoding: d, as: UTF8.self) }
        return nil
    }

    // MARK: Katalog

    func suche(_ text: String, grenze: Int) async throws -> [Treffer] {
        guard gekoppelt, let c = client else { return [] }
        let abfrage = [URLQueryItem(name: "limit", value: String(min(grenze, 100)))] + (text.isEmpty ? [] : [URLQueryItem(name: "suche", value: text)])
        let s = try await c.json(Suchergebnis.self, "GET", "/titel", abfrage: abfrage)
        // Reihenfolge des Servers (Guete), dazu worueber er traf (`treffer_grund`) wie an der Kachel
        return s.eintraege.map {
            var t = Treffer(art: "titel", name: $0.titel, titelId: $0.id, jahr: $0.jahr)
            t.trefferGrund = $0.trefferGrund?.rawValue
            t.originaltitel = $0.originaltitel
            t.serie = $0.serie.map { "\($0.titel) \(Serie.kurz($0))" }
            t.hinweis = Trefferhinweis.text($0)
            return t
        }
    }

    /// Ziel fuer die Engine: URL, Kopfzeilen (Token) und eine URLSession mit festgenageltem Schluessel.
    struct Abspielziel {
        var url: URL
        var kopf: [String: String]
        var sitzung: URLSession?
        var dateiID: String?
        /// Wie die Fassung gewaehlt wurde (Aushandeln oder Rueckfall), fuer Protokoll und Diagnose
        var wahl: String = ""
        /// Blu-ray-Abbild: Hauptplaylist laut Katalog (`technik.playlist`), sonst waehlt die Engine
        var playlist: String?
        /// Speicherort, von dem der Server liefert (Angebot `speicherort_id` bzw. `?speicherort=`); nil = Server waehlt
        var speicherort: String?
        /// Anzeigegroesse laut Server (`technik.video.anzeige_*`), wenn sie von der Pixelgroesse abweicht: die Engine nimmt
        /// sie als Seitenverhaeltnis, wenn der Datenstrom keines traegt (DVD-Abbild ohne PAR)
        var anzeige: (breite: Int, hoehe: Int)?
        /// Untertitel des gewaehlten Angebots (`Angebot.untertitel`); darin die Untertiteldateien (Weg `webvtt`/`datei`)
        var untertitel: [Angebot.Untertitel]?
        /// UHD-Abbild auch als HLS vom Server (`HLSAbbild`): die Engine spielt dann ueber AVPlayer, `url` ist der Rueckfall
        var hls: URL?
        /// Begleitton (Auftrag Engine 54): Tonspuren der Fassung aus einer Tondatei des Servers (`audio[].datei_id`, `url`)
        var begleitton: [BegleittonSpur] = []
    }

    /// Anzeigegroesse einer Fassung, nur wenn sie von der Pixelgroesse abweicht (sonst gibt es nichts nachzutragen)
    static func anzeige(_ d: Datei?) -> (breite: Int, hoehe: Int)? {
        guard let v = d?.technik.video, let ab = v.anzeigeBreite, let ah = v.anzeigeHoehe, ab > 0, ah > 0,
              ab != v.breite || ah != v.hoehe else { return nil }
        return (ab, ah)
    }

    /// Fragt beim Server nach der passenden Fassung (`Fassungswahl`: Range, gewuenschte Datei, bei Glaettung zuerst
    /// eine 60p-Fassung). Kennt der Server `/wiedergabe/aushandeln` nicht (404 auf den Pfad), geht es direkt ueber
    /// `/dateien/{id}/stream` der gewuenschten bzw. ersten Fassung.
    func abspielAdresse(titel: String, datei: String?, geraet: Geraet, sprachen: [String],
                        glaettung: Bool = false) async throws -> Abspielziel {
        guard let e = eingetragen, gekoppelt, let c = client, let f = geraet.faehigkeiten else {
            throw SteuerFehler("kein_server", "Kein gekoppelter Server; erst server_verbinden und server_koppeln.")
        }
        // Sprachen in ISO 639-2/B wie die Spuren des Servers (Einstellung "deu" -> "ger", "fra" -> "fre", "de" -> "ger")
        var b: [String] = []
        for s in sprachen.compactMap(Sprachcode.normalisiere) where !b.contains(s) { b.append(s) }
        let a = AushandelnAnfrage(titelId: titel, geraetId: e.geraetID, faehigkeiten: f, sprachen: b.isEmpty ? nil : b)
        let antwort: AushandelnAntwort
        do {
            // DTS nur eingeschraenkt (eigener Kern-Decoder): `faehigkeiten.audio_eingeschraenkt`, damit der Server den
            // Begleitton vorzieht (Auftrag Engine 54, Punkt 1; additiv, aeltere Server ueberlesen das Feld)
            antwort = try await c.json(AushandelnAntwort.self, "POST", "/wiedergabe/aushandeln", koerper: Begleitton.anfrage(a))
        } catch let fehler as SteuerFehler where fehler.status == 404 && fehler.code == "nicht_gefunden"
                                            && (fehler.serverMeldung?.code == "pfad_unbekannt" || fehler.meldung.contains("Pfad")) {
            let id: String
            if let datei { id = datei } else {
                let t = try await c.json(Titel.self, "GET", "/titel/\(titel)")
                let reihe = DVDFassung.reihenfolge(t.fassungen, kannMPEG2: f.video.contains(.mpeg2))
                guard let erste = reihe.first(where: { $0.speicherorte.contains(where: \.erreichbar) }) ?? reihe.first else {
                    throw SteuerFehler("format_nicht_verfuegbar", "Titel hat keine Fassung.")
                }
                id = erste.id
            }
            var z = try streamZiel(datei: id)
            z.wahl = "ohne Aushandeln (Server kennt /wiedergabe/aushandeln nicht)"
            z.anzeige = Self.anzeige(try? await self.datei(id))
            return z
        }
        // Bildraten der Fassungen nur holen, wenn es etwas zu waehlen gibt (ohne MPEG-2 auch, wenn die gewuenschte
        // Fassung fehlt: dann vielleicht ihre Umwandlung)
        let kannMPEG2 = f.video.contains(.mpeg2)
        var fassungen: [Datei] = []
        if datei == nil ? antwort.angebote.count > 1 : !kannMPEG2 && !antwort.angebote.contains(where: { $0.dateiId == datei }) {
            fassungen = (try? await c.json(Titel.self, "GET", "/titel/\(titel)"))?.fassungen ?? []
        }
        let wahl = Fassungswahl.waehle(antwort, fassungen: fassungen, datei: datei, glaettung: glaettung, kannMPEG2: kannMPEG2)
        // DVD ohne MPEG-2 und noch ohne Umwandlung: der Server schlaegt `video_umwandeln` vor; die Detailseite zeigt die Karte
        if wahl == nil, let v = antwort.vorschlag, v.auftrag?.art == .videoUmwandeln {
            throw SteuerFehler("umwandlung_noetig", "Diese DVD muss fuer dieses Geraet einmal umgewandelt werden: \(v.text) "
                               + "(auftrag_anlegen mit titel_id \(titel)).", status: 409,
                               serverMeldung: Meldung(v.textCode ?? "vorschlag_video_umwandeln",
                                                      (v.textWerte ?? [:]).merging(["datei_id": .text(v.auftrag?.dateiId ?? "")]) { a, _ in a }),
                               anzeige: String(localized: "Diese DVD muss für dieses Gerät einmal umgewandelt werden."))
        }
        // Kein Speicherort erreichbar (verfuegbar_grund): klare Meldung mit dem Grund aus der Titelliste statt "keine Fassung
        // passt"; nichts wird wiederholt
        if wahl == nil, !antwort.abgelehnt.isEmpty,
           antwort.vorschlag?.aktion == .quellePruefen || antwort.abgelehnt.allSatisfy({ $0.gruende.contains { $0.code == .quelleOffline } }) {
            throw Verfuegbarkeit.nichtVerfuegbar(titel: titel, grund: Verfuegbarkeit.grund(titel) ?? "")
        }
        guard let wahl, let ziel = URL(string: wahl.angebot.url, relativeTo: URL(string: e.adresse))?.absoluteURL else {
            let liste = antwort.abgelehnt.flatMap { $0.gruende.map(\.text) }
            let gruende = liste.isEmpty ? "keine Fassung passt" : liste.joined(separator: "; ")
            // Oberflaeche: dieselben Gruende in der Sprache der App (Meldungscodes des Servers)
            let uebersetzt = antwort.abgelehnt.flatMap { $0.gruende.map(\.anzeige) }
            let anzeige = uebersetzt.isEmpty ? String(localized: "Nicht abspielbar: keine Fassung passt.")
                                             : String(localized: "Nicht abspielbar: \(uebersetzt.joined(separator: "; "))")
            throw SteuerFehler("format_nicht_verfuegbar", "Nicht abspielbar: \(gruende)", anzeige: anzeige)
        }
        var kopf: [String: String] = [:]
        if let token { kopf["Authorization"] = "Bearer \(token)" }
        let gewaehlt = wahl.angebot
        if fassungen.isEmpty, gewaehlt.container == .img || gewaehlt.container == .iso || gewaehlt.container == nil {
            fassungen = (try? await c.json(Titel.self, "GET", "/titel/\(titel)"))?.fassungen ?? []
        }
        let pl = fassungen.first { $0.id == gewaehlt.dateiId }?.technik.playlist
        let playlist = pl?.name
        // Engine: Blu-ray-Playlist als Dateiname ("00800.mpls"), DVD-Titel als Nummer (Server: "titel-3", nummer 3)
        let enginePlaylist: String? = pl.flatMap { p in
            p.name.lowercased().hasSuffix(".mpls") ? p.name : p.name.lowercased().hasPrefix("titel-") ? String(p.nummer) : nil
        }
        var text = "Aushandeln: \(gewaehlt.dateiId) \(gewaehlt.art.rawValue) \(gewaehlt.eignung.rawValue) \(gewaehlt.hdrEffektiv?.rawValue ?? "-")"
        if let r = wahl.bildrate { text += String(format: " %.3f fps", r) }
        text += ", \(wahl.grund)"
        if let ein = gewaehlt.einschraenkungen, !ein.isEmpty { text += " [\(ein.map(\.text).joined(separator: "; "))]" }
        if let playlist { text += ", Playlist \(playlist)" }
        // Begleitton: Tonspuren aus der Tondatei (andere `datei_id` als die Fassung)
        let begleitton = Begleitton.spuren(gewaehlt, basis: URL(string: e.adresse))
        if !begleitton.isEmpty {
            text += ", Begleitton " + begleitton.map { "\($0.sprache ?? "und") \($0.dateiID ?? "?")#\($0.spur)" }.joined(separator: " ")
        }
        let ort = gewaehlt.speicherortId
            ?? URLComponents(url: ziel, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "speicherort" }?.value
        if let ort { text += ", Ort \(ort)" }
        // Seitenverhaeltnis des Servers als Rueckfall der Engine; ohne geladene Fassungen eine Anfrage `GET /dateien/{id}`
        let gewaehlteDatei: Datei? = if let d = fassungen.first(where: { $0.id == gewaehlt.dateiId }) { d }
                                     else { try? await self.datei(gewaehlt.dateiId) }
        let anzeige = Self.anzeige(gewaehlteDatei)
        if let anzeige { text += ", Anzeige \(anzeige.breite)x\(anzeige.hoehe)" }
        let dateien = (gewaehlt.untertitel ?? []).filter { $0.datei != nil || $0.spur >= UntertitelDateienVomServer.ersteSpur }
        if !dateien.isEmpty { text += ", Untertiteldateien " + dateien.map { "\($0.spur) \($0.weg.rawValue)" }.joined(separator: " ") }
        // UHD-Abbild: zweites Aushandeln fuer den System-Player (HLS-Remux des Servers, Auftrag Engine 52)
        var hls: URL?
        if HLSAbbild.eingeschaltet, HLSAbbild.kommtInFrage(gewaehlt, datei: gewaehlteDatei) {
            let a2 = AushandelnAnfrage(titelId: titel, geraetId: e.geraetID, faehigkeiten: HLSAbbild.faehigkeiten(f),
                                       sprachen: b.isEmpty ? nil : b)
            if let antwort2 = try? await c.json(AushandelnAntwort.self, "POST", "/wiedergabe/aushandeln", koerper: Begleitton.anfrage(a2)),
               let r = HLSAbbild.angebot(antwort2, datei: gewaehlt.dateiId),
               let u = URL(string: r.url, relativeTo: URL(string: e.adresse))?.absoluteURL {
                hls = u
                text += ", HLS-Remux \(r.hdrEffektiv?.rawValue ?? "-")"
                let hlsTon = (r.audio ?? []).filter { Begleitton.istBegleitton($0, in: r) }
                if !hlsTon.isEmpty { text += " mit Begleitton \(hlsTon.compactMap(\.sprache).joined(separator: ","))" }
                if let ein = r.einschraenkungen, !ein.isEmpty { text += " [\(ein.map(\.text).joined(separator: "; "))]" }
            } else {
                text += ", kein HLS-Angebot (Server ohne hls_abbild?)"
            }
        }
        return Abspielziel(url: ziel, kopf: kopf, sitzung: abspielSitzung, dateiID: gewaehlt.dateiId, wahl: text,
                           playlist: enginePlaylist, speicherort: ort, anzeige: anzeige, untertitel: gewaehlt.untertitel, hls: hls,
                           begleitton: begleitton)
    }

    /// Original einer Fassung per HTTP Range (`GET /dateien/{id}/stream`), Token im Kopf; mit `speicherort` von genau
    /// diesem Ort (sonst waehlt der Server den schnellsten erreichbaren).
    func streamZiel(datei: String, speicherort: String? = nil) throws -> Abspielziel {
        guard let e = eingetragen, gekoppelt, let token else {
            throw SteuerFehler("kein_server", "Kein gekoppelter Server; erst server_verbinden und server_koppeln.")
        }
        let pfad = datei.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? datei
        var k = URLComponents(string: e.adresse + "/api/v1/dateien/\(pfad)/stream")
        if let speicherort { k?.queryItems = [URLQueryItem(name: "speicherort", value: speicherort)] }
        guard let url = k?.url else {
            throw SteuerFehler("ungueltige_anfrage", "Serveradresse unlesbar.", status: 400)
        }
        return Abspielziel(url: url, kopf: ["Authorization": "Bearer \(token)"], sitzung: abspielSitzung, dateiID: datei,
                           speicherort: speicherort)
    }

    @ObservationIgnored private var _abspielSitzung: (schluessel: String, sitzung: URLSession)?

    /// URLSession fuer den Bereichsleser der Engine, mit festgenageltem Schluessel; eine je Server und Pin.
    var abspielSitzung: URLSession? {
        guard let e = eingetragen, e.adresse.hasPrefix("https") else { return nil }
        let schluessel = e.adresse + "|" + (e.fingerabdruck ?? "")
        if let a = _abspielSitzung, a.schluessel == schluessel { return a.sitzung }
        _abspielSitzung?.sitzung.finishTasksAndInvalidate()
        let k = URLSessionConfiguration.ephemeral
        k.httpMaximumConnectionsPerHost = 4
        k.timeoutIntervalForRequest = 30
        let s = URLSession(configuration: k, delegate: Nagel(e.fingerabdruck), delegateQueue: nil)
        _abspielSitzung = (schluessel, s)
        return s
    }

    final class Einmal: @unchecked Sendable {
        private let sperre = NSLock()
        private var erledigt = false
        func einmal() -> Bool {
            sperre.withLock {
                if erledigt { return false }
                erledigt = true
                return true
            }
        }
    }
}
