import Foundation
import Testing
@testable import CineviaEngine

/// Offset measurement of the companion audio (task Engine 54, item 5) along the server's path: DTS 5.1 (ffmpeg `dca`) as
/// the original, decoded from it by ffmpeg and encoded as E-AC-3 640k into an MKA (encoder delay of 256 samples
/// as CodecDelay). Converted exactly, the measurement must yield 0 ms; with a 30 ms delay, 30 ms.
@Suite("Audio-video offset")
struct AudioVideoOffsetTests {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cinevia-offset-test")

    static func ffmpeg(_ args: [String]) -> Bool {
        guard let f = CompanionAudioTests.ffmpeg else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: f)
        p.arguments = ["-v", "error", "-y"] + args
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// (original with DTS, companion audio exact, companion audio 30 ms later)
    static let files: (URL, URL, URL)? = {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let o = folder.appendingPathComponent("original.mkv"), g = folder.appendingPathComponent("exact.mka")
        let s = folder.appendingPathComponent("late30.mka")
        if [o, g, s].allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) { return (o, g, s) }
        // music-like: sweep tone plus noise in bursts (unambiguous correlation peak), 12 s
        let audio = "aevalsrc=0.4*sin(2*PI*(180+50*t)*t)+0.2*random(1)*gt(sin(2*PI*1.3*t)\\,0.6):s=48000:d=12"
        guard ffmpeg(["-f", "lavfi", "-i", audio, "-ac", "6", "-c:a", "dca", "-strict", "-2", "-b:a", "1509k", o.path]),
              ffmpeg(["-i", o.path, "-c:a", "eac3", "-b:a", "640k", g.path]),
              ffmpeg(["-i", o.path, "-af", "adelay=30:all=1", "-c:a", "eac3", "-b:a", "640k", s.path]) else { return nil }
        return (o, g, s)
    }()

    func measure(_ original: URL, _ companionAudio: URL, fromPoint: Double) async throws -> AudioVideoOffsetMeasurement {
        let main = try await MatroskaDemuxer.open(try FileByteSource(url: original))
        let d = try await CompanionAudioDemuxer.open(main: main, tracks: [CompanionAudioTrack(url: companionAudio, track: 1, derivedFrom: 1)])
        let t = await d.tracks
        let b = try #require(t.first { $0.companionAudio }), o = try #require(t.first { $0.number == 1 })
        #expect(o.codecID == "A_DTS" && b.codecID == "A_EAC3")
        return try await AudioVideoOffset.measure(d, companionAudio: b, original: o, fromPoint: fromPoint)
    }

    @Test(.enabled(if: CompanionAudioTests.ffmpeg != nil)) func exactlyConvertedIsZero() async throws {
        let (o, g, _) = try #require(Self.files)
        for fromPoint in [0.0, 3.0, 6.5] {
            let m = try await measure(o, g, fromPoint: fromPoint)
            #expect(m.method == "companion_audio_versus_original", "\(m)")
            let v = try #require(m.offsetMs)
            #expect(abs(v) <= 1, "offset \(v) ms at \(fromPoint) s, fit quality \(m.fitQuality ?? -1)")
            #expect((m.fitQuality ?? 0) >= 0.5)
            #expect(m.inTarget == true)
        }
    }

    @Test(.enabled(if: CompanionAudioTests.ffmpeg != nil)) func shiftedBy30ms() async throws {
        let (o, _, s) = try #require(Self.files)
        let m = try await measure(o, s, fromPoint: 4)
        let v = try #require(m.offsetMs)
        #expect(abs(v - 30) <= 1, "offset \(v) ms, fit quality \(m.fitQuality ?? -1)")
        #expect(m.inTarget == false)
    }

    /// Correlation alone: white noise shifted by 123 samples
    @Test func correlationFindsLag() {
        var g = SystemRandomNumberGenerator()
        let n = 48000 * 3
        let o = (0..<n).map { _ in Float.random(in: -1...1, using: &g) }
        let b = [Float](repeating: 0, count: 123) + o.dropLast(123)
        let r = AudioVideoOffset.offset(companionAudio: b, original: o, rate: 48000)
        #expect(r.map { abs($0.lag - 123) < 0.5 } == true, "\(String(describing: r))")
    }
}
