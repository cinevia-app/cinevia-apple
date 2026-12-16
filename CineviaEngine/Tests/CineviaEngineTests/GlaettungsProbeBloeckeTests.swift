import Foundation
import Testing
@testable import CineviaEngine

/// Befund iPad 7: 720p 83,1 ms und 540p 58,7 ms langsamer als 1080p 51,6 ms (im Befund davor 67,3 ms). Probe 3 waermt
/// nach Zeit auf und nimmt den Median aus drei Bloecken; gemerkte Proben aelterer Version gelten nicht mehr.
@Suite("Glaettungsprobe: Aufwaermen und Median aus drei Bloecken")
struct GlaettungsProbeBloeckeTests {
    @Test func median() {
        #expect(GlaettungsEchtzeitProbe.median([51.6, 83.1, 49.0]) == 51.6)
        #expect(GlaettungsEchtzeitProbe.median([20, 22]) == 21)
        #expect(GlaettungsEchtzeitProbe.median([]) == 0)
        #expect(GlaettungsEchtzeitProbe.bloecke == 3 && GlaettungsEchtzeitProbe.aufrufe == 24)
    }

    @Test func alteProbeGiltNichtMehr() throws {
        var p = GlaettungsProbeErgebnis(geraet: "iPad13,8", system: "26.6")
        p.vollstaendig = true
        #expect(p.gilt(geraet: "iPad13,8", system: "26.6"))
        p.version = 2
        #expect(!p.gilt(geraet: "iPad13,8", system: "26.6"), "Probe 2 wird neu gemessen")
        // Blockfelder sind optional (alte Eintraege lesbar)
        let alt = #"{"modus":"hoheQualitaet","klasse":"1080p","lauffaehig":true,"echtzeit24":false,"msMittel":51.6,"aufrufe":30,"fehler":0,"zehnBit":true}"#
        let e = try JSONDecoder().decode(GlaettungsProbeErgebnis.Eintrag.self, from: Data(alt.utf8))
        #expect(e.msBloecke == nil && e.aufwaermAufrufe == nil)
    }
}
