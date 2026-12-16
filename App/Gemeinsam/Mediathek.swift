import CineviaEngine
import FilmhortProtokoll
import FilmhortSteuerung
import Foundation

// Mediathek: Titel vom gekoppelten Server lesen, Spielbarkeit je Spur, Wiedergabestand melden.
// Endpunkte nach protokoll/openapi.yaml: GET /titel (suche, limit, nach), GET /titel/{id}, GET/PUT /fortschritt/{id}.

extension ServerVerbindung {
    struct Seite {
        var eintraege: [TitelKurz]
        var weiter: Cursor?
        var gesamt: Int?
    }

    private func gekoppelterClient() throws -> MediathekClient {
        guard gekoppelt, let c = client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.") }
        return c
    }

    /// Eine Seite der Titelliste; `nach` ist der Cursor der vorigen Seite, `art` filtert (etwa nur Filme).
    func titelSeite(suche: String, nach: Cursor?, grenze: Int = 50, art: TitelArt? = nil,
                    kriterien: TitelListe.Kriterien = .init(), fsk: Int? = nil) async throws -> Seite {
        var abfrage = [URLQueryItem(name: "limit", value: String(grenze))]
        let s = suche.trimmingCharacters(in: .whitespaces)
        if !s.isEmpty { abfrage.append(URLQueryItem(name: "suche", value: s)) }
        if let g = kriterien.genre { abfrage.append(URLQueryItem(name: "genre", value: g)) }
        if let j = kriterien.jahrVon { abfrage.append(URLQueryItem(name: "jahr_von", value: String(j))) }
        if let j = kriterien.jahrBis { abfrage.append(URLQueryItem(name: "jahr_bis", value: String(j))) }
        if let o = kriterien.sortierung { abfrage.append(URLQueryItem(name: "sortierung", value: o)) }
        if let fsk { abfrage.append(URLQueryItem(name: "fsk", value: String(fsk))) }
        if let art { abfrage.append(URLQueryItem(name: "art", value: art.rawValue)) }
        if let nach { abfrage.append(URLQueryItem(name: "nach", value: nach)) }
        abfrage.append(Self.sprachParameter)
        let e = try await gekoppelterClient().json(Suchergebnis.self, "GET", "/titel", abfrage: abfrage)
        Verfuegbarkeit.merke(e.eintraege)
        PosterLager.merke(e.eintraege)
        return Seite(eintraege: e.eintraege, weiter: e.weiter, gesamt: e.gesamt)
    }

    /// Genres des Katalogs mit Zahl der Titel (`GET /genres`), Namen in der Sprache der App
    func genres() async throws -> [Genre] {
        try await gekoppelterClient().json(GenreListe.self, "GET", "/genres", abfrage: [Self.sprachParameter]).eintraege
    }

    /// Eine Seite von `GET /serien` (Server ab 326d1b9): Serien mit Staffeln, Folgenzahl, erster und naechster Folge
    func serienSeite(nach: Cursor?, grenze: Int = 200) async throws -> Serienliste {
        var abfrage = [URLQueryItem(name: "limit", value: String(grenze))]
        if let nach { abfrage.append(URLQueryItem(name: "nach", value: nach)) }
        return try await gekoppelterClient().json(Serienliste.self, "GET", "/serien", abfrage: abfrage)
    }

    /// Alle Folgen einer Serie in Spielreihenfolge (`GET /serien/{id}/folgen`, seitenweise)
    func folgen(serie: String) async throws -> [TitelKurz] {
        var alle: [TitelKurz] = [], nach: Cursor?
        for _ in 0..<50 {
            var abfrage = [URLQueryItem(name: "limit", value: "500"), Self.sprachParameter]
            if let nach { abfrage.append(URLQueryItem(name: "nach", value: nach)) }
            let e = try await gekoppelterClient().json(Suchergebnis.self, "GET", "/serien/\(Self.pfadteil(serie))/folgen", abfrage: abfrage)
            alle += e.eintraege
            Verfuegbarkeit.merke(e.eintraege)
            PosterLager.merke(e.eintraege)
            // leere Seite oder derselbe Cursor noch einmal: aufhoeren statt dieselbe Seite wieder zu holen
            guard let w = e.weiter, !e.eintraege.isEmpty, w != nach else { break }
            nach = w
        }
        return alle
    }

