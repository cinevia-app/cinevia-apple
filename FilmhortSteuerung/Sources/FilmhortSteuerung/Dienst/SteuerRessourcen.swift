import FilmhortMCP
import FilmhortProtokoll
import Foundation

/// MCP-Ressourcen: dieselben Daten wie die Lese-Werkzeuge, fuer Clients, die lieber lesen als rufen.
/// Gelesen wird ueber den Katalog mit dem angemeldeten Aufrufer: Rolle, Audit und Rate-Limit gelten
/// wie bei `tools/call`.
///
///     steuerung://zustand                    zustand_lesen
///     steuerung://ansicht                    ansicht_lesen
///     steuerung://katalog/suche?text=...     suche (Vorlage, optional grenze=)
struct SteuerRessourcen: RessourcenQuelle {
    let katalog: SteuerKatalog

    static let zustand = "steuerung://zustand"
    static let ansicht = "steuerung://ansicht"
    static let suche = "steuerung://katalog/suche"

    func ressourcen() async -> [Ressource] {
        [Ressource(uri: Self.zustand, name: "zustand", titel: "Wiedergabezustand",
                   beschreibung: "Wie zustand_lesen: Status, Position, Dauer, Spuren, Meldung."),
         Ressource(uri: Self.ansicht, name: "ansicht", titel: "Ansicht",
                   beschreibung: "Wie ansicht_lesen: Bildschirm, Elemente mit IDs, Auswahl, Fokus.")]
    }

    func vorlagen() async -> [RessourcenVorlage] {
        [RessourcenVorlage(uriVorlage: Self.suche + "{?text,grenze}", name: "suche", titel: "Suche",
                           beschreibung: "Wie suche: Treffer in Dateien, Verlauf und im Katalog des Servers, mit adresse oder titel_id.")]
    }

    func lies(uri: String) async throws -> [RessourcenInhalt] {
        let (name, argumente) = try Self.werkzeug(fuer: uri)
        guard let w = katalog.werkzeug(name) else { throw RPCFehler.ressourceFehlt(uri) }
        let e = try await w.fuehreAus(argumente)
        if e.istFehler { throw WerkzeugFehler(e.text) }
        let inhalt: JSONWert = e.struktur ?? ["text": .text(e.text)]
        return [RessourcenInhalt(uri: uri, text: inhalt.jsonText())]
    }

    static func werkzeug(fuer uri: String) throws -> (String, JSONWert) {
        let teile = uri.split(separator: "?", maxSplits: 1).map(String.init)
        switch teile[0] {
        case zustand: return ("zustand_lesen", [:])
        case ansicht: return ("ansicht_lesen", [:])
        case suche:
            var a: [String: JSONWert] = [:]
            for (k, v) in SteuerDienst.abfrage(uri) {
                if k == "text" { a["text"] = .text(v) }
                if k == "grenze", let g = Int(v) { a["grenze"] = .ganz(g) }
            }
            return ("suche", .objekt(a))
        default: throw RPCFehler.ressourceFehlt(uri)
        }
    }
}
