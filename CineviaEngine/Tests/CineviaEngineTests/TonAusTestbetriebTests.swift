import Foundation
import Testing
@testable import CineviaEngine

/// Auftrag Engine 23, Punkt 2: Testbetrieb ohne Ton (`-ton aus`, `app.ton_aus`). Kein Audio-Renderer im Synchronizer,
/// keine AudioQueue; das Bild laeuft an der Uhr des Synchronizers, damit Glaettungslaeufe auf einem Geraet mit
/// kaputtem Tonsystem messbar sind.
@Suite("Testbetrieb ohne Ton", .serialized)
struct TonAusTestbetriebTests {
    @MainActor
    private func bereit(_ e: PlaybackEngine) async throws {
        // open() arbeitet asynchron: erst warten, bis der Zustand der vorigen Datei weg ist
        try await Task.sleep(for: .milliseconds(50))
        for _ in 0..<250 where e.state != .paused && e.state != .ready {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor
    private func warteAufsetzen(_ e: PlaybackEngine) async throws {
        try await Task.sleep(for: .milliseconds(100))
        for _ in 0..<250 where e.isSeeking { try await Task.sleep(for: .milliseconds(20)) }
    }

    @Test("Von Anfang an ohne Ton: Takt laeuft, kein Ton gelesen, Diagnose nennt den Testbetrieb", .enabled(if: Testdaten.vorhanden))
    @MainActor
    func vonAnfang() async throws {
        Zeitmessung.beobachten()
        let e = PlaybackEngine(tonAus: true)
        #expect(e.tonAusTestbetrieb)
        e.open(url: Testdaten.url("h264_aac.mkv"))
        try await bereit(e)
        e.play()
        try await Task.sleep(for: .milliseconds(1500))
        var d = await e.diagnostics()
        // Takt ueber 0,8 s nach 1,5 s. Unter Last stand er niedriger (0,62): die Engine haelt ihn an, solange der gelesene
        // Vorrat nicht reicht (Puffern, `stalls`); nur dann weiter warten, ausgelastet wie bisher bis 6 s
        let bis = Zeitmessung.uhr() + (d.stalls > 0 ? 10 : Zeitmessung.grenze(0, unterLast: 4.5))
        while d.time <= 0.8, Zeitmessung.uhr() < bis { try await Task.sleep(for: .milliseconds(100)); d = await e.diagnostics() }
        #expect(d.tonAus == PlaybackEngine.tonAusTestbetriebText)
        #expect(d.tonAusTestbetrieb == true)
        #expect(d.audioReadUntil == nil, "Ton gelesen bis \(d.audioReadUntil ?? -1)")
        #expect(d.time > 0.8, "Takt bei \(d.time), \(Zeitmessung.lastText)")
        #expect(d.tonProblem == nil)
        #expect(d.tonGeraetPruefungen == nil, "keine Pruefung des Tonsystems im Testbetrieb")
        #expect(e.tonProblem == nil)
        // Naechste Datei: weiter ohne Ton
        e.open(url: Testdaten.url("h264_aac.mkv"))
        try await bereit(e)
        e.play()
        try await Task.sleep(for: .milliseconds(800))
        var d2 = await e.diagnostics()
        // Wie oben: in nachweis3-engine-1/-2 (Last 23 bis 26) stand der Takt hier noch unter 0,3
        let bis2 = Zeitmessung.uhr() + (d2.stalls > 0 ? 10 : Zeitmessung.grenze(0, unterLast: 4.5))
        while d2.time <= 0.3, Zeitmessung.uhr() < bis2 { try await Task.sleep(for: .milliseconds(100)); d2 = await e.diagnostics() }
        #expect(d2.tonAus == PlaybackEngine.tonAusTestbetriebText && d2.audioReadUntil == nil)
        #expect(d2.time > 0.3, "Takt bei \(d2.time), gepuffert \(d2.stalls)x, \(Zeitmessung.lastText)")
        e.close()
    }

    @Test("Umschalten waehrend der Wiedergabe: aus setzt ohne Ton neu auf, an wieder mit Ton", .enabled(if: Testdaten.vorhanden))
    @MainActor
    func umschalten() async throws {
        let e = PlaybackEngine(tonAus: false)
        e.open(url: Testdaten.url("h264_aac.mkv"))
        try await bereit(e)
        e.play()
        try await Task.sleep(for: .milliseconds(800))
        #expect(await e.diagnostics().audioReadUntil != nil)

        e.tonAusTestbetriebSetzen(true)
        try await warteAufsetzen(e)
        let vorher = await e.diagnostics().time
        try await Task.sleep(for: .milliseconds(1000))
        let d = await e.diagnostics()
        #expect(d.tonAus == PlaybackEngine.tonAusTestbetriebText && d.tonAusTestbetrieb == true)
        #expect(d.audioReadUntil == nil, "nach dem Aufsetzen ohne Ton kein Ton gelesen")
        #expect(d.time - vorher > 0.6, "Takt ohne Ton: \(vorher) -> \(d.time)")
        #expect(e.state == .playing)

        e.tonAusTestbetriebSetzen(false)
        try await warteAufsetzen(e)
        try await Task.sleep(for: .milliseconds(800))
        let d3 = await e.diagnostics()
        #expect(d3.tonAus == nil && d3.tonAusTestbetrieb == nil)
        #expect(d3.audioReadUntil != nil, "Ton wieder da")
        #expect(e.state == .playing)
        e.close()
    }

    @Test("Gleicher Wert aendert nichts, ohne Datei kein Aufsetzen")
    @MainActor
    func ohneDatei() {
        let e = PlaybackEngine(tonAus: false)
        e.tonAusTestbetriebSetzen(false)
        #expect(!e.tonAusTestbetrieb)
        e.tonAusTestbetriebSetzen(true)
        #expect(e.tonAusTestbetrieb && !e.isSeeking)
        e.tonAusTestbetriebSetzen(false)
        #expect(!e.tonAusTestbetrieb && !e.isSeeking)
    }
}
