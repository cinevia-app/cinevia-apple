import FilmhortProtokoll
import Foundation

/// OpenAPI 3.1 aus dem Katalog (Werkzeug = Operation, `operationId` = Werkzeugname) plus die
/// Routen ohne Anmeldung (Gesundheit, Kopplung). Dieselben Schemas wie in `tools/list`.
public enum OpenAPI {
    public static func erzeuge(_ k: SteuerKatalog, konfiguration: SteuerKonfiguration) -> JSONWert {
        var pfade: [String: [String: JSONWert]] = [:]
        let problem: JSONWert = ["$ref": "#/components/responses/Problem"]
        for w in k.werkzeuge {
            var op: [String: JSONWert] = [
                "operationId": .text(w.name),
                "summary": .text(w.titel),
                "description": .text(w.beschreibung),
                "tags": .liste([.text(w.stufe.rawValue)]),
                "x-mcp-tool": .text(w.name),
                "x-stufe": .text(w.stufe.rawValue),
                "x-rolle": .text(w.rolle.rawValue),
            ]
            var parameter: [JSONWert] = w.route.parameter.map { p in
                ["name": .text(p), "in": "path", "required": true, "schema": w.eingabe["properties"]?[p] ?? ["type": "string"]]
            }
            let eigenschaften = w.eingabe["properties"]?.objekt ?? [:]
            let pflicht = Set(w.eingabe["required"]?.liste?.compactMap(\.text) ?? [])
            let imKoerper = ["POST", "PUT", "PATCH"].contains(w.route.methode)
            if imKoerper {
                var schema = w.eingabe
                if case .objekt(var o) = schema, !w.route.parameter.isEmpty {
                    var e = eigenschaften
                    for p in w.route.parameter { e[p] = nil }
                    o["properties"] = .objekt(e)
                    o["required"] = .liste(pflicht.subtracting(w.route.parameter).sorted().map { .text($0) })
                    schema = .objekt(o)
                }
                if !(schema["properties"]?.objekt ?? [:]).isEmpty {
                    op["requestBody"] = ["required": .bool(!pflicht.subtracting(w.route.parameter).isEmpty),
                                         "content": ["application/json": ["schema": schema]]]
                }
            } else {
                for (name, s) in eigenschaften.sorted(by: { $0.key < $1.key }) where !w.route.parameter.contains(name) {
                    var q: [String: JSONWert] = ["name": .text(name), "in": "query", "required": .bool(pflicht.contains(name)), "schema": s]
                    if let d = s["description"] { q["description"] = d }
                    parameter.append(.objekt(q))
                }
            }
            if !parameter.isEmpty { op["parameters"] = .liste(parameter) }
            let ok: JSONWert
            switch w.route.antwort {
            case .json:
                ok = ["description": "Ergebnis (wie structuredContent in MCP)",
                      "content": ["application/json": ["schema": w.ausgabe ?? ["type": "object"]]]]
            case .binaer(_, let typ, let felder):
                var o: [String: JSONWert] = ["description": "Rohdaten", "content": .objekt([typ: ["schema": ["type": "string", "contentMediaType": .text(typ)]]])]
                if !felder.isEmpty {
                    var k: [String: JSONWert] = [:]
                    for (f, name) in felder {
                        k[name] = ["description": .text("Feld \(f) der MCP-Antwort"), "schema": w.ausgabe?["properties"]?[f] ?? ["type": "string"]]
                    }
                    o["headers"] = .objekt(k)
                }
                ok = .objekt(o)
            }
            op["responses"] = ["200": ok, "400": problem, "401": problem, "403": problem, "422": problem, "503": problem]
            pfade["/api/v1" + w.route.pfad, default: [:]][w.route.methode.lowercased()] = .objekt(op)
        }
        let r = { (n: String) -> JSONWert in ["$ref": .text("#/components/schemas/\(n)")] }
        pfade["/api/v1/gesundheit"] = ["get": [
            "operationId": "gesundheit", "summary": "Lebenszeichen, ohne Anmeldung", "security": [], "tags": ["offen"],
            "responses": ["200": ["description": "Laeuft", "content": ["application/json": ["schema": ["type": "object"]]]]],
        ]]
        pfade["/api/v1/pairing"] = ["post": [
            "operationId": "pairingAnfragen", "summary": "Kopplung anfragen; die App zeigt eine sechsstellige PIN",
            "description": "Wie POST /pairing am Mediathek-Server. Eine offene Anfrage zur Zeit, 5 Minuten gueltig, 5 Fehlversuche.",
            "security": [], "tags": ["offen"],
            "requestBody": ["required": true, "content": ["application/json": ["schema": r("PairingAnfrage")]]],
            "responses": ["201": ["description": "PIN wird angezeigt", "content": ["application/json": ["schema": r("PairingVorgang")]]],
                          "429": problem],
        ]]
        pfade["/api/v1/pairing/{pairing_id}"] = ["get": [
            "operationId": "pairingStatus", "summary": "Stand einer Kopplung", "security": [], "tags": ["offen"],
            "parameters": [["name": "pairing_id", "in": "path", "required": true, "schema": ["type": "string"]]],
            "responses": ["200": ["description": "Stand", "content": ["application/json": ["schema": r("PairingVorgang")]]], "404": problem],
        ]]
        pfade["/api/v1/pairing/{pairing_id}/bestaetigen"] = ["post": [
            "operationId": "pairingBestaetigen", "summary": "PIN schicken, Token erhalten (nur dieses eine Mal im Klartext)",
            "security": [], "tags": ["offen"],
            "parameters": [["name": "pairing_id", "in": "path", "required": true, "schema": ["type": "string"]]],
            "requestBody": ["required": true, "content": ["application/json": ["schema": r("PairingBestaetigung")]]],
            "responses": ["200": ["description": "Gekoppelt", "content": ["application/json": ["schema": r("PairingErgebnis")]]],
                          "400": problem, "404": problem, "410": problem],
        ]]
        return [
            "openapi": "3.1.0",
            "info": [
                "title": .text("\(konfiguration.produktName) App-Steuerung"),
                "version": .text(konfiguration.version),
                "summary": "Steuerung der App per REST; dieselben Werkzeuge per MCP unter /mcp.",
                "description": .text(beschreibung),
            ],
            "servers": [["url": .text("http://127.0.0.1:\(SteuerKonfiguration.standardLoopbackPort)")],
                        ["url": .text("https://{host}:\(SteuerKonfiguration.standardLanPort)"), "variables": ["host": ["default": "appletv.local"]]]],
            "security": [["token": []]],
            "tags": .liste(Stufe.allCases.map { ["name": .text($0.rawValue), "description": .text(tagText($0))] } + [["name": "offen", "description": "Ohne Anmeldung"]]),
            "paths": .objekt(pfade.mapValues { .objekt($0) }),
            "components": [
                "securitySchemes": ["token": ["type": "http", "scheme": "bearer", "description": "Token aus der Kopplung oder aus der App (Einstellungen, API & MCP)"]],
                "responses": ["Problem": ["description": "Fehler nach RFC 9457 mit stabilem code",
                                          "content": ["application/problem+json": ["schema": r("Fehler")]]]],
                "schemas": [
                    "Fehler": Schemas.ausgabe(["type": Schemas.text(), "title": Schemas.text(), "status": Schemas.ganz(),
                                               "code": Schemas.text(), "detail": Schemas.text(),
                                               "detail_code": Schemas.text(), "detail_werte": ["type": "object"]], pflicht: ["status", "code", "detail"]),
                    "PairingAnfrage": Schemas.objekt(["geraet_name": Schemas.text(), "geraet_art": Schemas.text(aufzaehlung: GeraetArt.bekannt.map(\.rawValue)),
                                                      "plattform": Schemas.text(), "client": ["type": "object"], "faehigkeiten": ["type": "object"]],
                                                     pflicht: ["geraet_name", "geraet_art", "plattform"], offen: true),
                    "PairingVorgang": Schemas.ausgabe(["id": Schemas.text(), "status": Schemas.text(aufzaehlung: PairingStatus.bekannt.map(\.rawValue)),
                                                       "code_laenge": Schemas.ganz(), "gueltig_bis": Schemas.text(), "fingerabdruck": Schemas.text(),
                                                       "geraet_name": Schemas.text()], pflicht: ["id", "status", "gueltig_bis"]),
                    "PairingBestaetigung": Schemas.objekt(["code": Schemas.text()], pflicht: ["code"]),
                    "PairingErgebnis": Schemas.ausgabe(["geraet_id": Schemas.text(), "token": Schemas.text(), "token_id": Schemas.text(),
                                                        "rechte": Schemas.liste(Schemas.text()), "fingerabdruck": Schemas.text()],
                                                       pflicht: ["geraet_id", "token", "token_id", "rechte"]),
                ],
            ],
        ]
    }

