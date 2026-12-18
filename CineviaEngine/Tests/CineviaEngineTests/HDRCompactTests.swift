import CoreMedia
import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import CineviaEngine

/// HDR on the compact path (task Engine 22, item 3): x420 (10 bit 4:2:0) as decoder format and before the queue
/// instead of RGhA, color and dynamic range unchanged.
@Suite("HDR on the compact path", .serialized)
struct HDRCompactTests {
    static let x420 = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange

    static func hdrAttributes(_ pb: CVPixelBuffer) {
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
    }

    /// x420 with fixed 10-bit codes (video range), info BT.2020/PQ
    static func x420Frame(y: UInt16, cb: UInt16, cr: UInt16, w: Int = 1920, h: Int = 1080) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, x420, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        let p = try #require(pb)
        CVPixelBufferLockBaseAddress(p, [])
        // x420: 10 bits in the upper bits of a 16-bit word
        let yz = CVPixelBufferGetBytesPerRowOfPlane(p, 0), cz = CVPixelBufferGetBytesPerRowOfPlane(p, 1)
        for line in 0..<h {
            let z = (CVPixelBufferGetBaseAddressOfPlane(p, 0)! + line * yz).assumingMemoryBound(to: UInt16.self)
            for x in 0..<w { z[x] = y << 6 }
        }
        for line in 0..<(h / 2) {
            let z = (CVPixelBufferGetBaseAddressOfPlane(p, 1)! + line * cz).assumingMemoryBound(to: UInt16.self)
            for x in 0..<(w / 2) { z[2 * x] = cb << 6; z[2 * x + 1] = cr << 6 }
        }
        CVPixelBufferUnlockBaseAddress(p, [])
        hdrAttributes(p)
        return p
    }

    /// R'G'B' (PQ-encoded) from 10-bit codes per BT.2020 NCL, video range
    static func expected(y: UInt16, cb: UInt16, cr: UInt16) -> (Double, Double, Double) {
        let yy = (Double(y) - 64) / 876, u = (Double(cb) - 512) / 896, v = (Double(cr) - 512) / 896
        return (yy + 1.4746 * v, yy - 0.16455 * u - 0.57135 * v, yy + 1.8814 * u)
    }

    /// Format description HEVC 10 bit HDR (BT.2020, mastering and CLL like TestData/hevc10_hdr10_…)
    static func hdrFormat(transfer: CFString = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ, bits: Int = 10) throws -> VideoFormat {
        let ext: [String: Any] = [
            kCMFormatDescriptionExtension_TransferFunction as String: transfer,
            kCMFormatDescriptionExtension_ColorPrimaries as String: kCMFormatDescriptionColorPrimaries_ITU_R_2020,
            kCMFormatDescriptionExtension_YCbCrMatrix as String: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020,
            kCMFormatDescriptionExtension_BitsPerComponent as String: bits,
            kCMFormatDescriptionExtension_MasteringDisplayColorVolume as String: Data(repeating: 1, count: 24),
            kCMFormatDescriptionExtension_ContentLightLevelInfo as String: Data([0x03, 0xe8, 0x01, 0x90])]
        var f: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: 1920, height: 1080,
                                       extensions: ext as CFDictionary, formatDescriptionOut: &f)
        let fd = try #require(f)
        return VideoFormat(formatDescription: fd, codecType: kCMVideoCodecType_HEVC, configuration: nil, colourSource: .container,
                           masteringSource: .container, lightLevelSource: .container,
                           dimensions: CMVideoFormatDescriptionGetDimensions(fd), frameRate: 23.976)
    }

    static let colors: [(UInt16, UInt16, UInt16)] = [(500, 512, 512), (700, 400, 600), (300, 600, 450), (900, 512, 512),
                                                     (64, 512, 512), (940, 512, 512)]

    /// Input: x420 -> RGhA keeps the PQ encoding (no linearization, no tone mapping)
    @Test func inputX420ToRGhA() throws {
        let e = try #require(CompactInput(targetAttributes: CompactInputTests.rghaAttributes, sourceFormat: Self.x420))
        var largest = 0.0
        for (y, cb, cr) in Self.colors {
            let q = try Self.x420Frame(y: y, cb: cb, cr: cr)
            let z = try #require(e.forProcessor(q))
            #expect(CVPixelBufferGetPixelFormatType(z) == kCVPixelFormatType_64RGBAHalf)
            let (r, g, b) = CompactInputTests.rgb(z)
            let (er, eg, eb) = Self.expected(y: y, cb: cb, cr: cr)
            largest = max(largest, abs(r - er), abs(g - eg), abs(b - eb))
            print(String(format: "HDR INPUT x420 %d/%d/%d -> RGhA %.4f %.4f %.4f, expected %.4f %.4f %.4f", y, cb, cr, r, g, b, er, eg, eb))
            let tf = CVBufferCopyAttachment(z, kCVImageBufferTransferFunctionKey, nil) as? String
            #expect(tf == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String), "PQ stays on the RGhA buffer")
        }
        // A 10-bit step is 1/876 = 0.00114; half float has a resolution of 0.001 at 1.0
        print(String(format: "HDR INPUT largest deviation %.5f", largest))
        #expect(largest < 0.002)
        #expect(e.state.format == "x420" && e.state.failure == 0)
    }

    /// RGhA frame (PQ-encoded values) with the info of an HDR10 source
    static func rghaHDR(r: Float, g: Float, b: Float) throws -> CVPixelBuffer {
        let p = try CompactOutputTests.rgha(1920, 1080, r: r, g: g, b: b)
        hdrAttributes(p)
        CVBufferSetAttachment(p, kCVImageBufferMasteringDisplayColorVolumeKey, Data(repeating: 1, count: 24) as CFData, .shouldPropagate)
        CVBufferSetAttachment(p, kCVImageBufferContentLightLevelInfoKey, Data([0x03, 0xe8, 0x01, 0x90]) as CFData, .shouldPropagate)
        return p
    }

    /// Output: RGhA -> x420 before the queue and back; deviation on the order of one 10-bit step, color info
    /// (BT.2020, PQ) and HDR info (mastering, CLL) on the x420 buffer
    @Test func outputRGhAToX420AndBack() throws {
        let format = try Self.hdrFormat()
        #expect(CompactOutput.reason(forValue: format, sourceFormat: kCVPixelFormatType_64RGBAHalf) == nil, "HDR10 compact")
        #expect(CompactOutput.targetFormat(forValue: format) == Self.x420)
        let k = try #require(CompactOutput(width: 1920, height: 1080, formatDescription: format.formatDescription,
                                            targetFormat: CompactOutput.targetFormat(forValue: format)))
        let e = try #require(CompactInput(targetAttributes: CompactInputTests.rghaAttributes, sourceFormat: Self.x420))
        var largest = 0.0
        for (r0, g0, b0) in [(Float(0.5), Float(0.5), Float(0.5)), (0.75, 0.58, 0.40), (0.20, 0.35, 0.62), (0.95, 0.10, 0.10), (0.0, 0.0, 0.0)] {
            let q = try Self.rghaHDR(r: r0, g: g0, b: b0)
            let x = try #require(k.convert(q))
            #expect(CVPixelBufferGetPixelFormatType(x) == Self.x420)
            #expect(CVBufferCopyAttachment(x, kCVImageBufferTransferFunctionKey, nil) as? String == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String))
            #expect(CVBufferCopyAttachment(x, kCVImageBufferColorPrimariesKey, nil) as? String == (kCVImageBufferColorPrimaries_ITU_R_2020 as String))
            #expect(CVBufferCopyAttachment(x, kCVImageBufferYCbCrMatrixKey, nil) as? String == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String))
            #expect(CVBufferCopyAttachment(x, kCVImageBufferMasteringDisplayColorVolumeKey, nil) != nil, "mastering is carried along")
            #expect(CVBufferCopyAttachment(x, kCVImageBufferContentLightLevelInfoKey, nil) != nil, "CLL is carried along")
            let z = try #require(e.forProcessor(x))
            let (r, g, b) = CompactInputTests.rgb(z)
            largest = max(largest, abs(r - Double(r0)), abs(g - Double(g0)), abs(b - Double(b0)))
            print(String(format: "HDR OUTPUT RGhA %.3f %.3f %.3f -> x420 -> RGhA %.4f %.4f %.4f", r0, g0, b0, r, g, b))
        }
        print(String(format: "HDR OUTPUT largest deviation %.5f", largest))
        // There and back two quantizations (10 bit) and chroma subsampling (single color: no effect)
        #expect(largest < 0.004)
        #expect(k.state.format == "x420" && k.state.failure == 0)
    }

    @Test func whichMaterialIsCompact() throws {
        let rgha = kCVPixelFormatType_64RGBAHalf
        #expect(CompactInput.reason(forValue: try Self.hdrFormat(), sourceFormat: rgha) == nil, "HDR10 compact")
        #expect(CompactInput.reason(forValue: try Self.hdrFormat(transfer: kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG),
                                     sourceFormat: rgha) == nil, "HLG compact")
        #expect(CompactInput.decoderFormat(forValue: try Self.hdrFormat()) == Self.x420)
        #expect(CompactInput.reason(forValue: try Self.hdrFormat(bits: 12), sourceFormat: rgha) != nil, "12 bit stays RGhA")
        #expect(CompactOutput.reason(forValue: try Self.hdrFormat(bits: 12), sourceFormat: rgha) != nil)
    }

    /// Real HDR10 material (TestData): decoder directly to RGhA versus decoder x420 and conversion; the same values
    @Test(.enabled(if: TestData.present, "TestData/ missing"))
    func realHDR10DecoderVsCompact() async throws {
        let d = try await MatroskaDemuxer.open(try FileByteSource(url: TestData.url("hevc10_hdr10_ac3_aac_eac3.mkv")))
        let track = try #require(await d.tracks.first { $0.video != nil })
        let format = try VideoFormatFactory.make(for: track)
        #expect(CompactInput.decoderFormat(forValue: format) == Self.x420)
        var samples: [CMSampleBuffer] = []
        while samples.count < 12, let p = try await d.nextPacket() {
            guard p.track == track.number else { continue }
            samples.append(try SampleBufferFactory.video(p, format: format.formatDescription, frameDuration: track.defaultDuration))
        }
        final class Collector: @unchecked Sendable { var images: [Double: CVPixelBuffer] = [:]; let lock = NSLock() }
        func decode(_ fmt: OSType) throws -> [Double: CVPixelBuffer] {
            var s: VTDecompressionSession?
            let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: fmt,
                                        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary]
            VTDecompressionSessionCreate(allocator: nil, formatDescription: format.formatDescription, decoderSpecification: nil,
                                         imageBufferAttributes: attrs as CFDictionary, outputCallback: nil, decompressionSessionOut: &s)
            let session = try #require(s)
            let collector = Collector()
            for sb in samples {
                VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [], infoFlagsOut: nil) { st, _, pb, pts, _ in
                    if st == noErr, let pb { collector.lock.withLock { collector.images[pts.seconds] = pb } }
                }
            }
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
            return collector.lock.withLock { collector.images }
        }
        let direct = try decode(kCVPixelFormatType_64RGBAHalf)
        let isCompact = try decode(Self.x420)
        let e = try #require(CompactInput(targetAttributes: CompactInputTests.rghaAttributes, sourceFormat: Self.x420))
        var sum = 0.0, n = 0.0, largest = 0.0, comparedCount = 0
        for (pts, a) in direct.sorted(by: { $0.key < $1.key }) {
            guard let x = isCompact[pts] else { continue }
            #expect(CVPixelBufferGetPixelFormatType(x) == Self.x420)
            let b = try #require(e.forProcessor(x))
            CVPixelBufferLockBaseAddress(a, .readOnly); CVPixelBufferLockBaseAddress(b, .readOnly)
            let za = CVPixelBufferGetBytesPerRow(a), zb = CVPixelBufferGetBytesPerRow(b)
            for y in stride(from: 1, to: 1080, by: 7) {
                let pa = (CVPixelBufferGetBaseAddress(a)! + y * za).assumingMemoryBound(to: Float16.self)
                let pb = (CVPixelBufferGetBaseAddress(b)! + y * zb).assumingMemoryBound(to: Float16.self)
                for x in stride(from: 1, to: 1920, by: 7) {
                    for c in 0..<3 {
                        let dif = abs(Double(pa[x * 4 + c]) - Double(pb[x * 4 + c]))
                        sum += dif; n += 1; largest = max(largest, dif)
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(a, .readOnly); CVPixelBufferUnlockBaseAddress(b, .readOnly)
            comparedCount += 1
        }
        print(String(format: "HDR REAL: %d frames compared, mean deviation %.5f, largest %.4f", comparedCount, sum / max(n, 1), largest))
        #expect(comparedCount >= 8)
        #expect(sum / max(n, 1) < 0.002, "on average below one 10-bit step")
        // Individual pixels at edges: chroma interpolation of decoder and conversion can differ
        #expect(largest < 0.1)
    }

    /// The whole path with HDR10 (TestData, processor mock): decoder x420, RGhA only for the call, output x420 with PQ
    @Test(.enabled(if: TestData.present, "TestData/ missing"))
    func converterWithHDR10() async throws {
        Timing.observe()
        let d = try await MatroskaDemuxer.open(try FileByteSource(url: TestData.url("hevc10_hdr10_ac3_aac_eac3.mkv")))
        let track = try #require(await d.tracks.first { $0.video != nil })
        let format = try VideoFormatFactory.make(for: track)
        var samples: [CMSampleBuffer] = []
        while samples.count < 72, let p = try await d.nextPacket() {
            guard p.track == track.number else { continue }
            samples.append(try SampleBufferFactory.video(p, format: format.formatDescription, frameDuration: track.defaultDuration))
        }
        let mock = StallTests.Mock(hangAt: nil)
        let w = try FrameRateConverter(format: format, mode: .highQuality, mock: mock.processor)
        var output: [CMSampleBuffer] = []
        try await StallTests.drive(w, samples, output: &output)
        let flow = w.statsSnapshot
        try await StallTests.complete(w, output: &output)
        let s = w.statsSnapshot
        let formats = Set(output.compactMap { CMSampleBufferGetImageBuffer($0) }.map { DecoderProbe.fourCC(CVPixelBufferGetPixelFormatType($0)) })
        let pq = output.compactMap { CMSampleBufferGetImageBuffer($0) }.allSatisfy {
            CVBufferCopyAttachment($0, kCVImageBufferTransferFunctionKey, nil) as? String == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        }
        print("HDR CONVERTER: decoder \(s.decoderFormat), input \(s.isInputActive) (\(s.inputFrames) frames), output \(s.compactFormat ?? "-") " +
              "active \(s.compactActive), \(output.count) frames in \(formats.sorted()), all PQ \(pq), calls \(mock.count); " +
              "holders in flow " + flow.memory.holders.map { "\($0.name) \($0.count)/\($0.mb) (\($0.formats))" }.joined(separator: ", "))
        #expect(s.decoderFormat == "x420")
        #expect(s.isInputActive && s.inputFrames > 0 && s.inputErrors == 0)
        // The compact output switches itself off when it is too slow on average (`CompactOutput.limitMs`, against the
        // clock). On a busy machine that is correct and is only printed (1q (8), 1x: load 7 to 160)
        let tooSlow = !s.compactActive && (s.compactReason ?? "").hasPrefix("too slow")
        if tooSlow && Timing.isBusy {
            print("HDR CONVERTER as measurement: \(s.compactReason ?? "-"), \(Timing.loadText)")
            #expect(s.compactErrors == 0)
        } else {
            #expect(s.compactActive && s.compactFormat == "x420" && s.compactErrors == 0, "\(s.compactReason ?? "-"), \(Timing.loadText)")
            #expect(formats == ["x420"], "everything before the queue 10 bit 4:2:0")
        }
        #expect(pq, "PQ on every output frame")
        #expect(output.count >= 170, "72 source frames to 59.94")
        #expect(StallTests.isMonotonic(output))
    }
}
