import Foundation
import Testing
@testable import CineviaEngine

/// Versatzmessung des Begleittons (Auftrag Engine 54, Punkt 5) mit dem Weg des Servers: DTS 5.1 (ffmpeg `dca`) als
/// Original, daraus von ffmpeg dekodiert und als E-AC-3 640k in eine MKA gerechnet (Encoder-Verzoegerung 256 Abtastwerte
/// als CodecDelay). Genau umgerechnet muss die Messung 0 ms ergeben, mit 30 ms Verzoegerung 30 ms.
@Suite("Ton-Bild-Versatz")
struct TonBildVersatzTests {
    static let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("filmhort-versatz-test")

    static func ffmpeg(_ args: [String]) -> Bool {
        guard let f = BegleittonTests.ffmpeg else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: f)
        p.arguments = ["-v", "error", "-y"] + args
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// (Original mit DTS, Begleitton genau, Begleitton 30 ms spaeter)
    static let dateien: (URL, URL, URL)? = {
        try? FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        let o = ordner.appendingPathComponent("original.mkv"), g = ordner.appendingPathComponent("genau.mka")
        let s = ordner.appendingPathComponent("spaet30.mka")
        if [o, g, s].allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) { return (o, g, s) }
        // Musik-aehnlich: Gleitton plus Rauschen in Stoessen (eindeutige Korrelationsspitze), 12 s
        let ton = "aevalsrc=0.4*sin(2*PI*(180+50*t)*t)+0.2*random(1)*gt(sin(2*PI*1.3*t)\\,0.6):s=48000:d=12"
        guard ffmpeg(["-f", "lavfi", "-i", ton, "-ac", "6", "-c:a", "dca", "-strict", "-2", "-b:a", "1509k", o.path]),
              ffmpeg(["-i", o.path, "-c:a", "eac3", "-b:a", "640k", g.path]),
              ffmpeg(["-i", o.path, "-af", "adelay=30:all=1", "-c:a", "eac3", "-b:a", "640k", s.path]) else { return nil }
        return (o, g, s)
    }()

    func messe(_ original: URL, _ begleitton: URL, ab: Double) async throws -> TonBildVersatzMessung {
        let haupt = try await MatroskaDemuxer.open(try FileByteSource(url: original))
        let d = try await BegleittonDemuxer.open(haupt: haupt, spuren: [BegleittonSpur(url: begleitton, spur: 1, abgeleitetVon: 1)])
        let t = await d.tracks
        let b = try #require(t.first { $0.begleitton }), o = try #require(t.first { $0.number == 1 })
        #expect(o.codecID == "A_DTS" && b.codecID == "A_EAC3")
        return try await TonBildVersatz.messen(d, begleitton: b, original: o, ab: ab)
    }

    @Test(.enabled(if: BegleittonTests.ffmpeg != nil)) func genauUmgerechnetIstNull() async throws {
        let (o, g, _) = try #require(Self.dateien)
        for ab in [0.0, 3.0, 6.5] {
            let m = try await messe(o, g, ab: ab)
            #expect(m.methode == "begleitton_gegen_original", "\(m)")
            let v = try #require(m.versatzMs)
            #expect(abs(v) <= 1, "Versatz \(v) ms an \(ab) s, Guete \(m.guete ?? -1)")
            #expect((m.guete ?? 0) >= 0.5)
            #expect(m.imZiel == true)
        }
    }

    @Test(.enabled(if: BegleittonTests.ffmpeg != nil)) func verschobenUm30ms() async throws {
        let (o, _, s) = try #require(Self.dateien)
        let m = try await messe(o, s, ab: 4)
        let v = try #require(m.versatzMs)
        #expect(abs(v - 30) <= 1, "Versatz \(v) ms, Guete \(m.guete ?? -1)")
        #expect(m.imZiel == false)
    }

    /// Korrelation allein: weisses Rauschen, um 123 Abtastwerte verschoben
    @Test func korrelationFindetLag() {
        var g = SystemRandomNumberGenerator()
        let n = 48000 * 3
        let o = (0..<n).map { _ in Float.random(in: -1...1, using: &g) }
        let b = [Float](repeating: 0, count: 123) + o.dropLast(123)
        let r = TonBildVersatz.versatz(begleitton: b, original: o, rate: 48000)
        #expect(r.map { abs($0.lag - 123) < 0.5 } == true, "\(String(describing: r))")
    }
}