    static func tagText(_ s: Stufe) -> String {
        switch s {
        case .lesen: "Nur lesend"
        case .interaktion: "Aendert Zustand, zuruecknehmbar"
        case .destruktiv: "Nicht zuruecknehmbar (Rolle verwalten)"
        }
    }

    static let beschreibung = """
        Jedes Werkzeug des MCP-Katalogs ist hier eine Operation (operationId = Werkzeugname). \
        GET/DELETE nehmen die Argumente als Abfrageparameter, POST/PATCH als JSON-Koerper; Pfadparameter \
        sind Argumente. Die Antwort ist das, was MCP als structuredContent liefert. Fehler kommen als \
        application/problem+json. Anmeldung mit Bearer-Token; Rollen lesen < steuern < verwalten. \
        503 mit Retry-After 5: app_antwortet_nicht (der Hauptthread der App hat 5 s nicht geantwortet, die App \
        haengt) oder app_haengt (das Werkzeug wurde in seiner Frist nicht fertig).
        """

    public static func redocHTML(titel: String) -> String {
        """
        <!doctype html>
        <html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(titel) App-Steuerung</title></head>
        <body><redoc spec-url="/api/v1/openapi.json"></redoc>
        <script src="https://cdn.jsdelivr.net/npm/redoc@2.1.5/bundles/redoc.standalone.js"></script>
        </body></html>
        """
    }

