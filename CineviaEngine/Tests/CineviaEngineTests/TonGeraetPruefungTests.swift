import Foundation
import Testing
@testable import CineviaEngine

/// Ton-Geraet ohne IO-Zyklus (Auftrag Engine 22, Punkt 4) mit einer Attrappe des Tonsystems
@Suite("Ton-Geraet pruefen", .serialized)
struct TonGeraetPruefungTests {
    /// Attrappe: Sample-Zeit laeuft mit 48 kHz, steht (kein IO-Zyklus) oder fehlt; Zugriffe koennen blockieren
    final class Attrappe: TonGeraetZugang, @unchecked Sendable {
        enum Zeit { case laeuft, steht, keine }
        let zeit: Zeit
        let lebtWert: Bool?
        let geraetDa: Bool
        let blockiertS: Double
        let start = Date()
        init(zeit: Zeit = .laeuft, lebt: Bool? = true, geraetDa: Bool = true, blockiertS: Double = 0) {
            self.zeit = zeit; lebtWert = lebt; self.geraetDa = geraetDa; self.blockiertS = blockiertS
        }
        func standardGeraet() -> TonGeraetInfo? {
            if blockiertS > 0 { Thread.sleep(forTimeInterval: blockiertS) }
            return geraetDa ? TonGeraetInfo(id: 42, uid: "attrappe", name: "Attrappe") : nil
        }
        func lebt(_ g: TonGeraetInfo) -> Bool? { lebtWert }
        func sampleZeit(_ g: TonGeraetInfo) -> Double? {
            switch zeit {
            case .laeuft: return Date().timeIntervalSince(start) * 48000
            case .steht: return 123_456
            case .keine: return nil
            }
        }
    }

    /// Zeitgrenze fuer Pruefungen, die nicht das Haengen pruefen: 1 s wie in der App, auf einem ausgelasteten Rechner
    /// 5 s (in der parallelen Suite kam der Zugriff auf die Queue dort erst nach 1,1 bis 1,4 s dran: "antwortet nicht")
    static var grenze: Double { Zeitmessung.grenze(TonGeraetPruefer.grenzeS, unterLast: 5) }

    @Test func laufendesGeraetIstInOrdnung() async {
        Zeitmessung.beobachten()
        let p = await TonGeraetPruefer(zugang: Attrappe(), grenzeS: Self.grenze).pruefe(anlass: "test")
        print("TONGERAET ok: \(p), \(Zeitmessung.lastText)")
        #expect(p.befund == .ok && (p.samples ?? 0) > 10_000 && p.geraet == "Attrappe")
    }

    /// Das Geraet laeuft, liefert aber keinen IO-Zyklus (testmac): erkannt nach einem Fenster von 250 ms
    @Test func keinIOZyklus() async {
        Zeitmessung.beobachten()
        let p = await TonGeraetPruefer(zugang: Attrappe(zeit: .steht), grenzeS: Self.grenze).pruefe(anlass: "test")
        print("TONGERAET steht: \(p)")
        #expect(p.befund == .keinIOZyklus && p.samples == 0)
        // Fenster 250 ms; die Grenze laesst Luft fuer die ganze Suite parallel (dort einmal 993 ms), weit unter 15 s vorher
        #expect(p.dauerMs < Zeitmessung.grenze(1500, unterLast: 5000), "\(p.dauerMs) ms, \(Zeitmessung.lastText)")
        let r = await TonGeraetPruefer(zugang: Attrappe(zeit: .keine), grenzeS: Self.grenze).pruefe(anlass: "test")
        #expect(r.befund == .laeuftNicht, "keine Sample-Zeit: fuer diesen Prozess nicht in Gang")
        #expect(r.befund.gestoert)
    }

    @Test func totesOderFehlendesGeraet() async {
        #expect(await TonGeraetPruefer(zugang: Attrappe(lebt: false), grenzeS: Self.grenze).pruefe(anlass: "test").befund == .tot)
        #expect(await TonGeraetPruefer(zugang: Attrappe(geraetDa: false), grenzeS: Self.grenze).pruefe(anlass: "test").befund == .keinGeraet)
    }

    /// Ein haengendes Tonsystem blockiert auch die Pruefung: nach der Grenze "antwortet nicht", die naechste sofort
    @Test func haengendesTonsystem() async {
        Zeitmessung.beobachten()
        let pruefer = TonGeraetPruefer(zugang: Attrappe(blockiertS: 3))
        let t0 = Date()
        let p = await pruefer.pruefe(anlass: "test")
        let erste = Date().timeIntervalSince(t0)
        let t1 = Date()
        let q = await pruefer.pruefe(anlass: "test")
        let zweite = Date().timeIntervalSince(t1)
        print(String(format: "TONGERAET haengt: %@ nach %.2f s, zweite %@ nach %.3f s", p.befund.rawValue, erste, q.befund.rawValue, zweite))
        #expect(p.befund == .antwortetNicht && q.befund == .antwortetNicht)
        // Grenze 1 s gegen 3 s Blockieren; ausgelastet 2,5 s statt 1,5 s
        #expect(erste < TonGeraetPruefer.grenzeS + Zeitmessung.grenze(0.5, unterLast: 1.5), "\(erste) s, \(Zeitmessung.lastText)")
        // ausgelastet 0,5 s statt 0,1 s (der Zugriff haengt 3 s)
        #expect(zweite < Zeitmessung.grenze(0.1, unterLast: 0.5), "haengt der fruehere Zugriff noch, keinen weiteren einreihen (\(Zeitmessung.lastText))")
    }

    @Test func schrittDesWaechters() {
        #expect(TonGeraetSchritt.fuer(.ok, schonNeuGewaehlt: false) == .wieBisher)
        #expect(TonGeraetSchritt.fuer(.unbekannt, schonNeuGewaehlt: true) == .wieBisher)
        #expect(TonGeraetSchritt.fuer(.keinIOZyklus, schonNeuGewaehlt: false) == .geraetNeuWaehlen)
        #expect(TonGeraetSchritt.fuer(.antwortetNicht, schonNeuGewaehlt: false) == .geraetNeuWaehlen)
        #expect(TonGeraetSchritt.fuer(.keinIOZyklus, schonNeuGewaehlt: true) == .ohneTonMitMeldung)
        #expect(TonGeraetSchritt.fuer(.laeuftNicht, schonNeuGewaehlt: true) == .ohneTonMitMeldung)
    }
}
