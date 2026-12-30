import CineviaMCP
import CineviaProtocol
import Foundation
import Testing
@testable import CineviaControl

@MainActor
@Suite("Remote control", .serialized)
struct RemoteTests {
    func service(remoteOnly: Bool = true, playing: Bool = false) async throws -> ControlService {
        let app = AppMock()
        if playing { _ = try await app.start(PlaybackRequest(source: .address("/a.mkv"))) }
        var k = Probe.configuration(loopbackPort: nil, lanPort: 0)
        k.remoteOnly = remoteOnly
        return try Probe.service(app: app, role: .remote, configuration: k)
    }

    @Test("Role remote: playback yes, server, settings, log, images and foreign addresses no")
    func scope() async throws {
        let d = try await service(playing: true)
        #expect(await d.process(request("GET", "/api/v2/state", host: "192.168.1.5:1"), lanTLS).status == 200)
        #expect(await d.process(request("POST", "/api/v2/commands", host: "192.168.1.5:1", json: ["command": "pause"]), lanTLS).status == 200)
        for (m, p, b) in [("POST", "/jobs", ["title_id": "tit-1"]), ("PATCH", "/server/backup", ["off": true]), ("GET", "/log", nil),
                          ("GET", "/screenshot", nil), ("GET", "/settings", nil), ("GET", "/access-grants", nil),
                          ("POST", "/playback", ["address": "http://example.org/a.mkv"]),
                          ("POST", "/playback", ["playlist": ["http://example.org/a.mkv"]])] as [(String, String, JSONValue?)] {
            let a = await d.process(request(m, "/api/v2" + p, host: "192.168.1.5:1", json: b), lanTLS)
            #expect(a.status == 403, "\(m) \(p) \(a.status)")
        }
    }