    /// Eine Fassung mit ihren Speicherorten (`GET /dateien/{id}`)
    func datei(_ id: String) async throws -> Datei {
        try await gekoppelterClient().json(Datei.self, "GET", "/dateien/\(Self.pfadteil(id))")
    }

    func titel(_ id: String) async throws -> Titel {
        let t = try await gekoppelterClient().json(Titel.self, "GET", "/titel/\(Self.pfadteil(id))", abfrage: [Self.sprachParameter])
        PosterLager.merke(id: t.id, poster: t.bilder?.poster, herkunft: t.bilder?.posterHerkunft)
        return t
    }

    /// Sprache der Texte aus den Metadaten (Beschreibung, Genres, Folgentitel): die der App. Der Server faellt selbst auf
    /// die andere Sprache zurueck, wenn ein Text fehlt; Server ohne Metadaten uebergehen den Parameter.
    static var textsprache: String { Fehlertext.deutsch ? "de" : "en" }
    static var sprachParameter: URLQueryItem { URLQueryItem(name: "sprache", value: textsprache) }

    enum FortschrittAntwort {
        case stand(Fortschritt)
        /// Noch nie abgespielt
        case keiner
        /// Der Server kennt den Endpunkt nicht (404 auf den Pfad)
        case nichtUnterstuetzt
    }

    func fortschritt(_ titel: String) async throws -> FortschrittAntwort {
        do {
            return .stand(try await gekoppelterClient().json(Fortschritt.self, "GET", "/fortschritt/\(Self.pfadteil(titel))"))
        } catch let f as SteuerFehler where f.status == 404 {
            return Self.unbekannterPfad(f) ? .nichtUnterstuetzt : .keiner
        }
    }

    /// PUT /fortschritt/{titel}. 409 (Server hat einen juengeren Stand) gilt als erledigt.
    func meldeFortschritt(_ titel: String, _ m: FortschrittMeldung) async throws -> FortschrittAntwort {
        let c = try gekoppelterClient()
        do {
            let a = try await c.sende("PUT", "/fortschritt/\(Self.pfadteil(titel))", koerper: try JSONEncoder().encode(m))
            return .stand(try JSONDecoder().decode(Fortschritt.self, from: a.daten))
        } catch let f as SteuerFehler where f.status == 404 && Self.unbekannterPfad(f) {
            return .nichtUnterstuetzt
        } catch let f as SteuerFehler where f.status == 409 {
            return .keiner
        }
    }

    /// 404 wegen eines unbekannten Pfads (Server ohne den Endpunkt) statt wegen eines unbekannten Titels
    static func unbekannterPfad(_ f: SteuerFehler) -> Bool { f.meldung.contains("Unbekannter Pfad") }

    static func pfadteil(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? s
    }
}

// MARK: - Spielbarkeit

/// Was die Engine auf diesem Geraet mit einer Fassung anfangen kann, je Spur, aus `AppFassade.faehigkeiten`
/// (dieselben Faehigkeiten, die die App dem Server meldet).
struct Spielbarkeit: Equatable {
    struct Spur: Equatable, Identifiable {
        var id: String { "\(art)-\(nummer)" }
        var art: String
        var nummer: Int
        var text: String
        var sprache: String?
        var spielbar: Bool
        var hinweis: String?
    }

    var fassung: Bool
    var gruende: [String]
    var video: Spur?
    var audio: [Spur]
    var untertitel: [Spur]

    /// Wie `AudioTrackChoice.needsConverter` der Engine, aber in der Sprache der App
    static var umwandler: String { String(localized: "nicht spielbar, Umwandler nötig") }

