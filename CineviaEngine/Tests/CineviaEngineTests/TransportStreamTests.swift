import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

@Suite("Annex B und SPS")
struct AnnexBTests {
    @Test func zerlegenMitDreiUndVierByteStartcode() {
        let b: [UInt8] = [0, 0, 0, 1, 0x09, 0xF0, 0, 0, 1, 0x67, 0xAA, 0xBB, 0, 0, 0, 1, 0x65, 0x01, 0x02]
        let nals = AnnexB.split(b)
        #expect(nals.map { Array(b[$0]) } == [[0x09, 0xF0], [0x67, 0xAA, 0xBB], [0x65, 0x01, 0x02]])
    }

    @Test func laengenpraefixOhneAUDUndKeyframe() throws {
        // AUD (9), SPS (7), IDR (5)
        let b: [UInt8] = [0, 0, 0, 1, 0x09, 0xF0, 0, 0, 1, 0x67, 0xAA, 0, 0, 1, 0x65, 0x01, 0x02]
        let (data, key) = AnnexB.toLengthPrefixed(b, codec: .avc)
        #expect(key)
        #expect([UInt8](data) == [0, 0, 0, 2, 0x67, 0xAA, 0, 0, 0, 3, 0x65, 0x01, 0x02])
        // Nicht-IDR-Slice (1) ist kein Keyframe
        let (_, key2) = AnnexB.toLengthPrefixed([0, 0, 1, 0x41, 0x9A], codec: .avc)
        #expect(!key2)
        // HEVC: IDR_W_RADL = 19 (Header 0x26 0x01), TRAIL_R = 1 (0x02 0x01)
        #expect(AnnexB.toLengthPrefixed([0, 0, 1, 0x26, 0x01, 0xAF], codec: .hevc).1)
        #expect(!AnnexB.toLengthPrefixed([0, 0, 1, 0x02, 0x01, 0xAF], codec: .hevc).1)
    }
}

@Suite("MPEG-TS", .enabled(if: Testdaten.vorhanden, "Testdaten/ fehlt: werkzeuge/testdateien.sh ausfuehren"))
struct TransportStreamTests {
    func open(_ name: String) async throws -> TransportStreamDemuxer {
        try await TransportStreamDemuxer.open(try FileByteSource(url: Testdaten.url(name)))
    }

    @Test func erkennungDerPaketgroesse() async throws {
        #expect(try await open("hevc10_hdr10_ac3_eac3.m2ts").packetSize == 192)
        #expect(try await open("h264_ac3_dvb.ts").packetSize == 188)
        let d = try await Demuxers.open(try FileByteSource(url: Testdaten.url("h264_ac3.m2ts")))
        #expect(d is TransportStreamDemuxer)
    }

    @Test func hevcHDR10Spuren() async throws {
        let d = try await open("hevc10_hdr10_ac3_eac3.m2ts")
        let t = await d.tracks
        #expect(t.map(\.codecID) == ["V_MPEGH/ISO/HEVC", "A_AC3", "A_EAC3"])
        #expect(t.map(\.language) == ["und", "deu", "fra"])
        #expect(t[0].video?.pixelWidth == 1920 && t[0].video?.pixelHeight == 1080)
        #expect(t[0].defaultDuration == 41_708_333) // 23,976 fps
        #expect(t[1].audio?.channels == 6 && t[2].audio?.channels == 2)
        let dur = try #require(await d.info.duration)
        #expect(abs(dur.seconds - 30.0) < 0.05)

        // hvcC aus den Parametersaetzen: CoreMedia nimmt ihn an, HDR aus dem SEI
        let f = try VideoFormatFactory.make(for: t[0])
        #expect(f.codecType == kCMVideoCodecType_HEVC)
        #expect(f.isHDR)
        #expect(f.configuration?.bitDepthLuma == 10)
        let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        #expect(dims.width == 1920 && dims.height == 1080)
        #expect(f.extensions[kCMFormatDescriptionExtension_ContentLightLevelInfo as String] as? Data == Data([0x03, 0xE8, 0x01, 0x90]))
    }

    @Test func h264AbmessungenWieCoreMedia() async throws {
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

    @Test func allePaketeUndSpulen() async throws {
        let d = try await open("hevc10_hdr10_ac3_eac3.m2ts")
        var pakete: [UInt64: Int] = [:], rahmen: [UInt64: Int] = [:], keyframes = 0
        var lastAudio: Nanoseconds = -1
        while let p = try await d.nextPacket() {
            pakete[p.track, default: 0] += 1
            rahmen[p.track, default: 0] += p.frames.count
            if p.track == 4113, p.isKeyframe { keyframes += 1 }
            if p.track == 4352 { #expect(p.timestamp > lastAudio); lastAudio = p.timestamp }
        }
        #expect(pakete[4113] == 720)
        #expect(keyframes == 15)
        #expect(rahmen[4352] == 938 && rahmen[4353] == 938) // 30 s × 31,25 Syncframes/s

        let landed = try await d.seek(to: .from(seconds: 17.5), track: 4113)
        #expect(landed <= .from(seconds: 17.5) && landed > .from(seconds: 10))
        var first: MediaPacket?
        while let p = try await d.nextPacket() { if p.track == 4113 { first = p; break } }
        #expect(first?.isKeyframe == true)
    }

    @Test func dvbTonUndSyncframes() async throws {
        let d = try await open("h264_ac3_dvb.ts")
        #expect(await d.tracks.map(\.codecID) == ["V_MPEG4/ISO/AVC", "A_AC3"])
        var rahmen = 0
        while let p = try await d.nextPacket() {
            guard p.track == 257 else { continue }
            for f in p.frames {
                let h = try #require(AC3Header.parse(f))
                #expect(h.frameSize == f.count)
                rahmen += 1
            }
        }
        #expect(rahmen == 938)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: Testdaten.url("h264_lpcm.m2ts").path)))
    func blurayLPCM() async throws {
        let d = try await open("h264_lpcm.m2ts")
        let t = await d.tracks
        #expect(t.map(\.codecID) == ["V_MPEG4/ISO/AVC", "A_PCM/INT/BIG", "A_PCM/INT/BIG"])
        #expect(t[1].audio?.bitDepth == 16 && t[2].audio?.bitDepth == 24)
        #expect(t[1].audio?.channels == 2 && t[1].audio?.samplingFrequency == 48000)
        let f16 = try AudioFormatFactory.make(for: t[1]), f24 = try AudioFormatFactory.make(for: t[2])
        #expect(f16.bytesPerFrame == 4 && f24.bytesPerFrame == 6) // gepackt, ohne 4-Byte-Kopf
        var bytes: [UInt64: Int] = [:]
        while let p = try await d.nextPacket() { bytes[p.track, default: 0] += p.byteCount }
        #expect(bytes[4352] == 10 * 48_000 * 4) // genau 10 s: der PES-Kopf ist abgetrennt
        #expect((bytes[4353] ?? 0) % 6 == 0)
    }
}
