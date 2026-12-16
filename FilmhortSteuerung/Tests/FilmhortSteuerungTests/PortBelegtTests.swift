import Foundation
import Testing
@testable import FilmhortSteuerung

/// Haelt eine andere Instanz den Steuerungs-Port, versucht es die Zentrale jede Sekunde neu (bis 10 s) und sagt im
/// Audit, wer ihn haelt und dass er frei wurde (docs/offen.md 1v (6), Auftrag Engine 45 Punkt 2).
@MainActor
@Suite("Port belegt", .serialized)
struct PortBelegtTests {
    func zentrale() -> SteuerZentrale {
        let g = SteuerZentrale.Grundlage(dienstName: "app-probe", produktName: "Probe", version: "0.1", bonjourTyp: "_steuerung-probe._tcp",
                                         schluesselbund: "test.portbelegt", geraetName: "Probe", plattform: "macos")
        return SteuerZentrale(grundlage: g, app: AppAttrappe(), defaults: UserDefaults(suiteName: "test.portbelegt.\(UUID().uuidString)")!)
    }

    @Test("Zweite Instanz wartet, nennt den Inhaber und lauscht, sobald der Port frei ist")
    func wartetUndLauscht() async throws {
        let erste = try Probe.dienst()
        try await erste.starte()
        let port = try #require(erste.zustand.loopbackPort)

        let z = zentrale()
        await z.testbetrieb(port: port, token: "t", lan: false)
        #expect(!z.zustand.laeuft)
        let fehler = z.zustand.fehler ?? ""
        #expect(fehler.contains("Port \(port) belegt von einer anderen Steuerung (geraet_id app-test, Version 0.1"), "\(fehler)")
        #expect(Audit.letzte(50).contains { $0.stufe == "warnung" && $0.text.contains("Port \(port) belegt von einer anderen Steuerung") })

        try await Task.sleep(for: .milliseconds(1500))
        #expect(!z.zustand.laeuft, "die erste Instanz haelt den Port noch")
        erste.stoppe()
        for _ in 0..<40 where !z.zustand.laeuft { try await Task.sleep(for: .milliseconds(100)) }
        #expect(z.zustand.laeuft)
        #expect(z.zustand.loopbackPort == port)
        #expect(z.zustand.fehler == nil)
        #expect(Audit.letzte(50).contains { $0.text.contains("Port \(port) nach") && $0.text.contains("frei geworden") })
        z.stoppe()
    }

    @Test("Dieselbe Geraete-ID heisst eine fruehere Instanz dieser App")
    func fruehereInstanz() async throws {
        let erste = try Probe.dienst()
        try await erste.starte()
        defer { erste.stoppe() }
        let port = try #require(erste.zustand.loopbackPort)
        #expect(await SteuerZentrale.inhaber(port: port, eigeneID: "app-test").hasPrefix("einer frueheren Instanz dieser App"))
        #expect(await SteuerZentrale.inhaber(port: port, eigeneID: "app-anders").hasPrefix("einer anderen Steuerung"))
    }
}
