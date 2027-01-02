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
//   control-tool remote-target [--code-file <file>]
//                                            simulated device: remote control only, with a mock that plays
//   control-tool remote find               Cinevia apps on the network that can be controlled
//   control-tool remote pair --device <id> --store <file> [--code-file <file>]
//                                            pair as a remote control; the code comes from stdin or from the file
//   control-tool remote measure --store <file> [--count n]
//                                            while something plays: time from press to answer for pause and play
//   control-tool performance --address … --token t [--fingerprint key] [--link wired|wifi] [--away] [--no-match] [--seconds n]
//                                            the app's performance check from this computer; result as JSON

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
    case "remote-target":
        // A device to try the remote control on without a real app: remote only, announced like the app, something plays
        let app = AppMock()
        _ = try await app.start(PlaybackRequest(source: .address("/sample.mkv")))
        var k = Probe.configuration(loopbackPort: nil, lanPort: 0)
        k.bonjourType = "_cinevia-app._tcp"
        k.deviceName = "Probe"
        k.remoteOnly = true
        k.platform = "tvos"
        let d = try Probe.service(app: app, token: nil, configuration: k)
        try await d.start()
        print("Remote target on port \(d.state.lanPort ?? 0)")
        var shown: String?
        while true {
            let pin = d.pairing.pendingRequest?.pin
            if pin != shown {
                shown = pin
                if let file = value("--code-file") {
                    if let pin { try Data(pin.utf8).write(to: URL(fileURLWithPath: file), options: .atomic) } else { try? FileManager.default.removeItem(atPath: file) }
                }
                print("code \(pin == nil ? "gone" : "shown")")
            }
            try await Task.sleep(for: .milliseconds(200))
        }
    case "remote":
        try await remote()
    case "performance":
        guard let token = value("--token") else { throw ControlError("invalid_request", "--token missing") }
        var c = try await library()
        c.token = token
        let player = PlayerStatus(model: "control-tool", link: value("--link").map { PlayerStatus.Link(rawValue: $0) }, away: arguments.contains("--away"),
                                  matchesFrameRate: arguments.contains("--no-match") ? false : nil)
        let o = try await PerformanceCheck(client: c, seconds: value("--seconds").flatMap(Double.init) ?? 12).run(player: player) { p in
            FileHandle.standardError.write(Data("\(p.step.rawValue)\(p.mbit.map { " \($0) Mbit/s" } ?? "")\n".utf8))
        }
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try e.encode(PerformanceReport(kind: .check, check: o.measurement, result: o.result)), as: UTF8.self))
    default:
        FileHandle.standardError.write(Data("Usage: control-tool tools | openapi | reference | service [--port n] [--lan] [--token t] | pair … | server-path … | remote-target | remote find|pair|measure | performance …\n".utf8))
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

/// The same client as in the app, for trying out and measuring a real device
@MainActor
func remote() async throws {
    let browser = RemoteBrowser(service: "_cinevia-app._tcp", ownID: "control-tool")
    var found: [RemoteDevice] = []
    let begin = ContinuousClock.now
    var first: Duration?
    browser.changed = { found = $0; if first == nil, !$0.isEmpty { first = ContinuousClock.now - begin } }
    browser.start()
    defer { browser.stop() }
    func device(_ id: String?) async throws -> RemoteDevice {
        for _ in 0..<100 {
            if let d = found.first(where: { $0.id == id }) { return d }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ControlError("device_unreachable", "Device not found on the network")
    }
    switch arguments.dropFirst().first {
    case "find":
        try await Task.sleep(for: .seconds(6))
        for d in found { print("\(d.name)  id=\(d.id)  \(d.address)  \(d.fingerprint.prefix(12))…") }
        print("\(found.count) found, first after \(first.map { "\($0)" } ?? "-")")
    case "pair":
        guard let store = value("--store") else { throw ControlError("invalid_request", "--store missing") }
        let d = try await device(value("--device"))
        let c = RemoteClient(address: d.address, fingerprint: d.fingerprint, token: nil)
        let p = try await c.requestPairing(name: "control-tool", kind: .computer, platform: "macos")
        print("\(d.name) now shows the code")
        var code: String?
        if let file = value("--code-file") {
            for _ in 0..<200 where code == nil {
                code = try? String(contentsOfFile: file, encoding: .utf8)
                if code == nil { try await Task.sleep(for: .milliseconds(250)) }
            }
        } else { code = readLine() }
        let r = try await c.confirmPairing(p.id, code: (code ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        let data = try JSONEncoder().encode(RemotePairing(id: d.id, name: d.name, fingerprint: d.fingerprint, token: r.token))
        guard FileManager.default.createFile(atPath: store, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw ControlError("invalid_request", "Cannot write \(store)")
        }
        print("paired, permissions \(r.permissions.map(\.rawValue).joined(separator: ","))")
    case "measure":
        guard let store = value("--store") else { throw ControlError("invalid_request", "--store missing") }
        let p = try JSONDecoder().decode(RemotePairing.self, from: Data(contentsOf: URL(fileURLWithPath: store)))
        let d = try await device(p.id)
        let c = RemoteClient(address: d.address, fingerprint: p.fingerprint, token: p.token)
        func ms(_ t: Duration) -> Double { Double(t.components.attoseconds) / 1e15 + Double(t.components.seconds) * 1000 }
        let t0 = ContinuousClock.now
        let start = try await c.state()
        print(String(format: "connect + state %.0f ms, status %@", ms(ContinuousClock.now - t0), start.status.rawValue))
        guard start.status == .playing else { throw ControlError("nothing_playing", "Start something first") }
        var times: [String: [Double]] = [:]
        var wrong = 0
        for i in 0..<(value("--count").flatMap(Int.init) ?? 20) * 2 {
            let pause = i % 2 == 0
            let t = ContinuousClock.now
            let s = try await c.control(ControlCommand(command: pause ? .pause : .next))
            times[pause ? "pause" : "play", default: []].append(ms(ContinuousClock.now - t))
            if s.status != (pause ? .paused : .playing) { wrong += 1 }
            try await Task.sleep(for: .milliseconds(700))
        }
        for (k, l) in times.sorted(by: { $0.key < $1.key }) {
            let o = l.sorted()
            print(String(format: "%@: n=%d median %.0f ms, 90 %% %.0f ms, max %.0f ms", k, o.count, o[o.count / 2], o[o.count * 9 / 10], o[o.count - 1]))
        }
        print("answers with another status than asked for: \(wrong)")
    default:
        throw ControlError("invalid_request", "remote find | pair | measure")
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
try await mainProgram()
