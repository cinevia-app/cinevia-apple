import CineviaMCP
import CineviaProtocol
import Foundation
@testable import CineviaControl

let loopback = Origin(address: "127.0.0.1", loopback: true, tls: false)
let lanTLS = Origin(address: "192.168.1.20", loopback: false, tls: true)

func request(_ method: String, _ path: String, token: String? = "test-token", host: String = "127.0.0.1:47811",
             json: JSONValue? = nil, header: [String: String] = [:]) -> HTTPRequest {
    var k = header
    k["host"] = host
    if let token { k["authorization"] = "Bearer \(token)" }
    if json != nil, k["content-type"] == nil { k["content-type"] = "application/json" }
    k["accept"] = k["accept"] ?? "application/json, text/event-stream"
    return HTTPRequest(method: method, path: path, header: k, body: json?.data() ?? Data())
}

extension HTTPResponse {
    var json: JSONValue { (try? JSONValue.readInto(body ?? Data())) ?? .null }
}

/// JSON-RPC over /mcp (legacy without session does not work, so with initialize).
@MainActor
final class MCPClient {
    let service: ControlService
    let token: String
    var session: String?
    var nextID = 1

    init(_ d: ControlService, token: String = "test-token") {
        service = d
        self.token = token
    }

    func call(_ method: String, _ params: JSONValue = [:]) async -> JSONValue {
        if session == nil, method != "initialize" {
            let a = await call("initialize", ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]])
            _ = a
        }
        nextID += 1
        var header: [String: String] = [:]
        if let session { header["mcp-session-id"] = session }
        let a = await service.process(request("POST", "/mcp", token: token,
                                               json: ["jsonrpc": "2.0", "id": .whole(nextID), "method": .text(method), "params": params],
                                               header: header), loopback)
        if method == "initialize" { session = a.headerLine("Mcp-Session-Id") }
        return a.json
    }

    func tool(_ name: String, _ arguments: JSONValue = [:]) async -> JSONValue {
        await call("tools/call", ["name": .text(name), "arguments": arguments])
    }
}
