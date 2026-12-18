import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Dolby Vision (spike 4). The files come from scripts/test-files-dv.sh; without them only the tests without files run.
enum DVTestData {
    static func url(_ name: String) -> URL { TestData.url("dv/\(name)") }
    static var present: Bool { FileManager.default.fileExists(atPath: url("rpu/mel_to_81.bin").path) }
    /// RPU file from dovi_tool: start code 00 00 00 01, then the RPU from 0x19 with emulation prevention.
    static func rpu(_ name: String) throws -> [UInt8] {
        let b = [UInt8](try Data(contentsOf: url("rpu/\(name).bin")))
        return Array(b.dropFirst(4))
    }
}

@Suite("Dolby Vision")
struct DolbyVisionTests {
    @Test func readAndWriteConfiguration() throws {
        // From the Jellyfin samples (AVFoundation shows the same bytes)
        let p5 = try #require(DolbyVisionConfiguration(Data([0x01, 0x00, 0x0A, 0x2D, 0x00] + [UInt8](repeating: 0, count: 19))))
        #expect(p5.profile == 5 && p5.level == 5 && p5.rpuPresent && !p5.elPresent && p5.blPresent)
        #expect(p5.blSignalCompatibilityID == 0 && p5.atomName == "dvcC" && p5.name == "5")
        let p81 = try #require(DolbyVisionConfiguration(Data([0x01, 0x00, 0x10, 0x2D, 0x10] + [UInt8](repeating: 0, count: 19))))
        #expect(p81.profile == 8 && p81.blSignalCompatibilityID == 1 && p81.atomName == "dvvC" && p81.name == "8.1")
        #expect(p81.data == Data([0x01, 0x00, 0x10, 0x2D, 0x10] + [UInt8](repeating: 0, count: 19)))
        let p7 = DolbyVisionConfiguration(profile: 7, level: 6, elPresent: true, blSignalCompatibilityID: 6)
        #expect(DolbyVisionConfiguration(p7.data) == p7)
        let info = DolbyVisionInfo(source: p7)
        #expect(info.mode == .profile7To81 && info.output?.data == DolbyVisionConfiguration(profile: 8, level: 6, blSignalCompatibilityID: 1).data)
        #expect(info.description == "Dolby Vision 7.6 -> 8.1")
        #expect(DolbyVisionInfo(source: .init(profile: 4, level: 5, elPresent: true, blSignalCompatibilityID: 2)).mode == .baseLayerOnly)
    }

    @Test func emulationPreventionRoundTrip() {
        let raw: [UInt8] = [0x19, 0, 0, 1, 0, 0, 0, 0, 3, 0, 0, 2, 0x80]
        let protected = DolbyVisionRPU.addEmulationPrevention(raw)
        #expect(protected == [0x19, 0, 0, 3, 1, 0, 0, 3, 0, 0, 3, 3, 0, 0, 3, 2, 0x80])
        #expect(DolbyVisionRPU.removeEmulationPrevention(protected) == raw)
    }

    @Test(.enabled(if: DVTestData.present), arguments: [("mel_orig", "mel_to_81"), ("fel_orig", "fel_to_81")])
    func profile7To81LikeDoviTool(_ caseItem: (String, String)) throws {
        let orig = DolbyVisionRPU.removeEmulationPrevention(try DVTestData.rpu(caseItem.0))
        let expected = try DVTestData.rpu(caseItem.1)
        let L = try DolbyVisionRPU.layout(rbsp: orig)
        #expect(L.crcStored == L.crcComputed)
        #expect(L.nlqMethodIDC == 0 && !L.disableResidual)
        let new = try DolbyVisionRPU.convertToProfile81(rbsp: orig)
        #expect(DolbyVisionRPU.addEmulationPrevention(new) == expected)
        // The converted RPU is itself valid and no longer has a residual layer
        let L2 = try DolbyVisionRPU.layout(rbsp: new)
        #expect(L2.disableResidual && L2.nlqMethodIDC == nil && L2.crcStored == L2.crcComputed)
        // Converting twice changes nothing
        #expect(try DolbyVisionRPU.convertToProfile81(rbsp: new) == new)
    }

