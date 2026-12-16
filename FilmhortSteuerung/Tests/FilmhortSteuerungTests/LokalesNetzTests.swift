import Foundation
import Testing
@testable import FilmhortSteuerung

/// Befund iPad 7: frisch installiert stand "keine Verbindung zum Internet" fuer einen Server im Heimnetz. So meldet iOS
/// die fehlende Freigabe fuer das lokale Netz (-1009); die Leiste sagt dann, wo man sie gibt.
@Suite("Lokales Netz gesperrt (-1009 fuer einen Server im Heimnetz)")
struct LokalesNetzTests {
    let offline = URLError(.notConnectedToInternet)

    @Test func lokaleAdressen() {
        for a in ["https://192.168.178.148:48443", "http://10.0.0.5:8080", "https://172.20.1.2", "http://169.254.3.4",
                  "https://filmhort.local:48443", "https://[fe80::1]:48443", "https://[fd12:3456::1]"] {
            #expect(ServerErreichbarkeit.lokalesNetzGesperrt(offline, adresse: a), "\(a)")
        }
        for a in ["https://filmhort.example.org", "https://172.32.0.1", "http://127.0.0.1:8799", "http://localhost:8799",
                  "https://8.8.8.8"] {
            #expect(!ServerErreichbarkeit.lokalesNetzGesperrt(offline, adresse: a), "\(a)")
        }
        // Andere Fehler (abgelehnt, Zeitueberschreitung) sind kein Fall fuer die Freigabe
        #expect(!ServerErreichbarkeit.lokalesNetzGesperrt(URLError(.cannotConnectToHost), adresse: "https://192.168.1.2"))
    }

    @Test func text() {
        #expect(ServerErreichbarkeit.text(offline, adresse: "https://192.168.1.2").hasPrefix(ServerErreichbarkeit.lokalesNetzText))
        #expect(ServerErreichbarkeit.text(offline, adresse: "https://filmhort.example.org") == "kein Netz (-1009)")
        #expect(ServerErreichbarkeit.text(offline) == "kein Netz (-1009)")
        let e = ServerErreichbarkeit()
        e.verbindungsfehler("https://192.168.1.2", offline)
        #expect(e.stand("https://192.168.1.2")?.fehler?.hasPrefix(ServerErreichbarkeit.lokalesNetzText) == true)
    }
}
