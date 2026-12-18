import CineviaMCP
import CineviaProtocol
import Foundation
import Testing
@testable import CineviaControl

@MainActor
@Suite("Catalog")
struct CatalogTests {
    let catalog = try! Probe.service().catalog

    @Test("Limits: at most 100 tools, names <= 63 characters, unique, snake_case")
    func limits() {
        #expect(catalog.tools.count <= ControlCatalog.maxTools)
        #expect(catalog.tools.count >= 25)
        let names = catalog.tools.map(\.name)
        #expect(Set(names).count == names.count)
        for n in names {
            #expect(n.count <= ControlCatalog.maxNameLength, "\(n)")
            #expect(n.allSatisfy { $0.isLowercase || $0.isNumber || $0 == "_" }, "\(n)")
        }
    }

    @Test("The tools from the task are all there")
    func job() {
        let expected = ["get_state", "start_playback", "control_playback", "list_tracks", "list_chapters",
                    "diagnose", "get_view", "navigate", "search", "connect_server", "pair_server",
                    "list_servers", "get_settings", "set_setting", "get_device_info", "screenshot", "get_log",
                    "select_audio_track", "select_subtitles", "get_smoothing", "set_smoothing"]
        for n in expected { #expect(catalog.tool(n) != nil, "\(n) missing") }
    }

    @Test("Tier determines annotations, read tools have outputSchema, destructive ones need manage")
    func levels() {
        for w in catalog.tools {
            let h = w.hints
            #expect(h.readOnly == (w.level == .read), "\(w.name)")
            #expect(h.destructive == (w.level == .destructive), "\(w.name)")
            // renew_token: every access grant may renew its own token, also with role read.
            if w.name != "renew_token" { #expect(w.role >= w.level.minimumRole, "\(w.name)") }
            if w.level == .read { #expect(w.output != nil, "\(w.name) without outputSchema") }
            if w.level == .destructive { #expect(w.role == .manage, "\(w.name)") }
            if w.level == .read { #expect(["GET"].contains(w.route.method), "\(w.name): read-only, but \(w.route.method)") }
            #expect(w.input["type"]?.text == "object", "\(w.name)")
        }
    }

    @Test("REST routes are unique, path parameters are in the input schema")
    func routes() {
        var watched = Set<String>()
        for w in catalog.tools {
            let s = "\(w.route.method) \(w.route.path)"
            #expect(!watched.contains(s), "\(s) duplicated")
            watched.insert(s)
            for p in w.route.parameter {
                #expect(w.input["properties"]?[p] != nil, "\(w.name): path parameter \(p) missing in the schema")
                #expect(w.input["required"]?.list?.contains(.text(p)) == true, "\(w.name): \(p) not required")
            }
        }
    }

    @Test("OpenAPI has one operation per tool with operationId = name")
    func openapi() {
        let o = OpenAPI.generate(catalog, configuration: Probe.configuration())
        #expect(o["openapi"]?.text == "3.1.0")
        var ids: [String] = []
        for (_, path) in o["paths"]?.object ?? [:] {
            for (_, op) in path.object ?? [:] { if let id = op["operationId"]?.text { ids.append(id) } }
        }
        for w in catalog.tools { #expect(ids.contains(w.name), "\(w.name)") }
        #expect(ids.contains("requestPairing"))
    }
}

/// The schemas that exist in the protocol must have the same fields as the types from CineviaProtocol (which are
/// themselves tested against openapi.yaml).
@Suite("Schemas against CineviaProtocol")
struct SchemaTests {
    func fields(_ w: JSONValue) -> Set<String> { Set(w.object?.keys.map { $0 } ?? []) }
    func properties(_ s: JSONValue) -> Set<String> { Set(s["properties"]?.object?.keys.map { $0 } ?? []) }

    @Test func playbackState() throws {
        let z = PlaybackState(status: .playing, titleId: "t", fileId: "d", position: 1, duration: 2, audioTrack: 1, subtitleTrack: 2,
                                  message: "m", volume: 0.5, time: "2026-11-08T00:00:00Z")
        #expect(fields(try JSONValue.off(z)) == properties(Schemas.playbackState))
    }

    @Test func controlCommand() throws {
        let b = ControlCommand(command: .jump, position: 1, seconds: 2, chapters: 3, track: 4, value: 0.5)
        #expect(fields(try JSONValue.off(b)) == properties(Schemas.controlCommand))
        #expect(Schemas.controlCommand["properties"]?["command"]?["enum"]?.list?.count == DeviceCommand.known.count)
    }

    @Test func receiptAndDevice() throws {
        let q = CommandAck(commandId: "b", deviceId: "g", deliveredAt: "2026-11-08T00:00:00Z")
        #expect(fields(try JSONValue.off(q)) == properties(Schemas.commandReceipt))
        let f = Capabilities(container: ["mkv"], video: ["hevc"], hdr: ["hdr10"], audio: ["ac3"], audioPassThrough: [], subtitles: [],
                             maxBitrate: 1, maxResolution: .init(width: 1, height: 1), frameRates: [24])
        #expect(fields(try JSONValue.off(f)) == properties(Schemas.capabilities))
        let g = Device(id: "g", name: "n", kind: .tv, platform: "tvos", connected: true, lastConnected: "2026-11-08T00:00:00Z",
                       controllable: true, capabilities: f, state: PlaybackState(status: .empty, time: "2026-11-08T00:00:00Z"))
        #expect(fields(try JSONValue.off(g)) == properties(Schemas.device))
    }

    @Test("Outputs of the mock match their outputSchemas")
    @MainActor func outputs() async throws {
        let app = AppMock()
        let d = try Probe.service(app: app)
        _ = try await app.start(PlaybackRequest(source: .address("/a.mkv")))
        let who = Caller(access: d.accessGrants.all[0], address: nil, method: "test")
        for w in d.catalog.tools where w.level == .read {
            // at the pace of the throttle (20 tokens in stock, then one per 50 ms); there are more than 20 read tools
            try await Task.sleep(for: .milliseconds(55))
            // read tools with required input get an example from the mock
            let input: JSONValue = ["get_source_findings": ["source": "qu-1"]][w.name] ?? [:]
            let e = try await Caller.$current.withValue(who) { try await w.runFrom(input) }
            guard let s = e.structure, let schema = w.output else { continue }
            #expect(SchemaChecker.check(s, against: schema).isEmpty, "\(w.name): \(SchemaChecker.check(s, against: schema))")
        }
    }
}
