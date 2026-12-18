import CineviaProtocol
import CineviaControl
import Foundation

// Command line for the catalog of the app control API.
//
//   control-tool tools                 tools/list as JSON (like the golden file)
//   control-tool openapi               OpenAPI 3.1 as JSON
//   control-tool reference             tool reference as Markdown
//   control-tool service [--port n] [--lan] [--token t]
//                                            probe service with a mock (without the app), until Ctrl-C
//   control-tool pair --address https://host:port [--fingerprint hex]
//                                            request pairing at the media library server (the server shows the code)
//   control-tool pair --address … --pairing <id> --code <code>
//                                            confirm; prints device_id and the device token
//   control-tool server-path --address … --token t --device <id> [--fingerprint hex] [--seconds n]
//                                            server path with a mock against a real server, status per second

let arguments = Array(CommandLine.arguments.dropFirst())

func value(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}

@MainActor
func mainProgram() async throws {
    switch arguments.first {
    case "tools":
        let d = try Probe.service()
        print(await Probe.toolList(d), terminator: "")
    case "openapi":
        let d = try Probe.service()
        print(OpenAPI.generate(d.catalog, configuration: ControlConfiguration(
            serviceName: "app", productName: "App", version: "0.1", bonjourType: "_app._tcp", deviceName: "App")).jsonText(pretty: true))
    case "reference":
        let d = try Probe.service()
        print(OpenAPI.reference(d.catalog), terminator: "")
    case "service":
        let port = value("--port").flatMap(UInt16.init) ?? ControlConfiguration.defaultLoopbackPort
        let lan = arguments.contains("--lan")
        let token = value("--token") ?? "st1_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let d = try Probe.service(token: token, configuration: Probe.configuration(loopbackPort: port, lanPort: lan ? port + 1 : nil))
        try await d.start()
        let z = d.state
        print("Probe service with a mock")
        if let p = z.loopbackPort { print("  MCP   http://127.0.0.1:\(p)/mcp\n  REST  http://127.0.0.1:\(p)/api/v2/docs") }
        if let p = z.lanPort { print("  LAN   https://<ip>:\(p)/mcp  fingerprint \(z.fingerprint ?? "-")") }
        print("  Token \(token)")
        print("  claude mcp add --transport http app-probe http://127.0.0.1:\(z.loopbackPort ?? port)/mcp --header \"Authorization: Bearer \(token)\"")
        while true { try await Task.sleep(for: .seconds(3600)) }
    case "pair":
        let c = try await library()
        if let id = value("--pairing"), let code = value("--code") {
            let e = try await c.confirmPairing(id, code: code)
            print("device_id \(e.deviceId)\ntoken \(e.token)\npermissions \(e.permissions.map(\.rawValue).joined(separator: ","))")
        } else {
            let g = AppMock().device()
            let a = PairingRequest(deviceName: value("--name") ?? "control-tool", deviceKind: g.kind, platform: g.platform,
                                   client: Program(name: "control-tool", version: "0.1"), capabilities: g.capabilities)
            let (v, _) = try await c.requestPairing(a)
            print("pairing \(v.id) \(v.status.rawValue), valid until \(v.validUntil)")
            print("The server now shows the code. Then: pair --address \(c.address) --pairing \(v.id) --code <code>")
        }
    case "server-path":
        guard let token = value("--token"), let device = value("--device") else { throw ControlError("invalid_request", "--token and --device missing") }
        let c = try await library()
        let app = AppMock()
        let accessGrants = AccessGrantList(store: InMemoryStore())
        let pairing = Pairing(accessGrants: accessGrants)
        let catalog = ControlCatalog.app(app, accessGrants: accessGrants, pairing: pairing, info: {
            ServiceInfo(version: "0.1", mcp: [], api: [], fingerprint: nil, lan: false, bonjour: nil)
        }, controlSettings: { [] })
        let method = DevicePath(app: app) { catalog }
        method.start(DevicePath.Account(address: c.address, fingerprint: c.fingerprint, token: token, deviceID: device))
        let seconds = value("--seconds").flatMap(Int.init) ?? 30
        var before = ""
        for s in 0..<seconds {
            try await Task.sleep(for: .seconds(1))
            let z = "status=\(method.status.text) messages=\(method.messages) command=\(method.lastCommand ?? "-") error=\(method.lastError ?? "-") app=\(app.status.rawValue)"
            if z != before { print("\(s + 1) s  \(z)") }
            before = z
        }
        await method.pauseControl("end")
        print("End: status=\(method.status.text) messages=\(method.messages) error=\(method.lastError ?? "-")")
    default:
        FileHandle.standardError.write(Data("Usage: control-tool tools | openapi | reference | service [--port n] [--lan] [--token t] | pair … | server-path …\n".utf8))
        exit(2)
    }
}

/// Client for `--address`; without `--fingerprint` the key (SPKI) of the first answer applies (GET /server).
func library() async throws -> LibraryClient {
    guard let address = value("--address") else { throw ControlError("invalid_request", "--address missing") }
    var c = LibraryClient(address: address, fingerprint: value("--fingerprint"))
    let response = try await c.sendMessage("GET", "/server")
    let s = try JSONDecoder().decode(ServerDetails.self, from: response.data)
    if c.fingerprint == nil { c.fingerprint = response.seenKey ?? response.watched }
    print("server \(s.name) \(s.software?.version ?? "") log \(s.protocolVersion), key \(response.seenKey ?? "-")")
    if let f = s.fingerprint, let g = response.watched, !Fingerprint.equal(f, g) {
        print("Note: /server names fingerprint \(f), the certificate has \(g)")
    }
    return c
}

setvbuf(stdout, nil, _IOLBF, 0)
try await mainProgram()
