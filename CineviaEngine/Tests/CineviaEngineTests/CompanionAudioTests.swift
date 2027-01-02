import Foundation
import Testing
@testable import CineviaEngine

/// Companion audio (task Engine 54): video from the disc image, audio from an audio file (MKA, E-AC-3 with encoder
/// delay). ffmpeg generates the audio file on the first run into a folder under /tmp (skipped without ffmpeg).
@Suite("Companion audio")
struct CompanionAudioTests {
    /// Video as from a playlist with two clips: time 0 to 10 s continuous (the engine places the PlayItems one after
    /// another), keyframe every second, clip change at 6 s. Plus a DTS track that is never read.
    actor Frame: MediaDemuxer {
        let info: MediaInfo
        let tracks: [MediaTrack]
        let chapters: [Chapter] = []
        var ioStatistics: (reads: Int, bytes: Int64) { (0, 0) }
        private var next: Nanoseconds = 0
        static let frameDuration: Nanoseconds = 40_000_000
        static let duration: Nanoseconds = 10_000_000_000
        let duration: Nanoseconds

        init(duration: Nanoseconds = Frame.duration) {
            self.duration = duration
            var v = MediaTrack(); v.number = 4113; v.kind = .video; v.codecID = "V_TEST"; v.defaultDuration = Self.frameDuration
            var d = MediaTrack(); d.number = 4352; d.kind = .audio; d.codecID = "A_DTS"; d.language = "ger"; d.name = "Deutsch"
            d.audio = AudioSettings(samplingFrequency: 48000, channels: 6)
            tracks = [v, d]
            var i = MediaInfo(); i.duration = duration
            info = i
        }

        func nextPacket() async throws -> MediaPacket? {
            guard next < duration else { return nil }
            let t = next
            next += Self.frameDuration
            return MediaPacket(track: 4113, timestamp: t, decodeTimestamp: t, duration: Self.frameDuration,
                               isKeyframe: t % 1_000_000_000 == 0, isInvisible: false, isDiscardable: false,
                               frames: [Data([0, 0, 0, 1])], offset: 0, fromBlockGroup: false)
        }

        func seek(to time: Nanoseconds, track: UInt64?) async throws -> Nanoseconds {
            next = time / 1_000_000_000 * 1_000_000_000
            return next
        }
    }

    /// One region of the file is not readable (audio source fails in the middle of the movie; header and cues at the end stay readable)
    struct Cancelling: ByteSource {
        let inner: any ByteSource
        let broken: Range<Int64>
        var description: String { "cancelling" }
        var isRemote: Bool { false }
        func length() async throws -> Int64? { try await inner.length() }
        func read(at offset: Int64, count: Int) async throws -> Data {
            if broken.overlaps(offset..<(offset + Int64(count))) { throw URLError(.networkConnectionLost) }
            return try await inner.read(at: offset, count: count)
        }
    }

    /// First in PATH (so the CI can put its pinned version in front, scripts/ci-ffmpeg.sh), then at the usual places
    static let ffmpeg = ((ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
                         + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]).map { $0 + "/ffmpeg" }.first {
        FileManager.default.isExecutableFile(atPath: $0)
    }

    /// Audio file like the server's: E-AC-3 5.1 640 kbit/s, 10 s, clip change at 6 s (different audio), two languages.
    /// ffmpeg writes CodecDelay 5.333 ms (256 samples) and shifts the block times by the same amount.
    static let audioFile: URL? = generate("disc_image.p800.eac3.mka", seconds: 10, languages: 2)
    /// 60 s, one language: about 4.8 MB, several reader blocks (failure in the middle of the movie)
    static let longAudioFile: URL? = generate("long.eac3.mka", seconds: 60, languages: 1)

