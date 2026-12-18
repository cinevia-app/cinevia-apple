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
        #expect(v.colour.maxCLL == 1000 && v.colour.maxCase == 400)
        #expect(v.colour.mastering?.maxLuminance == 1000)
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
