import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import CineviaEngine

/// Hard telecine: logic with made-up fields, plus the whole path with the files from scripts/test-files-ntsc.sh
/// (macOS only, VideoToolbox decodes MPEG-2 only there).
@Suite("Hard telecine")
struct TelecineTests {
    /// Frame 16×40: vertical bar (width 4) at `x`, top field from film frame `o`, bottom from `u`
    static func image(up o: Int, down u: Int) -> [UInt8] {
        var b = [UInt8](repeating: 30, count: 16 * 40)
        for y in 0..<40 {
            let x0 = (y & 1 == 0 ? o : u) * 3
            for x in x0..<min(16, x0 + 4) { b[y * 16 + x] = 220 }
        }
        return b
    }

    static func withPlane<T>(_ b: [UInt8], _ f: (Telecine.Plane) -> T) -> T {
        b.withUnsafeBufferPointer { f(Telecine.Plane(base: $0.baseAddress!, rowStride: 16, width: 16, height: 40)) }
    }

    @Test func combAndChoice() {
        // Sequence AA BB BC CD DD (film frames 0-3)
        let episode = [(0, 0), (1, 1), (1, 2), (2, 3), (3, 3)].map { Self.image(up: $0.0, down: $0.1) }
        let combs = episode.map { b in Self.withPlane(b) { Telecine.comb(up: $0, down: $0) } }
        #expect(combs[0] == 0 && combs[1] == 0 && combs[4] == 0)
        #expect(combs[2] > 0 && combs[3] > 0, "BC and CD comb: \(combs)")
        // BC: top B matches the bottom field of BB (previous)
        let choice = Self.withPlane(episode[2]) { e in
            Self.withPlane(episode[1]) { v in
                Self.withPlane(episode[3]) { n in
                    Telecine.choose(own: Telecine.comb(up: e, down: e), priorFrame: Telecine.comb(up: e, down: v),
                                    next: Telecine.comb(up: e, down: n), minimum: 0)
                }
            }
        }
        #expect(choice == .priorFrame)
        // a clean frame stays with its own field
        #expect(Telecine.choose(own: 0, priorFrame: 0, next: 0, minimum: 0) == .own)
    }

    @Test func detectionLocksInAndOut() {
        var e = Telecine.Detection()
        let telecine = [9000, 4000, 30, 4100, 3900], video = [4000, 4100, 3900, 4200, 4050], still = [5, 3, 4, 6, 2]
        #expect(e.cycle(differences: telecine, combs: 2, fileMotion: 100) == nil)   // only one so far
        #expect(e.cycle(differences: telecine, combs: 2, fileMotion: 100) == 2)     // locked in, duplicate frame at 2
        #expect(e.cycle(differences: still, combs: 0, fileMotion: 100) == 4)        // still frame changes nothing
        #expect(e.isLockedIn)
        _ = e.cycle(differences: video, combs: 0, fileMotion: 100)
        _ = e.cycle(differences: video, combs: 0, fileMotion: 100)
        #expect(e.isLockedIn)
        #expect(e.cycle(differences: video, combs: 0, fileMotion: 100) == nil)      // after three without: off
        #expect(!e.isLockedIn && e.telecineCycles == 2)
    }

    #if os(macOS)
    struct Run {
        var statsSnapshot: InverseTelecine.Stats
        var times: [Double]
        /// Output frames with clear combing (over 1/60 of the samples; progressive testsrc2 has about 1/140 from fine
        /// edges, combed frames about 1/23)
        var combed: Int
        var input: Int
        var combs: [Int]
        /// Difference of each output frame to its predecessor
        var differences: [Int]
    }

