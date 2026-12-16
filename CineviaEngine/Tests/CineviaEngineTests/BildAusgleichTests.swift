import CoreGraphics
import Foundation
import Testing
@testable import CineviaEngine

/// Overscan-Ausgleich je Geraet (Auftrag Engine 36, Punkt 1)
@Suite struct BildAusgleichTests {
    private func frischeDefaults() -> UserDefaults {
        let name = "bild-ausgleich-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func standardIstGenauDasFenster() {
        let b = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        #expect(BildAusgleich.standard.istStandard)
        #expect(BildAusgleich.standard.rahmen(in: b) == b)
        #expect(BildAusgleich.standard.rahmen(in: b, yNachUnten: false) == b)
    }

    @Test func verkleinertUndVerschoben() {
        let b = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let a = BildAusgleich(versatzX: 20, versatzY: -8, groesse: 95)
        let r = a.rahmen(in: b)
        #expect(abs(r.width - 1824) < 0.001 && abs(r.height - 1026) < 0.001)
        #expect(abs(r.minX - (48 + 20)) < 0.001)
        #expect(abs(r.minY - (27 - 8)) < 0.001)
        // AppKit: y nach oben, der Versatz nach unten zieht den Ursprung nach oben
        let m = a.rahmen(in: b, yNachUnten: false)
        #expect(abs(m.minY - (27 + 8)) < 0.001)
    }

    @Test func grenzenUndUngueltigeWerte() {
        let a = BildAusgleich(versatzX: 900, versatzY: -900, groesse: 300)
        #expect(a.versatzX == 500 && a.versatzY == -500 && a.groesse == 150)
        let b = BildAusgleich(versatzX: .nan, versatzY: .infinity, groesse: 10)
        #expect(b.versatzX == 0 && b.versatzY == 0 && b.groesse == 50)
        #expect(BildAusgleich(groesse: .nan).istStandard)
        #expect(a.mit(groesse: 99).groesse == 99 && a.mit(groesse: 99).versatzX == 500)
    }

    @Test func speichernLadenZuruecksetzen() throws {
        let d = frischeDefaults()
        #expect(BildAusgleich.laden(d) == .standard)
        let a = BildAusgleich(versatzX: -12, versatzY: 4, groesse: 96)
        a.speichern(d)
        #expect(BildAusgleich.laden(d) == a)
        // Gespeichert unter festen, lesbaren Schluesseln
        let json = try #require(d.data(forKey: BildAusgleich.schluessel)).map { Character(UnicodeScalar($0)) }
        #expect(String(json).contains("\"versatz_x\""))
        // Standard loescht den Eintrag
        BildAusgleich.standard.speichern(d)
        #expect(d.object(forKey: BildAusgleich.schluessel) == nil)
        #expect(BildAusgleich.laden(d) == .standard)
    }

    @Test func unlesbarOderAusserhalbDerGrenzen() {
        let d = frischeDefaults()
        d.set(Data("kein json".utf8), forKey: BildAusgleich.schluessel)
        #expect(BildAusgleich.laden(d) == .standard)
        d.set(Data(#"{"versatz_x": 4000, "groesse": 20}"#.utf8), forKey: BildAusgleich.schluessel)
        let a = BildAusgleich.laden(d)
        #expect(a.versatzX == 500 && a.versatzY == 0 && a.groesse == 50)
    }
}
