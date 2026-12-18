import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// MP4/M4V/MOV reader (task Engine 36, item 2). Files from scripts/test-files-mp4.sh; skipped without them.
enum MP4TestData {
    static var present: Bool { FileManager.default.fileExists(atPath: TestData.url("h264_aac_frag_sidx.mp4").path) }
    static func openFile(_ name: String) async throws -> MP4Demuxer {
        try await MP4Demuxer.open(try FileByteSource(url: TestData.url(name)))
    }

    /// All packets of a file
    static func packets(_ d: MP4Demuxer) async throws -> [MediaPacket] {
        var r: [MediaPacket] = []
        while let p = try await d.nextPacket() { r.append(p) }
        return r
    }
}

@Suite("MP4 reader with test files", .enabled(if: MP4TestData.present, "Test data missing: scripts/test-files-mp4.sh"))
struct MP4DemuxerTests {
    @Test("Header: H.264 + AAC German + tx3g, chapters, duration, frame rate")
    func header() async throws {
        let d = try await MP4TestData.openFile("h264_aac.mp4")
        let t = await d.tracks
        #expect(t.map(\.codecID) == ["V_MPEG4/ISO/AVC", "A_AAC", "S_TEXT/UTF8"])
        #expect(t.map(\.kind) == [.video, .audio, .subtitle])
        #expect(t[1].language == "deu" && t[2].language == "deu")
        let v = try #require(t[0].video)
        #expect(v.pixelWidth == 1280 && v.pixelHeight == 720)
        #expect(abs((t[0].frameRate ?? 0) - 23.976) < 0.01)
        #expect(t[0].codecPrivate?.first == 1, "avcC")
        #expect((t[1].codecPrivate?.count ?? 0) >= 2, "AudioSpecificConfig from esds")
        #expect(t[1].audio?.samplingFrequency == 48000)
        #expect(await d.chapters.map(\.title) == ["Start", "Finish"])
        let duration = try #require(await d.info.duration)
        #expect(abs(duration.seconds - 10) < 0.1)
        #expect(await d.marker == "isom")
        #expect(await d.isFragmented == false)
        #expect(await Demuxers.reader(d) == "MP4/MOV (ISO-BMFF, isom)")
    }

    @Test("Packets: file order, times from 0, B-frames with decode time, subtitles as text")
    func packets() async throws {
        let d = try await MP4TestData.openFile("h264_aac.mp4")
        let p = try await MP4TestData.packets(d)
        let video = p.filter { $0.track == 1 }, audio = p.filter { $0.track == 2 }, ut = p.filter { $0.track == 3 }
        #expect(video.count == 240)
        #expect(video.first?.isKeyframe == true)
        // Edit list: first frame at 0 (not at the B-frame offset)
        let minPTS = video.map(\.timestamp).min() ?? -1
        #expect(abs(minPTS) < 1_000_000, "first frame at \(minPTS) ns")
        #expect(video.allSatisfy { ($0.decodeTimestamp ?? .max) <= $0.timestamp + 1_000 }, "DTS <= PTS")
        #expect(video.contains { $0.decodeTimestamp != $0.timestamp }, "B-frames: presentation after decoding")
        #expect(zip(video, video.dropFirst()).allSatisfy { ($0.decodeTimestamp ?? 0) < ($1.decodeTimestamp ?? 0) })
        #expect(video.filter(\.isKeyframe).count == 5, "keyframe every 48 frames")
        // Audio: ascending, ~10 s, AAC frames 1024 samples
        #expect(zip(audio, audio.dropFirst()).allSatisfy { $0.timestamp < $1.timestamp })
        #expect(abs((audio.last?.timestamp ?? 0).seconds - 9.98) < 0.1)
        #expect(abs((audio.first?.duration ?? 0).seconds - 1024.0 / 48000) < 0.0001)
        // Subtitles as UTF-8 text without length field, empty gaps omitted
        #expect(ut.map { String(decoding: $0.frames[0], as: UTF8.self) } == ["First subtitle", "Second subtitle"])
        #expect(abs((ut.first?.timestamp ?? 0).seconds - 1) < 0.01 && abs((ut.first?.duration ?? 0).seconds - 2) < 0.01)
        // File order
        #expect(zip(p, p.dropFirst()).allSatisfy { $0.offset <= $1.offset })
        let io = await d.ioStatistics
        #expect(io.bytes < 2 * 3_300_000, "read at most twice: \(io.bytes)")
    }

