import FilmhortSteuerung
import SwiftUI

/// Koppeln fuer neue Nutzer selbsterklaerend (Auftrag Engine 56): was der Code ist, wo er steht (Web-Seite des Servers,
/// Terminal, KI-Assistent per MCP) und Hilfe-Links. Namen mit der Server-Sitzung 86 abgestimmt: Web `#/kopplung`,
/// `sudo cinevia-server kopplung`, MCP-Werkzeug `kopplungen_wartend`.
enum KoppelHilfe {
    /// Hilfeseite, Abschnitt Koppeln
    static let hilfeKoppeln = URL(string: "https://juergenkoller.software/cinevia/support/#koppeln")!
    /// Hilfeseite, Abschnitt Server einrichten
    static let hilfeServer = URL(string: "https://juergenkoller.software/cinevia/support/#server")!
    /// Befehl am Server (ab Server 86); `journalctl` als Rueckfall fuer aeltere Server (die Logzeile gibt es schon lange)
    static let befehl = "sudo cinevia-server kopplung"
    static let befehlLog = "journalctl -u cinevia-server -n 50 | grep Kopplung"
    /// Satz fuer den KI-Assistenten (MCP-Werkzeug `kopplungen_wartend`)
    static var mcpSatz: String { String(localized: "Zeig mir die wartende Kopplung") }

    /// Web-Oberflaeche des Servers, direkt bei den wartenden Kopplungen
    static func serverSeite(_ adresse: String) -> URL? {
        var a = adresse
        while a.hasSuffix("/") { a.removeLast() }
        return URL(string: a + "/web/#/kopplung")
    }

    /// Fehler beim Bestaetigen in klaren Worten; `neuAnfordern` = die Anfrage gilt nicht mehr, nur ein neuer Code hilft.
    static func fehler(_ error: Error) -> (text: String, neuAnfordern: Bool) {
        guard let f = error as? SteuerFehler else { return (Fehlertext.anzeige(error), false) }
        let meldung = f.serverMeldung?.code
        switch (f.code, meldung) {
        case ("code_falsch", _):
            if case .ganz(let n)? = f.serverMeldung?.werte["versuche"] {
                return (String(localized: "Der Code stimmt nicht. Bitte Ziffer für Ziffer mit dem Code am Server vergleichen (noch \(n) Versuche)."), false)
            }
            return (String(localized: "Der Code stimmt nicht. Bitte Ziffer für Ziffer mit dem Code am Server vergleichen."), false)
        case (_, "kopplung_verworfen"):
            return (String(localized: "Zu viele falsche Codes: Der Server hat diese Anfrage verworfen. Bitte einen neuen Code anfordern."), true)
        case (_, "kopplung_abgeschlossen"):
            return (String(localized: "Diese Anfrage ist schon abgeschlossen. Bitte einen neuen Code anfordern."), true)
        case ("pairing_abgelaufen", _), (_, "kopplung_abgelaufen"), (_, "kopplung_unbekannt"):
            return (String(localized: "Der Code ist abgelaufen (er gilt 5 Minuten) oder der Server wurde neu gestartet. Bitte einen neuen Code anfordern."), true)
        case ("zu_viele_anfragen", _), ("gesperrt", _):
            return (String(localized: "Der Server nimmt gerade keine weiteren Versuche an. Bitte etwas warten und dann einen neuen Code anfordern."), true)
        default:
            return (Fehlertext.anzeige(error), false)
        }
    }
}

/// Link nach draussen. tvOS hat keinen Browser: dort zeigt ein Druck auf den Knopf QR-Code und Adresse (zum Scannen
/// mit dem Handy); mit `offen` stehen beide gleich da.
struct ExternerLink: View {
    let titel: LocalizedStringKey
    let url: URL
    let symbol: String
    let kennung: String
    var offen = false
    var fokus: FocusState<String?>.Binding?
    @State private var zeigen = false

