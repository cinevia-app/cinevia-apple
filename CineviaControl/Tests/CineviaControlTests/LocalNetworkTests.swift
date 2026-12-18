import Foundation
import Testing
@testable import CineviaControl

/// Finding iPad 7: freshly installed it said "no connection to the internet" for a server on the home network. That is
/// how iOS reports the missing local network permission (-1009); the bar then says where to grant it.
@Suite("Local network blocked (-1009 for a server on the home network)")
struct LocalNetworkTests {
    let offline = URLError(.notConnectedToInternet)

    @Test func localAddresses() {
        for a in ["https://192.168.178.148:48443", "http://10.0.0.5:8080", "https://172.20.1.2", "http://169.254.3.4",
                  "https://cinevia.local:48443", "https://[fe80::1]:48443", "https://[fd12:3456::1]"] {
            #expect(ServerReachability.localNetworkBlocked(offline, address: a), "\(a)")
        }
        for a in ["https://cinevia.example.org", "https://172.32.0.1", "http://127.0.0.1:8799", "http://localhost:8799",
                  "https://8.8.8.8"] {
            #expect(!ServerReachability.localNetworkBlocked(offline, address: a), "\(a)")
        }
        // Other errors (refused, timeout) are not a case for the permission
        #expect(!ServerReachability.localNetworkBlocked(URLError(.cannotConnectToHost), address: "https://192.168.1.2"))
    }

    @Test func text() {
        #expect(ServerReachability.text(offline, address: "https://192.168.1.2").hasPrefix(ServerReachability.localNetworkText))
        #expect(ServerReachability.text(offline, address: "https://cinevia.example.org") == "no network (-1009)")
        #expect(ServerReachability.text(offline) == "no network (-1009)")
        let e = ServerReachability()
        e.connectionFailed("https://192.168.1.2", offline)
        #expect(e.snapshot("https://192.168.1.2")?.failure?.hasPrefix(ServerReachability.localNetworkText) == true)
    }
}
