import CineviaProtocol
import Foundation

/// OpenAPI 3.1 from the catalog (tool = operation, `operationId` = tool name) plus the routes without authentication
/// (health, pairing). The same schemas as in `tools/list`.
public enum OpenAPI {
    public static func generate(_ k: ControlCatalog, configuration: ControlConfiguration) -> JSONValue {
        var paths: [String: [String: JSONValue]] = [:]
        let problem: JSONValue = ["$ref": "#/components/responses/Problem"]
        for w in k.tools {
            var op: [String: JSONValue] = [
                "operationId": .text(w.name),
                "summary": .text(w.title),
                "description": .text(w.description),
                "tags": .list([.text(w.level.rawValue)]),
                "x-mcp-tool": .text(w.name),
                "x-tier": .text(w.level.rawValue),
                "x-role": .text(w.role.rawValue),
            ]
            var parameter: [JSONValue] = w.route.parameter.map { p in
                ["name": .text(p), "in": "path", "required": true, "schema": w.input["properties"]?[p] ?? ["type": "string"]]
            }
            let properties = w.input["properties"]?.object ?? [:]
            let required = Set(w.input["required"]?.list?.compactMap(\.text) ?? [])
            let inBody = ["POST", "PUT", "PATCH"].contains(w.route.method)
            if inBody {
                var schema = w.input
                if case .object(var o) = schema, !w.route.parameter.isEmpty {
                    var e = properties
                    for p in w.route.parameter { e[p] = nil }
                    o["properties"] = .object(e)
                    o["required"] = .list(required.subtracting(w.route.parameter).sorted().map { .text($0) })
                    schema = .object(o)
                }
                if !(schema["properties"]?.object ?? [:]).isEmpty {
                    op["requestBody"] = ["required": .bool(!required.subtracting(w.route.parameter).isEmpty),
                                         "content": ["application/json": ["schema": schema]]]
                }
            } else {
                for (name, s) in properties.sorted(by: { $0.key < $1.key }) where !w.route.parameter.contains(name) {
                    var q: [String: JSONValue] = ["name": .text(name), "in": "query", "required": .bool(required.contains(name)), "schema": s]
                    if let d = s["description"] { q["description"] = d }
                    parameter.append(.object(q))
                }
            }
            if !parameter.isEmpty { op["parameters"] = .list(parameter) }
            let ok: JSONValue
            switch w.route.response {
            case .json:
                ok = ["description": "Result (like structuredContent in MCP)",
                      "content": ["application/json": ["schema": w.output ?? ["type": "object"]]]]
            case .binary(_, let type, let fields):
                var o: [String: JSONValue] = ["description": "Raw data", "content": .object([type: ["schema": ["type": "string", "contentMediaType": .text(type)]]])]
                if !fields.isEmpty {
                    var k: [String: JSONValue] = [:]
                    for (f, name) in fields {
                        k[name] = ["description": .text("Field \(f) of the MCP answer"), "schema": w.output?["properties"]?[f] ?? ["type": "string"]]
                    }
                    o["headers"] = .object(k)
                }
                ok = .object(o)
            }
            op["responses"] = ["200": ok, "400": problem, "401": problem, "403": problem, "422": problem, "503": problem]
            paths["/api/v2" + w.route.path, default: [:]][w.route.method.lowercased()] = .object(op)
        }
        let r = { (n: String) -> JSONValue in ["$ref": .text("#/components/schemas/\(n)")] }
        paths["/api/v2/health"] = ["get": [
            "operationId": "health", "summary": "Sign of life, without authentication", "security": [], "tags": ["public"],
            "responses": ["200": ["description": "Running", "content": ["application/json": ["schema": ["type": "object"]]]]],
        ]]
        // Same path as get_pairing/cancel_pairing (GET/DELETE with authentication): add the public POST next to them
        paths["/api/v2/pairing", default: [:]]["post"] = [
            "operationId": "requestPairing", "summary": "Request pairing; the app shows a six-digit PIN",
            "parameters": [["name": "scope", "in": "query", "description": "remote: the access grant may only control playback", "schema": ["type": "string", "enum": ["remote"]]]],
            "description": "Like POST /pairing at the media library server (protocol types PairingRequest etc.). One open request at a time, valid 5 minutes, 5 failed attempts.",
            "security": [], "tags": ["public"],
            "requestBody": ["required": true, "content": ["application/json": ["schema": r("PairingRequest")]]],
            "responses": ["201": ["description": "PIN is shown", "content": ["application/json": ["schema": r("PairingProcess")]]],
                          "429": problem],
        ]
        paths["/api/v2/pairing/{pairing_id}"] = ["get": [
            "operationId": "getPairingStatus", "summary": "Status of a pairing", "security": [], "tags": ["public"],
            "parameters": [["name": "pairing_id", "in": "path", "required": true, "schema": ["type": "string"]]],
            "responses": ["200": ["description": "Status", "content": ["application/json": ["schema": r("PairingProcess")]]], "404": problem],
        ], "delete": [
            "operationId": "withdrawPairing", "summary": "Withdraw the own request; the PIN disappears from the screen", "security": [], "tags": ["public"],
            "parameters": [["name": "pairing_id", "in": "path", "required": true, "schema": ["type": "string"]]],
            "responses": ["200": ["description": "Withdrawn"], "404": problem],
        ]]
        paths["/api/v2/pairing/{pairing_id}/confirm"] = ["post": [
            "operationId": "confirmPairing", "summary": "Send the PIN, receive the token (in plain text only this once)",
            "security": [], "tags": ["public"],
            "parameters": [["name": "pairing_id", "in": "path", "required": true, "schema": ["type": "string"]]],
            "requestBody": ["required": true, "content": ["application/json": ["schema": r("PairingConfirmation")]]],
            "responses": ["200": ["description": "Paired", "content": ["application/json": ["schema": r("PairingResult")]]],
                          "400": problem, "404": problem, "410": problem],
        ]]
        return [
            "openapi": "3.1.0",
            "info": [
                "title": .text("\(configuration.productName) app control API"),
                "version": .text(configuration.version),
                "summary": "Control the app via REST; the same tools via MCP at /mcp.",
                "description": .text(description),
            ],
            "servers": [["url": .text("http://127.0.0.1:\(ControlConfiguration.defaultLoopbackPort)")],
                        ["url": .text("https://{host}:\(ControlConfiguration.defaultLanPort)"), "variables": ["host": ["default": "appletv.local"]]]],
            "security": [["token": []]],
            "tags": .list(ToolLevel.allCases.map { ["name": .text($0.rawValue), "description": .text(tagText($0))] } + [["name": "public", "description": "Without authentication"]]),
            "paths": .object(paths.mapValues { .object($0) }),
            "components": [
                "securitySchemes": ["token": ["type": "http", "scheme": "bearer", "description": "Token from pairing or from the app (Settings, API & MCP)"]],
                "responses": ["Problem": ["description": "Error per RFC 9457 with a stable code",
                                          "content": ["application/problem+json": ["schema": r("Problem")]]]],
                "schemas": [
                    "Problem": Schemas.output(["type": Schemas.text(), "title": Schemas.text(), "status": Schemas.whole(),
                                               "code": Schemas.text(), "detail": Schemas.text(),
                                               "detail_code": Schemas.text(), "detail_values": ["type": "object"]], required: ["status", "code", "detail"]),
                    "PairingRequest": Schemas.object(["device_name": Schemas.text(), "device_kind": Schemas.text(enumeration: DeviceKind.known.map(\.rawValue)),
                                                      "platform": Schemas.text(), "client": ["type": "object"], "capabilities": ["type": "object"]],
                                                     required: ["device_name", "device_kind", "platform"], open: true),
                    "PairingProcess": Schemas.output(["id": Schemas.text(), "status": Schemas.text(enumeration: PairingStatus.known.map(\.rawValue)),
                                                       "code_length": Schemas.whole(), "valid_until": Schemas.text(), "fingerprint": Schemas.text(),
                                                       "device_name": Schemas.text()], required: ["id", "status", "valid_until"]),
                    "PairingConfirmation": Schemas.object(["code": Schemas.text()], required: ["code"]),
                    "PairingResult": Schemas.output(["device_id": Schemas.text(), "token": Schemas.text(), "token_id": Schemas.text(),
                                                        "permissions": Schemas.list(Schemas.text()), "fingerprint": Schemas.text()],
                                                       required: ["device_id", "token", "token_id", "permissions"]),
                ],
            ],
        ]
    }

