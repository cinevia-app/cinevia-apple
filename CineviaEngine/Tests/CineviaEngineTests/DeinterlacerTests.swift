import CoreMedia
import CoreVideo
import Foundation
import FieldMath
import Testing
@testable import CineviaEngine

/// Deinterlacing for PAL MPEG-2 (docs/offen.md 0s (1)): film stays 25p, real 50i becomes 50p without combing.
struct DeinterlacerTests {
    /// Compute kernel: still areas woven, moving ones averaged, without a previous frame pure field doubling
    @Test func computeKernel() {
        // 4 lines x 4 values: even lines 100 (top field), odd 200 (bottom)
        let w = 4, h = 4
        var image = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { image[y * w + x] = y & 1 == 0 ? 100 : 200 } }
        var before = image
        before[1 * w + 0] = 50   // at (0, 1) the bottom field moves
        var target = [UInt8](repeating: 0, count: w * h)
        let isMoving = image.withUnsafeBufferPointer { a in before.withUnsafeBufferPointer { v in target.withUnsafeMutableBufferPointer { z in
            FieldMath.field(target: z.baseAddress!, targetStride: w, current: a.baseAddress!, currentStride: w,
                                      before: v.baseAddress!, previousStride: w, bytesPerRow: w, height: h, parity: 0, threshold: 10)
        } } }
        #expect(isMoving == 1)
        #expect(target[0] == 100 && target[2 * w] == 100, "own lines")
        #expect(target[1 * w + 0] == 100, "moving: mean of the neighbors in the own field")
        #expect(target[1 * w + 1] == 200, "still: woven")
        #expect(target[3 * w + 0] == 200, "last line still: woven")
        let all = image.withUnsafeBufferPointer { a in target.withUnsafeMutableBufferPointer { z in
            FieldMath.field(target: z.baseAddress!, targetStride: w, current: a.baseAddress!, currentStride: w,
                                      before: nil, previousStride: 0, bytesPerRow: w, height: h, parity: 1, threshold: 10)
        } }
        #expect(all == 2 * w)
        #expect(target.allSatisfy { $0 == 200 }, "bottom field doubled")
    }

    @Test func fieldDescription() {
        // Picture header, then picture coding extension: byte 7 bit 7 top_field_first, byte 8 bit 7 progressive_frame
        let header: [UInt8] = [0, 0, 1, 0x00, 0x00, 0x0F, 0xFF, 0xF8]
        let ext: [UInt8] = [0, 0, 1, 0xB5, 0x8F, 0xFF, 0xF3, 0x80, 0x80]
        #expect(Deinterlacer.fieldDescription(header + ext) == .init(topFirst: true, progressive: true))
        let ext2: [UInt8] = [0, 0, 1, 0xB5, 0x8F, 0xFF, 0xF3, 0x00, 0x00]
        #expect(Deinterlacer.fieldDescription(header + ext2) == .init(topFirst: false, progressive: false))
        // Slice before the extension: no specification
        #expect(Deinterlacer.fieldDescription(header + [0, 0, 1, 0x01, 0, 0] + ext) == nil)
    }

    struct Run {
        var statsSnapshot: Deinterlacer.Stats
        var times: [Double]
        var input: Int
        /// Output frames with clear combing (over 1/60 of the samples)
        var combed: Int
        var formats: Set<String>
    }

    static func run(_ name: String, procedure: Deinterlacer.DeinterlaceMethod = .motionAdaptive) async throws -> Run {
        let d = try await ProgramStreamDemuxer.open(try FileByteSource(url: TestData.url(name)))
        let t = try #require(await d.tracks.first { $0.kind == .video })
        let vf = try VideoFormatFactory.make(for: t)
        let method = try Deinterlacer(format: vf, procedure: procedure)
        var times: [Double] = [], input = 0, combed = 0, formats = Set<String>()
        func claim() {
            while let sb = method.dequeue() {
                times.append(sb.presentationTimeStamp.seconds)
                guard let pb = sb.imageBuffer else { continue }
                formats.insert(DecoderProbe.fourCC(CVPixelBufferGetPixelFormatType(pb)))
                CVPixelBufferLockBaseAddress(pb, .readOnly)
                let p = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
                let e = Telecine.Plane(base: UnsafePointer(p), rowStride: CVPixelBufferGetBytesPerRowOfPlane(pb, 0),
                                       width: CVPixelBufferGetWidthOfPlane(pb, 0), height: CVPixelBufferGetHeightOfPlane(pb, 0))
                if Telecine.comb(up: e, down: e) * 60 > (e.width / 4) * e.height { combed += 1 }
                CVPixelBufferUnlockBaseAddress(pb, .readOnly)
            }
        }
        while let p = try await d.nextPacket() {
            guard p.track == t.number else { continue }
            input += p.frames.count
            method.submit(try SampleBufferFactory.video(p, format: vf.formatDescription, frameDuration: t.defaultDuration))
            while !method.isReadyForMoreMediaData { claim(); try await Task.sleep(for: .milliseconds(2)) }
            claim()
        }
        method.finish()
        claim()
        return Run(statsSnapshot: method.statsSnapshot, times: times, input: input, combed: combed, formats: formats)
    }

    /// 25p film in interlacing (like Running Man): stays 25p, each frame once, 40 ms grid, 4:2:0
    @Test(.enabled(if: FileManager.default.fileExists(atPath: TestData.url("pal_film.vob").path)))
    func filmStays25p() async throws {
        let l = try await Self.run("pal_film.vob")
        print("INTERLACING film: \(l.input) in, \(l.times.count) out, \(l.statsSnapshot)")
        #expect(l.statsSnapshot.mode == "film")
        #expect(l.statsSnapshot.change == 0)
        #expect(l.statsSnapshot.decoderErrors == 0)
        #expect(l.times.count == l.input)
        let a = zip(l.times.dropFirst(), l.times).map { $0 - $1 }
        #expect(a.allSatisfy { abs($0 - 0.04) < 0.0005 })
        #expect(l.formats == ["420v"])
        #expect(l.combed == 0)
    }

    /// Real 50i: after two combed frames 50p, intervals 20 ms, output without combing
    @Test(.enabled(if: FileManager.default.fileExists(atPath: TestData.url("pal_fields.vob").path)))
    func videoBecomes50p() async throws {
        for procedure in Deinterlacer.DeinterlaceMethod.allCases {
            let l = try await Self.run("pal_fields.vob", procedure: procedure)
            print("INTERLACING video \(procedure): \(l.input) in, \(l.times.count) out, combed \(l.combed), \(l.statsSnapshot)")
            #expect(l.statsSnapshot.mode == "video")
            #expect(l.statsSnapshot.topFirst == true)
            #expect(l.statsSnapshot.change == 1)
            #expect(abs(l.times.count - 2 * l.input) <= 4, "two frames per input (except the first ones)")
            let a = zip(l.times.dropFirst(), l.times).map { $0 - $1 }
            #expect(a.dropFirst(4).allSatisfy { abs($0 - 0.02) < 0.0005 }, "50p")
            #expect(l.combed <= 3, "combing only before switching")
            #expect(l.statsSnapshot.outputRate == 50)
            if procedure == .motionAdaptive { #expect(l.statsSnapshot.motionFraction > 0 && l.statsSnapshot.motionFraction < 1) }
        }
    }
}
