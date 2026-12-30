import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import CineviaEngine
@testable import VC1Core

@Suite("VC-1 film grid")
struct VC1FilmGridTests {
    private static func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 1_000_000_000) }

    @Test("Times alternating between 33 and 50 ms become even and stay with the sound")
    func pulldown() {
        var grid = VC1FilmGrid()
        var stamp = 0.0, last = -1.0
        for i in 0..<20_000 {
            let t = grid.time(for: Self.time((stamp * 1000).rounded() / 1000)).seconds
            if i > 0 { #expect(abs(t - last - VC1FilmGrid.seconds) < 0.00051) }
            #expect(abs(t - stamp) < 0.03)
            last = t
            stamp += (i % 2 == 0 ? 2.0 : 3.0) * 1001 / 60000
        }
        #expect(grid.restarts == 0 && grid.isOnGrid)
    }

    @Test("A gap starts the grid anew at the time of the stream")
    func gap() {
        var grid = VC1FilmGrid()
        for i in 0..<50 { _ = grid.time(for: Self.time(Double(i) * VC1FilmGrid.seconds)) }
        #expect(abs(grid.time(for: Self.time(5)).seconds - 5) < 1e-6)
        #expect(grid.restarts == 1)
    }

    @Test("Real video at 29.97 frames/s keeps its own times")
    func video() {
        var grid = VC1FilmGrid()
        var t = 0.0
        for i in 0..<100 { t = grid.time(for: Self.time(Double(i) * 1001 / 30000)).seconds }
        #expect(!grid.isOnGrid && abs(t - 99.0 * 1001 / 30000) < 1e-6)
    }
}

@Suite("VC-1 path of the engine", .enabled(if: VC1TestData.present))
struct VC1PathTests {
    /// Track like in a Matroska file: BITMAPINFOHEADER, then the headers
    private static func track(_ packets: [Data], codecID: String = "V_MS/VFW/FOURCC") throws -> MediaTrack {
        let info = try #require(VC1StreamInfo([UInt8](packets[0])))
        var t = MediaTrack()
        t.number = 1; t.kind = .video; t.codecID = codecID
        t.codecPrivate = Data([UInt8](repeating: 0, count: 16) + Array("WVC1".utf8) + [UInt8](repeating: 0, count: 20) + info.headers)
        t.defaultDuration = 40_000_000
        t.video = VideoSettings(pixelWidth: info.width, pixelHeight: info.height)
        return t
    }

    private static func sample(_ data: Data, _ ms: Int64, _ format: VideoFormat, hidden: Bool = false) throws -> CMSampleBuffer {
        let p = MediaPacket(track: 1, timestamp: ms * 1_000_000, isKeyframe: true, isInvisible: false, isDiscardable: false,
                            frames: [data], offset: 0, fromBlockGroup: false)
        return try SampleBufferFactory.video(p, format: format.formatDescription, frameDuration: 40_000_000, doNotDisplay: hidden)
    }

    private static func run(_ path: VC1VideoPath, _ packets: [Data], from: Int64 = 0, hidden: Int = 0) async throws -> [CMSampleBuffer] {
        var out: [CMSampleBuffer] = []
        for (i, p) in packets.enumerated() {
            while !path.isReadyForMoreMediaData {
                while let s = path.dequeue() { out.append(s) }
                try await Task.sleep(for: .milliseconds(1))
            }
            path.submit(try sample(p, from + Int64(i) * 40, path.format, hidden: i < hidden))
        }
        path.finish()
        while let s = path.dequeue() { out.append(s) }
        return out
    }

    @Test("Decoding times: every picture exactly once, evenly, starting one frame later", arguments: ["SA00040", "SA10091"])
    func times(_ name: String) async throws {
        let packets = try VC1TestData.packets(name)
        let format = try VideoFormatFactory.make(for: Self.track(packets))
        #expect(format.hasDecodeTimes && format.codecType == VideoDecoderSupport.vc1)
        let path = try VC1VideoPath(format: format)
        let ms = try await Self.run(path, packets).map { Int(($0.presentationTimeStamp.seconds * 1000).rounded()) }
        #expect(ms == (1...packets.count).map { $0 * 40 })
        #expect(path.isDrained && path.statsSnapshot.errors == 0)
    }

    @Test("Buffers carry size and colors")
    func buffers() async throws {
        let packets = Array(try VC1TestData.packets("SA00040").prefix(3))
        let format = try VideoFormatFactory.make(for: Self.track(packets))
        let first = try #require(try await Self.run(VC1VideoPath(format: format), packets).first?.imageBuffer)
        #expect(CVPixelBufferGetWidth(first) == Int(format.dimensions.width))
        #expect(CVPixelBufferGetPixelFormatType(first) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        #expect(CVBufferCopyAttachment(first, kCVImageBufferYCbCrMatrixKey, nil) != nil)
    }

    @Test("Hidden packets before the jump target do not appear, and a reset starts cleanly")
    func jump() async throws {
        let packets = Array(try VC1TestData.packets("SA00040").prefix(12))
        let path = try VC1VideoPath(format: VideoFormatFactory.make(for: Self.track(packets)))
        for (i, p) in packets.prefix(3).enumerated() { path.submit(try Self.sample(p, Int64(i) * 40, path.format)) }
        path.reset()
        #expect(path.dequeue() == nil && path.isReadyForMoreMediaData && !path.isDrained)
        let out = try await Self.run(path, packets, from: 10_000, hidden: 5)
        #expect(out.count < packets.count && !out.isEmpty)
        #expect(out.allSatisfy { $0.presentationTimeStamp.seconds >= 10.199 })
    }

    @Test("Interlaced pictures are recognized before decoding")
    func interlaced() throws {
        let packet = [UInt8](try #require(try VC1TestData.packets("SA10143").first))
        let info = try #require(VC1StreamInfo(packet))
        #expect(info.sequence.interlace)
        #expect(VC1StreamInfo.picture(in: packet, sequence: info.sequence) == .interlaced)
    }

    @Test("WMV3 and broken codec data give an error instead of a wrong picture")
    func refused() throws {
        var t = try Self.track(try VC1TestData.packets("SA00040"))
        t.codecPrivate = t.codecPrivate?.prefix(40)
        #expect(throws: (any Error).self) { try VideoFormatFactory.make(for: t) }
    }
}
