import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// DVD-Fassungen vom Umwandler (werkzeuge/testdateien.sh 4b/4c): anamorphes Seitenverhaeltnis und kaputte
/// Abschnittsfugen im AC-3 (Befund dat-995 "Running Man", Owner am iPad, 9.11.2026).
@Suite("Umgewandelte DVD", .enabled(if: Testdaten.vorhanden && FileManager.default.fileExists(atPath: Testdaten.url("dvd_kaputte_fuge.mkv").path),
                                   "Testdaten/ ohne dvd_*.mkv: werkzeuge/testdateien.sh ausfuehren"))
struct UmgewandeltTests {
    private func format(_ name: String) async throws -> VideoFormat {
        let d = try await MatroskaDemuxer.open(try FileByteSource(url: Testdaten.url(name)))
        let v = try #require(await d.tracks.first { $0.kind == .video })
        return try VideoFormatFactory.make(for: v)
    }

    @Test("Seitenverhaeltnis aus Matroska DisplayUnit 3 und aus der VUI")
    func seitenverhaeltnis() async throws {
        let breit = try await format("dvd_umgewandelt_169.mkv")
        #expect(breit.pixelAspect?.h == 64 && breit.pixelAspect?.v == 45)
        #expect(breit.displayAspectText == "16:9")
        let schmal = try await format("dvd_umgewandelt_43.mkv")
        #expect(schmal.pixelAspect?.h == 16 && schmal.pixelAspect?.v == 15)
        #expect(schmal.displayAspectText == "4:3")
        // Container quadratisch (ohne Display-Angabe), SAR 64:45 nur in der VUI des avcC
        let vui = try await format("dvd_nur_vui_169.mkv")
        #expect(vui.pixelAspect?.h == 64 && vui.pixelAspect?.v == 45)
        #expect(vui.displayAspectText == "16:9")
        #expect(VideoFormat.aspectText(width: 720, height: 576) == "5:4")
        #expect(VideoFormat.aspectText(width: 1920, height: 800) == "2.39:1")
        #expect(VideoFormat.aspectText(width: 2000, height: 800) == "2.50:1")
    }

    @Test("Kaputte Fuge: abgeschnittener Rahmen und Rest ohne Sync werden erkannt")
    func fugeErkannt() async throws {
        let d = try await MatroskaDemuxer.open(try FileByteSource(url: Testdaten.url("dvd_kaputte_fuge.mkv")))
        let ton = try #require(await d.tracks.first { $0.kind == .audio }).number
        _ = try await d.seek(to: .from(seconds: 19), track: 1)
        var kaputt: [Double] = [], heil = 0
        while let p = try await d.nextPacket(), p.timestamp.seconds < 21 {
            guard p.track == ton else { continue }
            if p.frames.allSatisfy(AC3Header.isComplete) { heil += 1 } else { kaputt.append(p.timestamp.seconds) }
        }
        #expect(kaputt.count == 2, "kaputt bei \(kaputt)")
        #expect(kaputt.allSatisfy { abs($0 - 20) < 0.05 })
        #expect(heil > 50)
    }

    @Test("Wiedergabe ueber die kaputte Fuge: Takt laeuft weiter, Rahmen verworfen, kein Neustart")
    @MainActor
    func wiedergabeUeberFuge() async throws {
        Zeitmessung.beobachten()
        let e = PlaybackEngine()
        e.open(url: Testdaten.url("dvd_kaputte_fuge.mkv"))
        for _ in 0..<200 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
        e.volume = 0
        e.seek(to: 18.5)
        for _ in 0..<200 where e.isSeeking { try await Task.sleep(for: .milliseconds(20)) }
        e.play()
        // Ueber die Fuge bei 20 s: 3,5 s Wiedergabe; ausgelastet bis 10 s (der Start kommt dort spaeter in Gang), es
        // zaehlt, dass der Takt ueber 21 s laeuft
        let bis = Zeitmessung.uhr() + Zeitmessung.grenze(3.5, unterLast: 10)
        var d = await e.diagnostics()
        while d.time <= 21, Zeitmessung.uhr() < bis { try await Task.sleep(for: .milliseconds(100)); d = await e.diagnostics() }
        #expect(d.time > 21, "Takt bei \(d.time), Neustarts \(d.restartReasons), \(Zeitmessung.lastText)")
        #expect(d.audioBroken == 2)
        #expect(d.haenger == 0)
        #expect(d.restartReasons.allSatisfy { !$0.contains("Ton-Ausgabe") }, "\(d.restartReasons)")
        #expect(d.displayedAspect == "16:9" && d.pixelAspect == "64:45")
        e.close()
    }
}
