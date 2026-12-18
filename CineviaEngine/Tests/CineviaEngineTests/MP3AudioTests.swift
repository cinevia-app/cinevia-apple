import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// MP3 audio (task Engine 37, item 3): header, splitting into frames, decoding via AudioToolbox, playback from
/// MP4, MOV and MKV. Header and splitting synthetic; the rest with files from scripts/test-files-mp4.sh.
@Suite("MP3 audio")
struct MP3AudioTests {
    /// MPEG-1 Layer III, 128 kbit/s, 48 kHz, stereo, without padding byte: 144 * 128000 / 48000 = 384 bytes
    static func frame(_ fill: Bool = false, mono: Bool = false) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 384 + (fill ? 1 : 0))
        b[0] = 0xFF; b[1] = 0xFB            // sync, MPEG-1, layer III, without CRC
        b[2] = 0x94 | (fill ? 0x02 : 0)    // bitrate 9 (128), rate 1 (48 kHz)
        b[3] = mono ? 0xC4 : 0x44
        return b
    }

    @Test func header() throws {
        let h = try #require(MPEGAudioHeader.parse(Self.frame(), at: 0))
        #expect(h == MPEGAudioHeader(version: 1, sampleRate: 48000, channels: 2, samplesPerFrame: 1152, frameSize: 384, bitrateKbps: 128))
        #expect(MPEGAudioHeader.parse(Self.frame(true), at: 0)?.frameSize == 385)
        #expect(MPEGAudioHeader.parse(Self.frame(mono: true), at: 0)?.channels == 1)
        // MPEG-2, 22.05 kHz, 48 kbit/s: 72 * 48000 / 22050 = 156 bytes, 576 per frame
        let m2 = try #require(MPEGAudioHeader.parse([0xFF, 0xF3, 0x60, 0xC4], at: 0))
        #expect(m2.version == 2 && m2.sampleRate == 22050 && m2.samplesPerFrame == 576 && m2.frameSize == 156 && m2.channels == 1)
        // layer II, free format, reserved version, no sync: no MP3 header
        #expect(MPEGAudioHeader.parse([0xFF, 0xFD, 0x94, 0x44], at: 0) == nil)
        #expect(MPEGAudioHeader.parse([0xFF, 0xFB, 0x04, 0x44], at: 0) == nil)
        #expect(MPEGAudioHeader.parse([0xFF, 0xEB, 0x94, 0x44], at: 0) == nil)
        #expect(MPEGAudioHeader.parse([0x0B, 0x77, 0x94, 0x44], at: 0) == nil)
        // the Data form searches for the first confirmed header (garbage in front)
        #expect(MPEGAudioHeader.parse(Data([1, 2, 3] + Self.frame() + Self.frame()))?.frameSize == 384)
    }

    @Test func parse() throws {
        let two = Self.frame() + Self.frame(true)
        #expect(MPEGAudioHeader.splitFrames(two) == [0..<384, 384..<769])
        #expect(MPEGAudioHeader.singleFrames([Data(two)]).map(\.count) == [384, 385])
        // a single frame stays the same data chunk; without a header the whole buffer
        #expect(MPEGAudioHeader.singleFrames([Data(Self.frame())]).map(\.count) == [384])
        #expect(MPEGAudioHeader.singleFrames([Data([1, 2, 3])]).map(\.count) == [3])
        // sample buffer: two frames in one packet become two packets with a duration of 2 * 1152 samples
        var t = MediaTrack()
        t.number = 2; t.kind = .audio; t.codecID = "A_MPEG/L3"; t.audio = AudioSettings()
        let f = try AudioFormatFactory.make(for: t, firstFrame: Data(two))
        #expect(f.codecName == "MP3" && f.sampleRate == 48000 && f.channels == 2)
        let sb = try SampleBufferFactory.audio(MediaPacket(track: 2, timestamp: 0, isKeyframe: true, isInvisible: false, isDiscardable: false,
                                                             frames: [Data(two)], offset: 0, fromBlockGroup: false), format: f)
        #expect(CMSampleBufferGetNumSamples(sb) == 2)
        #expect(abs(CMSampleBufferGetDuration(sb).seconds - 2 * 1152.0 / 48000) < 1e-6)
    }

    static var files: Bool { FileManager.default.fileExists(atPath: TestData.url("h264_mp3.mkv").path) }

    /// Decode all MP3 frames of a file via AudioToolbox (AVAudioConverter): duration, level, fundamental frequency
    static func decode(_ name: String) async throws -> (seconds: Double, rms: Float, hz: Double, format: AudioFormat) {
        let d = try await Demuxers.open(try FileByteSource(url: TestData.url(name)))
        let t = try #require(await d.tracks.first { $0.codecID == "A_MPEG/L3" })
        var frame: [Data] = []
        while let p = try await d.nextPacket() { if p.track == t.number { frame += p.frames } }
        let a = try AudioFormatFactory.make(for: t, firstFrame: frame.first)
        frame = MPEGAudioHeader.singleFrames(frame)
        let one = AVAudioFormat(cmAudioFormatDescription: a.formatDescription)
        let off = try #require(AVAudioFormat(standardFormatWithSampleRate: a.sampleRate, channels: AVAudioChannelCount(a.channels)))
        let k = try #require(AVAudioConverter(from: one, to: off))
        var i = 0
        var samples: [Float] = []
        while true {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: off, frameCapacity: 4608))
            var failure: NSError?
            let st = k.convert(to: buffer, error: &failure) { _, status in
                guard i < frame.count else { status.pointee = .endOfStream; return nil }
                let r = frame[i]; i += 1
                let c = AVAudioCompressedBuffer(format: one, packetCapacity: 1, maximumPacketSize: r.count)
                r.withUnsafeBytes { _ = memcpy(c.data, $0.baseAddress!, r.count) }
                c.packetDescriptions![0] = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(r.count))
                c.packetCount = 1
                c.byteLength = UInt32(r.count)
                status.pointee = .haveData
                return c
            }
            if let failure { throw failure }
            if buffer.frameLength > 0, let k0 = buffer.floatChannelData?[0] {
                samples += UnsafeBufferPointer(start: k0, count: Int(buffer.frameLength))
            }
            if st == .endOfStream || st == .error || (buffer.frameLength == 0 && i >= frame.count) { break }
        }
        // middle of the file (settling and end left out): level and zero crossings
        let middle = samples.count > 4 ? Array(samples[samples.count / 4..<samples.count * 3 / 4]) : samples
        let rms = middle.isEmpty ? 0 : sqrt(middle.reduce(0) { $0 + $1 * $1 } / Float(middle.count))
        var change = 0
        for j in 1..<max(middle.count, 1) where (middle[j - 1] < 0) != (middle[j] < 0) { change += 1 }
        let hz = Double(change) / 2 / (Double(middle.count) / a.sampleRate)
        return (Double(samples.count) / a.sampleRate, rms, hz, a)
    }

    @Test("Decoding via AudioToolbox: 440 Hz tone from MP4, MOV, MKV and MPEG-2 (22.05 kHz mono)", .enabled(if: Self.files))
    func decodeFromFiles() async throws {
        // the audio source (lavfi sine) is mono; libmp3lame then writes single-channel (ffprobe: channels=1)
        for (name, rate, channels) in [("h264_mp3_ac3.mp4", 48000.0, 1), ("h264_mp3.mov", 48000, 1), ("h264_mp3.mkv", 48000, 1),
                                      ("h264_mp3_22k_mono.mp4", 22050, 1)] {
            let e = try await Self.decode(name)
            print(String(format: "MP3 %@: %.2f s, RMS %.3f, %.0f Hz, %@ %.0f Hz %d ch, %d per frame", name, e.seconds, e.rms, e.hz,
                         e.format.codecName, e.format.sampleRate, e.format.channels, e.format.framesPerPacket))
            #expect(e.format.sampleRate == rate && e.format.channels == channels, "\(name)")
            #expect(e.seconds > 3.8 && e.seconds < 4.3, "\(name): \(e.seconds) s")
            #expect(e.rms > 0.05, "\(name): RMS \(e.rms) (silent?)")
            #expect(abs(e.hz - 440) < 10, "\(name): \(e.hz) Hz")
        }
    }

    @Test("Playback via the engine: MP3 audio from MP4, MOV and MKV plays", .enabled(if: Self.files))
    @MainActor
    func playback() async throws {
        Timing.observe()
        for name in ["h264_mp3_ac3.mp4", "h264_mp3.mov", "h264_mp3.mkv", "h264_mp3_22k_mono.mp4"] {
            let e = PlaybackEngine(audioOff: false)
            e.open(url: TestData.url(name))
            try await Task.sleep(for: .milliseconds(50))
            for _ in 0..<250 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
            #expect(e.state == .paused || e.state == .ready, "\(name): \(e.state)")
            e.play()
            try await Task.sleep(for: .milliseconds(1500))
            var d = await e.diagnostics()
            // clock above 0.5 s after 1.5 s; under load up to 6 s (during a parallel release build 0.42 after 1.5 s)
            let to = Timing.clock() + Timing.limit(0, underLoad: 4.5)
            while d.time <= 0.5, Timing.clock() < to { try await Task.sleep(for: .milliseconds(100)); d = await e.diagnostics() }
            print("MP3 playback \(name): \(d.audioFormat ?? "-"), audio \(d.audioEnqueued), clock \(d.time)")
            #expect(d.audioFormat?.hasPrefix("MP3") == true, "\(name): \(d.audioFormat ?? "-")")
            #expect(d.audioEnqueued > 20, "\(name): audio \(d.audioEnqueued)")
            #expect(d.feederFailure == nil, "\(name): \(d.feederFailure ?? "")")
            #expect(d.time > 0.5, "\(name): clock \(d.time)")
            e.close()
        }
    }
}
