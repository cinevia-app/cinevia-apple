import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing
@testable import FilmhortSteuerung

/// Antwortfrist des Hauptthreads (docs/engine-nebenlaeufigkeit.md W20, Auftrag Engine 28 Punkt 3): steht der Hauptthread,
/// antwortet die Steuerung nach der Frist mit 503 `app_antwortet_nicht` (MCP -32011, `data.grund`), statt mit der App zu
/// haengen.
///
/// Watchdog-Tests mit kuenstlich blockiertem Hauptthread. Der Hauptthread ist hier ein Ersatz (serielle Queue als
/// Executor eines Actors, `Hauptthread.puls` per TaskLocal), denn ein blockierter echter Hauptthread hielte die parallel
/// laufenden Suiten auf (Drossel- und Zeittests auf dem MainActor). Mit dem echten Hauptthread:
/// `STEUERUNG_HAUPTTHREAD_ECHT=1 swift test --filter Antwortfrist`.
@Suite("Antwortfrist des Hauptthreads (W20)", .serialized)
struct AntwortfristTests {
    /// Ersatz fuer den MainActor: ein Actor auf einer eigenen seriellen Queue, die sich blockieren laesst
    actor Ersatz {
        nonisolated let queue = DispatchSerialQueue(label: "ersatz-hauptthread")
        nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
        func zustand() -> String { "frei" }
        func puls() {}
        nonisolated func blockiere(_ s: Double) { queue.async { Thread.sleep(forTimeInterval: s) } }
    }

    static let token = "frist-token"

    /// Dienst mit einem Werkzeug, das (wie die Werkzeuge der App auf dem MainActor) auf den Ersatz wartet
    @MainActor
    static func dienst(_ e: Ersatz) throws -> SteuerDienst {
        let w = Steuerwerkzeug(name: "ersatz_lesen", titel: "e", beschreibung: "e", stufe: .lesen, ausgabe: [:],
                               route: Route("GET", "/ersatz")) { _ in
            WerkzeugErgebnis(struktur: ["zustand": .text(await e.zustand())], text: "ok")
        }
        let k = Probe.konfiguration()
        let zugaenge = Zugangsliste(ablage: SpeicherAblage())
        try zugaenge.neu(name: "Frist", rolle: .lesen, gueltigFuer: nil, herkunft: "start", token: token)
        let kopplung = Kopplung(zugaenge: zugaenge)
        return SteuerDienst(konfiguration: k, katalog: SteuerKatalog(werkzeuge: [w]), zugaenge: zugaenge, kopplung: kopplung,
                            tls: nil, geraetID: "app-test")
    }

