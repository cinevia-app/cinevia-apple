import FilmhortMCP
import FilmhortProtokoll
import Foundation

/// Policy-Stufe eines Werkzeugs (wie Nemeton `ToolTier`). Daraus folgen die MCP-`annotations` und die
/// Mindestrolle, sofern das Werkzeug keine eigene verlangt.
public enum Stufe: String, Sendable, Codable, CaseIterable {
    /// Liest nur, aendert nichts.
    case lesen
    /// Aendert Zustand, der sich zuruecknehmen laesst (Wiedergabe, Oberflaeche, Einstellungen).
    case interaktion
    /// Nicht zuruecknehmbar (Zugang widerrufen, Server vergessen, Verlauf leeren).
    case destruktiv

    var mindestrolle: Rolle {
        switch self {
        case .lesen: .lesen
        case .interaktion: .steuern
        case .destruktiv: .verwalten
        }
    }
}

/// REST-Abbildung eines Werkzeugs unter `/api/v1`.
public struct Route: Sendable, Equatable {
    public enum Antwort: Sendable, Equatable {
        case json
        /// Binaer: das Feld der Struktur (base64) wird als Koerper mit diesem Typ geliefert. `kopf` bildet weitere
        /// Felder der Struktur auf Kopfzeilen ab (Feld -> Kopfzeile), etwa den Deep Link der Ansicht.
        case binaer(feld: String, typ: String, kopf: [String: String] = [:])
    }

    public var methode: String
    /// Relativ zu `/api/v1`, Pfadparameter in Klammern: `/zugaenge/{id}`.
    public var pfad: String
    public var antwort: Antwort

    public init(_ methode: String, _ pfad: String, antwort: Antwort = .json) {
        self.methode = methode
        self.pfad = pfad
        self.antwort = antwort
    }

    var parameter: [String] {
        pfad.split(separator: "/").compactMap { t in t.hasPrefix("{") && t.hasSuffix("}") ? String(t.dropFirst().dropLast()) : nil }
    }

    /// Passt `pfad` (ohne `/api/v1`)? Liefert die Pfadparameter.
    func passt(_ anfrage: String) -> [String: String]? {
        let a = pfad.split(separator: "/", omittingEmptySubsequences: true)
        let b = anfrage.split(separator: "/", omittingEmptySubsequences: true)
        guard a.count == b.count else { return nil }
        var p: [String: String] = [:]
        for (x, y) in zip(a, b) {
            if x.hasPrefix("{") && x.hasSuffix("}") {
                p[String(x.dropFirst().dropLast())] = String(y).removingPercentEncoding ?? String(y)
            } else if x != y {
                return nil
            }
        }
        return p
    }
}

/// Wer gerade aufruft. Wird vom Dienst je Anfrage als Task-Local gesetzt, damit die Werkzeuge im
/// MCP-Kern (der davon nichts weiss) die Rolle pruefen koennen.
public struct Aufrufer: Sendable, Equatable {
    public var zugang: Zugang
    public var adresse: String?
    /// mcp, rest
    public var weg: String

    @TaskLocal public static var aktuell: Aufrufer?
}

/// Haus-Codes fuer JSON-RPC-Fehler (Bereich -32010 bis -32019; -32020 bis -32099 reserviert die
/// Spezifikation 2026-07-28).
public enum HausCode {
    public static let lizenz = -32010
    public static let appHaengt = -32011
    public static let rechtlich = -32012
    public static let rolleFehlt = -32013
    public static let nichtVerfuegbar = -32014
    /// Rate-Limit je Token (`Drossel`); `data.retry_after_ms`. REST: 429 mit Retry-After.
    public static let gedrosselt = -32015
}

/// Ein Werkzeug des Katalogs: MCP-Werkzeug und REST-Route aus einer Quelle.
public struct Steuerwerkzeug: Sendable {
    public var name: String
    public var titel: String
    public var beschreibung: String
    public var stufe: Stufe
    public var rolle: Rolle
    public var eingabe: JSONWert
    public var ausgabe: JSONWert?
    public var route: Route
    public var idempotent: Bool
    /// Laengste Laufzeit, danach -32011 (REST 503 `app_haengt`). Unabhaengig davon die Antwortfrist des Hauptthreads
    /// (`Hauptthread.frist`, 503 `app_antwortet_nicht`).
    public var frist: Duration
    public var aktion: @Sendable (JSONWert) async throws -> WerkzeugErgebnis

