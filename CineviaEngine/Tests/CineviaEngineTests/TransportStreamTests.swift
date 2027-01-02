import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

@Suite("Annex B and SPS")
struct AnnexBTests {
    @Test func splitWithThreeAndFourByteStartCode() {
        let b: [UInt8] = [0, 0, 0, 1, 0x09, 0xF0, 0, 0, 1, 0x67, 0xAA, 0xBB, 0, 0, 0, 1, 0x65, 0x01, 0x02]
        let nals = AnnexB.split(b)
        #expect(nals.map { Array(b[$0]) } == [[0x09, 0xF0], [0x67, 0xAA, 0xBB], [0x65, 0x01, 0x02]])
    }

    @Test func lengthPrefixWithoutAUDAndKeyframe() throws {
        // AUD (9), SPS (7), IDR (5)
        let b: [UInt8] = [0, 0, 0, 1, 0x09, 0xF0, 0, 0, 1, 0x67, 0xAA, 0, 0, 1, 0x65, 0x01, 0x02]
        let (data, key) = AnnexB.toLengthPrefixed(b, codec: .avc)
        #expect(key)
        #expect([UInt8](data) == [0, 0, 0, 2, 0x67, 0xAA, 0, 0, 0, 3, 0x65, 0x01, 0x02])
        // Non-IDR slice (1) is not a keyframe
        let (_, key2) = AnnexB.toLengthPrefixed([0, 0, 1, 0x41, 0x9A], codec: .avc)
        #expect(!key2)
        // HEVC: IDR_W_RADL = 19 (Header 0x26 0x01), TRAIL_R = 1 (0x02 0x01)
        #expect(AnnexB.toLengthPrefixed([0, 0, 1, 0x26, 0x01, 0xAF], codec: .hevc).1)
        #expect(!AnnexB.toLengthPrefixed([0, 0, 1, 0x02, 0x01, 0xAF], codec: .hevc).1)
    }
}

@Suite("MPEG-TS", .enabled(if: TestData.present, "TestData/ missing: run scripts/test-files.sh"))
struct TransportStreamTests {
    func open(_ name: String) async throws -> TransportStreamDemuxer {
        try await TransportStreamDemuxer.open(try FileByteSource(url: TestData.url(name)))
    }

    @Test func packetSizeDetection() async throws {
        #expect(try await open("hevc10_hdr10_ac3_eac3.m2ts").packetSize == 192)
        #expect(try await open("h264_ac3_dvb.ts").packetSize == 188)
        let d = try await Demuxers.open(try FileByteSource(url: TestData.url("h264_ac3.m2ts")))
        #expect(d is TransportStreamDemuxer)
    }

    @Test func hevcHDR10Tracks() async throws {
        let d = try await open("hevc10_hdr10_ac3_eac3.m2ts")
        let t = await d.tracks
        #expect(t.map(\.codecID) == ["V_MPEGH/ISO/HEVC", "A_AC3", "A_EAC3"])
        #expect(t.map(\.language) == ["und", "deu", "fra"])
        #expect(t[0].video?.pixelWidth == 1920 && t[0].video?.pixelHeight == 1080)
        #expect(t[0].defaultDuration == 41_708_333) // 23.976 fps
        #expect(t[1].audio?.channels == 6 && t[2].audio?.channels == 2)
        let dur = try #require(await d.info.duration)
        #expect(abs(dur.seconds - 30.0) < 0.05)

        // hvcC from the parameter sets: CoreMedia accepts it, HDR from the SEI
        let f = try VideoFormatFactory.make(for: t[0])
        #expect(f.codecType == kCMVideoCodecType_HEVC)
        #expect(f.isHDR)
        #expect(f.configuration?.bitDepthLuma == 10)
        let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        #expect(dims.width == 1920 && dims.height == 1080)
        #expect(f.extensions[kCMFormatDescriptionExtension_ContentLightLevelInfo as String] as? Data == Data([0x03, 0xE8, 0x01, 0x90]))
    }