    static func mcpAnfrage(_ name: String) -> HTTPAnfrage {
        anfrage("POST", "/mcp", token: token, json: [
            "jsonrpc": "2.0", "id": 9, "method": "tools/call",
            "params": ["name": .text(name), "arguments": [:],
                       "_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [:]]],
        ], kopf: ["mcp-protocol-version": "2026-07-28", "mcp-method": "tools/call", "mcp-name": .init(name)])
    }

    @Test("REST und MCP: 503 app_antwortet_nicht bzw. -32011 mit data.grund, nach der Frist statt nach dem Werkzeug")
    func restUndMCP() async throws {
        let e = Ersatz()
        let d = try await MainActor.run { try Self.dienst(e) }
        try await Hauptthread.$puls.withValue({ await e.puls() }) {
            try await Hauptthread.$frist.withValue(.milliseconds(400)) {
                let vorher = await d.bearbeite(anfrage("GET", "/api/v1/ersatz", token: Self.token), loopback)
                #expect(vorher.status == 200, "\(vorher.json)")

                e.blockiere(2.0)
                try await Task.sleep(for: .milliseconds(50))
                var t0 = ContinuousClock.now
                let r = await d.bearbeite(anfrage("GET", "/api/v1/ersatz", token: Self.token), loopback)
                #expect(ContinuousClock.now - t0 < .milliseconds(1200), "\(ContinuousClock.now - t0)")
                #expect(r.status == 503)
                #expect(r.json["code"]?.text == "app_antwortet_nicht", "\(r.json)")
                #expect(r.kopfzeile("Retry-After") == "5")
                #expect(r.json["detail"]?.text?.contains("ersatz_lesen") == true)

                t0 = ContinuousClock.now
                let m = await d.bearbeite(Self.mcpAnfrage("ersatz_lesen"), loopback)
                #expect(ContinuousClock.now - t0 < .milliseconds(1200), "\(ContinuousClock.now - t0)")
                let f = m.json["error"]
                #expect(f?["code"]?.ganz == HausCode.appHaengt, "\(m.json)")
                #expect(f?["data"]?["grund"]?.text == "app_antwortet_nicht")
                #expect(f?["data"]?["status"]?.ganz == 503)
                #expect(f?["data"]?["werkzeug"]?.text == "ersatz_lesen")
                #expect((f?["data"]?["wartet_ms"]?.ganz ?? 0) >= 380)
                #expect(f?["data"]?["seit"]?.text != nil)

                // Danach antwortet sie wieder
                await e.puls()
                let nachher = await d.bearbeite(anfrage("GET", "/api/v1/ersatz", token: Self.token), loopback)
                #expect(nachher.status == 200)
            }
        }
    }

    @Test("Langes Werkzeug mit freiem Hauptthread: keine Antwortfrist, nur die Frist des Werkzeugs")
    func langesWerkzeug() async throws {
        let w = Steuerwerkzeug(name: "lang", titel: "l", beschreibung: "l", stufe: .lesen, ausgabe: [:], route: Route("GET", "/l"),
                               frist: .seconds(10)) { _ in
            try await Task.sleep(for: .milliseconds(1200))
            return WerkzeugErgebnis(text: "fertig")
        }
        let z = Zugang(id: "z", name: "t", rolle: .lesen, erstellt: Date(), ablauf: nil, herkunft: "start", salz: Data(), pruefsumme: Data())
        let ersatz = Ersatz()
        let e = try await Hauptthread.$puls.withValue({ await ersatz.puls() }) {
            try await Hauptthread.$frist.withValue(.milliseconds(300)) {
                try await Aufrufer.$aktuell.withValue(Aufrufer(zugang: z, adresse: nil, weg: "test")) { try await w.fuehreAus([:]) }
            }
        }
        #expect(e.text == "fertig")
    }

    @Test("Werkzeug ohne Hauptthread: fertig, auch wenn der Hauptthread steht")
    func ohneHauptthread() async throws {
        let w = Steuerwerkzeug(name: "abseits", titel: "a", beschreibung: "a", stufe: .lesen, ausgabe: [:], route: Route("GET", "/a")) { _ in
            WerkzeugErgebnis(text: "abseits")
        }
        let z = Zugang(id: "z", name: "t", rolle: .lesen, erstellt: Date(), ablauf: nil, herkunft: "start", salz: Data(), pruefsumme: Data())
        let ersatz = Ersatz()
        ersatz.blockiere(1.0)
        let e = try await Hauptthread.$puls.withValue({ await ersatz.puls() }) {
            try await Hauptthread.$frist.withValue(.milliseconds(300)) {
                try await Aufrufer.$aktuell.withValue(Aufrufer(zugang: z, adresse: nil, weg: "test")) { try await w.fuehreAus([:]) }
            }
        }
        #expect(e.text == "abseits")
    }

    @Test("Echter Hauptthread blockiert (nur mit STEUERUNG_HAUPTTHREAD_ECHT=1, haelt parallele Suiten auf)",
          .enabled(if: ProcessInfo.processInfo.environment["STEUERUNG_HAUPTTHREAD_ECHT"] == "1"))
    func echterHauptthread() async throws {
        let d = try await MainActor.run { try Probe.dienst(token: "echt-token") }
        DispatchQueue.main.async { Thread.sleep(forTimeInterval: 1.5) }
        try await Task.sleep(for: .milliseconds(80))
        let t0 = ContinuousClock.now
        let r = await Hauptthread.$frist.withValue(.milliseconds(500)) {
            await d.bearbeite(anfrage("GET", "/api/v1/zustand", token: "echt-token"), loopback)
        }
        #expect(ContinuousClock.now - t0 < .milliseconds(1200), "\(ContinuousClock.now - t0)")
        #expect(r.status == 503)
        #expect(r.json["code"]?.text == "app_antwortet_nicht", "\(r.json)")
        await MainActor.run {}
    }
}
