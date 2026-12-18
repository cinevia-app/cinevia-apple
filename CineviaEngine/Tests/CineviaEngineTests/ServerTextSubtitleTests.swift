import Foundation
import Testing
@testable import CineviaEngine

/// Mock for `/subtitles/{track}` of a subtitle file: returns a text and counts the requests.
actor TextMock {
    let text: String
    var requests: [String] = []
    var failure: Int

    static let webvtt = URL(string: "https://server.test:8443/api/v2/files/dat-0001/subtitles/10001?format=webvtt")!

    init(_ text: String, failure: Int = 0) {
        self.text = text
        self.failure = failure
    }

    func fetch(_ url: URL) throws -> Data {
        requests.append(url.absoluteString)
        if failure > 0 {
            failure -= 1
            throw URLError(.badServerResponse)
        }
        return Data(text.utf8)
    }

    nonisolated var fetcher: ServerBitmapSubtitleTrack.Fetcher { { url in try await self.fetch(url) } }
}

@Suite("Subtitle files from the server (tracks from 10001)")
struct ServerTextSubtitleTests {
    static let vtt = """
    WEBVTT
    Kind: captions

    NOTE comment --- without arrow

    STYLE
    ::cue { color: yellow }

    1
    00:00:01.000 --> 00:00:02.500 line:90% align:center
    <v Anna>Hello <i>world</i></v>

    00:03.000 --> 00:05.000
    Second &amp; third
    line

    00:00:04.000 --> 00:00:04.500
    <c.yellow>above</c>

    00:00:06.000 --> 00:00:05.000
    backwards

    00:00:07.000 --> 00:00:08.000

    """

    @Test("WebVTT: header, NOTE, STYLE removed; settings, markup and entities; broken cues are dropped")
    func webvtt() {
        let c = TextSubtitleFile.cues(Self.vtt)
        #expect(c.count == 3)
        #expect(c[0] == TextFileCue(start: 1, end: 2.5, text: "Hello world"))
        #expect(c[1] == TextFileCue(start: 3, end: 5, text: "Second & third\nline"))
        #expect(c[2].text == "above")
    }