    @Test("moov at the end, MOV, M4V, fragmented (mfra) and fragmented (sidx) deliver the same frames and audio",
          arguments: ["h264_aac_moov_at_end.mp4", "h264_aac.mov", "h264_aac.m4v", "h264_aac_frag.mp4", "h264_aac_frag_sidx.mp4"])
    func variants(_ name: String) async throws {
        let reference = try await MP4TestData.packets(try await MP4TestData.openFile("h264_aac.mp4"))
        let d = try await MP4TestData.openFile(name)
        let p = try await MP4TestData.packets(d)
        // Relative to the first packet of the track: when fragmenting, ffmpeg (empty_moov) writes no edit list, there the
        // frames start at the B-frame offset (0.083 s) according to ffprobe too, and the audio without priming subtraction
        func times(_ l: [MediaPacket], _ track: UInt64) -> [Int64] {
            let x = l.filter { $0.track == track }
            let first = x.map(\.timestamp).min() ?? 0
            return x.map { ($0.timestamp - first + 500_000) / 1_000_000 }
        }
        #expect(times(p, 1) == times(reference, 1), "\(name): frames")
        // Audio from the second packet: when fragmenting, ffmpeg puts a gap after the first (ffprobe: 0, 0.083, ...)
        #expect(times(Array(p.filter { $0.track == 2 }.dropFirst()), 2) == times(Array(reference.filter { $0.track == 2 }.dropFirst()), 2),
                "\(name): audio")
        #expect(p.filter { $0.track == 1 }.map(\.byteCount) == reference.filter { $0.track == 1 }.map(\.byteCount))
        #expect(p.filter { $0.track == 1 && $0.isKeyframe }.count == 5, "\(name): keyframes")
        let frag = name.contains("frag")
        #expect(await d.isFragmented == frag)
        if frag {
            let n = await d.fragmentList.count
            #expect(n >= 5, "\(name): fragments known \(n)")
            #expect(await Demuxers.reader(d).contains("fragmented"))
        }
        if name.hasSuffix(".mov") { #expect(await d.marker == "qt  ") }
    }

