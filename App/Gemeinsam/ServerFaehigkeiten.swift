import FilmhortProtokoll
import FilmhortSteuerung
import Foundation

/// Welche neueren Operationen der Server kann (Checkliste Protokoll 1.0.0 Abschnitt 4, Auftrag Engine 23 Punkt 3).
///
/// Die App bietet eine Operation, die nach 0.2.0 dazukam, nur an, wenn der Server sie kann, statt auf `404` zu laufen:
/// 1. **genannt:** steht einer der Namen unten in `GET /server` `erweiterungen` (oder in einem Feld `faehigkeiten`),
///    fuehrt der Server eine Liste; dann gilt genau sie (nicht genannt = nicht anbieten).
/// 2. **Server aus dem Server-Repo ohne Liste:** `filmhort-server` und der Beispielserver (`mcp-beispielserver`, gleiche
///    Versionszaehlung) ab 0.3.0 koennen alle (0.3.0 ist nie getaggt erschienen; jede Fassung mit dieser Nummer hat die
///    Operationen), aeltere keine.
/// 3. **sonst** (fremder Server, Beispielserver ohne Namen): keine.
/// Zusaetzlich lernt die App aus einem `404` auf eine angebotene Operation, dass dieser Server sie nicht hat, und blendet
/// sie aus (ohne Fehlermeldung), bis zum Serverwechsel oder einer neuen Selbstauskunft mit dem Namen.
///
/// Felder ohne eigene Anfrage (`technik.playlist.winkel`, `treffer_grund`, `einrichtung` in der Auskunft) nutzt die App,
/// wenn sie da sind; ein Server ohne die Faehigkeit sendet sie nicht. Die Namen stehen auch im Server-Repo
/// (docs/offen.md, Hinweis der App-Sitzung Engine 23).
struct ServerFaehigkeiten: Sendable, Equatable {
    enum Operation: String, CaseIterable, Sendable {
        /// `GET /quellen/{id}/befunde` (Einstellungen ▸ Server-Stand ▸ Quelle ▸ Befunde)
        case befunde
        /// `GET /aktualisierung`, `POST /aktualisierung/pruefen`, `POST /aktualisierung/einspielen`
        case aktualisierung
        /// Quellen zur Laufzeit: `POST /quellen` (Quelle hinzufuegen)
        case quellenLaufzeit = "quellen_laufzeit"
        /// `einrichtung` in `GET /server` und die Web-Einrichtung (`POST /einrichtung`)
        case einrichtung
        /// Mehrere Blickwinkel (`technik.playlist.winkel`)
        case winkel
        /// Suche mit `treffer_grund`
        case trefferGrund = "treffer_grund"
    }

    /// Woher die Antwort kommt (fuer `server_lesen` und die Diagnose)
    enum Herkunft: String, Sendable {
        case liste            // der Server nennt seine Faehigkeiten
        case referenzVersion = "referenz_version"   // filmhort-server/Beispielserver ab 0.3.0 ohne Liste
        case aelter           // filmhort-server/Beispielserver vor 0.3.0
        case unbekannt        // fremder Server ohne Liste, oder noch keine Auskunft
    }

    /// Ab dieser Fassung koennen Referenz- und Beispielserver alle Operationen oben
    static let referenzAb = "0.3.0"
    static let referenzProgramme: Set<String> = ["filmhort-server", "mcp-beispielserver"]

    private(set) var kann: Set<Operation>
    let herkunft: Herkunft
    /// Aus einem 404 gelernt: angeboten, aber nicht vorhanden
    private(set) var gelernt: Set<Operation> = []

    /// Noch keine Auskunft: nichts anbieten, was eine Anfrage ausloest (die Seite liest `GET /server` zuerst)
    static let unbekannt = ServerFaehigkeiten(kann: [], herkunft: .unbekannt)

    init(kann: Set<Operation>, herkunft: Herkunft) {
        self.kann = kann
        self.herkunft = herkunft
    }

    /// Aus der Selbstauskunft und dem optionalen Feld `faehigkeiten` (Rohdaten von `GET /server`)
    init(_ a: ServerAuskunft, faehigkeiten: [String]? = nil) {
        let namen = Set(a.erweiterungen.map(\.rawValue) + (faehigkeiten ?? []))
        let genannt = Set(Operation.allCases.filter { namen.contains($0.rawValue) })
        if !genannt.isEmpty || faehigkeiten != nil {
            self.init(kann: genannt, herkunft: .liste)
        } else if let n = a.software?.name, Self.referenzProgramme.contains(n), let v = a.software?.version {
            let neu = v.compare(Self.referenzAb, options: .numeric) != .orderedAscending
            self.init(kann: neu ? Set(Operation.allCases) : [], herkunft: neu ? .referenzVersion : .aelter)
        } else {
            self.init(kann: [], herkunft: .unbekannt)
        }
    }

    func kann(_ o: Operation) -> Bool { kann.contains(o) && !gelernt.contains(o) }

    /// Die Operation antwortete mit 404: fuer diesen Server ausblenden
    mutating func nichtVorhanden(_ o: Operation) { gelernt.insert(o) }

    /// 404, weil der Server die Route nicht kennt (`pfad_unbekannt`, oder ein fremder Server ohne Fehlerkoerper), nicht
    /// weil es das Ding nicht gibt (etwa eine Quelle: 404 mit anderer Meldung)
    static func routeUnbekannt(_ f: SteuerFehler) -> Bool {
        f.status == 404 && (f.serverMeldung == nil || f.serverMeldung?.code == "pfad_unbekannt")
    }

    /// Rohdaten von `GET /server`: das Feld `faehigkeiten`, falls der Server seine Liste getrennt von `erweiterungen` fuehrt
    static func feld(_ daten: Data) -> [String]? {
        struct Roh: Decodable { var faehigkeiten: [String]? }
        return (try? JSONDecoder().decode(Roh.self, from: daten))?.faehigkeiten
    }

    /// Fuer `server_lesen`: je Operation ja/nein, Herkunft, aus 404 gelernt
    func json() -> JSONWert {
        var je: [String: JSONWert] = [:]
        for o in Operation.allCases { je[o.rawValue] = .bool(kann(o)) }
        return .objekt(["je": .objekt(je), "herkunft": .text(herkunft.rawValue),
                        "aus_404": .liste(gelernt.map(\.rawValue).sorted().map { .text($0) })])
    }
}