    init(_ t: Technik, faehigkeiten f: Faehigkeiten = AppFassade.faehigkeiten) {
        var gruende: [String] = []
        let containerOK = f.container.contains(t.container)
        if !containerOK { gruende.append(String(localized: "Container \(t.container.rawValue): \(Self.umwandler)")) }

        if let v = t.video {
            let ok = f.video.contains(v.codec)
            var text = "\(Self.name(v.codec)) \(v.breite)×\(v.hoehe)"
            // Seitenverhaeltnis der Anzeige vom Server (DVD 720×576 ist 16:9 oder 4:3, nicht 5:4)
            if let sv = v.seitenverhaeltnis { text += " \(Technikzeilen.seitenverhaeltnisText(sv))" }
            if let r = v.bildrate { text += " \(r.formatted(.number.precision(.significantDigits(1...4)))) fps" }
            if v.zeilensprung == true { text += " i" }
            let hdr = v.hdr.filter { $0 != .sdr }.map(\.rawValue)
            if !hdr.isEmpty { text += " " + hdr.joined(separator: "+") }
            // Regeln mit HDR-Folge (z. B. dv7 nur aus MKV) wie der Server auf den Container anwenden
            var erlaubt = f.hdr ?? [.sdr]
            for r in f.regeln ?? [] where r.wenn.container?.contains(t.container) == true && r.wenn.video == nil && r.wenn.abAufloesung == nil {
                if let h = r.nur.hdr { erlaubt = erlaubt.filter(h.contains) }
            }
            let unbekanntesHDR = v.hdr.first { !erlaubt.contains($0) }
            video = Spur(art: "video", nummer: 0, text: text, sprache: nil, spielbar: ok,
                         hinweis: ok ? unbekanntesHDR.map { String(localized: "\($0.rawValue): nur die Basisschicht") } : Self.umwandler)
            if !ok { gruende.append(String(localized: "Video \(Self.name(v.codec)): \(Self.umwandler)")) }
        } else {
            video = nil
        }

        audio = t.audio.map { a in
            let (ok, hinweis) = Self.audio(a, f)
            var text = a.bezeichnung ?? Self.name(a.codec)
            if let k = a.kanaele, !text.contains(Self.kanaele(k)) { text += " " + Self.kanaele(k) }
            if a.atmos == true { text += " Atmos" }
            return Spur(art: "audio", nummer: a.spur, text: text, sprache: a.sprache, spielbar: ok, hinweis: hinweis)
        }
        if !t.audio.isEmpty, !audio.contains(where: \.spielbar) { gruende.append(String(localized: "kein spielbarer Ton (Bild ohne Ton)")) }

        untertitel = t.untertitel.map { u in
            let ok = (f.untertitel ?? []).contains(u.format)
            return Spur(art: "untertitel", nummer: u.spur, text: u.format.rawValue.uppercased() + (u.erzwungen == true ? " " + String(localized: "erzwungen", comment: "Untertitel") : ""),
                        sprache: u.sprache, spielbar: ok, hinweis: ok ? nil : String(localized: "nicht darstellbar"))
        }
        fassung = containerOK && (video?.spielbar ?? true)
        self.gruende = gruende
    }

    /// DTS und DTS-HD: der Core (eigener Decoder). TrueHD nur mit AC-3-Kern (Blu-ray-TS).
    static func audio(_ a: AudioSpur, _ f: Faehigkeiten) -> (Bool, String?) {
        switch a.codec {
        case .dts, .dtshd:
            return f.audio.contains(.dts) ? (true, String(localized: "DTS-Kern")) : (false, umwandler)
        case .truehd:
            if let k = a.kern, f.audio.contains(k) { return (true, String(localized: "\(name(k))-Kern")) }
            return (false, umwandler)
        default:
            return f.audio.contains(a.codec) ? (true, nil) : (false, umwandler)
        }
    }

    static func name(_ c: VideoCodec) -> String {
        switch c {
        case .h264: "H.264"
        case .hevc: "HEVC"
        case .mpeg2: "MPEG-2"
        case .vc1: "VC-1"
        case .av1: "AV1"
        default: c.rawValue
        }
    }

    static func name(_ c: AudioCodec) -> String {
        switch c {
        case .ac3: "AC-3"
        case .eac3: "E-AC-3"
        case .dts: "DTS"
        case .dtshd: "DTS-HD"
        case .truehd: "TrueHD"
        case .pcm: "LPCM"
        case .aac: "AAC"
        default: c.rawValue.uppercased()
        }
    }

    static func kanaele(_ n: Int) -> String {
        switch n {
        case 1: "1.0"
        case 2: "2.0"
        case 6: "5.1"
        case 8: "7.1"
        default: String(localized: "\(n) Kan.", comment: "Tonkanaele")
        }
    }
}

// MARK: - Fortschritt