    @Test("Of all links only an invitation may be handed over")
    func invitationOnly() {
        let link = InvitationLink(addresses: ["203.0.113.7:48443"], keyFingerprint: "k", id: "inv-1", secret: String(repeating: "a", count: 43), name: "n")
        #expect(RemoteScope.allows("open_link", ["url": .text(link.url())]))
        for u in ["cinevia://settings", "cinevia://play/tit-1", "cinevia://connect", ""] { #expect(!RemoteScope.allows("open_link", ["url": .text(u)])) }
        #expect(!RemoteScope.allows("open_link", [:]))
        let d = Throttle()
        #expect((0..<2).allSatisfy { _ in d.take(access: "a", tool: "open_link", remote: true) == nil })
        #expect(d.take(access: "a", tool: "open_link", remote: true) != nil)
    }

    @Test("Every tool of the scope exists; no read role by accident")
    func names() async throws {
        let d = try await service()
        for t in RemoteScope.tools { #expect(d.catalog.tool(t) != nil, "\(t)") }
        #expect(!Role.allCases.contains(.remote))
        #expect(Role.remote < .read)
        #expect(Role.remote.permissions.map(\.rawValue) == ["remote"])
        #expect(Role.control.permissions.map(\.rawValue) == ["read", "control"])
    }

    @Test("Remote only: no MCP, no description, other access grants are rejected")
    func remoteOnly() async throws {
        let d = try await service()
        for p in ["/mcp", "/api/v2/openapi.json", "/api/v2/docs"] {
            #expect(await d.process(request("GET", p, host: "192.168.1.5:1"), lanTLS).status == 404)
        }
        try d.accessGrants.new(name: "Full", role: .manage, validFor: nil, origin: "start", token: "full")
        #expect(await d.process(request("GET", "/api/v2/state", token: "full", host: "192.168.1.5:1"), lanTLS).status == 403)
    }

    @Test("Pairing grants remote only, also when the full control API is on")
    func pairingRole() async throws {
        for only in [true, false] {
            let d = try await service(remoteOnly: only)
            let a = await d.process(request("POST", "/api/v2/pairing?scope=remote", token: nil, host: "192.168.1.5:1",
                                            json: ["device_name": "iPhone", "device_kind": "phone", "platform": "ios"]), lanTLS)
            #expect(a.status == 201)
            let o = try #require(d.pairing.pendingRequest)
            let r = try d.pairing.confirm(o.id, code: o.pin)
            #expect(d.accessGrants.all.first { $0.id == r.tokenId }?.role == .remote)
        }
    }

    @Test("Client over TLS: pair, wrong code, pause, wrong certificate")
    func client() async throws {
        let d = try await service(playing: true)
        try await d.start()
        defer { d.stop() }
        let address = "https://127.0.0.1:\(try #require(d.state.lanPort))", f = try #require(d.state.fingerprint)
        let open = RemoteClient(address: address, fingerprint: f, token: nil)
        let v = try await open.requestPairing(name: "iPhone", kind: .phone, platform: "ios")
        let pin = try #require(d.pairing.pendingRequest?.pin)
        await #expect(throws: ControlError.self) { try await open.confirmPairing(v.id, code: pin == "000000" ? "111111" : "000000") }
        let r = try await open.confirmPairing(v.id, code: pin)
        let c = RemoteClient(address: address, fingerprint: f, token: r.token)
        #expect(try await c.state().status == .playing)
        #expect(try await c.control(ControlCommand(command: .pause)).status == .paused)
        #expect(!(try await c.tracks()).isEmpty)
        let foreign = RemoteClient(address: address, fingerprint: String(repeating: "0", count: 64), token: r.token)
        do { _ = try await foreign.state(); Issue.record("wrong certificate accepted") } catch { #expect((error as? ControlError)?.code == "fingerprint") }
    }

    @Test("TXT record: older apps without remote are left out")
    func txt() async throws {
        let t = try await service().bonjourTXT()
        #expect(RemoteDevice.from(name: "TV", address: "https://a:1", txt: t)?.id == "app-test")
        var old = t
        old["remote"] = nil
        #expect(RemoteDevice.from(name: "TV", address: "https://a:1", txt: old) == nil)
    }

    @Test("Withdrawing: only with the id of the request; the code is gone and a new request is possible at once")
    func withdraw() async throws {
        let d = try await service()
        try await d.start()
        defer { d.stop() }
        let c = RemoteClient(address: "https://127.0.0.1:\(try #require(d.state.lanPort))", fingerprint: try #require(d.state.fingerprint), token: nil)
        let p = try await c.requestPairing(name: "iPhone", kind: .phone, platform: "ios")
        await #expect(throws: ControlError.self) { try await c.withdrawPairing("pair-00000000") }
        #expect(d.pairing.pendingRequest != nil)
        try await c.withdrawPairing(p.id)
        #expect(d.pairing.pendingRequest == nil)
        #expect(try await c.requestPairing(name: "iPhone", kind: .phone, platform: "ios").id != p.id)
    }

    @Test("Renewal: the new token is a remote again, the old one is refused; when it is due")
    func renewal() async throws {
        let d = try await service(playing: true)
        try await d.start()
        defer { d.stop() }
        let address = "https://127.0.0.1:\(try #require(d.state.lanPort))", f = try #require(d.state.fingerprint)
        let (_, token) = try d.accessGrants.new(name: "iPhone", role: .remote, validFor: Pairing.tokenValidity, origin: "pairing")
        let old = RemoteClient(address: address, fingerprint: f, token: token)
        let new = try await old.renewToken()
        #expect(try await RemoteClient(address: address, fingerprint: f, token: new).state().status == .playing)
        do { _ = try await old.state(); Issue.record("old token accepted") } catch { #expect((error as? ControlError)?.status == 401) }
        #expect(d.accessGrants.all.filter { $0.name == "iPhone" }.map(\.role) == [.remote])
        let now = Date()
        #expect(!RemotePairing(id: "a", name: "a", fingerprint: "", token: "", issued: now.addingTimeInterval(-59 * 86_400)).needsRenewal(at: now))
        #expect(RemotePairing(id: "a", name: "a", fingerprint: "", token: "", issued: now.addingTimeInterval(-61 * 86_400)).needsRenewal(at: now))
        #expect(RemotePairing(id: "a", name: "a", fingerprint: "", token: "").needsRenewal(at: now))
    }

    @Test("Starting a title: allowed for a remote; without a media server over there the reason arrives")
    func play() async throws {
        let d = try await service()
        try await d.start()
        defer { d.stop() }
        let (_, token) = try d.accessGrants.new(name: "iPhone", role: .remote, validFor: nil, origin: "pairing")
        let c = RemoteClient(address: "https://127.0.0.1:\(try #require(d.state.lanPort))", fingerprint: try #require(d.state.fingerprint), token: token)
        do { _ = try await c.play(titleID: "tit-1", position: 60); Issue.record("no server, but playing") } catch { #expect((error as? ControlError)?.code == "no_server") }
    }

    @Test("Switched off: not announced, no pairing, existing remotes refused, other access grants unaffected")
    func off() async throws {
        var k = Probe.configuration(loopbackPort: nil, lanPort: 0)
        k.remoteAllowed = false
        let d = try Probe.service(app: AppMock(), role: .remote, configuration: k)
        #expect(d.bonjourTXT()["remote"] == nil)
        #expect(await d.process(request("GET", "/api/v2/state", host: "192.168.1.5:1"), lanTLS).status == 403)
        let body: JSONValue = ["device_name": "iPhone", "device_kind": "phone", "platform": "ios"]
        #expect(await d.process(request("POST", "/api/v2/pairing?scope=remote", token: nil, host: "192.168.1.5:1", json: body), lanTLS).status == 403)
        try d.accessGrants.new(name: "Full", role: .control, validFor: nil, origin: "start", token: "full")
        #expect(await d.process(request("GET", "/api/v2/state", token: "full", host: "192.168.1.5:1"), lanTLS).status == 200)
        #expect(await d.process(request("POST", "/api/v2/pairing", token: nil, host: "192.168.1.5:1", json: body), lanTLS).status == 201)
    }

    @Test("Closed client: running requests finish, later ones end quietly")
    func closed() async throws {
        let d = try await service(playing: true)
        try await d.start()
        defer { d.stop() }
        let (_, token) = try d.accessGrants.new(name: "iPhone", role: .remote, validFor: nil, origin: "pairing")
        let c = RemoteClient(address: "https://127.0.0.1:\(try #require(d.state.lanPort))", fingerprint: try #require(d.state.fingerprint), token: token)
        async let running = c.control(ControlCommand(command: .pause))
        try await Task.sleep(for: .milliseconds(1))
        c.close()
        c.close()
        _ = try? await running
        await #expect(throws: CancellationError.self) { try await c.state() }
    }
}
