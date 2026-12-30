import CineviaProtocol
import Foundation
import Testing
@testable import CineviaControl

@Suite("Invitations: the app's side")
struct InvitationClientTests {
    static let code = InvitationCode(address: [203, 0, 113, 7], secret: [1, 2, 3, 4, 5], port: 48443)!
    static let link = InvitationLink(addresses: ["home.example.net:48443", "[2001:db8::7]:443"], keyFingerprint: Data(repeating: 7, count: 32).base64EncodedString(),
                                     id: "inv-1", secret: String(repeating: "a", count: 43), name: "Living room")

    @Test("Typed code and both kinds of link are recognized, everything else is not")
    func input() {
        #expect(InvitationInput(" \(Self.code.text.lowercased()) ") == .code(Self.code))
        #expect(InvitationInput(Self.link.url()) == .link(Self.link))
        #expect(InvitationInput(Self.link.url(page: "https://example.net/connect/") + "\n") == .link(Self.link))
        for t in ["", "123456", "https://example.net/", "cinevia://title/tit-7", String(Self.code.text.dropLast())] { #expect(InvitationInput(t) == nil, "\(t)") }
        #expect(InvitationInput.code(Self.code).addresses == ["203.0.113.7:48443"])
        #expect(InvitationInput.code(Self.code).name == nil)
        #expect(InvitationInput.link(Self.link).name == "Living room")
    }

    @Test("The name in a link cannot continue the app's question")
    func shown() {
        func link(_ name: String, _ a: String = "203.0.113.7:48443") -> InvitationInput {
            .link(InvitationLink(addresses: [a], keyFingerprint: "k", id: "i", secret: Self.link.secret, name: name))
        }
        #expect(link("Home\u{201D}?\nYour own server.\u{202E}\u{201C}").name == "Home?Your own server.")
        #expect(link("Anna\u{2019}s films").name == "Anna\u{2019}s films")
        #expect(link(String(repeating: "x", count: 500)).name?.count == 40)
        #expect(link(" \u{200B}\n").name == nil)
        #expect(link("n").shownAddress == "203.0.113.7:48443")
        for a in ["b\u{FC}cher.example:1", "a b:1", "a:1/x", String(repeating: "a", count: 200) + ":1"] { #expect(link("n", a).shownAddress == nil, "\(a)") }
    }

    @Test("Server IDs that could name another server's keychain entry are refused")
    func serverID() {
        #expect(ServerID.valid("srv-57df1d4af049"))
        for s in ["", "outside.srv-57df1d4af049", "https://192.0.2.1:48443", "a/b", "srv \u{E4}", String(repeating: "a", count: 65)] { #expect(!ServerID.valid(s), "\(s)") }
    }

    @Test("A pinned server is never reached over plain http, and an answer without its key is refused")
    func pinned() async {
        let pin = Self.link.keyFingerprint
        #expect(throws: ControlError.self) { try LibraryClient(address: "http://203.0.113.7:1", fingerprint: pin, token: "t").request("GET", "/me") }
        #expect(throws: Never.self) { try LibraryClient(address: "http://192.0.2.1:1").request("GET", "/me") }
        #expect(await !AwayAddress.answers("http://127.0.0.1:1", fingerprint: pin, deadline: 1))
        func r(_ key: String?) -> LibraryClient.Response { .init(data: Data(), status: 200, watched: nil, seenKey: key) }
        #expect(throws: Never.self) { try r(pin).requirePin(pin) }
        #expect(throws: Never.self) { try r(nil).requirePin(nil) }
        for k in [nil, Data(repeating: 8, count: 32).base64EncodedString()] { #expect(throws: ControlError.self) { try r(k).requirePin(pin) } }
    }

    @Test("Addresses: host and port, IPv6 in brackets, nothing that smuggles in a path or a user")
    func split() {
        #expect(AwayAddress.split("home.example.net:48443").map { "\($0.host) \($0.port)" } == "home.example.net 48443")
        #expect(AwayAddress.split("[2001:db8::7]:443").map { "\($0.host) \($0.port)" } == "2001:db8::7 443")
        for t in ["home.example.net", "a:0", "a:70000", "a:1/x", "u@a:1", "a:1?x", "a:1#x", ""] { #expect(AwayAddress.split(t) == nil, "\(t)") }
    }

    @Test("IP addresses resolve to themselves")
    func resolve() async {
        #expect(await AwayAddress.resolve("127.0.0.1:48443") == ["https://127.0.0.1:48443"])
        #expect(await AwayAddress.resolve("[::1]:48443") == ["https://[::1]:48443"])
        #expect(await AwayAddress.resolve("nonsense") == [])
    }

    @Test("PBKDF2 against a known value (SHA-256, 32 bytes)")
    func pbkdf2() {
        func hex(_ rounds: Int) -> String {
            InvitationKey.pbkdf2(Array("password".utf8), salt: Array("salt".utf8), rounds: rounds).map { String(format: "%02x", $0) }.joined()
        }
        #expect(hex(1) == "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b")
        #expect(hex(4096) == "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a")
    }

    @Test("The key depends on the server key; a proof for another message or key does not fit")
    func proof() {
        for i in [InvitationInput.code(Self.code), .link(Self.link)] {
            let a = InvitationKey.key(i, keyFingerprint: "A", rounds: 2), b = InvitationKey.key(i, keyFingerprint: "B", rounds: 2)
            #expect(a != b)
            let p = InvitationKey.proof(a, "m")
            #expect(InvitationKey.fits(p, a, "m"))
            #expect(!InvitationKey.fits(p, b, "m"))
            #expect(!InvitationKey.fits(p, a, "n"))
            #expect(!InvitationKey.fits("", a, "m"))
        }
    }

    /// Against a real server: CINEVIA_INVITATION (link or code) from a server with an away port; used up afterwards.
    @Test("Redeem at a real server", .enabled(if: ProcessInfo.processInfo.environment["CINEVIA_INVITATION"] != nil))
    func realServer() async throws {
        let input = try #require(InvitationInput(ProcessInfo.processInfo.environment["CINEVIA_INVITATION"]!))
        let device = Device(id: "", name: "Test device", kind: .tv, platform: "tvos", connected: true, controllable: false)
        let r = try await InvitationClient.redeem(input, device: device)
        #expect(r.result.permissions == [.read, .play])
        let c = LibraryClient(address: r.address, fingerprint: r.fingerprint, token: r.result.token)
        #expect(try await c.json(Me.self, "GET", "/me").deviceId == r.result.deviceId)
        await #expect(throws: ControlError.self) { try await InvitationClient.redeem(input, device: device) }
        // Another key at the same address is not accepted
        #expect(await !AwayAddress.answers(r.address, fingerprint: Data(repeating: 1, count: 32).base64EncodedString(), deadline: 5))
    }

    @Test("The long code is recognized as well")
    func longCode() throws {
        let c = try #require(InvitationCode(address: [203, 0, 113, 7], secret: [1, 2, 3, 4, 5, 6, 7, 0x80], port: 443))
        #expect(InvitationInput(c.text.lowercased().replacingOccurrences(of: "-", with: "")) == .code(c))
        #expect(InvitationInput(String(c.text.dropLast())) == nil)
    }

    @Test("Code on the Apple TV: only addresses of the home network, nothing missing, nothing twice")
    func handOverLink() {
        let k = String(repeating: "a", count: 64), t = String(repeating: "b", count: 32)
        let l = HandOverLink(addresses: ["192.168.1.5:47812", "[fd00::5]:47812"], fingerprint: k, secret: t)
        #expect(HandOverLink(url: l.url) == l)
        for a in ["203.0.113.7:1", "tv.local:1", "tv.example:1", "192.168.1.5", "192.168.1.5.evil.example:1", "[2001:db8::7]:1", "fd.example:1", "192.168.1.5:1,203.0.113.7:1"] {
            #expect(HandOverLink(url: "cinevia://receive#v=1&a=\(a)&k=\(k)&t=\(t)") == nil, "\(a)")
        }
        for u in ["cinevia://connect#v=1&a=192.168.1.5:1&k=\(k)&t=\(t)", "cinevia://receive#v=2&a=192.168.1.5:1&k=\(k)&t=\(t)",
                  "cinevia://receive#v=1&a=192.168.1.5:1&k=\(k)", l.url + "&t=" + t, Self.link.url()] { #expect(HandOverLink(url: u) == nil, "\(u)") }
    }

    @Test("Hand over: once, only with the secret on the screen, only in time, only an invitation")
    func receiver() async throws {
        let got = Received(), r = InvitationReceiver(), now = Date()
        func body(_ s: String, _ u: String = Self.link.url()) throws -> Data { try JSONEncoder().encode(InvitationReceiver.HandOver(secret: s, url: u)) }
        #expect(await r.receive(try body("x")).status == 403)
        let old = r.start(now: now) { await got.add($0) }
        let s = r.start(now: now) { await got.add($0) }
        #expect(await r.receive(try body(old), now: now).status == 403)
        #expect(await r.receive(try body(s, "cinevia://settings"), now: now).status == 400)
        #expect(await r.receive(try body(s), now: now + InvitationReceiver.validity).status == 403)
        #expect(await got.links.isEmpty)
        #expect(await r.receive(try body(s), now: now).status == 204)
        #expect(await r.receive(try body(s), now: now).status == 403)
        #expect(await got.links == [Self.link])
        let t = r.start { await got.add($0) }
        r.stop()
        #expect(await r.receive(try body(t)).status == 403)
    }

    @Test("Hand over through the service: over TLS to the pinned certificate, never in plain text")
    @MainActor func handOver() async throws {
        let got = Received(), r = InvitationReceiver()
        var k = Probe.configuration(loopbackPort: nil, lanPort: 0)
        k.remoteOnly = true
        k.receiver = r
        let d = try Probe.service(app: AppMock(), role: .remote, configuration: k)
        try await d.start()
        defer { d.stop() }
        let a = "127.0.0.1:\(try #require(d.state.lanPort))", f = try #require(d.state.fingerprint).filter(\.isHexDigit).lowercased()
        let s = r.start { await got.add($0) }
        #expect(await d.process(request("POST", "/api/v2/handover", token: nil, host: "127.0.0.1", json: ["secret": .text(s), "url": .text(Self.link.url())]), Origin(address: "127.0.0.1", loopback: true, tls: false)).status != 204)
        await #expect(throws: ControlError.self) {
            try await RemoteClient.handOver(Self.link, to: HandOverLink(addresses: [a], fingerprint: String(repeating: "0", count: 64), secret: s))
        }
        #expect(await got.links.isEmpty)
        try await RemoteClient.handOver(Self.link, to: HandOverLink(addresses: ["127.0.0.1:1", a], fingerprint: f, secret: s))
        #expect(await got.links == [Self.link])
    }
}

private actor Received {
    var links: [InvitationLink] = []
    func add(_ l: InvitationLink) { links.append(l) }
}