/// Meldet den Wiedergabestand von Server-Titeln (`Sitzung.titelID`): alle 30 s beim Spielen, sofort bei Pause und
/// Ende, und beim Wechsel oder Schliessen mit der letzten bekannten Position. Kennt der Server den Endpunkt nicht,
/// bleibt der Melder fuer diesen Server still.
@Observable @MainActor
final class FortschrittMelder {
    /// Der Melder der App (Umzug und Entfernen eines Servers aendern seine ausstehenden Staende)
    @ObservationIgnored static weak var geteilt: FortschrittMelder?
    /// Messlauf ohne Menschen (DiagnoseLauf, `-diag.abspielen`): nichts an den Server melden, damit der Stand fuer
    /// Weiterschauen unberuehrt bleibt (`-diag.fortschritt 1` meldet doch)
    @ObservationIgnored static var ruht = false
    init() { Self.geteilt = self }
    private(set) var status = "–"
    private(set) var gemeldet = 0
    @ObservationIgnored private var arbeit: Task<Void, Never>?
    @ObservationIgnored private var nichtUnterstuetzt: String?
    /// Nach jedem gemeldeten Stand (Weiterschauen gilt dann als veraltet)
    @ObservationIgnored var nachMeldung: (@MainActor () -> Void)?

    struct Stand: Equatable {
        var titel: String
        var datei: String?
        var position: Double
        var dauer: Double
        var spielt: Bool
    }

