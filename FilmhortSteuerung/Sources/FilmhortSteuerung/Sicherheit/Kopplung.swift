import FilmhortProtokoll
import Foundation

/// Kopplung per PIN, in derselben Form wie am Server (`POST /pairing`, `POST /pairing/{id}/bestaetigen`):
/// Ein Client fragt an, die App zeigt eine sechsstellige PIN auf dem Bildschirm, der Client schickt sie
/// zurueck und bekommt ein Token. Die PIN beweist, dass jemand vor dem Geraet sitzt.
///
/// Grenzen: eine offene Anfrage zur Zeit, 5 Minuten gueltig, nach 5 falschen PINs verworfen,
/// hoechstens 5 Anfragen je Adresse in 10 Minuten.
public final class Kopplung: @unchecked Sendable {
    public struct Offen: Sendable, Equatable {
        public var id: String
        public var pin: String
        public var geraetName: String
        public var plattform: String
        public var gueltigBis: Date
        public var fehlversuche: Int
    }

    public static let gueltigkeit: TimeInterval = 300
    public static let maxFehlversuche = 5
    public static let tokenGueltigkeit: TimeInterval = 180 * 86_400
    static let fenster: TimeInterval = 600
    static let maxJeFenster = 5

    private let zugaenge: Zugangsliste
    private let jetzt: @Sendable () -> Date
    private let sperre = NSLock()
    private var offen: Offen?
    /// Abgeschlossene oder verworfene Anfragen (fuer `GET /pairing/{id}`), nur Status.
    private var erledigt: [String: PairingStatus] = [:]
    private var anfragenJeAdresse: [String: [Date]] = [:]
    /// Rolle fuer neu gekoppelte Zugaenge.
    public var rolle: Rolle = .steuern
    public var fingerabdruck: (@Sendable () -> String?) = { nil }
    /// Oberflaeche nachziehen (PIN zeigen/ausblenden).
    public var geaendert: (@Sendable (Offen?) -> Void)?

    public init(zugaenge: Zugangsliste, jetzt: @escaping @Sendable () -> Date = { Date() }) {
        self.zugaenge = zugaenge
        self.jetzt = jetzt
    }

    public var offeneAnfrage: Offen? {
        sperre.withLock {
            raeumeAuf()
            return offen
        }
    }

    public func anfragen(_ a: PairingAnfrage, adresse: String?) throws -> PairingVorgang {
        let name = a.geraetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 64 else {
            throw SteuerFehler("ungueltige_anfrage", "geraet_name muss 1 bis 64 Zeichen haben.", status: 400)
        }
        let vorgang: (Offen, PairingVorgang) = try sperre.withLock {
            raeumeAuf()
            let schluessel = adresse ?? "?"
            let t = jetzt()
            var liste = (anfragenJeAdresse[schluessel] ?? []).filter { t.timeIntervalSince($0) < Self.fenster }
            guard liste.count < Self.maxJeFenster else {
                throw SteuerFehler("zu_viele_anfragen", "Zu viele Kopplungsanfragen, bitte spaeter erneut.", status: 429)
            }
            guard offen == nil else {
                throw SteuerFehler("kopplung_laeuft", "Es wartet schon eine Kopplung auf ihre PIN.", status: 429)
            }
            liste.append(t)
            anfragenJeAdresse[schluessel] = liste
            let o = Offen(id: "pair-" + Zufall.hex(4), pin: Zufall.ziffern(6), geraetName: name, plattform: a.plattform,
                          gueltigBis: t.addingTimeInterval(Self.gueltigkeit), fehlversuche: 0)
            offen = o
            return (o, vorgangLocked(o, status: .wartet))
        }
        Audit.info("Kopplung angefragt von \(adresse ?? "?") fuer \"\(name)\" (\(vorgang.0.id))")
        geaendert?(vorgang.0)
        return vorgang.1
    }

    public func status(_ id: String) -> PairingVorgang? {
        sperre.withLock {
            raeumeAuf()
            if let o = offen, o.id == id { return vorgangLocked(o, status: .wartet) }
            if let s = erledigt[id] { return PairingVorgang(id: id, status: s, gueltigBis: Zeit.text(jetzt())) }
            return nil
        }
    }

    public func bestaetige(_ id: String, code: String) throws -> PairingErgebnis {
        enum Ausgang { case ok(Offen), falsch(Offen?) }
        let ausgang: Ausgang = try sperre.withLock {
            raeumeAuf()
            guard var o = offen, o.id == id else {
                if erledigt[id] != nil {
                    throw SteuerFehler("pairing_abgelaufen", "Die Kopplung ist abgelaufen oder verworfen.", status: 410)
                }
                throw SteuerFehler("nicht_gefunden", "Kopplung \(id) gibt es nicht.", status: 404)
            }
            if konstantGleich(Array(code.utf8), Array(o.pin.utf8)) {
                offen = nil
                erledigt[id] = .gekoppelt
                return .ok(o)
            }
            o.fehlversuche += 1
            if o.fehlversuche >= Self.maxFehlversuche {
                offen = nil
                erledigt[id] = .verworfen
                return .falsch(nil)
            }
            offen = o
            return .falsch(o)
        }
        switch ausgang {
        case .falsch(let o):
            Audit.warnung("Kopplung \(id): falsche PIN\(o == nil ? ", verworfen" : "")")
            geaendert?(o)
            if o == nil { throw SteuerFehler("pairing_abgelaufen", "Zu viele falsche PINs, die Kopplung ist verworfen.", status: 410) }
            throw SteuerFehler("code_falsch", "Die PIN stimmt nicht.", status: 400)
        case .ok(let o):
            geaendert?(nil)
            let (z, token) = try zugaenge.neu(name: o.geraetName, rolle: rolle, gueltigFuer: Self.tokenGueltigkeit,
                                              herkunft: "kopplung")
            Audit.info("Kopplung \(id) bestaetigt: Zugang \(z.id) \"\(z.name)\" Rolle \(z.rolle.rawValue)")
            return PairingErgebnis(geraetId: z.id, token: token, tokenId: z.id, rechte: z.rolle.rechte,
                                   fingerabdruck: fingerabdruck())
        }
    }

    /// Vom Bildschirm aus abbrechen.
    public func abbrechen() {
        sperre.withLock {
            if let o = offen { erledigt[o.id] = .verworfen }
            offen = nil
        }
        geaendert?(nil)
    }

    private func vorgangLocked(_ o: Offen, status: PairingStatus) -> PairingVorgang {
        PairingVorgang(id: o.id, status: status, codeLaenge: o.pin.count, gueltigBis: Zeit.text(o.gueltigBis),
                       fingerabdruck: fingerabdruck(), geraetName: o.geraetName)
    }

    private func raeumeAuf() {
        if let o = offen, o.gueltigBis <= jetzt() {
            erledigt[o.id] = .abgelaufen
            offen = nil
            let f = geaendert
            DispatchQueue.main.async { f?(nil) }
        }
    }
}

enum Zeit {
    static func text(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }
}
