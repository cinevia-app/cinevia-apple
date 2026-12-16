import CryptoKit
import FilmhortProtokoll
import Foundation

/// Rolle eines Zugangs. Jede hoehere Rolle schliesst die niedrigeren ein. Die Werte sind dieselben wie
/// `Recht` im Protokoll (lesen, steuern, verwalten).
public enum Rolle: String, Codable, Sendable, Comparable, CaseIterable {
    case lesen, steuern, verwalten

    var rang: Int {
        switch self {
        case .lesen: 0
        case .steuern: 1
        case .verwalten: 2
        }
    }

    public static func < (a: Rolle, b: Rolle) -> Bool { a.rang < b.rang }

    /// Als Rechte im Protokollformat (`PairingErgebnis.rechte`).
    public var rechte: [Recht] { Rolle.allCases.filter { $0 <= self }.map { Recht(rawValue: $0.rawValue) } }
}

/// Ein Client mit eigenem Token. Gespeichert werden nur Salz und SHA-256(Salz ‖ Token).
public struct Zugang: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var rolle: Rolle
    public var erstellt: Date
    public var ablauf: Date?
    /// kopplung, app, start (Startargument, nur Debug, nur im Speicher)
    public var herkunft: String
    var salz: Data
    var pruefsumme: Data

    public func abgelaufen(_ jetzt: Date) -> Bool { ablauf.map { $0 <= jetzt } ?? false }

    static func summe(_ token: String, salz: Data) -> Data {
        var h = SHA256()
        h.update(data: salz)
        h.update(data: Data(token.utf8))
        return Data(h.finalize())
    }
}

/// Zuletzt benutzt (nur Anzeige, nicht im Schluesselbund).
public struct Nutzung: Sendable, Equatable {
    public var zuletzt: Date
    public var adresse: String?
}

/// Zugangsliste. Liste und Pruefsummen liegen in einer `GeheimAblage` (Schluesselbund): wer die
/// Einstellungen der App schreiben kann, soll sich keinen Zugang eintragen koennen.
public final class Zugangsliste: @unchecked Sendable {
    public enum Ergebnis: Equatable, Sendable {
        case gueltig(Zugang)
        case abgelaufen(Zugang)
        case unbekannt
    }

    /// Prefix fuer Tokens dieser App (zum Wiedererkennen in Logs und Geheimnis-Scannern).
    public static let tokenPrefix = "st1_"

    private let ablage: any GeheimAblage
    private let jetzt: @Sendable () -> Date
    private let sperre = NSLock()
    private var zugaenge: [Zugang] = []
    /// Zugaenge aus Startargumenten: nie gespeichert.
    private var fluechtig: [Zugang] = []
    private var nutzung: [String: Nutzung] = [:]
    public private(set) var ladeproblem: String?
    /// Wird nach jeder Aenderung aufgerufen (Oberflaeche nachziehen).
    public var geaendert: (@Sendable () -> Void)?

    public init(ablage: any GeheimAblage, jetzt: @escaping @Sendable () -> Date = { Date() }) {
        self.ablage = ablage
        self.jetzt = jetzt
        switch ablage.lies() {
        case .gefunden(let d):
            if let l = try? JSONDecoder().decode([Zugang].self, from: d) { zugaenge = l } else {
                ladeproblem = "Zugangsliste im Schluesselbund beschaedigt"
            }
        case .fehlt: break
        case .unlesbar(let s): ladeproblem = "Zugangsliste im Schluesselbund nicht lesbar (OSStatus \(s))"
        }
    }

    public var alle: [Zugang] { sperre.withLock { zugaenge + fluechtig } }

    public func nutzung(_ id: String) -> Nutzung? { sperre.withLock { nutzung[id] } }