    func starte(server: ServerVerbindung, sitzung: Sitzung, engine: PlaybackEngine) {
        guard arbeit == nil else { return }
        arbeit = Task { [weak self] in
            var letzter: Stand?
            var gesendet: Stand?
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                if Self.ruht { letzter = nil; continue }
                let jetzt: Stand? = sitzung.titelID.map { t in
                    Stand(titel: t, datei: sitzung.dateiID, position: engine.currentTime, dauer: engine.duration,
                          spielt: engine.state == .playing)
                }
                // Titel gewechselt oder geschlossen: letzten Stand des vorigen melden
                if let l = letzter, l.titel != jetzt?.titel, l != gesendet {
                    await self.melde(l, server)
                    gesendet = l
                }
                if let j = jetzt, j.position > 0, j.dauer > 0 {
                    let g = gesendet?.titel == j.titel ? gesendet : nil
                    // `-ruckel-ohne fortschritt`: waehrend des Spielens nicht regelmaessig melden (Eingrenzen, Lauf AL)
                    let regelmaessig = !Ruckelprotokoll.aus("fortschritt")
                    let faellig = g == nil ? j.spielt && j.position >= 5 && regelmaessig
                        : (j.spielt != g!.spielt) || (j.spielt && regelmaessig && abs(j.position - g!.position) >= 30)
                    if faellig {
                        await self.melde(j, server)
                        gesendet = j
                    }
                    letzter = j
                } else if jetzt == nil {
                    letzter = nil
                }
            }
        }
    }

    private func melde(_ s: Stand, _ server: ServerVerbindung) async {
        Ruckelprotokoll.geteilt.arbeit("fortschritt", detail: s.spielt ? "spielt" : "steht")
        let m = FortschrittMeldung(position: (s.position * 10).rounded() / 10, dauer: s.dauer, dateiId: s.datei,
                                   gesehen: s.position >= s.dauer * 0.92 ? true : nil, geaendertAm: AppFassade.jetzt())
        await sende(s.titel, m, server)
    }

    /// Sendet einen Stand; scheitert die Verbindung (Server weg), bleibt er liegen (`ausstehend`, je Titel der juengste,
    /// auch ueber einen Neustart) und geht mit `nachmelden` raus, sobald der Server wieder da ist. `geaendert_am` bleibt
    /// die Zeit der Messung: der Server nimmt ihn nur, wenn er keinen juengeren hat (sonst 409, dann gilt er als erledigt).
    @discardableResult
    private func sende(_ titel: String, _ m: FortschrittMeldung, _ server: ServerVerbindung) async -> Bool {
        guard let adresse = server.schluessel, nichtUnterstuetzt != adresse else { return true }
        var erledigt = true
        do {
            switch try await server.meldeFortschritt(titel, m) {
            case .stand(let f):
                gemeldet += 1
                nachMeldung?()
                status = "\(titel) bei \(Zeit.text(f.position))\(f.gesehen ? ", gesehen" : "")"
            case .keiner:
                status = "\(titel): Server hat einen neueren Stand"
            case .nichtUnterstuetzt:
                nichtUnterstuetzt = adresse
                status = "aus: Server kennt /fortschritt nicht"
            }
        } catch let f as SteuerFehler where f.istVerbindungsfehler {
            erledigt = false
            status = "wartet auf den Server: \(titel) bei \(Zeit.text(m.position))"
        } catch {
            status = "Fehler: \((error as? SteuerFehler)?.meldung ?? error.localizedDescription)"
        }
        var a = ausstehend
        if erledigt {
            // Ein juengerer Stand ging durch: der liegengebliebene aeltere ist ueberholt
            if let alt = a[adresse]?[titel], alt.geaendertAm <= m.geaendertAm { a[adresse]?[titel] = nil }
        } else {
            a[adresse, default: [:]][titel] = m
        }
        if a != ausstehend { ausstehend = a }
        if Startargumente.diagnose { Startargumente.log("FORTSCHRITT \(status)") }
        return erledigt
    }

    /// Liegengebliebene Staende je Server und Titel (UserDefaults `fortschritt.ausstehend`)
    private(set) var ausstehend: [String: [String: FortschrittMeldung]] = FortschrittMelder.ladeAusstehend() {
        didSet {
            defaults.set(try? JSONEncoder().encode(ausstehend), forKey: "fortschritt.ausstehend")
        }
    }
    @ObservationIgnored private let defaults = UserDefaults.standard
    /// Nachgemeldete Staende seit dem Start
    private(set) var nachgemeldet = 0

    var ausstehendAnzahl: Int { ausstehend.values.reduce(0) { $0 + $1.count } }

    /// Liegengebliebene Staende eines Servers (Vorschau beim Entfernen)
    func ausstehend(_ schluessel: String) -> Int { ausstehend[schluessel]?.count ?? 0 }

    /// Server-Schluessel von der Adresse auf die `server_id` (ServerSchluessel.umziehen)
    static func umziehen(von alt: String, nach neu: String, defaults: UserDefaults = .standard) {
        if let m = geteilt {
            guard let l = m.ausstehend[alt] else { return }
            m.ausstehend[neu, default: [:]].merge(l) { a, b in a.geaendertAm >= b.geaendertAm ? a : b }
            m.ausstehend[alt] = nil
            return
        }
        guard let d = defaults.data(forKey: "fortschritt.ausstehend"),
              var a = try? JSONDecoder().decode([String: [String: FortschrittMeldung]].self, from: d), let l = a[alt] else { return }
        a[neu, default: [:]].merge(l) { x, y in x.geaendertAm >= y.geaendertAm ? x : y }
        a[alt] = nil
        defaults.set(try? JSONEncoder().encode(a), forKey: "fortschritt.ausstehend")
    }

    /// Server entfernt: seine liegengebliebenen Staende verwerfen
    static func vergessen(_ schluessel: String, defaults: UserDefaults = .standard) {
        if let m = geteilt { if m.ausstehend[schluessel] != nil { m.ausstehend[schluessel] = nil }; return }
        guard let d = defaults.data(forKey: "fortschritt.ausstehend"),
              var a = try? JSONDecoder().decode([String: [String: FortschrittMeldung]].self, from: d), a[schluessel] != nil else { return }
        a[schluessel] = nil
        defaults.set(try? JSONEncoder().encode(a), forKey: "fortschritt.ausstehend")
    }

    private static func ladeAusstehend() -> [String: [String: FortschrittMeldung]] {
        guard let d = UserDefaults.standard.data(forKey: "fortschritt.ausstehend") else { return [:] }
        return (try? JSONDecoder().decode([String: [String: FortschrittMeldung]].self, from: d)) ?? [:]
    }

    /// Server wieder da (VerbindungsWaechter) bzw. Start: liegengebliebene Staende melden, aeltester zuerst. Scheitert die
    /// Verbindung wieder, hoert es auf (der naechste Wiederkehr-Lauf macht weiter).
    func nachmelden(_ server: ServerVerbindung) async {
        guard let adresse = server.schluessel, server.gekoppelt, let offen = ausstehend[adresse], !offen.isEmpty else { return }
        for (titel, m) in offen.sorted(by: { $0.value.geaendertAm < $1.value.geaendertAm }) {
            guard await sende(titel, m, server) else { break }
            nachgemeldet += 1
            Startargumente.log("FORTSCHRITT nachgemeldet: \(titel) bei \(Zeit.text(m.position)) (\(m.geaendertAm))")
        }
    }
}