    static func generate(_ name: String, seconds: Int, languages: Int) -> URL? {
        guard let ffmpeg else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cinevia-companion_audio-test")
        let target = folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: target.path) { return target }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        // Sweep tone over 10 s (unambiguous cross-correlation), from 6 s double frequency like a new clip
        let audio = "aevalsrc=sin(2*PI*(220+40*t)*t)*if(lt(t\\,6)\\,0.5\\,0.3):s=48000:d=\(seconds)"
        var args = ["-v", "error", "-y"]
        for _ in 0..<languages { args += ["-f", "lavfi", "-i", audio] }
        for i in 0..<languages { args += ["-map", "\(i):a"] }
        args += ["-ac", "6", "-c:a", "eac3", "-b:a", "640k", "-metadata:s:a:0", "language=ger"]
        if languages > 1 { args += ["-metadata:s:a:1", "language=eng"] }
        p.arguments = args + [target.path]
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? target : nil
    }

    func openItem(_ url: URL, broken: Range<Int64>? = nil, duration: Nanoseconds = Frame.duration) async throws -> CompanionAudioDemuxer {
        let tracks = [CompanionAudioTrack(url: url, track: 1, fileID: "dat-9", language: "ger", derivedFrom: 4352),
                      CompanionAudioTrack(url: url, track: 2, fileID: "dat-9", language: "eng")]
        return try await CompanionAudioDemuxer.open(main: Frame(duration: duration), tracks: tracks, source: { u in
            let f = try FileByteSource(url: u)
            if let k = broken { return Cancelling(inner: f, broken: k) }
            return f
        })
    }

    /// Server numbers from 20001 (k-th audio track of the audio file) like Matroska numbers
    @Test(.enabled(if: ffmpeg != nil)) func serverTrackNumbers() async throws {
        let url = try #require(Self.audioFile)
        let d = try await CompanionAudioDemuxer.open(main: Frame(), tracks: [CompanionAudioTrack(url: url, track: 20002, language: "eng")])
        let t = try #require(await d.tracks.first { $0.companionAudio })
        #expect(t.number == CompanionAudioNumber.number(source: 0, track: 20002) && t.language == "eng")
        await d.selectAudio(t.number)
        _ = try await d.seek(to: 0, track: 4113)
        var audio = 0
        while let p = try await d.nextPacket() { if p.track == t.number { audio += 1 } }
        #expect(audio > 300)
    }

    /// Tracks: disc image plus audio file with its own numbers; language, source track and name arrive
    @Test(.enabled(if: ffmpeg != nil)) func tracksOfAudioFile() async throws {
        let d = try await openItem(try #require(Self.audioFile))
        let t = await d.tracks
        #expect(t.count == 4)
        let ger = try #require(t.first { $0.number == CompanionAudioNumber.number(source: 0, track: 1) })
        #expect(ger.companionAudio && ger.derivedFrom == 4352 && ger.codecID == "A_EAC3" && ger.language == "ger")
        #expect(ger.name == "Deutsch" && ger.codecDelay == 0 && !ger.isDefault)
        #expect(AudioTrackChoice.choose(t, preferredLanguages: ["de"]).track == ger.number)
    }

    /// Without selected companion audio the demuxer only reads the disc image
    @Test(.enabled(if: ffmpeg != nil)) func noSelectionVideoOnly() async throws {
        let d = try await openItem(try #require(Self.audioFile))
        await d.selectAudio(4352)
        _ = try await d.seek(to: 0, track: 4113)
        var n = 0
        while let p = try await d.nextPacket() { #expect(p.track == 4113); n += 1 }
        #expect(n == 250)
    }

    /// Shared clock: audio and video interleaved by time, encoder delay subtracted (first sample at -5.333 ms, then
    /// the audible audio runs from 0), audio without gaps across the clip change up to the end
    @Test(.enabled(if: ffmpeg != nil)) func sharedClockWithEncoderDelay() async throws {
        let d = try await openItem(try #require(Self.audioFile))
        let ger = CompanionAudioNumber.number(source: 0, track: 1)
        await d.selectAudio(ger)
        _ = try await d.seek(to: 0, track: 4113)
        var audio: [MediaPacket] = [], image = 0
        var lastFrameTime: Nanoseconds = -1
        while let p = try await d.nextPacket() {
            if p.track == ger {
                // never delivered after a later frame
                #expect(p.timestamp + Nanoseconds(32_000_000) >= lastFrameTime)
                audio.append(p)
            } else {
                #expect(p.track == 4113)
                lastFrameTime = p.timestamp
                image += 1
            }
        }
        #expect(image == 250)
        let first = try #require(audio.first)
        #expect(abs(first.timestamp - (-5_333_333)) <= 1_000_000, "first audio packet \(first.timestamp) ns")
        // 1536 samples per frame = 32 ms, without gaps (also at the clip change at 6 s)
        for (a, b) in zip(audio, audio.dropFirst()) { #expect(abs(b.timestamp - a.timestamp - 32_000_000) <= 1_000_000) }
        let end = try #require(audio.last).timestamp + 32_000_000
        #expect(abs(end - Frame.duration) <= 40_000_000, "Audio ends at \(end) ns")
        #expect(await d.outage == nil)
    }

    /// Seeking across the clip change (forward and back) and language change: the audio never starts after the video
    @Test(.enabled(if: ffmpeg != nil)) func seekAcrossClipBoundaries() async throws {
        let d = try await openItem(try #require(Self.audioFile))
        for (target, track) in [(7.3, 1), (2.5, 1), (6.0, 2), (9.2, 2), (0.0, 1)] as [(Double, UInt64)] {
            let n = CompanionAudioNumber.number(source: 0, track: track)
            await d.selectAudio(n)
            let landed = try await d.seek(to: Nanoseconds.from(seconds: target), track: 4113)
            #expect(landed == Nanoseconds.from(seconds: floor(target)))
            var firstShownFrame: Nanoseconds?, firstAudioTime: Nanoseconds?, audio = 0
            for _ in 0..<200 {
                guard let p = try await d.nextPacket() else { break }
                if p.track == n { firstAudioTime = firstAudioTime ?? p.timestamp; audio += 1 } else { firstShownFrame = firstShownFrame ?? p.timestamp }
            }
            let b = try #require(firstShownFrame), a = try #require(firstAudioTime)
            #expect(b == landed)
            #expect(a <= b, "Audio from \(a), video from \(b) (target \(target))")
            #expect(audio > 10)
        }
    }

    /// Audio source breaks off: failure reported (once), the video keeps running to the end
    @Test(.enabled(if: ffmpeg != nil)) func failureOfAudioSource() async throws {
        let url = try #require(Self.longAudioFile)
        // Block 2 (2-3 MiB, about 26-39 s) not readable; the video lasts 60 s
        let d = try await openItem(url, broken: (2 << 20)..<(3 << 20), duration: 60_000_000_000)
        let reported = Counter()
        await d.reportOnFailure { _, _ in reported.plus() }
        let ger = CompanionAudioNumber.number(source: 0, track: 1)
        await d.selectAudio(ger)
        _ = try await d.seek(to: 0, track: 4113)
        var image = 0
        var audioUntil: Nanoseconds = 0
        while let p = try await d.nextPacket() { if p.track == 4113 { image += 1 } else { audioUntil = p.timestamp } }
        #expect(image == 1500)
        #expect(audioUntil > 20_000_000_000 && audioUntil < 40_000_000_000, "Audio until \(audioUntil)")
        let a = try #require(await d.outage)
        #expect(a.reason.hasPrefix("Audio source"))
        #expect(reported.value == 1)
    }

    final class Counter: @unchecked Sendable {
        private let l = NSLock()
        private var n = 0
        func plus() { l.withLock { n += 1 } }
        var value: Int { l.withLock { n } }
    }
}

/// Audio file whose server does not respond: opening ends after the deadline, even if the source ignores cancellation
struct CompanionAudioDeadlineTests {
    struct HangingSource: ByteSource {
        var description: String { "hangs" }
        func length() async throws -> Int64? { nil }
        func read(at offset: Int64, count: Int) async throws -> Data {
            // deliberately ignores cancellation
            await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
            return Data()
        }
    }

    @Test func deadlineOnOpen() async throws {
        let beginning = Date()
        await #expect(throws: CompanionAudioDemuxer.DeadlineExpired.self) {
            _ = try await CompanionAudioDemuxer.withDeadline(0.5) { try await Demuxers.open(HangingSource()) }
        }
        // Ends despite the hanging source (under full load of the test runs sometimes a few seconds later)
        #expect(Date().timeIntervalSince(beginning) < 30)
        #expect(try await CompanionAudioDemuxer.withDeadline(1) { 42 } == 42)
    }
}