    static func tagText(_ s: ToolLevel) -> String {
        switch s {
        case .read: "Read only"
        case .interaction: "Changes state, can be undone"
        case .destructive: "Cannot be undone (role manage)"
        }
    }

    static let description = """
        Every tool of the MCP catalog is an operation here (operationId = tool name). \
        GET/DELETE take the arguments as query parameters, POST/PUT/PATCH as a JSON body; path parameters \
        are arguments. The answer is what MCP returns as structuredContent. Errors come as \
        application/problem+json. Authentication with a bearer token; roles read < control < manage. \
        503 with Retry-After 5: app_not_responding (the app's main thread did not answer for 5 s, the app \
        is stuck) or app_stalled (the tool did not finish within its deadline).
        """

    public static func redocHTML(title: String) -> String {
        """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(title) app control API</title></head>
        <body><redoc spec-url="/api/v2/openapi.json"></redoc>
        <script src="https://cdn.jsdelivr.net/npm/redoc@2.1.5/bundles/redoc.standalone.js"></script>
        </body></html>
        """
    }

    /// Tool reference as Markdown (docs/control-tools.md).
    public static func reference(_ k: ControlCatalog) -> String {
        var s = "# Tool reference\n\nGenerated from the catalog with `swift run control-tool reference`. Do not edit by hand.\n\n"
        s += "| Tool | Tier | Role | REST | Title |\n|---|---|---|---|---|\n"
        for w in k.tools {
            s += "| `\(w.name)` | \(w.level.rawValue) | \(w.role.rawValue) | `\(w.route.method) /api/v2\(w.route.path)` | \(w.title) |\n"
        }
        for w in k.tools {
            s += "\n## \(w.name)\n\n\(w.description)\n\n"
            s += "- Tier `\(w.level.rawValue)`, role `\(w.role.rawValue)`, REST `\(w.route.method) /api/v2\(w.route.path)`\n"
            let e = w.input["properties"]?.object ?? [:]
            let required = Set(w.input["required"]?.list?.compactMap(\.text) ?? [])
            if !e.isEmpty {
                s += "- Input:\n"
                for (n, sch) in e.sorted(by: { $0.key < $1.key }) {
                    let type = sch["type"].map { $0.text ?? $0.jsonText() } ?? "any"
                    let values = sch["enum"]?.list.map { " (" + $0.compactMap(\.text).joined(separator: ", ") + ")" } ?? ""
                    s += "  - `\(n)`\(required.contains(n) ? " (required)" : ""): \(type)\(values)\(sch["description"]?.text.map { " – \($0)" } ?? "")\n"
                }
            }
            if let a = w.output?["properties"]?.object {
                s += "- Output: " + a.keys.sorted().map { "`\($0)`" }.joined(separator: ", ") + "\n"
            }
        }
        return s
    }
}
