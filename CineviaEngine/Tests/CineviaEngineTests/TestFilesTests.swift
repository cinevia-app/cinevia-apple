import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Tests against the files generated with scripts/test-files.sh. Without TestData/ they are skipped.
enum TestData {
    static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("TestData")
    static func url(_ name: String) -> URL { folder.appendingPathComponent(name) }
    static var present: Bool { FileManager.default.fileExists(atPath: url("hevc10_hdr10_ac3_aac_eac3.mkv").path) }
}

@Suite("Test files", .enabled(if: TestData.present, "TestData/ missing: run scripts/test-files.sh"))
struct TestFilesTests {
    @Test func hdr10Header() async throws {
        let d = try await MatroskaDemuxer.open(try FileByteSource(url: TestData.url("hevc10_hdr10_ac3_aac_eac3.mkv")))
        let tracks = await d.tracks
        #expect(tracks.map(\.codecID) == ["V_MPEGH/ISO/HEVC", "A_AC3", "A_AAC", "A_EAC3", "S_TEXT/UTF8"])
        #expect(tracks.map(\.language) == ["und", "deu", "eng", "fra", "deu"])
        let v = try #require(tracks[0].video)
        #expect(v.pixelWidth == 1920 && v.pixelHeight == 1080)
        #expect(v.colour.primaries == 9 && v.colour.transferCharacteristics == 16 && v.colour.matrixCoefficients == 9)
        // Whether ffmpeg carries CLL and mastering from the SEI into the container depends on its version (7.1 does not):
        // if they are there, they must be right. Reading them is proven by `hdr10MetadataFromContainer`
        #expect(v.colour.maxCLL == nil || v.colour.maxCLL == 1000)
        #expect(v.colour.maxCase == nil || v.colour.maxCase == 400)
        #expect(v.colour.mastering == nil || v.colour.mastering?.maxLuminance == 1000)
        #expect(await d.chapters.map(\.title) == ["Start", "Middle", "End"])
        #expect(await d.cues.count > 10)
        let dur = try #require(await d.info.duration)
        #expect(abs(dur.seconds - 30.03) < 0.05)
    }

    @Test func hdr10Format() async throws {
        for name in ["hevc10_hdr10_ac3_aac_eac3.mkv", "hevc10_hdr10_only_bitstream.mkv"] {
            let d = try await MatroskaDemuxer.open(try FileByteSource(url: TestData.url(name)))
            let f = try VideoFormatFactory.make(for: try #require(await d.tracks.first))
            #expect(f.isHDR, "\(name)")
            #expect(f.codecType == kCMVideoCodecType_HEVC)
            #expect(f.configuration?.bitDepthLuma == 10)
            let ext = f.extensions
            #expect(ext[kCMFormatDescriptionExtension_MasteringDisplayColorVolume as String] as? Data
                    == Data(hex: "33c286c41d4c0bb884d03e803d1340420098968000000001"), "\(name)")
            #expect(ext[kCMFormatDescriptionExtension_ContentLightLevelInfo as String] as? Data == Data([0x03, 0xE8, 0x01, 0x90]))
        }
    }

