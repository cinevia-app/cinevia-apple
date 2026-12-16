import Foundation
import Testing
@testable import CineviaEngine

@Suite("Ton- und Untertitelversatz")
struct VersatzTests {
    @Test("Versatz: 10-ms-Raster, hoechstens 5 s")
    func normalisiert() {
        #expect(PlaybackEngine.normalizedOffset(0.123) == 0.12)
        #expect(PlaybackEngine.normalizedOffset(-0.125) == -0.13)
        #expect(PlaybackEngine.normalizedOffset(7) == 5)
        #expect(PlaybackEngine.normalizedOffset(-9) == -5)
        #expect(PlaybackEngine.normalizedOffset(.nan) == 0)
    }

    /// Die Engine verschiebt die Zeitstempel der Tonpakete: der gelesene Ton reicht um den Versatz weiter (bzw. weniger
    /// weit) als das Bild, bei gleicher Leseposition in der Datei.
    @Test("Tonversatz verschiebt die Zeitstempel der Tonpakete", .enabled(if: Testdaten.vorhanden))
    @MainActor
    func zeitstempel() async throws {
        var abstand: [Double: Double] = [:]
        for versatz in [0.0, 1.5, -1.0] {
            let e = PlaybackEngine()
            e.open(url: Testdaten.url("h264_aac.mkv"), audioOffset: versatz)
            for _ in 0..<200 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
            try await Task.sleep(for: .milliseconds(600))
            let d = await e.diagnostics()
            #expect(d.audioOffset == versatz)
            let a = try #require(d.audioReadUntil), v = try #require(d.videoReadUntil)
            abstand[versatz] = a - v
            e.close()
        }
        let null = try #require(abstand[0])
        #expect(abs(try #require(abstand[1.5]) - null - 1.5) < 0.15, "\(abstand)")
        #expect(abs(try #require(abstand[-1.0]) - null + 1.0) < 0.15, "\(abstand)")
    }

    /// Nach einem Sprung mit positivem Tonversatz beginnt der Ton am Ziel (gelesen ab Ziel minus Versatz), nicht erst
    /// um den Versatz spaeter; mit negativem Versatz ebenso (dort reicht das Lesen ab dem Ziel).
    @Test("Sprung mit Tonversatz: Ton ab dem Ziel, ohne Luecke", .enabled(if: Testdaten.vorhanden))
    @MainActor
    func sprungOhneLuecke() async throws {
        Zeitmessung.beobachten()
        for versatz in [0.0, 1.5, 3.0, -1.0] {
            let e = PlaybackEngine()
            e.open(url: Testdaten.url("h264_aac.mkv"), audioOffset: versatz)
            for _ in 0..<200 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
            let ziel = min(4.0, max(0, e.duration - 2))
            e.seek(to: ziel)
            for _ in 0..<200 where e.isSeeking { try await Task.sleep(for: .milliseconds(20)) }
            // Bis der Ton nach dem Sprung angesetzt ist: frueher fest 300 ms, in der parallelen Suite zu kurz (dort stand
            // noch der Start vor dem Sprung, 3,0 bei Ziel 4,0). Gewartet wird, bis der Start nicht mehr vor dem Ziel liegt;
            // ein zu spaeter Ton (der Fehler, den der Test sucht) bleibt rot
            try await Task.sleep(for: .milliseconds(300))
            var d = await e.diagnostics()
            for _ in 0..<250 where (d.audioStart ?? -1) < ziel - 0.1 { try await Task.sleep(for: .milliseconds(20)); d = await e.diagnostics() }
            let start = try #require(d.audioStart, "Versatz \(versatz): kein Ton (\(Zeitmessung.lastText))")
            #expect(start <= ziel + 0.05 && start >= ziel - 0.1, "Versatz \(versatz): Ton ab \(start), Ziel \(ziel)")
            e.close()
        }
    }

    @Test("Wechsel setzt neu auf, gleicher Wert nicht", .enabled(if: Testdaten.vorhanden))
    @MainActor
    func wechsel() async throws {
        let e = PlaybackEngine()
        e.open(url: Testdaten.url("h264_aac.mkv"))
        for _ in 0..<200 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
        e.setAudioOffset(0.254)
        #expect(e.audioOffset == 0.25)
        e.setSubtitleOffset(-0.3)
        #expect(e.subtitleOffset == -0.3)
        try await Task.sleep(for: .milliseconds(800))
        let d = await e.diagnostics()
        #expect(d.audioOffset == 0.25 && d.subtitleOffset == -0.3)
        e.close()
    }
}
