import Foundation
import Testing
@testable import CineviaEngine

/// Befund 3 (c730204): der Hauptthread hing je Neustart rund 10 s in `setRate` (AudioQueue wartete auf das Ton-Geraet),
/// der Takt-steht-Waechter wiederholte es alle 5 s. Jetzt laeuft alles, was die AudioQueue erreicht, auf der Takt-Queue;
/// die Engine wartet mit Zeitgrenze und haelt den Hauptthread frei.
@Suite("Takt-Queue und Waechter-Stufen", .serialized)
struct TaktSteuerungTests {
    final class Zaehler: @unchecked Sendable {
        let lock = NSLock()
        var werte: [String] = []
        func merke(_ s: String) { lock.withLock { werte.append(s) } }
        var alle: [String] { lock.withLock { werte } }
    }

    @Test func schnellerAufruf() async {
        let t = TaktSteuerung()
        let z = Zaehler()
        #expect(await t.ausfuehren("rate 1") { z.merke("a") })
        #expect(z.alle == ["a"])
        #expect(!t.haengt)
        #expect(t.stand.aufrufe == 1 && t.stand.ueberfaellig == 0)
    }

    /// Wie `setRate` in Befund 3: der Aufruf haengt 3 s (frueher 1,5 s: das Fenster zwischen "gilt als haengend" nach 1 s
    /// und "zurueck" war 0,5 s breit und wurde in der parallelen Suite verfehlt, weil der Schlaf des Tests spaeter endete). Der Hauptthread bleibt frei, `ausfuehren` meldet nach der Grenze
    /// false, `haengt` ist gesetzt, die folgenden Aufrufe laufen danach in ihrer Reihenfolge.
    @MainActor @Test func haengenderAufrufBlockiertDenHauptthreadNicht() async throws {
        Zeitmessung.beobachten()
        let t = TaktSteuerung()
        let z = Zaehler()
        var hauptthreadTakte = 0
        var groessteLueckeMs = 0.0
        let puls = Task { @MainActor in
            var letzter = Date()
            while !Task.isCancelled {
                hauptthreadTakte += 1
                groessteLueckeMs = max(groessteLueckeMs, Date().timeIntervalSince(letzter) * 1000)
                letzter = Date()
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        // Kontrolle: derselbe Puls auf einem eigenen Thread, der mit Takt-Queue und Hauptthread nichts zu tun hat. Seine
        // Luecke zeigt, wie lange der ganze Prozess keine Rechenzeit bekam (pruefung-52, nachweis2-engine-3, Last 32:
        // Rueckkehr nach 1616 ms auch abseits des Hauptthreads, Puls-Luecke 2192 ms). Nur was darueber hinausgeht, geht
        // auf das Konto der Takt-Queue.
        let kontrolle = KontrollPuls()
        defer { kontrolle.stopp() }
        // Der Aufruf haengt, bis der Test loslaesst (wenigstens 3 s): mit fest 3 s war er unter Last vorbei, bevor
        // `haengt` geprueft wurde
        let los = Zaehler()
        let haengtAb = HaengtAb()
        // Die Rueckkehr abseits des Hauptthreads messen: auf dem Hauptthread kam der Test erst dran, wenn andere
        // @MainActor-Tests der parallelen Suite ihn freigaben (nachweis4-engine-3: 1284 ms bei Grenze 300 ms). Ob der
        // Hauptthread frei bleibt, zeigt der Puls unten.
        let (ok, ms) = await Task.detached {
            let t0 = Date()
            let ok = await t.ausfuehren("takt 0 aufsetzen", grenze: 0.3) {
                haengtAb.setze()
                let bis = Date().addingTimeInterval(30)
                while Date() < bis, !los.alle.contains("los") { Thread.sleep(forTimeInterval: 0.005) }
                z.merke("haengt")
            }
            return (ok, Date().timeIntervalSince(t0) * 1000)
        }.value
        #expect(!ok)
        // Grenze 300 ms, Haenger 3 s: zurueck nach 600 ms, ausgelastet 1200 ms (siehe `Zeitmessung.grenze`)
        #expect(ms < Zeitmessung.grenze(600, unterLast: 1200) + kontrolle.groessteLueckeMs,
                "zurueck nach \(ms) ms, Prozess stand bis \(Int(kontrolle.groessteLueckeMs)) ms, \(Zeitmessung.lastText)")
        t.einreihen("leeren") { z.merke("leeren") }
        t.einreihen("takt 1 aufgesetzt") { z.merke("aufgesetzt") }
        try await Task.sleep(for: .milliseconds(900))
        #expect(t.haengt, "nach 1 s gilt der Aufruf als haengend")
        #expect(t.stand.laeuft == "takt 0 aufsetzen")
        #expect(t.stand.ueberfaellig == 1 && t.stand.letzterUeberfaellig == "takt 0 aufsetzen")
        // Bis er zurueck ist (wenigstens 3 s Haenger ab seinem Beginn auf der Takt-Queue, wie Befund 3; frueher ab dem
        // Einreihen gerechnet, unter Last begann er spaeter: dauerMsMax unter 2900, nachweis3-engine-2)
        let bisFrei = Date().addingTimeInterval(30)
        while let rest = haengtAb.rest(3.0), rest > 0, Date() < bisFrei { try await Task.sleep(for: .milliseconds(Int(rest * 1000) + 20)) }
        los.merke("los")
        #expect(await t.ausfuehren("warten", grenze: 5) {})
        puls.cancel()
        #expect(z.alle == ["haengt", "leeren", "aufgesetzt"])
        #expect(!t.haengt)
        #expect(t.stand.dauerMsMax >= 2900)
        let kontrollLuecke = kontrolle.groessteLueckeMs
        print("TAKT: Hauptthread \(hauptthreadTakte) Takte, groesste Luecke \(Int(groessteLueckeMs)) ms, Kontrolle \(Int(kontrollLuecke)) ms")
        // Ein blockierter Hauptthread zeigte eine Luecke von 3 s (so lange haengt der Aufruf wenigstens) und hoechstens
        // einen Takt; ausgelastet 2000 ms statt 1000 und 3 Takte statt 5. Stand der ganze Prozess (Kontrolle), zaehlt das
        // nicht gegen den Hauptthread; unter 2900 ms bleibt die Luecke immer
        #expect(hauptthreadTakte >= Int(Zeitmessung.grenze(5, unterLast: 3)), "\(hauptthreadTakte) Takte, \(Zeitmessung.lastText)")
        #expect(groessteLueckeMs < max(Zeitmessung.grenze(1000, unterLast: 2000), kontrollLuecke + 500) && groessteLueckeMs < 2900,
                "Hauptthread lief weiter: Luecke \(groessteLueckeMs) ms, Kontrolle \(kontrollLuecke) ms, \(Zeitmessung.lastText)")
    }