    @Test(.enabled(if: DVTestData.present), arguments: ["profile5", "profile8"])
    func profile5And8StayUnchanged(_ name: String) throws {
        let orig = DolbyVisionRPU.removeEmulationPrevention(try DVTestData.rpu(name))
        let L = try DolbyVisionRPU.layout(rbsp: orig)
        #expect(L.crcStored == L.crcComputed && L.disableResidual)
        #expect(try DolbyVisionRPU.convertToProfile81(rbsp: orig) == orig)
    }

    @Test func brokenRPU() {
        #expect(throws: DolbyVisionError.notAnRPU) { try DolbyVisionRPU.layout(rbsp: [0x20, 0x80]) }
        #expect(throws: DolbyVisionError.self) { try DolbyVisionRPU.convertToProfile81(rbsp: [0x19, 0x08, 0x09, 0, 0, 0, 0, 0x80]) }
    }

    @Test func rewriterRemovesEnhancementLayer() throws {
        // Length prefix 4: VPS-like NAL (type 1), NAL 63, RPU (broken) -> frame stays, 63 gone, RPU gone
        let nal1: [UInt8] = [0x02, 0x01, 0xAA, 0xBB]
        let el: [UInt8] = [0x7E, 0x01, 0x40, 0x01]
        let rpu: [UInt8] = [0x7C, 0x01, 0x19, 0x00, 0x80]
        func lp(_ n: [UInt8]) -> [UInt8] { [0, 0, 0, UInt8(n.count)] + n }
        let rw = try #require(DolbyVisionSampleRewriter(mode: .profile7To81, nalLengthSize: 4))
        let off = rw.rewrite(Data(lp(nal1) + lp(el) + lp(rpu)))
        #expect([UInt8](off) == lp(nal1))
        #expect(rw.statsSnapshot.extensionDiscarded == 1 && rw.statsSnapshot.rpuDropped == 1 && rw.statsSnapshot.lastError != nil)
        #expect(DolbyVisionSampleRewriter(mode: .profile8, nalLengthSize: 4) == nil)
    }
}

@Suite("Dolby Vision with files", .enabled(if: FileManager.default.fileExists(atPath: DVTestData.url("dv_P8.1.mkv").path)))
struct DolbyVisionFileTests {
    func track(_ name: String) async throws -> (MatroskaDemuxer, MediaTrack) {
        let d = try await MatroskaDemuxer.open(try FileByteSource(url: DVTestData.url(name)))
        let t = try #require(await d.tracks.first { $0.kind == .video })
        return (d, t)
    }

    @Test func profile5BecomesDvh1() async throws {
        let (d, t) = try await track("dv_P5.mkv")
        #expect(t.dolbyVisionConfiguration?.profile == 5)
        let (f, r) = try await DecoderProbe.run(demuxer: d, track: t, count: 30)
        #expect(f.codecType == kCMVideoCodecType_DolbyVisionHEVC)
        #expect(f.dolbyVision?.mode == .profile5 && f.sampleRewriter == nil)
        let atoms = try #require(f.extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Data])
        #expect(Set(atoms.keys) == ["hvcC", "dvcC"])
        #expect(atoms["dvcC"]?.prefix(5) == Data([0x01, 0x00, 0x0A, 0x2D, 0x00]))
        #expect(r.accepted && r.framesDecoded == 30)
        #expect(r.attachmentKeys.contains("DolbyVisionRPUData"))
    }

    @Test func profile81BecomesHvc1WithDvvC() async throws {
        let (d, t) = try await track("dv_P8.1.mkv")
        let (f, r) = try await DecoderProbe.run(demuxer: d, track: t, count: 30)
        #expect(f.codecType == kCMVideoCodecType_HEVC && f.dolbyVision?.mode == .profile8 && f.isHDR)
        let atoms = try #require(f.extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Data])
        #expect(atoms["dvvC"]?.prefix(5) == Data([0x01, 0x00, 0x10, 0x2D, 0x10]))
        #expect(r.accepted && r.framesDecoded == 30)
        // VideoToolbox takes the Dolby Vision path: RPU and compatibility are attached to the decoded frame
        #expect(r.attachmentKeys.contains("DolbyVisionRPUData") && r.attachmentKeys.contains("DolbyCompatibilityID"))
    }

