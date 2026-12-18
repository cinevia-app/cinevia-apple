import CineviaMCP
import CineviaProtocol
import Foundation
import Testing
@testable import CineviaControl

final class Timekeeper: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { t } }
    func next(_ s: TimeInterval) { lock.withLock { t += s } }
}

@Suite("Access grants and tokens")
struct AccessTests {
    @Test("Token is valid, a wrong one is not, the store holds no plain text")
    func token() throws {
        let store = InMemoryStore()
        let l = AccessGrantList(store: store)
        let (z, token) = try l.new(name: "A", role: .control, validFor: nil, origin: "app")
        #expect(token.hasPrefix(AccessGrantList.tokenPrefix))
        #expect(l.check(token) == .valid(z))
        #expect(l.check(token + "x") == .unknown)
        #expect(l.check("") == .unknown)
        guard case .found(let d) = store.read() else { Issue.record("not stored"); return }
        #expect(String(decoding: d, as: UTF8.self).contains(token) == false)
        // Reloaded from the same store, the token stays valid.
        #expect(AccessGrantList(store: store).check(token) == .valid(z))
    }

    @Test("Launch access grant (memory only): set role like revoke, without store")
    func startAccessRole() throws {
        let store = InMemoryStore()
        let l = AccessGrantList(store: store)
        let (z, token) = try l.new(name: "Start", role: .manage, validFor: nil, origin: "start", token: "start-token")
        try l.setRole(z.id, .read)
        #expect(l.all.first { $0.id == z.id }?.role == .read)
        guard case .valid(let g) = l.check(token) else { Issue.record("Token no longer valid"); return }
        #expect(g.role == .read)
        if case .found(let d) = store.read() { #expect(String(decoding: d, as: UTF8.self).contains("Start") == false) }
        #expect(throws: ControlError.self) { try l.setRole("grant-nonexistent", .read) }
    }

    @Test("Expiry and revocation")
    func flow() throws {
        let clock = Timekeeper()
        let l = AccessGrantList(store: InMemoryStore(), now: { clock.now })
        let (z, token) = try l.new(name: "A", role: .read, validFor: 60, origin: "pairing")
        #expect(l.check(token) == .valid(z))
        clock.next(61)
        #expect(l.check(token) == .expired(z))
        let (z2, t2) = try l.new(name: "B", role: .read, validFor: nil, origin: "app")
        _ = try l.revoke(z2.id)
        #expect(l.check(t2) == .unknown)
        #expect(throws: ControlError.self) { try l.revoke("grant-nonexistent") }
    }

    @Test("Access grants from launch arguments do not end up in the store")
    func volatile() throws {
        let store = InMemoryStore()
        let l = AccessGrantList(store: store)
        try l.new(name: "S", role: .manage, validFor: nil, origin: "start", token: "abc")
        #expect(store.read() == .missing)
        #expect(l.check("abc") != .unknown)
    }

    @Test("Unreadable keychain: no silent overwrite")
    func unreadable() {
        struct LockedSecretStore: SecretStore {
            func read() -> StorageResult { .unreadable(-25308) }
            func write(_ data: Data) -> Bool { Issue.record("must not write"); return false }
            func delete() {}
        }
        let l = AccessGrantList(store: LockedSecretStore())
        #expect(l.loadProblem != nil)
        #expect(throws: ControlError.self) { try l.new(name: "A", role: .read, validFor: nil, origin: "app") }
    }

    @Test func constantTimeComparison() {
        #expect(constantTimeEqual([1, 2, 3], [1, 2, 3]))
        #expect(!constantTimeEqual([1, 2, 3], [1, 2, 4]))
        #expect(!constantTimeEqual([1, 2], [1, 2, 3]))
    }

    @Test func scroll() {
        #expect(Role.read < .control && Role.control < .manage)
        #expect(Role.control.permissions.map(\.rawValue) == ["read", "control"])
        // Wire values are English; grants stored before v2 carry the German protocol names
        #expect(Role.allCases.map(\.rawValue) == ["read", "control", "manage"])
        let legacy = try? JSONDecoder().decode([Role].self, from: Data(#"["lesen","control","verwalten","manage"]"#.utf8))
        #expect(legacy == [.read, .control, .manage, .manage])
    }
}

@MainActor
@Suite("Authentication, roles, host and origin")
struct ServiceProtectionTests {
    @Test("Without, with a wrong and with a valid token")
    func registration() async throws {
        let d = try Probe.service()
        #expect(await d.process(request("GET", "/api/v2/state", token: nil), loopback).status == 401)
        let wrong = await d.process(request("GET", "/api/v2/state", token: "wrong"), loopback)
        #expect(wrong.status == 401)
        #expect(wrong.headerLine("WWW-Authenticate")?.hasPrefix("Bearer") == true)
        #expect(await d.process(request("POST", "/mcp", token: nil, json: ["jsonrpc": "2.0", "id": 1, "method": "ping"]), loopback).status == 401)
        #expect(await d.process(request("GET", "/api/v2/state"), loopback).status == 200)
        // Open without authentication: health, OpenAPI, docs.
        #expect(await d.process(request("GET", "/api/v2/health", token: nil), loopback).status == 200)
        #expect(await d.process(request("GET", "/api/v2/openapi.json", token: nil), loopback).status == 200)
    }

    @Test("429 after 10 wrong tokens per address")
    func lock() async throws {
        let d = try Probe.service()
        for _ in 0..<10 { _ = await d.process(request("GET", "/api/v2/state", token: "wrong"), loopback) }
        #expect(await d.process(request("GET", "/api/v2/state"), loopback).status == 429)
        let other = Origin(address: "127.0.0.2", loopback: true, tls: false)
        #expect(await d.process(request("GET", "/api/v2/state"), other).status == 200)
    }

    @Test("Role read may read but not control (REST 403, MCP -32013)")
    func role() async throws {
        let d = try Probe.service(role: .read)
        #expect(await d.process(request("GET", "/api/v2/state"), loopback).status == 200)
        let r = await d.process(request("POST", "/api/v2/commands", json: ["command": "pause"]), loopback)
        #expect(r.status == 403)
        #expect(r.json["code"]?.text == "role_missing")
        let m = MCPClient(d)
        let e = await m.tool("control_playback", ["command": "pause"])
        #expect(e["error"]?["code"]?.whole == InHouseCode.roleMissing)
        #expect(await d.process(request("GET", "/api/v2/access-grants"), loopback).status == 403)
    }

    @Test("Role control may control but not manage")
    func control() async throws {
        let d = try Probe.service(role: .control)
        #expect(await d.process(request("POST", "/api/v2/playback", json: ["address": "/a.mkv"]), loopback).status == 200)
        #expect(await d.process(request("DELETE", "/api/v2/recent"), loopback).status == 403)
        #expect(await d.process(request("PATCH", "/api/v2/settings", json: ["name": "app.autoplay", "value": false]), loopback).status == 403)
    }

    @Test("Host: loopback only with loopback names; LAN with IP and .local, a foreign domain never (DNS rebinding)")
    func host() async throws {
        let d = try Probe.service()
        for h in ["127.0.0.1", "localhost:47811", "[::1]:47811", "LOCALHOST"] {
            #expect(await d.process(request("GET", "/api/v2/device", host: h), loopback).status == 200, "\(h)")
        }
        for h in ["evil.example", "evil.example:47811", "192.168.1.20:47811", "appletv.local"] {
            #expect(await d.process(request("GET", "/api/v2/device", host: h), loopback).status == 403, "\(h)")
        }
        for h in ["192.168.1.20:47812", "living_room.local:47812", "[fe80::1]:47812"] {
            #expect(await d.process(request("GET", "/api/v2/device", host: h), lanTLS).status == 200, "\(h)")
        }
        #expect(await d.process(request("GET", "/api/v2/device", host: "evil.example"), lanTLS).status == 403)
        var without = request("GET", "/api/v2/state")
        without.header["host"] = nil
        #expect(await d.process(without, loopback).status == 400)
    }

    @Test("Origin: every request with an origin is 403 unless it is allowed")
    func origin() async throws {
        let d = try Probe.service()
        for o in ["http://evil.example", "http://localhost:3000", "null"] {
            let a = request("POST", "/mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "ping"], header: ["origin": o])
            #expect(await d.process(a, loopback).status == 403, "\(o)")
        }
        var k = Probe.configuration()
        k.allowedOrigins = ["http://localhost:6274"]
        let d2 = try Probe.service(configuration: k)
        let a = request("GET", "/api/v2/state", header: ["origin": "http://localhost:6274"])
        #expect(await d2.process(a, loopback).status == 200)
    }

    @Test("Content-Type required with a body")
    func contentType() async throws {
        let d = try Probe.service()
        let a = request("POST", "/api/v2/commands", json: ["command": "pause"], header: ["content-type": "text/plain"])
        #expect(await d.process(a, loopback).status == 415)
    }
}

@Suite("Pairing via PIN")
struct PairingTests {
    let requestA = PairingRequest(deviceName: "Laptop", deviceKind: .computer, platform: "macos")

    @Test("Request, PIN, token with role control and expiry")
    func flow() throws {
        let clock = Timekeeper()
        let l = AccessGrantList(store: InMemoryStore(), now: { clock.now })
        let k = Pairing(accessGrants: l, now: { clock.now })
        let v = try k.requests(requestA, address: "10.0.0.2")
        #expect(v.status == .waiting && v.codeLength == 6)
        let pin = try #require(k.pendingRequest?.pin)
        #expect(pin.count == 6 && pin.allSatisfy(\.isNumber))
        let e = try k.confirm(v.id, code: pin)
        #expect(e.permissions.map(\.rawValue) == ["read", "control"])
        guard case .valid(let z) = l.check(e.token) else { Issue.record("Token not valid"); return }
        #expect(z.expiry != nil && z.origin == "pairing")
        #expect(k.pendingRequest == nil)
        #expect(k.status(v.id)?.status == .paired)
        // A second time does not work.
        #expect(throws: ControlError.self) { try k.confirm(v.id, code: pin) }
        clock.next(Pairing.tokenValidity + 1)
        #expect(l.check(e.token) == .expired(z))
    }

    @Test("Five wrong PINs discard the request (410)")
    func failedAttempts() throws {
        let k = Pairing(accessGrants: AccessGrantList(store: InMemoryStore()))
        let v = try k.requests(requestA, address: "10.0.0.2")
        let pin = k.pendingRequest!.pin
        let wrong = pin == "000000" ? "111111" : "000000"
        for i in 1...Pairing.maxFailedAttempts {
            do {
                _ = try k.confirm(v.id, code: wrong)
                Issue.record("wrong PIN accepted")
            } catch let f as ControlError {
                #expect(f.status == (i < Pairing.maxFailedAttempts ? 400 : 410))
            }
        }
        #expect(k.pendingRequest == nil)
        #expect(throws: ControlError.self) { try k.confirm(v.id, code: pin) }
    }

    @Test("One open request at a time, limit per address, expiry after 5 minutes")
    func limits() throws {
        let clock = Timekeeper()
        let k = Pairing(accessGrants: AccessGrantList(store: InMemoryStore()), now: { clock.now })
        _ = try k.requests(requestA, address: "10.0.0.2")
        #expect(throws: ControlError.self) { try k.requests(requestA, address: "10.0.0.3") }
        clock.next(Pairing.validity + 1)
        #expect(k.pendingRequest == nil)
        for _ in 0..<4 {
            _ = try k.requests(requestA, address: "10.0.0.2")
            k.cancel()
        }
        do {
            _ = try k.requests(requestA, address: "10.0.0.2")
            Issue.record("Limit per address does not apply")
        } catch let f as ControlError { #expect(f.status == 429) }
        _ = try k.requests(requestA, address: "10.0.0.9")
    }

    @Test("Via the service: POST /pairing, wrong code, right code, token controls")
    @MainActor func viaREST() async throws {
        let d = try Probe.service()
        let a = await d.process(request("POST", "/api/v2/pairing", token: nil,
                                          json: ["device_name": "Script", "device_kind": "script", "platform": "macos"]), loopback)
        #expect(a.status == 201)
        let id = try #require(a.json["id"]?.text)
        let wrong = await d.process(request("POST", "/api/v2/pairing/\(id)/confirm", token: nil, json: ["code": "x"]), loopback)
        #expect(wrong.status == 400)
        let pin = try #require(d.pairing.pendingRequest?.pin)
        let ok = await d.process(request("POST", "/api/v2/pairing/\(id)/confirm", token: nil, json: ["code": .text(pin)]), loopback)
        #expect(ok.status == 200)
        let token = try #require(ok.json["token"]?.text)
        #expect(await d.process(request("POST", "/api/v2/commands", token: token, json: ["command": "stop"]), loopback).status == 200)
        #expect(await d.process(request("GET", "/api/v2/access-grants", token: token), loopback).status == 403)
    }
}
