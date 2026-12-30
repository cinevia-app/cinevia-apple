import CryptoKit
import Foundation
import Testing
@testable import VC1Core

/// VC-1 test data lives outside the repo (ExternalTestData.vc1Folder): conformance streams from the public FFmpeg test
/// suite and next to each the MD5 of every picture (`ffmpeg -f framemd5`, yuv420p).
enum VC1TestData {
    static func url(_ name: String) -> URL { ExternalTestData.vc1Folder.appendingPathComponent(name) }
    static var present: Bool { FileManager.default.fileExists(atPath: url("SA00040.vc1").path) }

    /// One packet per picture, together with the headers before it
    static func packets(_ name: String) throws -> [Data] {
        let d = [UInt8](try Data(contentsOf: url(name + ".vc1")))
        var starts: [Int] = [], pending: Int?
        for i in 0..<d.count - 3 where d[i] == 0 && d[i + 1] == 0 && d[i + 2] == 1 {
            if d[i + 3] == 0x0F || d[i + 3] == 0x0E { pending = pending ?? i }
            if d[i + 3] == 0x0D { starts.append(pending ?? i); pending = nil }
        }
        return starts.indices.map { Data(d[starts[$0]..<($0 + 1 < starts.count ? starts[$0 + 1] : d.count)]) }
    }

    static func md5(_ f: VC1Frame) -> String {
        let w = f.width, h = f.height
        var luma = [UInt8](repeating: 0, count: w * h), chroma = [UInt8](repeating: 0, count: w * h / 2)
        f.copy(luma: &luma, lumaStride: w, chroma: &chroma, chromaStride: w)
        var hash = Insecure.MD5()
        hash.update(data: luma)
        for offset in 0..<2 { hash.update(data: stride(from: offset, to: chroma.count, by: 2).map { chroma[$0] }) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

@Suite("VC-1", .enabled(if: VC1TestData.present))
struct VC1StreamTests {
    @Test("Every picture is identical to the reference", arguments: ["SA00040", "SA00050", "SA10091", "SA20021"], [1, 4])
    func identical(_ name: String, _ threads: Int) throws {
        let reference = try String(contentsOf: VC1TestData.url(name + ".md5"), encoding: .utf8).split(separator: "\n").map(String.init)
        let decoder = VC1Decoder(threads: threads)
        var frames: [VC1Frame] = []
        for (i, packet) in try VC1TestData.packets(name).enumerated() { frames += try decoder.decode(packet, tag: Int64(i)) }
        frames += decoder.finish()
        #expect(frames.map(VC1TestData.md5) == reference)
        #expect(Set(frames.map(\.tag)).count == frames.count)
        #expect(!frames.contains { $0.isDamaged })
    }

    @Test("An interlace coded picture is refused, not shown wrong")
    func interlaced() throws {
        let decoder = VC1Decoder(threads: 2)
        let packet = try #require(try VC1TestData.packets("SA10143").first)
        #expect(throws: VC1Error.self) { try decoder.decode(packet, tag: 0) }
    }

    @Test("After a reset nothing appears until the next I picture")
    func reset() throws {
        let packets = try VC1TestData.packets("SA20021")
        let decoder = VC1Decoder(threads: 2)
        for (i, packet) in packets.prefix(10).enumerated() { _ = try decoder.decode(packet, tag: Int64(i)) }
        decoder.reset()
        let before = decoder.statistics.pictures
        _ = try decoder.decode(packets[10], tag: 10)
        #expect(decoder.statistics.pictures == before && decoder.finish().isEmpty)
        // From the start again: the same pictures as without the jump
        var frames = try decoder.decode(packets[0], tag: 0)
        frames += decoder.finish()
        let first = try String(contentsOf: VC1TestData.url("SA20021.md5"), encoding: .utf8).split(separator: "\n").first.map(String.init)
        #expect(frames.map(VC1TestData.md5) == [first])
    }

    @Test("A cut packet gives a picture marked as damaged")
    func cut() throws {
        let packets = try VC1TestData.packets("SA20021")
        let decoder = VC1Decoder(threads: 2)
        var frames = try decoder.decode(packets[0], tag: 0)
        frames += try decoder.decode(packets[1].prefix(packets[1].count / 3), tag: 1)
        frames += decoder.finish()
        #expect(frames.count == 2)
        #expect(frames.contains { $0.isDamaged })
    }
}

@Suite("VC-1 transform")
struct VC1TransformTests {
    /// Annex A computed literally with plain integers
    @Test("The vector transform equals the matrices of the standard")
    func matrices() {
        let t8 = [[12, 12, 12, 12, 12, 12, 12, 12], [16, 15, 9, 4, -4, -9, -15, -16], [16, 6, -6, -16, -16, -6, 6, 16], [15, -4, -16, -9, 9, 16, 4, -15],
                  [12, -12, -12, 12, 12, -12, -12, 12], [9, -16, 4, 15, -15, -4, 16, -9], [6, -16, 16, -6, -6, 16, -16, 6], [4, -9, 15, -16, 16, -15, 9, -4]]
        let t4 = [[17, 17, 17, 17], [22, 10, -10, -22], [17, -17, -17, 17], [10, -22, 22, -10]]
        var generator = SystemRandomNumberGenerator()
        let block = UnsafeMutablePointer<Int16>.allocate(capacity: 64)
        defer { block.deallocate() }
        for round in 0..<400 {
            let wide = round & 1 == 0, tall = round & 2 == 0
            var d = [[Int]](repeating: [Int](repeating: 0, count: 8), count: 8)
            for _ in 0..<Int.random(in: 1...12, using: &generator) { d[.random(in: 0..<8, using: &generator)][.random(in: 0..<8, using: &generator)] = .random(in: -200...200, using: &generator) }
            for r in 0..<8 { for c in 0..<8 { block[8 * c + r] = Int16(d[r][c]) } }
            let v = VC1InverseTransform.run(block, wide8: wide, tall8: tall)
            let rows = [v.0, v.1, v.2, v.3, v.4, v.5, v.6, v.7]
            var e = d, expected = d
            for r in 0..<8 {
                for c in 0..<8 {
                    e[r][c] = wide ? ((0..<8).reduce(0) { $0 + d[r][$1] * t8[$1][c] } + 4) >> 3
                        : ((0..<4).reduce(0) { $0 + d[r][c / 4 * 4 + $1] * t4[$1][c % 4] } + 4) >> 3
                }
            }
            for r in 0..<8 {
                for c in 0..<8 {
                    expected[r][c] = tall ? ((0..<8).reduce(0) { $0 + e[$1][c] * t8[$1][r] } + (r < 4 ? 64 : 65)) >> 7
                        : ((0..<4).reduce(0) { $0 + e[r / 4 * 4 + $1][c] * t4[$1][r % 4] } + 64) >> 7
                }
            }
            #expect(rows.map { row in (0..<8).map { Int(row[$0]) } } == expected)
            #expect((0..<64).allSatisfy { block[$0] == 0 })
        }
    }
}