    @Test("SRT (path file, format=roh): numbers, comma, CRLF, BOM, font markup")
    func srt() {
        let s = "\u{FEFF}1\r\n00:00:12,000 --> 00:00:14,500\r\n<font color=\"#fff\">Wo sind die anderen?</font>\r\n\r\n"
            + "2\r\n01:00:20,250 --> 01:00:22,000\r\n{\\an8}Unten im Keller.\r\n"
        let c = TextSubtitleFile.cues(s)
        #expect(c == [TextFileCue(start: 12, end: 14.5, text: "Wo sind die anderen?"),
                      TextFileCue(start: 3620.25, end: 3622, text: "Unten im Keller.")])
    }

    @Test("Times: hh:mm:ss.mmm, mm:ss.mmm, nonsense")
    func times() {
        #expect(TextSubtitleFile.time("01:02:03.500") == 3723.5)
        #expect(TextSubtitleFile.time("02:03,25") == 123.25)
        #expect(TextSubtitleFile.time("3.5") == nil)
        #expect(TextSubtitleFile.time("a:b:c") == nil)
        #expect(TextSubtitleFile.time("01.5:02:03") == nil)
    }

    @Test("Track: fetched only on start(), once; text at time with overlap")
    func track() async throws {
        let a = TextMock(Self.vtt)
        let s = ServerTextSubtitleTrack(url: TextMock.webvtt, fetch: a.fetcher)
        #expect(s.statsSnapshot.state == "waiting" && s.statsSnapshot.format == "webvtt")
        try await Task.sleep(for: .milliseconds(20))
        #expect(await a.requests.isEmpty)
        s.start()
        s.start()
        for _ in 0..<100 where s.statsSnapshot.state != "ready" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(s.statsSnapshot.cues == 3)
        #expect(await a.requests.count == 1)
        #expect(s.text(at: 0.5) == nil)
        #expect(s.text(at: 1.0) == "Hello world")
        #expect(s.text(at: 2.5) == nil)
        #expect(s.text(at: 4.2) == "Second & third\nline\nabove")
        #expect(s.text(at: 4.9) == "Second & third\nline")
        #expect(s.text(at: 100) == nil)
        s.start()
        #expect(await a.requests.count == 1)
    }

    @Test("Track: after an error, again on the next start()")
    func errorThenNew() async throws {
        let a = TextMock("WEBVTT\n\n00:01.000 --> 00:02.000\nx\n", failure: 1)
        let s = ServerTextSubtitleTrack(url: TextMock.webvtt, fetch: a.fetcher)
        s.start()
        for _ in 0..<100 where !s.statsSnapshot.state.hasPrefix("error") { try await Task.sleep(for: .milliseconds(10)) }
        #expect(s.statsSnapshot.state.hasPrefix("error"))
        #expect(s.text(at: 1.5) == nil)
        s.start()
        for _ in 0..<100 where s.statsSnapshot.state != "ready" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(s.text(at: 1.5) == "x")
        #expect(await a.requests.count == 2)
    }

    @Test("Recognized track (recognize_subtitles, ….ocr.vtt): marked, otherwise like any subtitle file")
    @MainActor
    func detected() async throws {
        let a = TextMock("WEBVTT\n\n00:01.000 --> 00:02.000 line:10%\nRecognized text\n\n")
        let e = PlaybackEngine()
        let n = e.addServerTextSubtitles([
            .init(track: 10001, format: "webvtt", language: "ger", file: "Film (2001).de.ocr.vtt", url: TextMock.webvtt, recognized: true),
            .init(track: 10002, format: "srt", language: "ger", file: "Film (2001).de.srt", url: TextMock.webvtt),
        ], fetch: a.fetcher)
        #expect(n == [10001, 10002])
        let t = try #require(e.tracks.first { $0.number == 10001 })
        #expect(t.isServerFile && t.isRecognized && t.isPlayable && t.codec == "WEBVTT")
        #expect(t.detail == "File (WEBVTT, server) · recognized")
        let s = try #require(e.tracks.first { $0.number == 10002 })
        #expect(!s.isRecognized && s.detail == "File (SRT, server)")
        // The text comes the same way (WebVTT, settings like line: are dropped)
        #expect(TextSubtitleFile.cues("WEBVTT\n\n00:01.000 --> 00:02.000 line:10%\nRecognized text\n\n")
                == [TextFileCue(start: 1, end: 2, text: "Recognized text")])
    }

    @Test("Engine: file track with server number, text at time, offset, diagnostics", .enabled(if: TestData.present))
    @MainActor
    func engine() async throws {
        var vtt = "WEBVTT\n\n"
        for i in 0..<60 { vtt += String(format: "00:%02d.000 --> 00:%02d.900\nSekunde %d\n\n", i, i, i) }
        let a = TextMock(vtt)
        let e = PlaybackEngine()
        e.open(url: TestData.url("h264_aac.mkv"))
        for _ in 0..<200 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
        let before = e.tracks.count
        let n = e.addServerTextSubtitles([.init(track: 10001, format: "srt", language: "ger", sdh: true,
                                                file: "Film (2001).de.sdh.srt", url: TextMock.webvtt)], fetch: a.fetcher)
        #expect(n == [10001])
        #expect(e.tracks.count == before + 1)
        let t = try #require(e.tracks.last)
        #expect(t.isServerFile && !t.isServerImages && t.isSDH && t.isPlayable && t.codec == "SRT")
        #expect(t.name == "Film (2001).de.sdh.srt" && t.detail == "File (SRT, server) · SDH")
        // Server image track with number 1 avoids the file track (10000 + 1 is taken)
        let b = e.addServerSubtitles([.init(track: 1, format: "pgs", language: "eng", schedule: ImageMock.root)],
                                     fetch: { _ in Data() })
        #expect(b == [10002])
        try await Task.sleep(for: .milliseconds(50))
        #expect(await a.requests.isEmpty)
        e.selectSubtitleTrack(10001)
        e.seek(to: 2.3)
        for _ in 0..<200 where e.isSeeking { try await Task.sleep(for: .milliseconds(20)) }
        // Until the text matches the time (the clock may still catch up after the jump; in the parallel suite the text
        // was once still at the time before)
        for _ in 0..<250 where e.subtitleText != "Sekunde \(Int(e.currentTime.rounded(.down)))" { try await Task.sleep(for: .milliseconds(20)) }
        #expect(e.subtitleText == "Sekunde \(Int(e.currentTime.rounded(.down)))", "Time \(e.currentTime), \(Timing.loadText)")
        #expect(e.subtitleImage == nil)
        let d = await e.diagnostics()
        #expect(d.subtitleSource == "File from server")
        #expect(d.serverSubtitleFile?.state == "ready" && d.serverSubtitleFile?.cues == 60)
        // Offset +1 s: the text of the second before
        e.setSubtitleOffset(1)
        for _ in 0..<250 where e.subtitleText != "Sekunde \(Int((e.currentTime - 1).rounded(.down)))" { try await Task.sleep(for: .milliseconds(20)) }
        #expect(e.subtitleText == "Sekunde \(Int((e.currentTime - 1).rounded(.down)))", "Time \(e.currentTime), \(Timing.loadText)")
        e.selectSubtitleTrack(nil)
        #expect(e.subtitleText == nil)
        // Selecting again does not fetch again
        e.selectSubtitleTrack(10001)
        #expect(await a.requests.count == 1)
        e.close()
        for _ in 0..<100 where e.state != .idle { try await Task.sleep(for: .milliseconds(20)) }
        #expect(e.serverTextSubtitle(10001) == nil)
    }
}