    @Test("Seeking: last keyframe before, audio from there; also fragmented",
          arguments: ["h264_aac.mp4", "h264_aac_moov_at_end.mp4", "h264_aac_frag.mp4", "h264_aac_frag_sidx.mp4"])
    func scrubTo(_ name: String) async throws {
        // Keyframes of the file (every 48 frames; fragmented without edit list 0.083 s later)
        let all = try await MP4TestData.packets(try await MP4TestData.openFile(name))
        let key = all.filter { $0.track == 1 && $0.isKeyframe }.map(\.timestamp.seconds).sorted()
        #expect(key.count == 5)
        let d = try await MP4TestData.openFile(name)
        for target in [5.0, 0.5, 8.5, key[1], 3.0, 0.0] {
            let expected = key.last { $0 <= target + 0.000_001 } ?? key[0]
            let t = try await d.seek(to: Nanoseconds.from(seconds: target), track: nil)
            #expect(abs(t.seconds - expected) < 0.002, "\(name): \(target) -> \(t.seconds), expected \(expected)")
            var firstShownFrame: MediaPacket?, firstAudioPacket: MediaPacket?
            for _ in 0..<400 {
                guard let p = try await d.nextPacket() else { break }
                if p.track == 1, firstShownFrame == nil { firstShownFrame = p }
                if p.track == 2, firstAudioPacket == nil { firstAudioPacket = p }
                if firstShownFrame != nil, firstAudioPacket != nil { break }
            }
            #expect(firstShownFrame?.isKeyframe == true && abs((firstShownFrame?.timestamp ?? 0).seconds - expected) < 0.002,
                    "\(name) \(target): first frame \((firstShownFrame?.timestamp ?? 0).seconds)")
            let audio = (firstAudioPacket?.timestamp ?? 0).seconds
            #expect(audio > expected - 0.05 && audio < expected + 0.05, "\(name) \(target): audio from \(audio)")
        }
        // Back to the start and read everything
        _ = try await d.seek(to: 0, track: nil)
        let p = try await MP4TestData.packets(d)
        #expect(p.filter { $0.track == 1 }.count == 240, "\(name)")
    }

    @Test("HEVC 10 bit (hvc1) + AC-3 5.1 + E-AC-3: formats for renderer and audio")
    func hevcAC3() async throws {
        let d = try await MP4TestData.openFile("hevc_ac3_eac3.mp4")
        let t = await d.tracks
        #expect(t.map(\.codecID) == ["V_MPEGH/ISO/HEVC", "A_AC3", "A_EAC3"])
        let f = try VideoFormatFactory.make(for: t[0])
        #expect(f.codecType == kCMVideoCodecType_HEVC)
        #expect(f.configuration?.bitDepthLuma == 10)
        let p = try await MP4TestData.packets(d)
        let ac3 = try #require(p.first { $0.track == 2 })
        let eac3 = try #require(p.first { $0.track == 3 })
        let a = try AudioFormatFactory.make(for: t[1], firstFrame: ac3.frames[0], ac3DecodeOurselves: false)
        #expect(a.channels == 6 && a.sampleRate == 48000 && a.codecName == "AC-3")
        let e = try AudioFormatFactory.make(for: t[2], firstFrame: eac3.frames[0], ac3DecodeOurselves: false)
        #expect(e.channels == 2 && e.codecName == "E-AC-3")
        #expect(p.filter { $0.track == 1 }.count == 144)
    }

    @Test("Audio like tit-1170: MP3 (track 1) and AC-3 (track 2) playable; the engine picks the first, i.e. MP3", .enabled(if: FileManager.default.fileExists(atPath: TestData.url("h264_mp3_ac3.mp4").path)))
    func mp3AndAC3() async throws {
        let d = try await MP4TestData.openFile("h264_mp3_ac3.mp4")
        let t = await d.tracks
        #expect(t.map(\.codecID) == ["V_MPEG4/ISO/AVC", "A_MPEG/L3", "A_AC3"])
        #expect(AudioTrackChoice.isPlayable(t[1]) && AudioTrackChoice.note(t[1]) == nil)
        #expect(AudioTrackChoice.isPlayable(t[2]))
        let w = AudioTrackChoice.choose(t, preferredLanguages: ["de-DE"])
        #expect(w.track == t[1].number)
        let w2 = AudioTrackChoice.choose(t, preferredLanguages: ["en-US"])
        #expect(w2.track == t[1].number && w2.reason == "System language en")
        let p = try await MP4TestData.packets(d)
        let mp3 = try #require(p.first { $0.track == t[1].number })
        let a = try AudioFormatFactory.make(for: t[1], firstFrame: mp3.frames[0])
        #expect(a.codecName == "MP3" && a.sampleRate == 48000 && a.channels == 1 && a.framesPerPacket == 1152, "\(a.codecName) \(a.sampleRate) \(a.channels)")
    }

    @Test("2160p60 H.264 like Big Buck Bunny (tit-1170): header and format")
    func fourK60() async throws {
        let d = try await MP4TestData.openFile("h264_2160p60.mp4")
        let t = await d.tracks
        let v = try #require(t.first?.video)
        #expect(v.pixelWidth == 3840 && v.pixelHeight == 2160)
        #expect(abs((t[0].frameRate ?? 0) - 60) < 0.01)
        let f = try VideoFormatFactory.make(for: t[0])
        #expect(f.codecType == kCMVideoCodecType_H264)
        #expect(f.dimensions.width == 3840 && f.dimensions.height == 2160)
        let a = try AudioFormatFactory.make(for: t[1])
        #expect(a.codecName == "AAC" && a.sampleRate == 48000)
    }

    @Test("Detecting and opening via Demuxers like MKV")
    func detect() async throws {
        for name in ["h264_aac.mp4", "h264_aac_moov_at_end.mp4", "h264_aac.mov", "h264_aac.m4v", "h264_aac_frag.mp4", "hevc_ac3_eac3.mp4"] {
            let q = try FileByteSource(url: TestData.url(name))
            let header = try await q.read(at: 0, count: 1024)
            #expect(Demuxers.sniff([UInt8](header)) == .isoBMFF, "\(name)")
            #expect(try await Demuxers.open(q) is MP4Demuxer, "\(name)")
        }
        #expect(Demuxers.sniff([UInt8](try await FileByteSource(url: TestData.url("h264_aac.mkv")).read(at: 0, count: 1024))) == .matroska)
    }

    @Test("Playback through the engine: video and audio run, diagnostics name the reader", .enabled(if: TestData.present))
    @MainActor
    func playback() async throws {
        for name in ["h264_aac.mp4", "h264_aac_frag.mp4"] {
            let e = PlaybackEngine(audioOff: false)
            e.open(url: TestData.url(name))
            try await Task.sleep(for: .milliseconds(50))
            for _ in 0..<250 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
            #expect(e.state == .paused || e.state == .ready, "\(name): \(e.state)")
            e.play()
            // "Clock running" over a 1 s window after it has started. Previously fixed "above 0.5 after 1.5 s": under load
            // it was at 0.28 there without buffering (check run 52, evidence2-engine-3, load 32): the rate comes via the
            // clock queue, with audio the clock only runs from the first IO cycle. The startup is not the point.
            try await Task.sleep(for: .milliseconds(500))
            var d = await e.diagnostics()
            let untilStartup = Date().addingTimeInterval(10)
            while d.time <= 0.05, Date() < untilStartup { try await Task.sleep(for: .milliseconds(50)); d = await e.diagnostics() }
            let t1 = d.time, stalls1 = d.stalls
            try await Task.sleep(for: .milliseconds(1000))
            d = await e.diagnostics()
            // Buffering stops the clock (buffer not sufficient): then up to 10 s more, until it is 0.5 s further
            let to = Date().addingTimeInterval(d.stalls > stalls1 ? 10 : 0)
            while d.time - t1 <= 0.5, Date() < to { try await Task.sleep(for: .milliseconds(100)); d = await e.diagnostics() }
            print("MP4 \(name): clock from \(t1) to \(d.time) s, buffered \(d.stalls)x, \(Timing.loadText)")
            #expect(d.reader?.hasPrefix("MP4/MOV") == true, "\(name): \(d.reader ?? "-")")
            #expect(d.videoEnqueued > 20, "\(name): frames \(d.videoEnqueued)")
            #expect(d.audioEnqueued > 20, "\(name): audio \(d.audioEnqueued)")
            #expect(d.feederFailure == nil, "\(name): \(d.feederFailure ?? "")")
            #expect(t1 > 0.05 && d.time - t1 > 0.5, "\(name): clock from \(t1) to \(d.time), buffered \(d.stalls)x")
            #expect(e.chapters.map(\.title) == (name == "h264_aac.mp4" ? ["Start", "Finish"] : ["Start", "Finish"]))
            e.close()
        }
    }
}