    public init(name: String, titel: String, beschreibung: String, stufe: Stufe, rolle: Rolle? = nil,
                eingabe: JSONWert = Schemas.leer, ausgabe: JSONWert? = nil, route: Route, idempotent: Bool? = nil,
                frist: Duration = .seconds(10), aktion: @escaping @Sendable (JSONWert) async throws -> WerkzeugErgebnis) {
        self.name = name
        self.titel = titel
        self.beschreibung = beschreibung
        self.stufe = stufe
        self.rolle = rolle ?? stufe.mindestrolle
        self.eingabe = eingabe
        self.ausgabe = ausgabe
        self.route = route
        self.idempotent = idempotent ?? (stufe == .lesen)
        self.frist = frist
        self.aktion = aktion
    }

    var hinweise: WerkzeugHinweise {
        WerkzeugHinweise(nurLesend: stufe == .lesen, zerstoerend: stufe == .destruktiv, idempotent: idempotent, offeneWelt: false)
    }

    /// Beschreibung mit Rolle und Stufe am Ende, damit Modell und Mensch sie sehen.
    var volleBeschreibung: String { "\(beschreibung) [Stufe \(stufe.rawValue), Rolle \(rolle.rawValue), REST \(route.methode) /api/v1\(route.pfad)]" }

    /// Fuehrt das Werkzeug fuer den aktuellen Aufrufer aus: Rolle, Frist, Audit.
    func fuehreAus(_ argumente: JSONWert) async throws -> WerkzeugErgebnis {
        let wer = Aufrufer.aktuell
        guard let wer else {
            throw RPCFehler(code: HausCode.rolleFehlt, nachricht: "Kein angemeldeter Aufrufer")
        }
        guard wer.zugang.rolle >= rolle else {
            Audit.warnung("\(wer.weg) \(name) abgelehnt: \(wer.zugang.name) hat Rolle \(wer.zugang.rolle.rawValue), braucht \(rolle.rawValue)")
            throw RPCFehler(code: HausCode.rolleFehlt, nachricht: "Rolle \(rolle.rawValue) noetig, Zugang hat \(wer.zugang.rolle.rawValue)",
                            daten: ["noetig": .text(rolle.rawValue), "hat": .text(wer.zugang.rolle.rawValue)])
        }
        try Drossel.geteilt.pruefe(wer, name)
        let start = ContinuousClock.now
        do {
            let e = try await Frist.mit(frist, name: name, hauptthread: Hauptthread.frist) { try await aktion(argumente) }
            let d = (ContinuousClock.now - start).components
            let ms = d.seconds * 1000 + d.attoseconds / 1_000_000_000_000_000
            Audit.info("\(wer.weg) \(name) von \(wer.zugang.name) (\(wer.adresse ?? "?")) -> \(e.istFehler ? "Fehler: " + e.text : "ok") \(ms) ms")
            return e
        } catch let f as SteuerFehler {
            Audit.info("\(wer.weg) \(name) von \(wer.zugang.name) -> \(f.code): \(f.meldung)")
            // Meldung des Servers als Code mit Werten (protokoll/meldungen.md) mitgeben: REST nennt sie wie der Server in
            // detail_code/detail_werte (Engine 30); der MCP-Kern zeigt bei Fehlern nur den Text
            var daten: [String: JSONWert] = ["code": .text(f.code), "status": .ganz(f.status)]
            if let s = f.wartenS { daten["retry_after_s"] = .ganz(s) }
            if let m = f.serverMeldung {
                daten["detail_code"] = .text(m.code)
                if !m.werte.isEmpty { daten["detail_werte"] = .objekt(m.werte) }
            }
            throw WerkzeugFehler(f.meldung, daten: .objekt(daten))
        } catch {
            Audit.warnung("\(wer.weg) \(name) von \(wer.zugang.name) -> \(error)")
            throw error
        }
    }

    /// Als Werkzeug fuer den MCP-Kern.
    var mcp: Werkzeug {
        let w = self
        return Werkzeug(name: name, titel: titel, beschreibung: volleBeschreibung, eingabe: eingabe, ausgabe: ausgabe,
                        hinweise: hinweise) { argumente, _ in try await w.fuehreAus(argumente) }
    }
}

