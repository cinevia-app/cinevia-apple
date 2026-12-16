import FilmhortMCP
import FilmhortProtokoll
import Foundation

/// Dienst mit Attrappe, alles im Speicher: fuer Tests und `steuerung-werkzeug dienst`.
public enum Probe {
    public static func konfiguration(loopbackPort: UInt16? = 0, lanPort: UInt16? = nil) -> SteuerKonfiguration {
        SteuerKonfiguration(dienstName: "app-probe", produktName: "Probe", version: "0.1", bonjourTyp: "_steuerung-probe._tcp",
                            geraetName: "Probe", loopbackPort: loopbackPort, lanPort: lanPort)
    }

    @MainActor
    public static func dienst(app: any AppSteuerung = AppAttrappe(), token: String? = "test-token", rolle: Rolle = .verwalten,
                              konfiguration k: SteuerKonfiguration = konfiguration()) throws -> SteuerDienst {
        let zugaenge = Zugangsliste(ablage: SpeicherAblage())
        if let token { try zugaenge.neu(name: "Probe", rolle: rolle, gueltigFuer: nil, herkunft: "start", token: token) }
        let kopplung = Kopplung(zugaenge: zugaenge)
        var tls: TLSIdentitaet.Geladen?
        if k.lanPort != nil {
            tls = try TLSIdentitaet(ablage: SpeicherAblage(), organisation: k.produktName)
                .ladeOderErzeuge(dnsNamen: ["localhost"], ipAdressen: ["127.0.0.1", "::1"])
        }
        let fp = tls?.info.fingerabdruck
        let katalog = SteuerKatalog.app(app, zugaenge: zugaenge, kopplung: kopplung, auskunft: {
            DienstAuskunft(version: k.version, mcp: [], api: [], fingerabdruck: fp, lan: fp != nil, bonjour: nil)
        }, steuerEinstellungen: { [] })
        return SteuerDienst(konfiguration: k, katalog: katalog, zugaenge: zugaenge, kopplung: kopplung, tls: tls, geraetID: "app-test")
    }

    /// `tools/list` ueber den echten Kern (Legacy ohne Sitzung), sortiert und huebsch: Inhalt der Golden-Datei.
    public static func werkzeugliste(_ d: SteuerDienst) async -> String {
        let antwort = await d.mcp.bearbeiteAnfrage(["jsonrpc": "2.0", "id": 1, "method": "tools/list"], sitzung: nil)
        return (antwort["result"] ?? .null).jsonText(huebsch: true) + "\n"
    }
}