/// Finding Apple TV 17: after switching to another title the diagnostics showed the geometry of the previous one until
/// the first new frame ("gezeigt 720x576" at tit-1170). `open` with a different source clears the shown frame, the same
/// source keeps it. (Without a window the renderer shows no frame in the test; the simulator checks the effect, see
/// docs/offen.md 1p.)
@Suite("Title change clears the shown frame")
struct TitleChangeShownTests {
    @Test func rule() {
        #expect(!PlaybackEngine.removeFrameOnOpen(last: nil, new: "a.mkv"), "first source: nothing to clear")
        #expect(!PlaybackEngine.removeFrameOnOpen(last: "a.mkv", new: "a.mkv"), "same source")
        #expect(PlaybackEngine.removeFrameOnOpen(last: "a.mkv", new: "b.mp4"), "different source")
        #expect(PlaybackEngine.removeFrameOnOpen(last: "https://s/api/v2/files/dat-1/content",
                                                         new: "https://s/api/v2/files/dat-2/content"))
    }
}

/// Without test files: boxes, text, language, edit list, fragment
@Suite("MP4 reader synthetic")
struct MP4SyntheticTests {
    static func box(_ type: String, _ content: [UInt8]) -> [UInt8] {
        let n = UInt32(content.count + 8)
        return [UInt8(n >> 24), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] + Array(type.utf8) + content
    }
    static func u32(_ x: UInt32) -> [UInt8] { [UInt8(x >> 24), UInt8(x >> 16 & 0xFF), UInt8(x >> 8 & 0xFF), UInt8(x & 0xFF)] }

    @Test func detect() {
        #expect(MP4Boxes.detect(Self.box("ftyp", Array("isom".utf8) + [0, 0, 2, 0])))
        #expect(MP4Boxes.detect(Self.box("free", [0, 0]) + Self.box("moov", [])))
        #expect(!MP4Boxes.detect([0x1A, 0x45, 0xDF, 0xA3, 0, 0, 0, 0]))
        #expect(!MP4Boxes.detect(Array(repeating: 0x47, count: 188 * 3)))
        #expect(!MP4Boxes.detect(Self.box("abcd", [1, 2, 3])))
    }

