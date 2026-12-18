import Foundation
import Testing
@testable import CineviaControl

/// If another instance holds the control port, the hub retries every second (up to 10 s) and says in the audit who holds
/// it and that it became free (docs/offen.md 1v (6), Engine task 45 point 2).
@MainActor
@Suite("Port in use", .serialized)
struct PortInUseTests {
    func hub() -> ControlHub {
        let g = ControlHub.ControlBasics(serviceName: "app-probe", productName: "Probe", version: "0.1", bonjourType: "_control-probe._tcp",
                                         keychain: "test.port_in_use", deviceName: "Probe", platform: "macos")
        return ControlHub(basics: g, app: AppMock(), defaults: UserDefaults(suiteName: "test.portbelegt.\(UUID().uuidString)")!)
    }

    @Test("Second instance waits, names the owner and listens as soon as the port is free")
    func waitsAndListens() async throws {
        let first = try Probe.service()
        try await first.start()
        let port = try #require(first.state.loopbackPort)

        let z = hub()
        await z.testMode(port: port, token: "t", lan: false)
        #expect(!z.state.running)
        let failure = z.state.failure ?? ""
        #expect(failure.contains("Port \(port) in use by another control API (device_id app-test, version 0.1"), "\(failure)")
        #expect(Audit.last(50).contains { $0.level == "warning" && $0.text.contains("port \(port) in use by another control API") })

        try await Task.sleep(for: .milliseconds(1500))
        #expect(!z.state.running, "the first instance still holds the port")
        first.stop()
        for _ in 0..<40 where !z.state.running { try await Task.sleep(for: .milliseconds(100)) }
        #expect(z.state.running)
        #expect(z.state.loopbackPort == port)
        #expect(z.state.failure == nil)
        #expect(Audit.last(50).contains { $0.text.contains("port \(port) free after") && $0.text.contains("control API running") })
        z.stop()
    }

    @Test("The same device id means an earlier instance of this app")
    func earlierInstance() async throws {
        let first = try Probe.service()
        try await first.start()
        defer { first.stop() }
        let port = try #require(first.state.loopbackPort)
        #expect(await ControlHub.portOwner(port: port, ownID: "app-test").hasPrefix("an earlier instance of this app"))
        #expect(await ControlHub.portOwner(port: port, ownID: "app-different").hasPrefix("another control API"))
    }
}
