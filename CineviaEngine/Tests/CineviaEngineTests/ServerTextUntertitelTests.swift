import Foundation
import Testing
@testable import CineviaEngine

/// Attrappe fuer `/untertitel/{spur}` einer Untertiteldatei: liefert einen Text und zaehlt die Anfragen.
actor TextAttrappe {
    let text: String
    var anfragen: [String] = []
    var fehler: Int

    static let webvtt = URL(string: "https://server.test:8443/api/v1/dateien/dat-0001/untertitel/10001?format=webvtt")!

    init(_ text: String, fehler: Int = 0) {
        self.text = text
        self.fehler = fehler
    }

    func hole(_ url: URL) throws -> Data {
        anfragen.append(url.absoluteString)
        if fehler > 0 {
            fehler -= 1
            throw URLError(.badServerResponse)
        }
        return Data(text.utf8)
    }

    nonisolated var holer: ServerBildSpur.Holer { { url in try await self.hole(url) } }
}

@Suite("Untertiteldateien vom Server (Spuren ab 10001)")
struct ServerTextUntertitelTests {
    static let vtt = """
    WEBVTT
    Kind: captions

    NOTE Kommentar --- ohne Pfeil

    STYLE
    ::cue { color: yellow }

    1
    00:00:01.000 --> 00:00:02.500 line:90% align:center
    <v Anna>Hallo <i>Welt</i></v>

    00:03.000 --> 00:05.000
    Zweite &amp; dritte
    Zeile

    00:00:04.000 --> 00:00:04.500
    <c.gelb>darüber</c>

    00:00:06.000 --> 00:00:05.000
    rückwärts

    00:00:07.000 --> 00:00:08.000

    """

    @Test("WebVTT: Kopf, NOTE, STYLE weg; Einstellungen, Auszeichnung und Entitaeten; kaputte Cues fallen weg")
    func webvtt() {
        let c = TextUntertitelDatei.cues(Self.vtt)
        #expect(c.count == 3)
        #expect(c[0] == TextDateiCue(start: 1, ende: 2.5, text: "Hallo Welt"))
        #expect(c[1] == TextDateiCue(start: 3, ende: 5, text: "Zweite & dritte\nZeile"))
        #expect(c[2].text == "darüber")
    }

