import Beispielkatalog
import FilmhortMCP
import FilmhortSteuerung
import Foundation
import Security
import SocketHTTP

/// Demo-Modus ("Demo ansehen", App Review Richtlinie 2.1): wer keinen Mediathek-Server hat, sieht die App mit einem
/// eingebauten Katalog. Der Beispielserver des Protokolls (FilmhortMCP: Beispielkatalog, REST unter /api/v1) laeuft
/// dafuer im Prozess auf 127.0.0.1 (freier Port, zufaelliges Token) und die App verbindet sich wie mit einem echten
/// Server, nur im Speicher (`ServerVerbindung.demo`). Ohne Netz lauffaehig.
///
/// Inhalt: App/Demo (werkzeuge/demo-paket.py) mit frei erfundenen Titeln, selbst erzeugten Postern und drei
/// synthetischen Clips (Testbild und Pruefton, je 10 s; 1080p, 576p, 2160p HDR10).
@MainActor
enum DemoModus {
    private static var laufend: (http: SocketHTTPServer, adresse: String, token: String)?

    /// Ordner des Demo-Pakets im Bundle
    static var ordner: URL? { Bundle.main.url(forResource: "Demo", withExtension: nil) }

    /// Den Demo-Server starten (einmal je Prozess) und die App damit verbinden.
    static func starten(_ server: ServerVerbindung) async throws {
        let (adresse, token) = try await serverStarten()
        try await server.demo(adresse: adresse, token: token)
        Startargumente.log("DEMO verbunden \(adresse)")
    }

    private static func serverStarten() async throws -> (String, String) {
        if let l = laufend { return (l.adresse, l.token) }
        guard let ordner else { throw SteuerFehler("demo_fehlt", "Das Demo-Paket fehlt in dieser Ausgabe.", status: 500) }
        let testmedien = try Testmedien.lade(ordner: ordner.appendingPathComponent("testmedien").path)
        let demo = try Demo.lade(ordner: ordner.path, testmedien: testmedien)
        let katalog = Beispielkatalog.Katalog(demo: demo)
        let token = zufallsToken()
        let rest = Beispielrest(katalog: katalog, token: token)
        // Keine Anfragegrenze: Poster und Bilder einer Seite kommen auf einmal
        await rest.grenzeSetzen(jeSekunde: 0, spitze: 0)
        let http = SocketHTTPServer(host: "127.0.0.1", port: 0) { anfrage in
            Beispielrest.zustaendig(anfrage) ? await rest.bearbeite(anfrage) : HTTPAntwort(status: 404)
        }
        try http.starte()
        let adresse = "http://127.0.0.1:\(http.port)"
        laufend = (http, adresse, token)
        return (adresse, token)
    }

    private static func zufallsToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return "demo-" + bytes.map { String(format: "%02x", $0) }.joined()
    }
}
