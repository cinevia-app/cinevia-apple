import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import CineviaEngine

/// Wartebeziehungen der Engine mit kuenstlich haengendem Gegenueber (docs/engine-nebenlaeufigkeit.md). Jede Pruefung
/// laesst ein Gegenueber haengen und misst, ob die Zugriffe, die Hauptthread und Feeder machen, trotzdem sofort
/// zurueckkommen. Grenze je Zugriff 100 ms (im Fluss unter 1 ms; Last im VM mitgerechnet), auf einem ausgelasteten
/// Rechner 1000 ms (CI 34090, Last bis 64): weiterhin unter den 2 s, die das Gegenueber haengt.
@Suite("Nebenlaeufigkeit: Wartebeziehungen mit haengendem Gegenueber", .serialized)
struct NebenlaeufigkeitTests {
    static var grenzeMs: Double { Zeitmessung.grenze(100, unterLast: 1000) }

    /// Zugriffe, die die Engine vom Hauptthread (Anzeige, Diagnose, Ruhe) und der Feeder machen; langsamster in ms
    static func zugriffe(_ w: BildratenWandler) -> (ms: Double, welcher: String) {
        var schlimmster = (0.0, "-")
        func miss(_ name: String, _ f: () -> Void) {
            let ms = HaengerTests.ms(f)
            if ms > schlimmster.0 { schlimmster = (ms, name) }
        }
        miss("statistik") { _ = w.statistik }
        miss("isReadyForMoreMediaData") { _ = w.isReadyForMoreMediaData }
        miss("isDrained") { _ = w.isDrained }
        miss("naechstePTS") { _ = w.naechstePTS }
        miss("ausgabeWartend") { _ = w.ausgabeWartend }
        miss("dequeue") { _ = w.dequeue() }
        miss("ruhe lesen") { _ = w.ruhe }
        miss("takt setzen") { w.takt = w.takt }
        return schlimmster
    }

    /// Wartet, bis `bedingung` gilt (hoechstens `s` Sekunden), und holt dabei ab
    static func warte(_ w: BildratenWandler, _ s: Double, _ bedingung: () -> Bool) async throws -> Bool {
        let bis = Date().addingTimeInterval(s)
        while !bedingung(), Date() < bis {
            while w.dequeue() != nil {}
            try await Task.sleep(for: .milliseconds(2))
        }
        return bedingung()
    }