    /// Counter-check: the same track without dvvC is plain HDR10, the RPU in the frame is ignored.
    @Test func noConfigurationNoDolbyVision() async throws {
        let (d, t0) = try await track("dv_P8.1.mkv")
        var t = t0
        t.blockAdditionMappings = []
        let (f, r) = try await DecoderProbe.run(demuxer: d, track: t, count: 10)
        #expect(f.dolbyVision == nil && r.framesDecoded == 10)
        #expect(!r.attachmentKeys.contains("DolbyVisionRPUData"))
    }

    /// Profile 7 does not exist as a free sample. Replica from the 8.1 sample: every RPU replaced by the MEL RPU from
    /// dovi_tool, plus an enhancement layer (NAL 63) per frame, configuration dvcC profile 7.6.
    @Test(.enabled(if: DVTestData.present)) func profile7ReplicaPlaysAs81() async throws {
        let (d, t0) = try await track("dv_P8.1.mkv")
        var t = t0
        let p7 = DolbyVisionConfiguration(profile: 7, level: 5, elPresent: true, blSignalCompatibilityID: 6)
        t.blockAdditionMappings = [BlockAdditionMapping(idValue: 1, idType: DolbyVisionConfiguration.typeDVCC, extraData: p7.data)]
        let f = try VideoFormatFactory.make(for: t)
        #expect(f.codecType == kCMVideoCodecType_HEVC && f.dolbyVision?.mode == .profile7To81)
        let atoms = try #require(f.extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Data])
        #expect(atoms["dvvC"] == p7.asProfile81.data && atoms["dvcC"] == nil)
        let rw = try #require(f.sampleRewriter)

        let mel = try DVTestData.rpu("mel_orig"), expected = try DVTestData.rpu("mel_to_81")
        let el: [UInt8] = [0x7E, 0x01] + [0x40, 0x01, 0x0C, 0x01, 0xFF, 0xFF] // NAL 63 with wrapped EL NAL
        func lp(_ n: [UInt8]) -> [UInt8] { withUnsafeBytes(of: UInt32(n.count).bigEndian) { Array($0) } + n }
        var samples: [CMSampleBuffer] = []
        var rpusFound = 0
        while samples.count < 30, let p0 = try await d.nextPacket() {
            guard p0.track == t.number else { continue }
            var p = p0
            p.frames = p.frames.map { fr in
                var b = [UInt8](), o = 0
                let a = [UInt8](fr)
                while o + 4 <= a.count {
                    let n = Int(a[o]) << 24 | Int(a[o + 1]) << 16 | Int(a[o + 2]) << 8 | Int(a[o + 3])
                    let nal = Array(a[(o + 4)..<(o + 4 + n)])
                    b += (nal[0] >> 1) & 0x3F == 62 ? lp(el) + lp([0x7C, 0x01] + mel) : lp(nal)
                    o += 4 + n
                }
                return Data(b)
            }
            p.frames = p.frames.map(rw.rewrite)
            for fr in p.frames {
                let a = [UInt8](fr)
                var o = 0
                while o + 4 <= a.count {
                    let n = Int(a[o]) << 24 | Int(a[o + 1]) << 16 | Int(a[o + 2]) << 8 | Int(a[o + 3])
                    let type = (a[o + 4] >> 1) & 0x3F
                    #expect(type != 63)
                    if type == 62 { #expect(Array(a[(o + 6)..<(o + 4 + n)]) == expected); rpusFound += 1 }
                    o += 4 + n
                }
            }
            samples.append(try SampleBufferFactory.video(p, format: f.formatDescription, frameDuration: t.defaultDuration))
        }
        #expect(rpusFound == 30)
        let s = rw.statsSnapshot
        #expect(s.images == 30 && s.rpuConverted == 30 && s.extensionDiscarded == 30 && s.rpuDropped == 0)
        let r = DecoderProbe.run(format: f.formatDescription, samples: samples, codecName: "dv7", tenBitOutput: true)
        #expect(r.accepted && r.framesDecoded == 30 && r.callbackErrors.isEmpty)
        #expect(r.attachmentKeys.contains("DolbyVisionRPUData") && r.attachmentKeys.contains("DolbyCompatibilityID"))
    }
}