    @Test func h264DimensionsLikeCoreMedia() async throws {
        let d = try await open("h264_ac3.m2ts")
        let v = try #require(await d.tracks.first)
        #expect(v.video?.pixelWidth == 1280 && v.video?.pixelHeight == 720)
        #expect(v.defaultDuration == 40_000_000)
        let config = try DecoderConfiguration.parseAVCC(try #require(v.codecPrivate))
        let sps = try #require(config.nalUnits.first { $0.type == 7 }).data
        let pps = try #require(config.nalUnits.first { $0.type == 8 }).data
        var desc: CMFormatDescription?
        let st = sps.withUnsafeBytes { s in
            pps.withUnsafeBytes { p in
                var ptrs = [s.bindMemory(to: UInt8.self).baseAddress!, p.bindMemory(to: UInt8.self).baseAddress!]
                var sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2,
                                                                           parameterSetPointers: &ptrs, parameterSetSizes: &sizes,
                                                                           nalUnitHeaderLength: 4, formatDescriptionOut: &desc)
            }
        }
        #expect(st == noErr)
        let dims = CMVideoFormatDescriptionGetDimensions(try #require(desc))
        #expect(Int(dims.width) == v.video?.pixelWidth && Int(dims.height) == v.video?.pixelHeight)
    }

    @Test func allPacketsAndSeeks() async throws {
        let d = try await open("hevc10_hdr10_ac3_eac3.m2ts")
        var packets: [UInt64: Int] = [:], frame: [UInt64: Int] = [:], keyframes = 0
        var lastAudio: Nanoseconds = -1
        while let p = try await d.nextPacket() {
            packets[p.track, default: 0] += 1
            frame[p.track, default: 0] += p.frames.count
            if p.track == 4113, p.isKeyframe { keyframes += 1 }
            if p.track == 4352 { #expect(p.timestamp > lastAudio); lastAudio = p.timestamp }
        }
        #expect(packets[4113] == 720)
        #expect(keyframes == 15)
        #expect(frame[4352] == 938 && frame[4353] == 938) // 30 s × 31.25 sync frames/s

        let landed = try await d.seek(to: .from(seconds: 17.5), track: 4113)
        #expect(landed <= .from(seconds: 17.5) && landed > .from(seconds: 10))
        var first: MediaPacket?
        while let p = try await d.nextPacket() { if p.track == 4113 { first = p; break } }
        #expect(first?.isKeyframe == true)
    }

    @Test func dvbAudioAndSyncFrames() async throws {
        let d = try await open("h264_ac3_dvb.ts")
        #expect(await d.tracks.map(\.codecID) == ["V_MPEG4/ISO/AVC", "A_AC3"])
        var frame = 0, bytes = 0
        while let p = try await d.nextPacket() {
            guard p.track == 257 else { continue }
            for f in p.frames {
                let h = try #require(AC3Header.parse(f))
                #expect(h.frameSize == f.count)
                frame += 1
                bytes += f.count
            }
        }
        // Compared with the stream itself, read without the demuxer: nothing lost, nothing twice. How many frames ffmpeg
        // writes depends on its version (938 or 939: priming of the AAC source at the start, padding at the end)
        let stream = try Self.payload("h264_ac3_dvb.ts", pid: 257)
        #expect(bytes == stream.data.count, "all bytes of the audio PES in sync frames")
        #expect(frame == Self.syncFrames(stream.data), "every sync frame once")
        #expect((937...940).contains(frame), "30 s at 31.25 sync frames/s, up to two more: \(frame)")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: TestData.url("h264_lpcm.m2ts").path)))
    func blurayLPCM() async throws {
        let d = try await open("h264_lpcm.m2ts")
        let t = await d.tracks
        #expect(t.map(\.codecID) == ["V_MPEG4/ISO/AVC", "A_PCM/INT/BIG", "A_PCM/INT/BIG"])
        #expect(t[1].audio?.bitDepth == 16 && t[2].audio?.bitDepth == 24)
        #expect(t[1].audio?.channels == 2 && t[1].audio?.samplingFrequency == 48000)
        let f16 = try AudioFormatFactory.make(for: t[1]), f24 = try AudioFormatFactory.make(for: t[2])
        #expect(f16.bytesPerFrame == 4 && f24.bytesPerFrame == 6) // packed, without 4-byte header
        var bytes: [UInt64: Int] = [:]
        while let p = try await d.nextPacket() { bytes[p.track, default: 0] += p.byteCount }
        // Exactly the audio of the stream (read without the demuxer) minus the 4-byte LPCM header of each PES. ffmpeg fills
        // whole PES of 5 ms, one more or fewer depending on the version: 10 s up to 25 ms
        for (track, frameBytes) in [(UInt64(4352), 4), (4353, 6)] {
            let stream = try Self.payload("h264_lpcm.m2ts", pid: Int(track))
            #expect(bytes[track] == stream.data.count - 4 * stream.pes, "track \(track): the PES header is stripped, nothing else")
            #expect((bytes[track] ?? 0) % frameBytes == 0)
            let seconds = Double(bytes[track] ?? 0) / Double(48_000 * frameBytes)
            #expect(abs(seconds - 10) <= 0.025, "track \(track): \(seconds) s")
        }
    }

    /// Payload of a PID, read independently of the demuxer: PES headers stripped, `pes` = how many there were
    static func payload(_ name: String, pid: Int) throws -> (data: [UInt8], pes: Int) {
        let b = [UInt8](try Data(contentsOf: TestData.url(name)))
        // Blu-ray: 4 bytes of arrival time in front of each packet
        let (size, sync) = name.hasSuffix(".m2ts") ? (192, 4) : (188, 0)
        var data: [UInt8] = [], pes = 0
        for start in stride(from: sync, to: b.count - 187, by: size) {
            try #require(b[start] == 0x47, "sync byte at \(start)")
            guard Int(b[start + 1] & 0x1F) << 8 | Int(b[start + 2]) == pid, b[start + 3] & 0x10 != 0 else { continue }
            var i = start + 4
            if b[start + 3] & 0x20 != 0 { i += 1 + Int(b[i]) }
            if b[start + 1] & 0x40 != 0 { pes += 1; i += 9 + Int(b[i + 8]) }
            data += b[i..<(start + 188)]
        }
        return (data, pes)
    }

    /// AC-3 sync frames that follow each other without a gap (frame size table of A/52 for 48 kHz)
    static func syncFrames(_ b: [UInt8]) -> Int {
        let words = [64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 640, 768, 896, 1024, 1152, 1280]
        var i = 0, n = 0
        while i + 5 <= b.count, b[i] == 0x0B, b[i + 1] == 0x77, b[i + 4] >> 6 == 0, Int(b[i + 4] & 0x3F) / 2 < words.count {
            i += words[Int(b[i + 4] & 0x3F) / 2] * 2
            n += 1
        }
        return i == b.count ? n : -1
    }
}
