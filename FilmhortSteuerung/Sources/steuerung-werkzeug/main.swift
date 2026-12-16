import FilmhortProtokoll
import FilmhortSteuerung
import Foundation

// Kommandozeile zum Katalog der App-Steuerung.
//
//   steuerung-werkzeug tools                 tools/list als JSON (wie die Golden-Datei)
//   steuerung-werkzeug openapi               OpenAPI 3.1 als JSON
//   steuerung-werkzeug referenz              Werkzeug-Referenz als Markdown
//   steuerung-werkzeug dienst [--port n] [--lan] [--token t]
//                                            Probedienst mit Attrappe (ohne App), bis Strg-C
//   steuerung-werkzeug koppeln --adresse https://host:port [--fingerabdruck hex]
//                                            Kopplung beim Mediathek-Server anfragen (der Server zeigt den Code)
//   steuerung-werkzeug koppeln --adresse … --kopplung <id> --code <code>
//                                            bestaetigen; gibt geraet_id und Geraete-Token aus
//   steuerung-werkzeug server-weg --adresse … --token t --geraet <id> [--fingerabdruck hex] [--sekunden n]
//                                            Server-Weg mit Attrappe gegen einen echten Server, Status je Sekunde

let argumente = Array(CommandLine.arguments.dropFirst())

func wert(_ name: String) -> String? {
    guard let i = argumente.firstIndex(of: name), i + 1 < argumente.count else { return nil }
    return argumente[i + 1]
}

@MainActor
func hauptprogramm() async throws {
    switch argumente.first {
    case "tools":
        let d = try Probe.dienst()
        print(await Probe.werkzeugliste(d), terminator: "")
    case "openapi":
        let d = try Probe.dienst()
        print(OpenAPI.erzeuge(d.katalog, konfiguration: SteuerKonfiguration(
            dienstName: "app", produktName: "App", version: "0.1", bonjourTyp: "_app._tcp", geraetName: "App")).jsonText(huebsch: true))
    case "referenz":
        let d = try Probe.dienst()
        print(OpenAPI.referenz(d.katalog), terminator: "")
    case "dienst":
        let port = wert("--port").flatMap(UInt16.init) ?? SteuerKonfiguration.standardLoopbackPort
        let lan = argumente.contains("--lan")
        let token = wert("--token") ?? "st1_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let d = try Probe.dienst(token: token, konfiguration: Probe.konfiguration(loopbackPort: port, lanPort: lan ? port + 1 : nil))
        try await d.starte()
        let z = d.zustand
        print("Probedienst mit Attrappe")
        if let p = z.loopbackPort { print("  MCP   http://127.0.0.1:\(p)/mcp\n  REST  http://127.0.0.1:\(p)/api/v1/docs") }
        if let p = z.lanPort { print("  LAN   https://<ip>:\(p)/mcp  Fingerabdruck \(z.fingerabdruck ?? "-")") }
        print("  Token \(token)")
        print("  claude mcp add --transport http app-probe http://127.0.0.1:\(z.loopbackPort ?? port)/mcp --header \"Authorization: Bearer \(token)\"")
        while true { try await Task.sleep(for: .seconds(3600)) }
    case "koppeln":
        let c = try await mediathek()
        if let id = wert("--kopplung"), let code = wert("--code") {
            let e = try await c.kopplungBestaetigen(id, code: code)
            print("geraet_id \(e.geraetId)\ntoken \(e.token)\nrechte \(e.rechte.map(\.rawValue).joined(separator: ","))")
        } else {
            let g = AppAttrappe().geraet()
            let a = PairingAnfrage(geraetName: wert("--name") ?? "steuerung-werkzeug", geraetArt: g.art, plattform: g.plattform,
                                   client: Programm(name: "steuerung-werkzeug", version: "0.1"), faehigkeiten: g.faehigkeiten)
            let (v, _) = try await c.kopplungAnfragen(a)
            print("kopplung \(v.id) \(v.status.rawValue), gueltig bis \(v.gueltigBis)")
            print("Der Server zeigt jetzt den Code. Dann: koppeln --adresse \(c.adresse) --kopplung \(v.id) --code <code>")
        }
    case "server-weg":
        guard let token = wert("--token"), let geraet = wert("--geraet") else { throw SteuerFehler("ungueltige_anfrage", "--token und --geraet fehlen") }
        let c = try await mediathek()
        let app = AppAttrappe()
        let zugaenge = Zugangsliste(ablage: SpeicherAblage())
        let kopplung = Kopplung(zugaenge: zugaenge)
        let katalog = SteuerKatalog.app(app, zugaenge: zugaenge, kopplung: kopplung, auskunft: {
            DienstAuskunft(version: "0.1", mcp: [], api: [], fingerabdruck: nil, lan: false, bonjour: nil)
        }, steuerEinstellungen: { [] })
        let weg = GeraeteWeg(app: app) { katalog }
        weg.starte(GeraeteWeg.Konto(adresse: c.adresse, fingerabdruck: c.fingerabdruck, token: token, geraetID: geraet))
        let sekunden = wert("--sekunden").flatMap(Int.init) ?? 30
        var vorher = ""
        for s in 0..<sekunden {
            try await Task.sleep(for: .seconds(1))
            let z = "status=\(weg.status.text) meldungen=\(weg.meldungen) befehl=\(weg.letzterBefehl ?? "-") fehler=\(weg.letzterFehler ?? "-") app=\(app.status.rawValue)"
            if z != vorher { print("\(s + 1) s  \(z)") }
            vorher = z
        }
        await weg.anhalten("Ende")
        print("Ende: status=\(weg.status.text) meldungen=\(weg.meldungen) fehler=\(weg.letzterFehler ?? "-")")
    default:
        FileHandle.standardError.write(Data("Aufruf: steuerung-werkzeug tools | openapi | referenz | dienst [--port n] [--lan] [--token t] | koppeln … | server-weg …\n".utf8))
        exit(2)
    }
}

/// Client fuer `--adresse`; ohne `--fingerabdruck` gilt der Schluessel (SPKI) der ersten Antwort (GET /server).
func mediathek() async throws -> MediathekClient {
    guard let adresse = wert("--adresse") else { throw SteuerFehler("ungueltige_anfrage", "--adresse fehlt") }
    var c = MediathekClient(adresse: adresse, fingerabdruck: wert("--fingerabdruck"))
    let antwort = try await c.sende("GET", "/server")
    let s = try JSONDecoder().decode(ServerAuskunft.self, from: antwort.daten)
    if c.fingerabdruck == nil { c.fingerabdruck = antwort.gesehenSchluessel ?? antwort.gesehen }
    print("server \(s.name) \(s.software?.version ?? "") protokoll \(s.protokollVersion), Schluessel \(antwort.gesehenSchluessel ?? "-")")
    if let f = s.fingerabdruck, let g = antwort.gesehen, !Fingerabdruck.gleich(f, g) {
        print("Hinweis: /server nennt fingerabdruck \(f), das Zertifikat hat \(g)")
    }
    return c
}

setvbuf(stdout, nil, _IOLBF, 0)
try await hauptprogramm()
