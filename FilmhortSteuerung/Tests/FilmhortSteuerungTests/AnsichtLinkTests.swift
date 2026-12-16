import Foundation
import Testing
@testable import FilmhortSteuerung

@Suite("Deep Links und Bildgroesse")
struct AnsichtLinkTests {
    @Test("Links hin und zurueck")
    func rundweg() {
        let alle: [AnsichtLink] = [.auswahl, .server, .mediathek(suche: nil), .mediathek(suche: "Blade Runner"), .einstellungen,
                                   .wiedergabe, .serie("ser-1399"), .titel("tit-7"),
                                   .abspielen(titel: "tit-7", datei: nil, position: nil),
                                   .abspielen(titel: "tit-7", datei: "dat-3", position: 600),
                                   .abspielen(titel: "tit-7", datei: nil, position: 12.5)]
        for l in alle {
            let t = l.text(schema: "beispiel")
            #expect(AnsichtLink(t, schema: "beispiel") == l, "\(t)")
        }
        #expect(AnsichtLink.titel("tit-7").text(schema: "beispiel") == "beispiel://titel/tit-7")
        #expect(AnsichtLink.abspielen(titel: "tit-7", datei: "dat-3", position: 600).text(schema: "beispiel")
            == "beispiel://abspielen/tit-7?datei=dat-3&position=600")
        #expect(AnsichtLink.mediathek(suche: "a b").text(schema: "beispiel") == "beispiel://mediathek?suche=a%20b")
    }

    @Test("server=<server_id> bei Titel, Serie und Abspielen (Stufe B), aeltere Links ohne gelten weiter")
    func mitServer() {
        let a = AnsichtLink.abspielen(titel: "tit-7", datei: "dat-3", position: 600)
        let t = a.text(schema: "beispiel", server: "srv-57df1d4af049")
        #expect(t == "beispiel://abspielen/tit-7?datei=dat-3&position=600&server=srv-57df1d4af049")
        #expect(AnsichtLink(t, schema: "beispiel") == a)
        #expect(AnsichtLink.server(t) == "srv-57df1d4af049")
        #expect(AnsichtLink.titel("tit-7").text(schema: "beispiel", server: "srv-1") == "beispiel://titel/tit-7?server=srv-1")
        #expect(AnsichtLink.serie("ser-1399").text(schema: "beispiel", server: "srv-1") == "beispiel://serie/ser-1399?server=srv-1")
        // Ziele ohne IDs des Servers bleiben ohne
        #expect(AnsichtLink.mediathek(suche: nil).text(schema: "beispiel", server: "srv-1") == "beispiel://mediathek")
        #expect(AnsichtLink.einstellungen.text(schema: "beispiel", server: "srv-1") == "beispiel://einstellungen")
        #expect(AnsichtLink.titel("tit-7").text(schema: "beispiel", server: nil) == "beispiel://titel/tit-7")
        #expect(AnsichtLink.server("beispiel://titel/tit-7") == nil)
        #expect(AnsichtLink.server("beispiel://titel/tit-7?server=") == nil)
    }

    @Test("Fremde Schemata und unbekannte Ziele werden abgelehnt")
    func abgelehnt() {
        #expect(AnsichtLink("https://titel/tit-7", schema: "beispiel") == nil)
        #expect(AnsichtLink("beispiel://titel", schema: "beispiel") == nil)
        #expect(AnsichtLink("beispiel://loeschen/tit-7", schema: "beispiel") == nil)
        #expect(AnsichtLink("beispiel://abspielen/tit-7?position=-3", schema: "beispiel") == nil)
        #expect(AnsichtLink("BEISPIEL://Mediathek", schema: "beispiel") == .mediathek(suche: nil))
    }

    @Test("Bildgroesse: Seitenverhaeltnis bleibt, nie groesser als das Bild")
    func groesse() {
        #expect(BildWahl().zielgroesse(breite: 1920, hoehe: 1080) == (1920, 1080))
        #expect(BildWahl(maxBreite: 960).zielgroesse(breite: 1920, hoehe: 1080) == (960, 540))
        #expect(BildWahl(maxHoehe: 270).zielgroesse(breite: 1920, hoehe: 1080) == (480, 270))
        #expect(BildWahl(maxBreite: 960, maxHoehe: 270).zielgroesse(breite: 1920, hoehe: 1080) == (480, 270))
        #expect(BildWahl(maxBreite: 4000).zielgroesse(breite: 1920, hoehe: 1080) == (1920, 1080))
    }
}