    var body: some View {
        #if os(tvOS)
        if !offen {
            Button { zeigen.toggle() } label: { Label(titel, systemImage: symbol) }
                .steuerbarOptional(kennung, fokus: fokus)
        }
        if offen || zeigen {
            HStack(alignment: .center, spacing: 32) {
                QRCode(text: url.absoluteString).frame(width: 240, height: 240)
                VStack(alignment: .leading, spacing: 8) {
                    if offen { Text(titel).font(.headline) }
                    Text("Mit dem Handy scannen oder im Browser öffnen:").foregroundStyle(.nebentext)
                    Text(verbatim: url.absoluteString).font(.callout).monospaced()
                }
            }
            .kennung(kennung + "_qr")
            .focusable()
        }
        #else
        Link(destination: url) { Label(titel, systemImage: symbol) }
            .steuerbarOptional(kennung, fokus: fokus)
        #endif
    }
}

extension View {
    /// `steuerbar` mit Fokus, wo die Ansicht einen fuehrt; sonst nur die Kennung (Einstellungen)
    @ViewBuilder func steuerbarOptional(_ id: String, fokus: FocusState<String?>.Binding?) -> some View {
        if let fokus { steuerbar(id, fokus: fokus) } else { kennung(id) }
    }
}

/// Erklaerung und die drei Wege zum Code; unter dem Codefeld im Koppel-Bildschirm.
struct CodeWege: View {
    let servername: String
    let adresse: String
    let geraetname: String
    let fokus: FocusState<String?>.Binding

    var body: some View {
        Section {
            if let url = KoppelHilfe.serverSeite(adresse) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("1. Auf der Server-Seite im Browser").font(.headline)
                    Text("Unter „Kopplung“ steht der Code neben „\(geraetname)“. Ohne Anmeldung: die Seite am Server-Rechner selbst öffnen oder dort mit „sudo cinevia-server web-link“ einen Einmal-Link holen.")
                        .font(.callout).foregroundStyle(.nebentext)
                }
                ExternerLink(titel: "Server-Seite öffnen", url: url, symbol: "safari", kennung: "server_seite_oeffnen",
                             offen: Self.tvOS, fokus: fokus)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("2. Im Terminal am Server").font(.headline)
                Text(verbatim: KoppelHilfe.befehl).font(.callout).monospaced().waehlbar()
                    .kennung("befehl_kopplung")
                Text("Ältere Server: der Code steht im Log.").font(.caption).foregroundStyle(.nebentext)
                Text(verbatim: KoppelHilfe.befehlLog).font(.caption).monospaced().waehlbar()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("3. Mit einem KI-Assistenten").font(.headline)
                Text("Ist der Server per MCP angebunden und dort „mcpKopplung“ eingeschaltet (aus Sicherheitsgründen ab Werk aus), frag ihn: „\(KoppelHilfe.mcpSatz)“.")
                    .font(.callout).foregroundStyle(.nebentext).waehlbar()
                    .kennung("weg_mcp")
            }
            ExternerLink(titel: "Hilfe zum Koppeln", url: KoppelHilfe.hilfeKoppeln, symbol: "questionmark.circle",
                         kennung: "hilfe_koppeln", fokus: fokus)
        } header: {
            Text("Wo steht der Code?")
        }
    }

    static var tvOS: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }
}

/// Hilfe-Links (Server-Bildschirm und Einstellungen): Koppeln und Server einrichten
struct HilfeLinks: View {
    var fokus: FocusState<String?>.Binding?

    var body: some View {
        ExternerLink(titel: "Koppeln: so geht’s", url: KoppelHilfe.hilfeKoppeln, symbol: "questionmark.circle",
                     kennung: "hilfe_koppeln", fokus: fokus)
        ExternerLink(titel: "Noch keinen Server? So richtest du ihn ein", url: KoppelHilfe.hilfeServer, symbol: "server.rack",
                     kennung: "hilfe_server", fokus: fokus)
    }
}