    /// Werkzeug-Referenz als Markdown (docs/steuerung-werkzeuge.md).
    public static func referenz(_ k: SteuerKatalog) -> String {
        var s = "# Werkzeug-Referenz\n\nErzeugt mit `swift run steuerung-werkzeug referenz` aus dem Katalog. Nicht von Hand aendern.\n\n"
        s += "| Werkzeug | Stufe | Rolle | REST | Titel |\n|---|---|---|---|---|\n"
        for w in k.werkzeuge {
            s += "| `\(w.name)` | \(w.stufe.rawValue) | \(w.rolle.rawValue) | `\(w.route.methode) /api/v1\(w.route.pfad)` | \(w.titel) |\n"
        }
        for w in k.werkzeuge {
            s += "\n## \(w.name)\n\n\(w.beschreibung)\n\n"
            s += "- Stufe `\(w.stufe.rawValue)`, Rolle `\(w.rolle.rawValue)`, REST `\(w.route.methode) /api/v1\(w.route.pfad)`\n"
            let e = w.eingabe["properties"]?.objekt ?? [:]
            let pflicht = Set(w.eingabe["required"]?.liste?.compactMap(\.text) ?? [])
            if !e.isEmpty {
                s += "- Eingabe:\n"
                for (n, sch) in e.sorted(by: { $0.key < $1.key }) {
                    let typ = sch["type"].map { $0.text ?? $0.jsonText() } ?? "beliebig"
                    let werte = sch["enum"]?.liste.map { " (" + $0.compactMap(\.text).joined(separator: ", ") + ")" } ?? ""
                    s += "  - `\(n)`\(pflicht.contains(n) ? " (Pflicht)" : ""): \(typ)\(werte)\(sch["description"]?.text.map { " – \($0)" } ?? "")\n"
                }
            }
            if let a = w.ausgabe?["properties"]?.objekt {
                s += "- Ausgabe: " + a.keys.sorted().map { "`\($0)`" }.joined(separator: ", ") + "\n"
            }
        }
        return s
    }
}