enum Zeit {
    /// 5025 -> "1:23:45", 83 -> "1:23"
    static func text(_ s: Double) -> String {
        let t = max(0, Int(s.rounded(.down)))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// Technik einer Fassung als beschriftete Zeilen: Detailseite (Kennung `technik:<datei>:<feld>`) und ansicht_lesen.
/// Felder: container, video (Codec und Profil), aufloesung, bildrate (mit Zeilensprung und Film-Bildrate bei
/// Pulldown), hdr, bitrate (Mittel und Spitze), ton (Zahl der Spuren). Kanaele je Tonspur stehen in den Spurzeilen.
enum Technikzeilen {
    struct Zeile: Identifiable, Equatable {
        var id: String
        var name: String
        var wert: String
    }

    /// "16:9", "2,39:1" (Dezimalkomma im Deutschen)
    static func seitenverhaeltnisText(_ s: String) -> String {
        Fehlertext.deutsch ? s.replacingOccurrences(of: ".", with: ",") : s
    }

    static func zeilen(_ t: Technik) -> [Zeile] {
        var z = [Zeile(id: "container", name: String(localized: "Container"), wert: t.container.rawValue.uppercased()
                       + (t.playlist.map { " · \($0.name)" } ?? ""))]
        // Mehrere Blickwinkel (Server 0.3.0, `technik.playlist.winkel`): "2 Winkel"; Wahl in der Wiedergabe
        if let w = t.playlist?.winkel, w > 1 {
            z.append(.init(id: "winkel", name: String(localized: "Winkel"), wert: String(localized: "\(w) Winkel")))
        }
        if let v = t.video {
            z.append(.init(id: "video", name: String(localized: "Video"), wert: Spielbarkeit.name(v.codec) + (v.profil.map { " (\($0))" } ?? "")))
            z.append(.init(id: "aufloesung", name: String(localized: "Auflösung"), wert: "\(v.breite) × \(v.hoehe)"))
            if let sv = v.seitenverhaeltnis {
                // Anamorph (DVD): gespeichert 720 × 576, gezeigt 1024 × 576
                var w = seitenverhaeltnisText(sv)
                if let ab = v.anzeigeBreite, let ah = v.anzeigeHoehe, ab != v.breite || ah != v.hoehe {
                    w += " · " + String(localized: "angezeigt \(ab) × \(ah)")
                }
                z.append(.init(id: "seitenverhaeltnis", name: String(localized: "Seitenverhältnis"), wert: w))
            }
            z.append(.init(id: "bildrate", name: String(localized: "Bildrate"), wert: bildrate(v)))
            z.append(.init(id: "hdr", name: String(localized: "Dynamikumfang"), wert: hdr(v.hdr)))
        }
        if let b = t.bitrate {
            var w = mbit(b)
            if let s = t.bitrateSpitze, s > b { w += " · " + String(localized: "Spitze \(mbit(s))") }
            z.append(.init(id: "bitrate", name: String(localized: "Bitrate"), wert: w))
        }
        if !t.audio.isEmpty {
            z.append(.init(id: "ton", name: String(localized: "Tonspuren"), wert: "\(t.audio.count)"))
        }
        return z
    }

    static func zahl(_ r: Double) -> String { r.formatted(.number.precision(.fractionLength(0...3))) }

    static func mbit(_ b: Int) -> String { "\((Double(b) / 1e6).formatted(.number.precision(.fractionLength(1)))) Mbit/s" }

    /// "29,97 Bilder/s, Zeilensprung · Film 23,976 Bilder/s (Pulldown)"
    static func bildrate(_ v: Technik.Video) -> String {
        guard let r = v.bildrate else { return "–" }
        var s = String(localized: "\(zahl(r)) Bilder/s")
        if v.zeilensprung == true { s += ", " + String(localized: "Zeilensprung") }
        if let f = v.filmBildrate { s += " · " + String(localized: "Film \(zahl(f)) Bilder/s (Pulldown)") }
        return s
    }

    /// "HDR10", "Dolby Vision 7 + HDR10", "SDR"
    static func hdr(_ h: [HDR]) -> String {
        let n = h.filter { $0 != .sdr }.map { x -> String in
            switch x {
            case .hdr10: "HDR10"
            case .hdr10plus: "HDR10+"
            case .hlg: "HLG"
            case .dv5: "Dolby Vision 5"
            case .dv7: "Dolby Vision 7"
            case .dv8: "Dolby Vision 8"
            default: x.rawValue
            }
        }
        // Dolby Vision zuerst (die Basisschicht folgt)
        return n.isEmpty ? "SDR" : n.sorted { $0.hasPrefix("Dolby") && !$1.hasPrefix("Dolby") }.joined(separator: " + ")
    }
}