    @Test func textSamples() {
        #expect(MP4Demuxer.text(Data([0, 5] + Array("Hello".utf8))) == "Hello")
        // Style boxes after the text stay out
        #expect(MP4Demuxer.text(Data([0, 3] + Array("Yes".utf8) + Self.box("styl", [0, 0]))) == "Yes")
        #expect(MP4Demuxer.text(Data([0, 0])) == nil, "empty sample: gap")
        #expect(MP4Demuxer.text(Data([0, 6, 0xFE, 0xFF, 0, 0x48, 0, 0x69])) == "Hi", "UTF-16 with BOM")
        #expect(MP4Demuxer.text(Data([0, 9])) == nil, "length past the end")
    }

    @Test func languageAndTime() {
        // "deu" packed: d=4, e=5, u=21
        #expect(MP4Tracks.language(4 << 10 | 5 << 5 | 21) == "deu")
        #expect(MP4Tracks.language(0x7FFF) == "und")
        #expect(MP4Tracks.language(0) == "eng")
        #expect(MP4Tracks.ns(48000, 48000) == 1_000_000_000)
        #expect(MP4Tracks.ns(1001, 24000) == 41_708_333)
        #expect(MP4Tracks.ns(Int64(1) << 62, 1) > 0, "no overflow")
    }

    @Test func editList() {
        // Version 0: empty lead-in 500, then media time 1024
        let e = [0, 0, 0, 0] + Self.u32(2) + Self.u32(500) + Self.u32(0xFFFF_FFFF) + Self.u32(0x0001_0000)
            + Self.u32(9000) + Self.u32(1024) + Self.u32(0x0001_0000)
        let r = MP4Tracks.elst(e[...])
        #expect(r.start == 1024 && r.leadIn == 500)
    }

    @Test("Fragment: tfhd defaults, tfdt, trun with data offset, sizes and flags")
    func fragment() throws {
        var track = MP4TrackInfo(id: 1, track: MediaTrack(), timeScale: 90000)
        track.track.kind = .video
        track.trexDuration = 3750
        // tfhd: flags 0x020000 (base = moof) | 0x10 (default size) | 0x20 (default flags: not sync)
        let tfhd = Self.box("tfhd", [0, 0x02, 0x00, 0x30] + Self.u32(1) + Self.u32(100) + Self.u32(0x0001_0000))
        let tfdt = Self.box("tfdt", [1, 0, 0, 0] + Self.u32(0) + Self.u32(180_000))
        // trun: data_offset (0x01) | first_sample_flags (0x04) | sizes (0x200); 3 samples
        let trun = Self.box("trun", [0, 0, 0x02, 0x05] + Self.u32(3) + Self.u32(200) + Self.u32(0x0200_0000)
            + Self.u32(1000) + Self.u32(10) + Self.u32(20))
        let moof = Self.box("traf", tfhd + tfdt + trun)
        let f = try MP4Tracks.fragment(moof[...], moofStart: 5000, tracks: [1: track], lastDTSByTrack: [:])
        let p = try #require(f[1])
        #expect(p.map(\.offset) == [5200, 6200, 6210])
        #expect(p.map(\.size) == [1000, 10, 20])
        #expect(p.map(\.dts) == [180_000, 183_750, 187_500])
        #expect(p.map(\.sync) == [true, false, false])
    }

    @Test("Sample table: stsc with varying samples per chunk, ctts, stss")
    func sampleTable() throws {
        let stsz = Self.box("stsz", [0, 0, 0, 0] + Self.u32(0) + Self.u32(5) + [10, 20, 30, 40, 50].flatMap { Self.u32($0) })
        let stco = Self.box("stco", [0, 0, 0, 0] + Self.u32(2) + Self.u32(1000) + Self.u32(5000))
        let stsc = Self.box("stsc", [0, 0, 0, 0] + Self.u32(2) + Self.u32(1) + Self.u32(3) + Self.u32(1) + Self.u32(2) + Self.u32(2) + Self.u32(1))
        let stts = Self.box("stts", [0, 0, 0, 0] + Self.u32(1) + Self.u32(5) + Self.u32(100))
        let ctts = Self.box("ctts", [0, 0, 0, 0] + Self.u32(2) + Self.u32(1) + Self.u32(200) + Self.u32(4) + Self.u32(100))
        let stss = Self.box("stss", [0, 0, 0, 0] + Self.u32(1) + Self.u32(1))
        let p = try MP4Tracks.sampleTable((stsz + stco + stsc + stts + ctts + stss)[...])
        #expect(p.map(\.offset) == [1000, 1010, 1030, 5000, 5040])
        #expect(p.map(\.dts) == [0, 100, 200, 300, 400])
        #expect(p.map(\.cto) == [200, 100, 100, 100, 100])
        #expect(p.map(\.sync) == [true, false, false, false, false])
    }
}