    /// Nur Zahlen fuer einen Haenger: haengt einmal beim n-ten Aufruf fuer `s` Sekunden
    final class Haken: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        private var _haengt = false, _gewesen = false, _los = false
        let beim: Int, s: Double
        init(beim: Int, s: Double) { self.beim = beim; self.s = s }
        var haengt: Bool { lock.withLock { _haengt } }
        var gewesen: Bool { lock.withLock { _gewesen } }
        /// Beendet den Haenger vor `s` (wie `HaengerTests.Attrappe.loslassen`)
        func loslassen() { lock.withLock { _los = true } }
        /// Der Haenger dauert wenigstens `s` und so lange, bis so oft waehrend des Haengers gemessen wurde (hoechstens 30 s)
        var mindestensGemessen = 0
        private var _gemessen = 0
        func gemessen() { lock.withLock { _gemessen += 1 } }
        func vielleichtHaengen() {
            let jetzt = lock.withLock { () -> Bool in n += 1; return n == beim }
            guard jetzt else { return }
            lock.withLock { _haengt = true; _gewesen = true }
            let ab = Date()
            while Date().timeIntervalSince(ab) < 30, !lock.withLock({ _los }) {
                let genug = lock.withLock { _gemessen >= mindestensGemessen }
                if Date().timeIntervalSince(ab) >= s, genug { break }
                Thread.sleep(forTimeInterval: 0.005)
            }
            lock.withLock { _haengt = false }
        }
    }

    // MARK: - W2 Hauptthread -> Wandler.invalidate -> Prozessor-Aufruf (Verstoss V2, behoben)

    /// Bis Engine 26 wartete `invalidate` bis zu 3 s auf einen laufenden Aufruf, auf dem Hauptthread (Schliessen,
    /// Oeffnen, Wechsel). Jetzt kehrt es sofort zurueck; der Abbau wartet abseits, bis der Aufruf zurueck ist.
    @Test func invalidateWartetNichtAufDenAufruf() async throws {
        let bilder = try HaengerTests.h264(anzahl: 48)
        let attrappe = HaengerTests.Attrappe(haengeBeim: 4, haengtS: 30)
        let w = try HaengerTests.wandler(bilder, attrappe)
        var ausgabe: [CMSampleBuffer] = []
        // Bilder in Sechsergruppen, bis der vierte Aufruf haengt (hoechstens 20 s je Gruppe). Frueher fest 24 Bilder und 5 s:
        // unter Last (Release-Bau daneben, Last 35) laeuft der Anlauf mit mehr Quellbildern, und 24 Bilder ergaben keine
        // vier Aufrufe
        var gefahren = 0
        while !attrappe.haengt, gefahren < bilder.count {
            try await HaengerTests.fahre(w, bilder[gefahren..<min(gefahren + 6, bilder.count)], ausgabe: &ausgabe)
            gefahren = min(gefahren + 6, bilder.count)
            if gefahren >= 24 { _ = try await Self.warte(w, 2) { attrappe.haengt } }
        }
        try #require(try await Self.warte(w, 20) { attrappe.haengt }, "Aufruf haengt nicht nach \(gefahren) Bildern (\(Zeitmessung.lastText))")
        let laufendVorher = w.aufrufeLaufend
        let ms = HaengerTests.ms { w.invalidate() }
        let laufendDanach = w.aufrufeLaufend
        let zweitesMal = HaengerTests.ms { w.invalidate() }
        let (zugriffMs, welcher) = Self.zugriffe(w)
        attrappe.loslassen()
        // Der Abbau wartet, bis der haengende Aufruf zurueck ist (danach endet die Sitzung, im VM gibt es keine)
        let frei = try await Self.warte(w, Zeitmessung.grenze(5, unterLast: 20)) { w.aufrufeLaufend == 0 }
        print(String(format: "NEBEN invalidate: %.1f ms (zweites Mal %.1f ms), Aufrufe laufend %d -> %d, frei nach dem Haenger: %@, langsamster Zugriff danach %.1f ms (%@)",
                     ms, zweitesMal, laufendVorher, laufendDanach, frei ? "ja" : "nein", zugriffMs, welcher))
        #expect(ms < Self.grenzeMs, "invalidate wartete \(ms) ms auf den Aufruf")
        #expect(laufendDanach >= 1, "der Aufruf lief beim invalidate noch")
        #expect(zweitesMal < 10)
        #expect(zugriffMs < Self.grenzeMs)
        #expect(frei, "der Zaehler kam nach dem Haenger auf 0")
        #expect(w.statistik.beendet)
    }

    /// Freigabe ohne `invalidate` (der letzte Halter laesst los, waehrend ein Aufruf haengt): `deinit` wartet nicht
    @Test func freigabeWartetNichtAufDenAufruf() async throws {
        let bilder = try HaengerTests.h264(anzahl: 36)
        let attrappe = HaengerTests.Attrappe(haengeBeim: 3, haengtS: 30)
        var w: BildratenWandler? = try HaengerTests.wandler(bilder, attrappe)
        var ausgabe: [CMSampleBuffer] = []
        try await HaengerTests.fahre(w!, bilder.prefix(24), ausgabe: &ausgabe)
        try #require(try await Self.warte(w!, 5) { attrappe.haengt }, "Aufruf haengt nicht")
        ausgabe.removeAll()
        weak var schwach = w
        let ms = HaengerTests.ms { w = nil }
        print(String(format: "NEBEN deinit: %.1f ms, Wandler noch da: %@", ms, schwach != nil ? "ja" : "nein"))
        #expect(ms < Self.grenzeMs)
        // Der Aufruf kommt zurueck, ohne dass etwas abstuerzt (Abschluss mit schwachem self)
        attrappe.loslassen()
        let bis = Date().addingTimeInterval(10)
        while attrappe.haengt, Date() < bis { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!attrappe.haengt)
    }

    // MARK: - W4 Wandler-Lock -> GPU-Wandlung der Ausgabe (Verstoss V1, behoben)

    /// Die Wandlung der Ausgabe (kompakte Ausgabe, GPU, eigene Sperre) lief fuer Quellbilder unter dem Lock des
    /// Wandlers. Haengt sie, durften Hauptthread und Feeder nicht mitwarten.
    @Test func haengendeAusgabewandlungHaeltDenWandlerNichtAn() async throws {
        let bilder = try HaengerTests.h264(anzahl: 72)
        let attrappe = HaengerTests.Attrappe(haengeBeim: nil)
        let w = try HaengerTests.wandler(bilder, attrappe)
        // Gemessen wird in einem eigenen Task, solange die Wandlung haengt; der Haenger dauert wenigstens 2 s und bis
        // dieser Task fuenfmal gemessen hat. Frueher nur in `fahre` beim Abholen (pruefung-52, nachweis0-engine-2: nichts
        // abzuholen, 0 Messungen) bzw. mit festen 2 s (nachweis2-engine-3: vorbei, bevor gemessen wurde); ein langer
        // Haenger mit Loslassen nach `fahre` ging nicht, solange er haengt, nimmt der Wandler nichts an (nachweis3-engine-3)
        let haken = Haken(beim: 30, s: 2)
        haken.mindestensGemessen = 5
        w.ausgabeWandlungZumTest = { pb in haken.vielleichtHaengen(); return nil }
        let messer = Task.detached { () -> (Int, (Double, String)) in
            var n = 0
            var schlimmster = (0.0, "-")
            let bis = Date().addingTimeInterval(60)
            while Date() < bis {
                if haken.haengt {
                    n += 1
                    let z = Self.zugriffe(w)
                    if z.ms > schlimmster.0 { schlimmster = z }
                    haken.gemessen()
                } else if haken.gewesen {
                    break
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return (n, schlimmster)
        }
        var ausgabe: [CMSampleBuffer] = []
        try await HaengerTests.fahre(w, bilder, ausgabe: &ausgabe)
        let ruheMs = HaengerTests.ms { w.ruhe = true } + HaengerTests.ms { w.ruhe = false }
        try await HaengerTests.abschliessen(w, ausgabe: &ausgabe)
        let (waehrend, schlimmster) = await messer.value
        print(String(format: "NEBEN Ausgabewandlung: haengt gewesen %@, %d Zugriffe waehrend, langsamster %.1f ms (%@), Ruhe an/aus %.1f ms, %d Bilder",
                     haken.gewesen ? "ja" : "nein", waehrend, schlimmster.0, schlimmster.1, ruheMs, ausgabe.count))
        #expect(haken.gewesen)
        #expect(waehrend > 0, "waehrend des Haengers gemessen (Ausgabe abgeholt oder Zugriffe)")
        #expect(schlimmster.0 < Self.grenzeMs)
        #expect(ruheMs < Self.grenzeMs)
        #expect(HaengerTests.monoton(ausgabe))
    }

    // MARK: - W5 Wandler -> Takt (Uhr des Synchronizers), nicht unter dem Lock

    /// Die Uhr des Synchronizers haengt am Ton-Weg (Befund c730204-3). Haengt das Lesen der Uhr in der Arbeitsrunde,
    /// warten Abholen, Einreichen und Statistik nicht darauf.
    @Test func haengenderTaktHaeltDenWandlerNichtAn() async throws {
        let bilder = try HaengerTests.h264(anzahl: 72)
        let attrappe = HaengerTests.Attrappe(haengeBeim: nil)
        let w = try HaengerTests.wandler(bilder, attrappe)
        // Hier fest 2 s: haengt das Lesen der Uhr, steht die Arbeitsrunde und der Wandler nimmt nichts an (lange Haenger
        // mit `loslassen` gingen deshalb nicht; gemessen wird auch beim Abschluss)
        let haken = Haken(beim: 40, s: 2)
        let start = Date()
        w.taktLesenZumTest = {
            haken.vielleichtHaengen()
            // Takt laeuft ab Beginn, 2 s Vorlauf: keine Latenzgrenze
            return .init(laeuft: true, zeit: CMTime(seconds: Date().timeIntervalSince(start) - 2, preferredTimescale: 600))
        }
        var ausgabe: [CMSampleBuffer] = []
        var schlimmster = (0.0, "-")
        var waehrend = 0
        try await HaengerTests.fahre(w, bilder, ausgabe: &ausgabe) { _ in
            guard haken.haengt else { return }
            waehrend += 1
            let z = Self.zugriffe(w)
            if z.ms > schlimmster.0 { schlimmster = z }
        }
        if !haken.gewesen || waehrend == 0 {
            // Haenger kam erst beim Abschluss: dort messen
            _ = try await Self.warte(w, 3) { haken.haengt }
            if haken.haengt { schlimmster = Self.zugriffe(w); waehrend = 1 }
        }
        try await HaengerTests.abschliessen(w, ausgabe: &ausgabe)
        print(String(format: "NEBEN Takt: haengt gewesen %@, %d Messungen waehrend, langsamster Zugriff %.1f ms (%@), %d Bilder",
                     haken.gewesen ? "ja" : "nein", waehrend, schlimmster.0, schlimmster.1, ausgabe.count))
        #expect(haken.gewesen)
        #expect(waehrend > 0)
        #expect(schlimmster.0 < Self.grenzeMs)
        #expect(HaengerTests.monoton(ausgabe))
    }

    // MARK: - W12 Operationen der Engine -> Netzwarten (Verstoss V3, behoben)

    /// Quelle, deren Antwort erst nach `s` Sekunden kommt (wie ein Server mit `503 datei_in_bewegung` oder ein Neustart);
    /// das Warten ist abbrechbar wie `Task.sleep` in `DateiBewegung.warte` und `NetzWiederverbindung`
    final class HaengendeQuelle: ByteSource, @unchecked Sendable {
        let s: Double
        private let lock = NSLock()
        private var _abgebrochen = false, _gefragt = false
        init(s: Double) { self.s = s }
        var abgebrochen: Bool { lock.withLock { _abgebrochen } }
        var gefragt: Bool { lock.withLock { _gefragt } }
        var description: String { "haengende Quelle" }
        var isRemote: Bool { true }
        private func warten() async throws {
            lock.withLock { _gefragt = true }
            do { try await Task.sleep(for: .seconds(s)) } catch { lock.withLock { _abgebrochen = true }; throw error }
            throw ByteSourceError.readFailed(60)
        }
        func length() async throws -> Int64? { try await warten(); return nil }
        func read(at offset: Int64, count: Int) async throws -> Data { try await warten(); return Data() }
    }

    /// Ein Oeffnen haengt am Netz; Schliessen und das naechste Oeffnen derselben Engine (die App hat eine) warten nicht
    /// darauf. Bis Engine 26 liefen sie erst nach dem Ende des Wartens (hier 30 s, in der App bis 5 min).
    @Test(.enabled(if: Testdaten.vorhanden))
    @MainActor
    func schliessenWartetNichtAufEinHaengendesOeffnen() async throws {
        // Erste Decoder-Probe des Prozesses vorher (im VM rund 30 s in VideoToolbox), sonst misst der Test sie mit
        _ = await Task.detached { VideoDecoderSupport.available }.value
        let e = PlaybackEngine(tonAus: true)
        let q = HaengendeQuelle(s: 30)
        e.open(source: q)
        for _ in 0..<100 where !q.gefragt { try await Task.sleep(for: .milliseconds(10)) }
        try #require(q.gefragt, "Quelle nicht gefragt")
        let t0 = Date()
        e.close()
        e.open(url: Testdaten.url("h264_aac.mkv"))
        try await Task.sleep(for: .milliseconds(50))
        for _ in 0..<500 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(10)) }
        let s = Date().timeIntervalSince(t0)
        print(String(format: "NEBEN Operationen: naechstes Oeffnen nach %.2f s bereit (%@), Quelle abgebrochen: %@", s, "\(e.state)",
                     q.abgebrochen ? "ja" : "nein"))
        #expect(q.abgebrochen, "das haengende Oeffnen wurde abgebrochen")
        #expect(e.state == .paused || e.state == .ready, "Zustand \(e.state)")
        #expect(s < 5, "naechstes Oeffnen erst nach \(s) s")
        if case .failed = e.state { Issue.record("abgebrochenes Oeffnen meldet einen Fehler") }
        e.close()
    }

    // MARK: - AufrufZaehler (Abbau wartet ohne Thread)

    @Test func aufrufZaehlerMeldetSichEinmal() async throws {
        final class Zaehlung: @unchecked Sendable { let lock = NSLock(); var n = 0; func plus() { lock.withLock { n += 1 } } }
        let z = AufrufZaehler()
        // Ohne laufende Aufrufe sofort
        let sofort = Zaehlung()
        z.wennFrei(fristS: 5) { sofort.plus() }
        #expect(sofort.lock.withLock { sofort.n } == 1)
        // Mit laufendem Aufruf: beim Ende, nicht noch einmal nach der Frist
        let beimEnde = Zaehlung()
        z.beginn(); z.beginn()
        z.wennFrei(fristS: 0.3) { beimEnde.plus() }
        z.ende()
        #expect(beimEnde.lock.withLock { beimEnde.n } == 0, "ein Aufruf laeuft noch")
        z.ende()
        #expect(beimEnde.lock.withLock { beimEnde.n } == 1)
        try await Task.sleep(for: .milliseconds(500))
        #expect(beimEnde.lock.withLock { beimEnde.n } == 1, "die Frist loest nicht ein zweites Mal aus")
        // Aufruf kommt nie zurueck: nach der Frist
        let frist = Zaehlung()
        z.beginn()
        let fristAb = Date()
        z.wennFrei(fristS: 0.2) { frist.plus() }
        try await Task.sleep(for: .milliseconds(400))
        // Der Frist-Wecker laeuft wie der Abbau, den er anstoesst (`endSession`), mit QoS utility: Aufraeumen stellt das
        // System unter Last zurueck (pruefung-52, nachweis4-engine-1/-2, Last 22 bis 28: nach 5 s noch nicht). Geprueft
        // wird "genau einmal nach der Frist", nicht der Zeitpunkt: bis 30 s warten, die Verzoegerung ausgeben
        for _ in 0..<1500 where frist.lock.withLock({ frist.n }) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        print(String(format: "AUFRUFZAEHLER Frist 0,2 s ausgeloest nach %.2f s, %@", Date().timeIntervalSince(fristAb), Zeitmessung.lastText))
        #expect(frist.lock.withLock { frist.n } == 1, Comment(rawValue: Zeitmessung.lastText))
        z.ende()
        #expect(frist.lock.withLock { frist.n } == 1)
        #expect(z.anzahl == 0)
    }
}