    /// CLL and mastering display in the Matroska header, written here instead of by ffmpeg: read exactly, preferred over
    /// the bitstream, and the same format as from the SEI of the test file
    @Test func hdr10MetadataFromContainer() async throws {
        let bitstream = try await MatroskaDemuxer.open(try FileByteSource(url: TestData.url("hevc10_hdr10_only_bitstream.mkv")))
        var track = try #require(await bitstream.tracks.first)
        let mastering = W.el(MKV.masteringMetadata, [
            W.float(MKV.primaryRX, 0.68), W.float(MKV.primaryRY, 0.32), W.float(MKV.primaryGX, 0.265), W.float(MKV.primaryGY, 0.69),
            W.float(MKV.primaryBX, 0.15), W.float(MKV.primaryBY, 0.06), W.float(MKV.whitePointX, 0.3127), W.float(MKV.whitePointY, 0.329),
            W.float(MKV.luminanceMax, 1000), W.float(MKV.luminanceMin, 0.0001)])
        let colour = W.el(MKV.colour, [W.uint(MKV.matrixCoefficients, 9), W.uint(MKV.transferCharacteristics, 16), W.uint(MKV.primaries, 9),
                                       W.uint(MKV.maxCLL, 1000), W.uint(MKV.maxCase, 400), mastering])
        let entry = W.el(MKV.trackEntry, [
            W.uint(MKV.trackNumber, 1), W.uint(MKV.trackUID, 11), W.uint(MKV.trackType, 1), W.str(MKV.codecID, "V_MPEGH/ISO/HEVC"),
            W.el(MKV.video, [W.uint(MKV.pixelWidth, 1920), W.uint(MKV.pixelHeight, 1080), colour])])
        let cluster = W.el(MKV.cluster, [W.uint(MKV.timestamp, 0), W.el(MKV.simpleBlock, W.block(track: 1, time: 0, flags: 0x80, frames: [[1, 2, 3]]))])
        let file = W.ebmlHeader() + W.el(MKV.segment, [W.el(MKV.info, [W.uint(MKV.timestampScale, 1_000_000)]), W.el(MKV.tracks, [entry]), cluster])
        let video = try #require(try await MatroskaDemuxer.open(MemoryByteSource(data: Data(file))).tracks.first?.video)
        #expect(video.colour.primaries == 9 && video.colour.transferCharacteristics == 16 && video.colour.matrixCoefficients == 9)
        #expect(video.colour.maxCLL == 1000 && video.colour.maxCase == 400)
        #expect(video.colour.mastering == MasteringDisplay(red: (0.68, 0.32), green: (0.265, 0.69), blue: (0.15, 0.06),
                                                           whitePoint: (0.3127, 0.329), maxLuminance: 1000, minLuminance: 0.0001))
        track.video?.colour = ColourInfo()
        let fromBitstream = try VideoFormatFactory.make(for: track)
        track.video?.colour = video.colour
        let fromContainer = try VideoFormatFactory.make(for: track)
        #expect(fromBitstream.masteringSource == .sei && fromBitstream.lightLevelSource == .sei)
        #expect(fromContainer.masteringSource == .container && fromContainer.lightLevelSource == .container)
        for key in [kCMFormatDescriptionExtension_MasteringDisplayColorVolume, kCMFormatDescriptionExtension_ContentLightLevelInfo] {
            let sei = try #require(fromBitstream.extensions[key as String] as? Data)
            #expect(fromContainer.extensions[key as String] as? Data == sei, "\(key)")
        }
    }

    @Test func allPacketsAndSeeks() async throws {
        let d = try await MatroskaDemuxer.open(try FileByteSource(url: TestData.url("hevc10_hdr10_ac3_aac_eac3.mkv")))
        var count: [UInt64: Int] = [:]
        var keyframes = 0
        while let p = try await d.nextPacket() {
            count[p.track, default: 0] += 1
            if p.track == 1, p.isKeyframe { keyframes += 1 }
        }
        #expect(count[1] == 720) // 30 s at 23.976 fps
        #expect(keyframes == 15)  // keyint 48
        #expect(count[5] == 2)    // two subtitles as BlockGroup
        let landed = try await d.seek(to: .from(seconds: 13.3), track: 1)
        #expect(landed <= .from(seconds: 13.3) && landed > .from(seconds: 11))
        var first: MediaPacket?
        while let p = try await d.nextPacket() { if p.track == 1 { first = p; break } }
        #expect(first?.isKeyframe == true && first?.timestamp == landed)
    }

    @Test func decodeWithVideoToolbox() async throws {
        for name in ["hevc10_hdr10_ac3_aac_eac3.mkv", "h264_aac.mkv"] {
            let d = try await MatroskaDemuxer.open(try FileByteSource(url: TestData.url(name)))
            let (_, r) = try await DecoderProbe.run(demuxer: d, track: try #require(await d.tracks.first), count: 24)
            #expect(r.sessionStatus == noErr && r.framesDecoded == 24, "\(name): \(r)")
        }
    }

    @Test func httpRangeViaURLProtocol() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FileRangeProtocol.self]
        let session = URLSession(configuration: config)
        let url = URL(string: "http://test.invalid/hevc10_hdr10_ac3_aac_eac3.mkv")!
        let http = HTTPByteSource(url: url, session: session)
        #expect(try await http.length() == Int64(try Data(contentsOf: TestData.url("hevc10_hdr10_ac3_aac_eac3.mkv")).count))
        let d = try await MatroskaDemuxer.open(http)
        #expect(await d.tracks.count == 5)
        #expect(await d.cues.count > 10)
        _ = try await d.seek(to: .from(seconds: 20), track: 1)
        #expect(try await d.nextPacket() != nil)
        let io = await d.ioStatistics
        #expect(io.reads <= 6, "too many requests: \(io.reads)")
        // A server without range support is rejected
        let without = HTTPByteSource(url: URL(string: "http://test.invalid/without-range")!, session: session)
        await #expect(throws: ByteSourceError.self) { _ = try await without.read(at: 0, count: 10) }
    }
}

/// Serves test files like an HTTP server with range support ("/without-range" responds with 200).
final class FileRangeProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "test.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        if url.path == "/without-range" {
            let r = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "3"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data([1, 2, 3]))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let data = (try? Data(contentsOf: TestData.url(String(url.path.dropFirst())))) ?? Data()
        let range = request.value(forHTTPHeaderField: "Range") ?? "bytes=0-"
        let parts = range.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
        let start = Int(parts[0]) ?? 0
        let end = min(parts.count > 1 ? Int(parts[1]) ?? data.count - 1 : data.count - 1, data.count - 1)
        guard start < data.count else {
            let r = HTTPURLResponse(url: url, statusCode: 416, httpVersion: "HTTP/1.1", headerFields: ["Content-Range": "bytes */\(data.count)"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let body = data.subdata(in: start..<(end + 1))
        let r = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1",
                                headerFields: ["Content-Range": "bytes \(start)-\(end)/\(data.count)", "Content-Length": "\(body.count)"])!
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension Data {
    init(hex: String) {
        var d = Data()
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            d.append(UInt8(hex[i..<j], radix: 16)!)
            i = j
        }
        self = d
    }
}
