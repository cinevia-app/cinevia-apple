import AVFoundation
import Foundation
import Testing
@testable import CineviaEngine

@Suite("Feeder")
struct FeederTests {
    /// Fixed list of packets
    actor Packets: MediaDemuxer {
        let info = MediaInfo()
        let tracks: [MediaTrack]
        let chapters: [Chapter] = []
        var ioStatistics: (reads: Int, bytes: Int64) { (0, 0) }
        private var list: ArraySlice<MediaPacket>
        init(tracks: [MediaTrack], _ list: [MediaPacket]) { self.tracks = tracks; self.list = list[...] }
        func nextPacket() async throws -> MediaPacket? { list.popFirst() }
        func seek(to time: Nanoseconds, track: UInt64?) async throws -> Nanoseconds { 0 }
    }

    static let video: MediaTrack = {
        var t = MediaTrack(); t.number = 1; t.kind = .video; t.codecID = "V_MPEG2"; t.defaultDuration = 40_000_000
        var v = VideoSettings(); v.pixelWidth = 720; v.pixelHeight = 576
        t.video = v
        return t
    }()

    static func packet(_ track: UInt64, _ time: Nanoseconds, _ data: Data, _ duration: Nanoseconds) -> MediaPacket {
        MediaPacket(track: track, timestamp: time, decodeTimestamp: nil, duration: duration, isKeyframe: true, isInvisible: false,
                    isDiscardable: false, frames: [data], offset: 0, fromBlockGroup: false)
    }

    /// Core frame of 2048 bytes: 48 kHz, 5.1, 512 samples (header as in DTSTests::syntheticHeader)
    static let dts: Data = {
        var w = BitWriter()
        w.put(0x7FFE_8001, 32); w.put(1, 1); w.put(31, 5); w.put(0, 1); w.put(15, 7); w.put(2047, 14)
        w.put(9, 6); w.put(13, 4); w.put(24, 5); w.put(0, 1); w.put(0, 4); w.put(0, 3); w.put(0, 1); w.put(0, 1)
        w.put(2, 2); w.put(1, 1); w.put(0, 1); w.put(7, 4); w.put(0, 2); w.put(0, 3); w.put(0, 2); w.put(0, 4)
        return Data(w.bytes + [UInt8](repeating: 0, count: 2048 - w.bytes.count))
    }()

    @MainActor
    func run(_ audio: MediaTrack, _ packets: [MediaPacket]) async throws -> Feeder.Snapshot {
        let layer = AVSampleBufferDisplayLayer()
        let f = Feeder(.init(demuxer: Packets(tracks: [Self.video, audio], packets), videoTrack: Self.video, videoFormat: try VideoFormatFactory.make(for: Self.video),
                             audioTrack: audio, formats: AudioFormatCache(), videoRenderer: layer.sampleBufferRenderer,
                             audioRenderer: AVSampleBufferAudioRenderer(), start: 0))
        f.start()
        for _ in 0..<500 where !f.snapshot.endOfStream { try await Task.sleep(for: .milliseconds(10)) }
        let s = f.snapshot
        await f.stop()
        return s
    }

    @Test("TON-014: a first DTS packet without a readable core is dropped, the film plays on")
    func firstDTSPacketWithoutCoreIsSkipped() async throws {
        var audio = MediaTrack(); audio.number = 2; audio.kind = .audio; audio.codecID = "A_DTS"
        audio.audio = AudioSettings(samplingFrequency: 48000, channels: 6)
        var list: [MediaPacket] = []
        for n in 0..<20 {
            list.append(Self.packet(1, Nanoseconds(n) * 40_000_000, Data([0, 0, 1, 0, 0, 0x0F, 0xFF, 0xF8, 0, 0, 1, 1, 0x11]), 40_000_000))
            list.append(Self.packet(2, Nanoseconds(n) * 10_666_667, n == 0 ? Data(repeating: 0x5A, count: 512) : Self.dts, 10_666_667))
        }
        let s = try await run(audio, list)
        #expect(s.failure == nil)
        #expect(s.audioBroken == 1)
        #expect(s.lastVideoPTS == 19 * 40_000_000, "pictures only up to \(s.lastVideoPTS.seconds) s")
        #expect(s.audioDecoder != nil, "the sound does not begin with the next packet")
    }

    @Test("A packet without any bytes is passed over, not handed to CoreMedia")
    func emptyPacketsAreSkipped() async throws {
        var audio = MediaTrack(); audio.number = 2; audio.kind = .audio; audio.codecID = "A_PCM/INT/BIG"
        audio.audio = AudioSettings(samplingFrequency: 48000, channels: 2, bitDepth: 16)
        let picture = Data([0, 0, 1, 0, 0, 0x0F, 0xFF, 0xF8])
        var laced = Self.packet(2, 20_000_000, Data(repeating: 1, count: 400), 1_000_000)
        laced.frames.insert(Data(), at: 0)
        let s = try await run(audio, [Self.packet(1, 0, picture, 40_000_000), Self.packet(1, 40_000_000, Data(), 40_000_000), Self.packet(2, 0, Data(), 1_000_000),
                                      laced, Self.packet(1, 80_000_000, picture, 40_000_000)])
        #expect(s.failure == nil && s.lastVideoPTS == 80_000_000 && s.lastAudioEnd == 21_000_000)
    }
}
