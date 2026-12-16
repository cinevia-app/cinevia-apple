import Foundation
import Network
import Testing
@testable import FilmhortSteuerung

@Suite("Bonjour-Adresse (Befund Lauf AQ, %en0)")
struct BonjourAdresseTests {
    @Test func ipv4OhneSchnittstelle() throws {
        let a = try #require(IPv4Address("192.168.178.148%en0"))
        #expect("\(a)" == "192.168.178.148%en0")  // so kam es am Apple TV an
        let t = try #require(BonjourAdresse.hostPort(.ipv4(a), 48443))
        #expect(t == "192.168.178.148:48443")
        let u = try #require(URL(string: "https://" + t))
        #expect(u.host == "192.168.178.148")
        #expect(u.port == 48443)
        #expect(URL(string: "https://192.168.178.148%en0:48443") == nil)
    }

    @Test func ipv6MitZone() throws {
        let a = try #require(IPv6Address("fe80::1%en0"))
        let t = try #require(BonjourAdresse.hostPort(.ipv6(a), 48443))
        #expect(t == "[fe80::1%25en0]:48443")
        #expect(URL(string: "https://" + t)?.port == 48443)
        let b = try #require(IPv6Address("2001:db8::5"))
        #expect(BonjourAdresse.hostPort(.ipv6(b), 443) == "[2001:db8::5]:443")
        #expect(BonjourAdresse.hostPort(.name("cinevia-pi.local", nil), 48443) == "cinevia-pi.local:48443")
    }

    @Test func gleicheServerIdNimmtDieBekannteAdresse() {
        let g = [ServerEintrag(name: "cinevia-pi", adresse: "https://192.168.178.148:48443", herkunft: "bonjour",
                               verbunden: false, gekoppelt: false, serverId: "srv-57df1d4af049"),
                 ServerEintrag(name: "cinevia-pi", adresse: "https://[fe80::1%25en0]:48443", herkunft: "bonjour",
                               verbunden: false, gekoppelt: false, serverId: "srv-57df1d4af049"),
                 ServerEintrag(name: "anderer", adresse: "https://10.0.0.2:48443", herkunft: "bonjour",
                               verbunden: false, gekoppelt: false, serverId: "srv-x")]
        let z = BonjourAdresse.zuordnen(g, bekannte: [(serverId: "srv-57df1d4af049", adresse: "https://cinevia-pi.local:48443")])
        #expect(z.map(\.adresse) == ["https://cinevia-pi.local:48443", "https://10.0.0.2:48443"])
        // ohne Kennung bleibt alles, wie es ist
        #expect(BonjourAdresse.zuordnen(g, bekannte: [(serverId: nil, adresse: "https://cinevia-pi.local:48443")]).count == 3)
    }
}
