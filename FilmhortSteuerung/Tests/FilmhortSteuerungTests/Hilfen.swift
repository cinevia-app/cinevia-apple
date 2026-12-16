import FilmhortMCP
import FilmhortProtokoll
import Foundation
@testable import FilmhortSteuerung

let loopback = Herkunft(adresse: "127.0.0.1", loopback: true, tls: false)
let lanTLS = Herkunft(adresse: "192.168.1.20", loopback: false, tls: true)

func anfrage(_ methode: String, _ pfad: String, token: String? = "test-token", host: String = "127.0.0.1:47811",
             json: JSONWert? = nil, kopf: [String: String] = [:]) -> HTTPAnfrage {
    var k = kopf
    k["host"] = host
    if let token { k["authorization"] = "Bearer \(token)" }
    if json != nil, k["content-type"] == nil { k["content-type"] = "application/json" }
    k["accept"] = k["accept"] ?? "application/json, text/event-stream"
    return HTTPAnfrage(methode: methode, pfad: pfad, kopf: k, koerper: json?.daten() ?? Data())
}

extension HTTPAntwort {
    var json: JSONWert { (try? JSONWert.lies(koerper ?? Data())) ?? .null }
}

/// JSON-RPC ueber /mcp (Legacy ohne Sitzung geht nicht, also mit initialize).
@MainActor
final class MCPClient {
    let dienst: SteuerDienst
    let token: String
    var sitzung: String?
    var naechsteID = 1

    init(_ d: SteuerDienst, token: String = "test-token") {
        dienst = d
        self.token = token
    }

    func rufe(_ methode: String, _ params: JSONWert = [:]) async -> JSONWert {
        if sitzung == nil, methode != "initialize" {
            let a = await rufe("initialize", ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]])
            _ = a
        }
        naechsteID += 1
        var kopf: [String: String] = [:]
        if let sitzung { kopf["mcp-session-id"] = sitzung }
        let a = await dienst.bearbeite(anfrage("POST", "/mcp", token: token,
                                               json: ["jsonrpc": "2.0", "id": .ganz(naechsteID), "method": .text(methode), "params": params],
                                               kopf: kopf), loopback)
        if methode == "initialize" { sitzung = a.kopfzeile("Mcp-Session-Id") }
        return a.json
    }

    func werkzeug(_ name: String, _ argumente: JSONWert = [:]) async -> JSONWert {
        await rufe("tools/call", ["name": .text(name), "arguments": argumente])
    }
}
