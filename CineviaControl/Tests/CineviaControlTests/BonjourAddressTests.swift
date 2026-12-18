import Foundation
import Network
import Testing
@testable import CineviaControl

@Suite("Bonjour address (finding run AQ, %en0)")
struct BonjourAddressTests {
    @Test func ipv4WithoutInterface() throws {
        let a = try #require(IPv4Address("192.168.178.148%en0"))
        #expect("\(a)" == "192.168.178.148%en0")  // this is how it arrived on the Apple TV
        let t = try #require(BonjourAddress.hostPort(.ipv4(a), 48443))
        #expect(t == "192.168.178.148:48443")
        let u = try #require(URL(string: "https://" + t))
        #expect(u.host == "192.168.178.148")
        #expect(u.port == 48443)
        #expect(URL(string: "https://192.168.178.148%en0:48443") == nil)
    }

    @Test func ipv6WithZone() throws {
        let a = try #require(IPv6Address("fe80::1%en0"))
        let t = try #require(BonjourAddress.hostPort(.ipv6(a), 48443))
        #expect(t == "[fe80::1%25en0]:48443")
        #expect(URL(string: "https://" + t)?.port == 48443)
        let b = try #require(IPv6Address("2001:db8::5"))
        #expect(BonjourAddress.hostPort(.ipv6(b), 443) == "[2001:db8::5]:443")
        #expect(BonjourAddress.hostPort(.name("cinevia-pi.local", nil), 48443) == "cinevia-pi.local:48443")
    }

    @Test func sameServerIdTakesKnownAddress() {
        let g = [ServerEntry(name: "cinevia-pi", address: "https://192.168.178.148:48443", origin: "bonjour",
                               connected: false, paired: false, serverId: "srv-57df1d4af049"),
                 ServerEntry(name: "cinevia-pi", address: "https://[fe80::1%25en0]:48443", origin: "bonjour",
                               connected: false, paired: false, serverId: "srv-57df1d4af049"),
                 ServerEntry(name: "other", address: "https://10.0.0.2:48443", origin: "bonjour",
                               connected: false, paired: false, serverId: "srv-x")]
        let z = BonjourAddress.match(g, known: [(serverId: "srv-57df1d4af049", address: "https://cinevia-pi.local:48443")])
        #expect(z.map(\.address) == ["https://cinevia-pi.local:48443", "https://10.0.0.2:48443"])
        // without an id everything stays as it is
        #expect(BonjourAddress.match(g, known: [(serverId: nil, address: "https://cinevia-pi.local:48443")]).count == 3)
    }
}