    static func run(_ name: String) async throws -> Run {
        let d = try await ProgramStreamDemuxer.open(try FileByteSource(url: TestData.url(name)))
        let t = try #require(await d.tracks.first { $0.kind == .video })
        let vf = try VideoFormatFactory.make(for: t)
        let method = try InverseTelecine(format: vf)
        var times: [Double] = [], combed = 0, input = 0, combs: [Int] = [], differences: [Int] = []
        var before: CVPixelBuffer?
        func claim() {
            while let sb = method.dequeue() {
                times.append(sb.presentationTimeStamp.seconds)
                if let pb = sb.imageBuffer {
                    CVPixelBufferLockBaseAddress(pb, .readOnly)
                    let p = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
                    let e = Telecine.Plane(base: UnsafePointer(p), rowStride: CVPixelBufferGetBytesPerRowOfPlane(pb, 0),
                                           width: CVPixelBufferGetWidthOfPlane(pb, 0), height: CVPixelBufferGetHeightOfPlane(pb, 0))
                    let k = Telecine.comb(up: e, down: e)
                    combs.append(k)
                    if k * 60 > (e.width / 4) * e.height { combed += 1 }
                    if let v = before {
                        CVPixelBufferLockBaseAddress(v, .readOnly)
                        let q = CVPixelBufferGetBaseAddressOfPlane(v, 0)!.assumingMemoryBound(to: UInt8.self)
                        let f = Telecine.Plane(base: UnsafePointer(q), rowStride: CVPixelBufferGetBytesPerRowOfPlane(v, 0),
                                               width: e.width, height: e.height)
                        differences.append(Telecine.difference((e, e), (f, f)))
                        CVPixelBufferUnlockBaseAddress(v, .readOnly)
                    }
                    before = pb
                    CVPixelBufferUnlockBaseAddress(pb, .readOnly)
                }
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
        return Run(statsSnapshot: method.statsSnapshot, times: times, combed: combed, input: input, combs: combs, differences: differences)
    }

    static func distances(_ z: [Double]) -> [Double] { zip(z.dropFirst(), z).map { $0 - $1 } }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: TestData.url("ntsc_hard_telecine.vob").path)))
    func hardTelecineAs24p() async throws {
        let l = try await Self.run("ntsc_hard_telecine.vob")
        let a = Self.distances(l.times)
        let movie = a.filter { abs($0 - 1001.0 / 24000) < 0.002 }.count
        print("COMBS hard: median \(l.combs.sorted()[l.combs.count / 2]), after locking in at most \(l.combs.dropFirst(10).max() ?? 0)")
        print("TELECINE hard: \(l.input) frames in, \(l.times.count) out, 24p intervals \(movie) of \(a.count), combed \(l.combed), \(l.statsSnapshot)")
        #expect(l.statsSnapshot.isLockedIn)
        #expect(l.statsSnapshot.decoderErrors == 0)
        #expect(abs(Double(l.times.count) - Double(l.input) * 0.8) < 12, "about four of five frames")
        #expect(Double(movie) > Double(a.count) * 0.95, "intervals 1001/24000 s")
        #expect(a.allSatisfy { $0 > 0 }, "times increase")
        // No duplicate frame after locking in: each frame differs from the previous one by about the same amount
        let d = l.differences.dropFirst(10).sorted()
        print("DIFFERENCE hard: smallest \(d.first ?? 0), median \(d[d.count / 2])")
        #expect((d.first ?? 0) * 4 > d[d.count / 2], "no duplicate frame in the output")
        #expect(l.combed <= 4, "combs only before locking in (two cycles, two each)")
        #expect(abs((l.times.last! - l.times.first!) - Double(l.input - 1) * 1001 / 30000) < 0.2, "same duration")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: TestData.url("ntsc_fields.vob").path)))
    func interlacedVideoStays() async throws {
        for name in ["ntsc_fields.vob", "ntsc_2997.vob"] {
            let l = try await Self.run(name)
            print("COMBS \(name): median \(l.combs.sorted()[l.combs.count / 2]), at most \(l.combs.max() ?? 0)")
            print("TELECINE \(name): \(l.input) in, \(l.times.count) out, \(l.statsSnapshot)")
            #expect(!l.statsSnapshot.isLockedIn && l.statsSnapshot.omitted == 0, "\(name)")
            #expect(l.times.count == l.input, "\(name): all frames")
            #expect(Self.distances(l.times).allSatisfy { abs($0 - 1001.0 / 30000) < 0.002 }, "\(name): 29.97")
        }
    }
    #endif
}