    @Test("SRT (Weg datei, format=roh): Nummern, Komma, CRLF, BOM, Schrift-Auszeichnung")
    func srt() {
        let s = "\u{FEFF}1\r\n00:00:12,000 --> 00:00:14,500\r\n<font color=\"#fff\">Wo sind die anderen?</font>\r\n\r\n"
            + "2\r\n01:00:20,250 --> 01:00:22,000\r\n{\\an8}Unten im Keller.\r\n"
        let c = TextUntertitelDatei.cues(s)
        #expect(c == [TextDateiCue(start: 12, ende: 14.5, text: "Wo sind die anderen?"),
                      TextDateiCue(start: 3620.25, ende: 3622, text: "Unten im Keller.")])
    }

    @Test("Zeiten: hh:mm:ss.mmm, mm:ss.mmm, Unsinn")
    func zeiten() {
        #expect(TextUntertitelDatei.zeit("01:02:03.500") == 3723.5)
        #expect(TextUntertitelDatei.zeit("02:03,25") == 123.25)
        #expect(TextUntertitelDatei.zeit("3.5") == nil)
        #expect(TextUntertitelDatei.zeit("a:b:c") == nil)
        #expect(TextUntertitelDatei.zeit("01.5:02:03") == nil)
    }

    @Test("Spur: erst bei starten() geholt, einmal; Text zur Zeit mit Ueberlappung")
    func spur() async throws {
        let a = TextAttrappe(Self.vtt)
        let s = ServerTextSpur(url: TextAttrappe.webvtt, holen: a.holer)
        #expect(s.statistik.zustand == "wartet" && s.statistik.format == "webvtt")
        try await Task.sleep(for: .milliseconds(20))
        #expect(await a.anfragen.isEmpty)
        s.starten()
        s.starten()
        for _ in 0..<100 where s.statistik.zustand != "bereit" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(s.statistik.cues == 3)
        #expect(await a.anfragen.count == 1)
        #expect(s.text(at: 0.5) == nil)
        #expect(s.text(at: 1.0) == "Hallo Welt")
        #expect(s.text(at: 2.5) == nil)
        #expect(s.text(at: 4.2) == "Zweite & dritte\nZeile\ndarüber")
        #expect(s.text(at: 4.9) == "Zweite & dritte\nZeile")
        #expect(s.text(at: 100) == nil)
        s.starten()
        #expect(await a.anfragen.count == 1)
    }

    @Test("Spur: nach einem Fehler beim naechsten starten() erneut")
    func fehlerDannNeu() async throws {
        let a = TextAttrappe("WEBVTT\n\n00:01.000 --> 00:02.000\nx\n", fehler: 1)
        let s = ServerTextSpur(url: TextAttrappe.webvtt, holen: a.holer)
        s.starten()
        for _ in 0..<100 where !s.statistik.zustand.hasPrefix("fehler") { try await Task.sleep(for: .milliseconds(10)) }
        #expect(s.statistik.zustand.hasPrefix("fehler"))
        #expect(s.text(at: 1.5) == nil)
        s.starten()
        for _ in 0..<100 where s.statistik.zustand != "bereit" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(s.text(at: 1.5) == "x")
        #expect(await a.anfragen.count == 2)
    }

    @Test("Erkannte Spur (untertitel_erkennen, ….ocr.vtt): gekennzeichnet, sonst wie jede Untertiteldatei")
    @MainActor
    func erkannt() async throws {
        let a = TextAttrappe("WEBVTT\n\n00:01.000 --> 00:02.000 line:10%\nErkannter Text\n\n")
        let e = PlaybackEngine()
        let n = e.addServerTextSubtitles([
            .init(spur: 10001, format: "webvtt", language: "ger", datei: "Film (2001).de.ocr.vtt", url: TextAttrappe.webvtt, recognized: true),
            .init(spur: 10002, format: "srt", language: "ger", datei: "Film (2001).de.srt", url: TextAttrappe.webvtt),
        ], fetch: a.holer)
        #expect(n == [10001, 10002])
        let t = try #require(e.tracks.first { $0.number == 10001 })
        #expect(t.isServerFile && t.isRecognized && t.isPlayable && t.codec == "WEBVTT")
        #expect(t.detail == "Datei (WEBVTT, Server) · erkannt")
        let s = try #require(e.tracks.first { $0.number == 10002 })
        #expect(!s.isRecognized && s.detail == "Datei (SRT, Server)")
        // Der Text kommt auf demselben Weg (WebVTT, Einstellungen wie line: fallen weg)
        #expect(TextUntertitelDatei.cues("WEBVTT\n\n00:01.000 --> 00:02.000 line:10%\nErkannter Text\n\n")
                == [TextDateiCue(start: 1, ende: 2, text: "Erkannter Text")])
    }

    @Test("Engine: Dateispur mit Server-Nummer, Text zur Zeit, Versatz, Diagnose", .enabled(if: Testdaten.vorhanden))
    @MainActor
    func engine() async throws {
        var vtt = "WEBVTT\n\n"
        for i in 0..<60 { vtt += String(format: "00:%02d.000 --> 00:%02d.900\nSekunde %d\n\n", i, i, i) }
        let a = TextAttrappe(vtt)
        let e = PlaybackEngine()
        e.open(url: Testdaten.url("h264_aac.mkv"))
        for _ in 0..<200 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
        let vorher = e.tracks.count
        let n = e.addServerTextSubtitles([.init(spur: 10001, format: "srt", language: "ger", sdh: true,
                                                datei: "Film (2001).de.sdh.srt", url: TextAttrappe.webvtt)], fetch: a.holer)
        #expect(n == [10001])
        #expect(e.tracks.count == vorher + 1)
        let t = try #require(e.tracks.last)
        #expect(t.isServerFile && !t.isServerImages && t.isSDH && t.isPlayable && t.codec == "SRT")
        #expect(t.name == "Film (2001).de.sdh.srt" && t.detail == "Datei (SRT, Server) · SDH")
        // Server-Bildspur mit Nummer 1 weicht der Dateispur aus (10000 + 1 ist belegt)
        let b = e.addServerSubtitles([.init(spur: 1, format: "pgs", language: "eng", zeitplan: BildAttrappe.wurzel)],
                                     fetch: { _ in Data() })
        #expect(b == [10002])
        try await Task.sleep(for: .milliseconds(50))
        #expect(await a.anfragen.isEmpty)
        e.selectSubtitleTrack(10001)
        e.seek(to: 2.3)
        for _ in 0..<200 where e.isSeeking { try await Task.sleep(for: .milliseconds(20)) }
        // Bis der Text zur Zeit passt (der Takt kann nach dem Sprung noch nachziehen; in der parallelen Suite stand der Text
        // einmal noch auf der Zeit davor)
        for _ in 0..<250 where e.subtitleText != "Sekunde \(Int(e.currentTime.rounded(.down)))" { try await Task.sleep(for: .milliseconds(20)) }
        #expect(e.subtitleText == "Sekunde \(Int(e.currentTime.rounded(.down)))", "Zeit \(e.currentTime), \(Zeitmessung.lastText)")
        #expect(e.subtitleImage == nil)
        let d = await e.diagnostics()
        #expect(d.subtitleSource == "Datei vom Server")
        #expect(d.serverSubtitleFile?.zustand == "bereit" && d.serverSubtitleFile?.cues == 60)
        // Versatz +1 s: der Text der Sekunde davor
        e.setSubtitleOffset(1)
        for _ in 0..<250 where e.subtitleText != "Sekunde \(Int((e.currentTime - 1).rounded(.down)))" { try await Task.sleep(for: .milliseconds(20)) }
        #expect(e.subtitleText == "Sekunde \(Int((e.currentTime - 1).rounded(.down)))", "Zeit \(e.currentTime), \(Zeitmessung.lastText)")
        e.selectSubtitleTrack(nil)
        #expect(e.subtitleText == nil)
        // Neu waehlen holt nicht noch einmal
        e.selectSubtitleTrack(10001)
        #expect(await a.anfragen.count == 1)
        e.close()
        for _ in 0..<100 where e.state != .idle { try await Task.sleep(for: .milliseconds(20)) }
        #expect(e.serverTextSubtitle(10001) == nil)
    }
}