    /// Legt einen Zugang an und liefert das Token im Klartext (das einzige Mal).
    @discardableResult
    public func neu(name: String, rolle: Rolle, gueltigFuer: TimeInterval?, herkunft: String,
                    token vorgegeben: String? = nil) throws -> (Zugang, String) {
        let token = vorgegeben ?? Self.tokenPrefix + Zufall.base64url(32)
        let salz = Data(Zufall.bytes(16))
        let z = Zugang(id: "zug-" + Zufall.hex(4), name: name, rolle: rolle, erstellt: jetzt(),
                       ablauf: gueltigFuer.map { jetzt().addingTimeInterval($0) }, herkunft: herkunft,
                       salz: salz, pruefsumme: Zugang.summe(token, salz: salz))
        try sperre.withLock {
            if herkunft == "start" {
                fluechtig.append(z)
            } else {
                guard ladeproblem == nil else { throw SteuerFehler("ablage", ladeproblem!, status: 500) }
                var neu = zugaenge
                neu.append(z)
                try speichere(neu)
                zugaenge = neu
            }
        }
        geaendert?()
        return (z, token)
    }

    public func widerrufe(_ id: String) throws -> Zugang {
        let z: Zugang = try sperre.withLock {
            if let i = fluechtig.firstIndex(where: { $0.id == id }) { return fluechtig.remove(at: i) }
            guard let i = zugaenge.firstIndex(where: { $0.id == id }) else {
                throw SteuerFehler("nicht_gefunden", "Zugang \(id) gibt es nicht.", status: 404)
            }
            var neu = zugaenge
            let z = neu.remove(at: i)
            try speichere(neu)
            zugaenge = neu
            nutzung[id] = nil
            return z
        }
        geaendert?()
        return z
    }

    /// Neues Token fuer denselben Zugang (Name, Rolle, Herkunft, gleiche Laufzeit ab jetzt); das alte
    /// gilt danach nicht mehr. Fuer `POST /tokens/erneuern` vor dem Ablauf.
    public func erneuere(_ id: String) throws -> (Zugang, String) {
        guard let alt = alle.first(where: { $0.id == id }) else {
            throw SteuerFehler("nicht_gefunden", "Zugang \(id) gibt es nicht.", status: 404)
        }
        let laufzeit = alt.ablauf.map { $0.timeIntervalSince(alt.erstellt) }
        let neu = try neu(name: alt.name, rolle: alt.rolle, gueltigFuer: laufzeit, herkunft: alt.herkunft)
        _ = try widerrufe(id)
        return neu
    }

    public func setzeRolle(_ id: String, _ rolle: Rolle) throws {
        try sperre.withLock {
            // Start-Zugaenge (nur im Speicher) wie bei widerrufe: aendern ohne zu speichern
            if let i = fluechtig.firstIndex(where: { $0.id == id }) { fluechtig[i].rolle = rolle; return }
            guard let i = zugaenge.firstIndex(where: { $0.id == id }) else {
                throw SteuerFehler("nicht_gefunden", "Zugang \(id) gibt es nicht.", status: 404)
            }
            var neu = zugaenge
            neu[i].rolle = rolle
            try speichere(neu)
            zugaenge = neu
        }
        geaendert?()
    }

    /// Prueft gegen alle Zugaenge, ohne beim ersten Treffer auszusteigen: die Laufzeit verraet weder
    /// ob noch an welcher Stelle ein Token passt.
    public func pruefe(_ token: String, adresse: String? = nil) -> Ergebnis {
        guard !token.isEmpty else { return .unbekannt }
        let liste = alle
        var treffer: Zugang?
        for z in liste {
            if konstantGleich(Zugang.summe(token, salz: z.salz), z.pruefsumme), treffer == nil { treffer = z }
        }
        guard let z = treffer else { return .unbekannt }
        if z.abgelaufen(jetzt()) { return .abgelaufen(z) }
        sperre.withLock { nutzung[z.id] = Nutzung(zuletzt: jetzt(), adresse: adresse) }
        return .gueltig(z)
    }

    private func speichere(_ l: [Zugang]) throws {
        guard let d = try? JSONEncoder().encode(l), ablage.schreibe(d) else {
            throw SteuerFehler("ablage", "Zugangsliste liess sich nicht im Schluesselbund ablegen.", status: 500)
        }
    }
}