    /// Das Muster aus Befund 3: ein Weg der AudioQueue wartet seinerseits auf den Hauptthread (`DispatchQueue.main.sync`).
    /// Liefe `setRate` auf dem Hauptthread, waere das ein Deadlock; auf der Takt-Queue wartet die Engine mit `await`.
    @MainActor @Test func aufrufDerAufDenHauptthreadWartet() async {
        let t = TaktSteuerung()
        let z = Zaehler()
        let ok = await t.ausfuehren("rate 0 pause", grenze: 2) {
            DispatchQueue.main.sync { z.merke("auf dem Hauptthread") }
            z.merke("fertig")
        }
        #expect(ok)
        #expect(z.alle == ["auf dem Hauptthread", "fertig"])
    }

    @Test func zeitgrenze() async {
        Zeitmessung.beobachten()
        #expect(await TaktSteuerung.mitGrenze(1) { try? await Task.sleep(for: .milliseconds(10)) })
        let t0 = Date()
        #expect(await !TaktSteuerung.mitGrenze(0.2) { try? await Task.sleep(for: .seconds(2)) })
        // Grenze 0,2 s gegen 2 s Schlaf; ausgelastet 1,8 s statt 1 s
        #expect(Date().timeIntervalSince(t0) < Zeitmessung.grenze(1, unterLast: 1.8), Comment(rawValue: Zeitmessung.lastText))
    }

    @Test func stufenDesWaechters() {
        #expect(HaengerStufe.fuer(jetzt: 100, frueher: []) == .neuAufsetzen)
        // Befund 3: alle 15 s ein Haenger
        #expect(HaengerStufe.fuer(jetzt: 115, frueher: [100]) == .glaettungAusTonNeu)
        #expect(HaengerStufe.fuer(jetzt: 130, frueher: [100, 115]) == .ohneTon)
        // Einer vor mehr als einer Minute zaehlt nicht
        #expect(HaengerStufe.fuer(jetzt: 200, frueher: [100]) == .neuAufsetzen)
        #expect(HaengerStufe.fuer(jetzt: 200, frueher: [100, 150]) == .glaettungAusTonNeu)
    }
}

/// Puls auf einem eigenen Thread (alle 20 ms): groesste Luecke = laengste Zeit ohne Rechenzeit fuer den Prozess
final class KontrollPuls: @unchecked Sendable {
    private let lock = NSLock()
    private var luecke = 0.0, aus = false
    var groessteLueckeMs: Double { lock.withLock { luecke } }
    init() {
        Thread.detachNewThread { [self] in
            var letzter = Date()
            while !lock.withLock({ aus }) {
                Thread.sleep(forTimeInterval: 0.02)
                let jetzt = Date()
                let ms = jetzt.timeIntervalSince(letzter) * 1000
                lock.withLock { luecke = max(luecke, ms) }
                letzter = jetzt
            }
        }
    }
    func stopp() { lock.withLock { aus = true } }
}

/// Beginn eines Aufrufs auf der Takt-Queue (vom Aufruf selbst gesetzt)
final class HaengtAb: @unchecked Sendable {
    private let lock = NSLock()
    private var ab: Date?
    func setze() { lock.withLock { ab = Date() } }
    /// Sekunden bis `s` nach dem Beginn; vor dem Beginn `s` selbst
    func rest(_ s: Double) -> Double? { lock.withLock { ab.map { s - Date().timeIntervalSince($0) } ?? s } }
}