/// Antwortfrist des Hauptthreads (docs/engine-nebenlaeufigkeit.md W20, Auftrag Engine 28 Punkt 3). Die Werkzeuge der App
/// laufen auf dem MainActor; steht der Hauptthread, wartete ein Aufruf bisher bis zur Frist des Werkzeugs (10 s, bei
/// manchen Minuten) oder ohne Ende. Neben jedem Aufruf fragt ein Puls alle 0,5 s den MainActor; antwortet er `frist`
/// lang nicht, endet der Aufruf mit -32011 und `daten.grund` `app_antwortet_nicht` (REST 503 `app_antwortet_nicht`,
/// Retry-After 5). Ein lange laufendes Werkzeug mit freiem Hauptthread (warten, Aufnahmen) betrifft das nicht.
public enum Hauptthread {
    /// 5 s; Tests setzen weniger (`Hauptthread.$frist.withValue`)
    @TaskLocal public static var frist: Duration = .seconds(5)
    /// Der Puls: kehrt zurueck, sobald der Hauptthread ihn bedient hat. Tests setzen einen Ersatz (serielle Queue), damit
    /// ein blockierter Ersatz nicht die parallel laufenden Suiten auf dem echten Hauptthread aufhaelt.
    @TaskLocal public static var puls: @Sendable () async -> Void = { await MainActor.run {} }
    static let takt: Duration = .milliseconds(500)
    public static let grund = "app_antwortet_nicht"
}

enum Frist {
    /// Laeuft `op` laenger als `dauer`, kommt -32011 (`app_haengt`). Antwortet der Hauptthread `hauptthread` lang nicht,
    /// kommt -32011 mit `grund` `app_antwortet_nicht`. Der Vorgang selbst laeuft weiter; er laesst sich nicht abbrechen,
    /// wenn er auf den Hauptthread wartet.
    static func mit<T: Sendable>(_ dauer: Duration, name: String, hauptthread: Duration? = nil,
                                 _ op: @escaping @Sendable () async throws -> T) async throws -> T {
        let einmal = Einmal<T>()
        return try await withCheckedThrowingContinuation { k in
            einmal.setze(k)
            let arbeit = Task {
                do { einmal.fertig(.success(try await op())) } catch { einmal.fertig(.failure(error)) }
            }
            Task {
                try? await Task.sleep(for: dauer)
                if einmal.fertig(.failure(RPCFehler(code: HausCode.appHaengt, nachricht: "\(name) nach \(dauer) nicht fertig (Frist des Werkzeugs)",
                                                    daten: ["grund": "app_haengt", "status": 503]))) {
                    Audit.fehler("\(name): Frist \(dauer) ueberschritten, App haengt?")
                    arbeit.cancel()
                }
            }
            if let hauptthread {
                let puls = Hauptthread.puls
                Task {
                    let start = ContinuousClock.now
                    while !einmal.erledigt {
                        let marke = Marke()
                        let gesendet = ContinuousClock.now
                        Task { await puls(); marke.setze() }
                        while !marke.da, !einmal.erledigt, ContinuousClock.now - gesendet < hauptthread {
                            try? await Task.sleep(for: .milliseconds(20))
                        }
                        if einmal.erledigt { return }
                        if !marke.da {
                            let ms = { (d: Duration) in Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000) }
                            let seit = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-Double(ms(ContinuousClock.now - gesendet)) / 1000))
                            let f = RPCFehler(code: HausCode.appHaengt,
                                              nachricht: "App antwortet nicht: Hauptthread seit \(ms(ContinuousClock.now - gesendet)) ms blockiert (\(name))",
                                              daten: ["grund": .text(Hauptthread.grund), "status": 503, "werkzeug": .text(name),
                                                      "wartet_ms": .ganz(ms(ContinuousClock.now - gesendet)),
                                                      "aufruf_ms": .ganz(ms(ContinuousClock.now - start)), "seit": .text(seit)])
                            if einmal.fertig(.failure(f)) {
                                Audit.fehler("\(name): Hauptthread antwortet seit \(hauptthread) nicht")
                                arbeit.cancel()
                            }
                            return
                        }
                        try? await Task.sleep(for: Hauptthread.takt)
                    }
                }
            }
        }
    }

    /// Antwort des Hauptthreads auf einen Puls
    final class Marke: @unchecked Sendable {
        private let sperre = NSLock()
        private var _da = false
        var da: Bool { sperre.withLock { _da } }
        func setze() { sperre.withLock { _da = true } }
    }

    final class Einmal<T: Sendable>: @unchecked Sendable {
        private let sperre = NSLock()
        private var k: CheckedContinuation<T, Error>?
        private var _erledigt = false
        var erledigt: Bool { sperre.withLock { _erledigt } }

        func setze(_ k: CheckedContinuation<T, Error>) { sperre.withLock { self.k = k } }

        @discardableResult
        func fertig(_ r: Result<T, Error>) -> Bool {
            let k: CheckedContinuation<T, Error>? = sperre.withLock {
                guard !_erledigt else { return nil }
                _erledigt = true
                return self.k
            }
            guard let k else { return false }
            k.resume(with: r)
            return true
        }
    }
}
