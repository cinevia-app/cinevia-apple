import Foundation
import Testing
@testable import DTSCore

/// DTS test data lives outside the repo (ExternalTestData.dtsFolder; generated with ffmpeg, references decoded by
/// ffmpeg; the core-only references with `ffmpeg -core_only 1`).
enum DTSTestData {
    static let folder = ExternalTestData.dtsFolder
    static func url(_ name: String) -> URL { folder.appendingPathComponent(name) }
    static var present: Bool { FileManager.default.fileExists(atPath: url("dts_51_1536k.dts").path) }

    /// WAV Float32 (also WAVE_FORMAT_EXTENSIBLE), interleaved
    static func wav(_ name: String) throws -> (channels: Int, samples: [Float]) {
        let d = try Data(contentsOf: url(name))
        let b = [UInt8](d)
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        var i = 12, channels = 0
        while i + 8 <= b.count {
            let id = String(bytes: b[i..<i + 4], encoding: .ascii), size = u32(i + 4)
            if id == "fmt " { channels = u16(i + 10) }
            if id == "data" {
                let body = d.subdata(in: (i + 8)..<min(i + 8 + size, d.count))
                return (channels, body.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
            }
            i += 8 + size + (size & 1)
        }
        throw CocoaError(.fileReadCorruptFile)
    }

    /// SNR per channel in dB without shift
    static func snr(_ a: [Float], _ ref: [Float], channels: Int) -> [Double] {
        let n = min(a.count, ref.count) / channels
        return (0..<channels).map { c in
            var e = 0.0, s = 0.0
            for i in 0..<n {
                let x = Double(a[i * channels + c]), y = Double(ref[i * channels + c])
                e += (x - y) * (x - y); s += y * y
            }
            return e == 0 ? 200 : 10 * log10(s / e)
        }
    }
}

@Suite("DTS core")
struct DTSTablesTests {
    /// Every code of every Huffman table from D.5 yields its value, and the reader is positioned exactly after it.
    @Test func huffmanRoundTrip() {
        for (name, triples) in zip(DTSTables.huffmanNames, DTSTables.huffman) {
            let tree = DTSHuffman(triples)
            for k in stride(from: 0, to: triples.count, by: 3) {
                let value = Int(triples[k]), length = Int(triples[k + 1]), code = UInt32(triples[k + 2])
                let word = (code << (32 - UInt32(length))).bigEndian
                withUnsafeBytes(of: word) { raw in
                    var r = DTSBits(raw.bindMemory(to: UInt8.self).baseAddress!, count: 4)
                    #expect(tree.decode(&r) == value, "\(name): code \(code)/\(length)")
                    #expect(r.pos == length, "\(name)")
                }
            }
        }
        #expect(DTSTables.huffman.count == 62)
        #expect(DTSTables.rms6.count == 63 && DTSTables.rms7.count == 125 && DTSTables.joint.count == 129)
        #expect(DTSTables.qmfLossy.count == 512 && DTSTables.lfe64.count == 512)
    }

    /// Example from C.3.2: code 64, 3 levels -> (0, -1, 0, +1)
    @Test func blockCodeExample() {
        var code = 64
        var v: [Int] = []
        for _ in 0..<4 { v.append(code % 3 - 1); code /= 3 }
        #expect(v == [0, -1, 0, 1] && code == 0)
    }

    @Test func syntheticHeader() {
        // Sync, FTYPE 1, SHORT 31, CPF 0, NBLKS 15, FSIZE 2047, AMODE 9, SFREQ 13, RATE 24, ... LFF 2
        var w = BitWriter()
        w.put(0x7FFE_8001, 32); w.put(1, 1); w.put(31, 5); w.put(0, 1); w.put(15, 7); w.put(2047, 14)
        w.put(9, 6); w.put(13, 4); w.put(24, 5); w.put(0, 1); w.put(0, 4); w.put(0, 3); w.put(0, 1); w.put(0, 1)
        w.put(2, 2); w.put(1, 1); w.put(0, 1); w.put(7, 4); w.put(0, 2); w.put(0, 3); w.put(0, 2); w.put(0, 4)
        w.put(0, 32)
        let h = try! #require(DTSFrameHeader.parse(Data(w.bytes)))
        #expect(h.amode == 9 && h.sampleRate == 48000 && h.samplesPerFrame == 512 && h.frameSize == 2048)
        #expect(h.lff == 2 && h.channels == 6 && h.isNormalFrame && h.predictorHistory)
        #expect(DTSCoreDecoder.channelBitmap(h) == 0x3F)
        #expect(DTSFrameHeader.parse(Data([0x7F, 0xFE, 0x80, 0x02] + [UInt8](repeating: 0, count: 16))) == nil)
    }
}

struct BitWriter {
    var bytes: [UInt8] = []
    var bit = 0
    mutating func put(_ v: Int, _ n: Int) {
        for i in stride(from: n - 1, through: 0, by: -1) {
            if bit % 8 == 0 { bytes.append(0) }
            if (v >> i) & 1 == 1 { bytes[bytes.count - 1] |= 0x80 >> UInt8(bit % 8) }
            bit += 1
        }
    }
}

@Suite("DTS test data", .enabled(if: DTSTestData.present, "external DTS test data missing (ExternalTestData)"))
struct DTSTestDataTests {
    /// ffmpeg-encoded streams without ADPCM/HF-VQ: the decoder has to match the reference practically exactly.
    @Test(arguments: [("dts_51_1536k", 6), ("dts_51_768k", 6), ("dts_20_768k", 2)])
    func againstReference(name: String, channels: Int) throws {
        let data = try Data(contentsOf: DTSTestData.url(name + ".dts"))
        let h = try #require(DTSFrameHeader.findCore(in: data))
        #expect(h.channels == channels && h.sampleRate == 48000 && h.samplesPerFrame == 512)
        let dec = DTSCoreDecoder()
        var out: [Float] = []
        let n = dec.decode(data, into: &out)
        let s = dec.statistics
        #expect(s.frames == 750 && s.dsyncErrors == 0 && s.invalidFrames == 0 && s.blockCodeErrors == 0)
        #expect(n == 384_000)                      // 8.000 s
        #expect(out.count == n * channels)
        let ref = try DTSTestData.wav(name + ExternalTestData.referenceSuffix)
        #expect(ref.channels == channels && ref.samples.count == out.count)
        let snr = DTSTestData.snr(out, ref.samples, channels: channels)
        for (c, v) in snr.enumerated() {
            // Main channels ~114 dB, LFE ~99 dB (float computation against fixed-point reference)
            #expect(v > (channels == 6 && c == 3 ? 90 : 100), "\(name) channel \(c): \(v) dB")
        }
    }

    /// Real DTS-HD MA core: substreams are skipped, length is right; quality limited without VQ tables.
    @Test func dtshdCore() throws {
        let data = try Data(contentsOf: DTSTestData.url(ExternalTestData.dtsHDReal30s + ".dts"))
        let dec = DTSCoreDecoder()
        var out: [Float] = []
        let n = dec.decode(data, into: &out)
        let s = dec.statistics
        #expect(s.frames == 2835 && s.dsyncErrors == 0 && s.invalidFrames == 0)
        #expect(n == 2835 * 512)                   // 30.24 s
        #expect(s.adpcmSubbands > 0 && s.hfvqSubbands > 0 && !dec.hasAllTables)
        if FileManager.default.fileExists(atPath: DTSTestData.url(ExternalTestData.dtsHDReal30s + ExternalTestData.coreSuffix).path) {
            let ref = try DTSTestData.wav(ExternalTestData.dtsHDReal30s + ExternalTestData.coreSuffix)
            let snr = DTSTestData.snr(out, ref.samples, channels: 6)
            // State without D.10.1/D.10.2: 5-10 dB in the main channels (docs/spike-8-dts.md); rough check only
            #expect(snr[2] > 3, "Center \(snr[2]) dB")
        }
    }

    /// Loud scene (Blade Runner 2049 from 1:40:00, German, 60 s; ffmpeg -ss 6000 -map 0:3 -c copy -t 60 -f dts):
    /// the estimated predictor built up (peak 3.8, audible as clicks). Now never above full scale.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: DTSTestData.url(ExternalTestData.dtsHDLoud60s + ".dts").path)))
    func loudSceneWithoutClipping() throws {
        let url = DTSTestData.url(ExternalTestData.dtsHDLoud60s + ".dts")
        let dec = DTSCoreDecoder()
        var out: [Float] = []
        _ = dec.decode(try Data(contentsOf: url), into: &out)
        let peak = out.reduce(Float(0)) { max($0, abs($1)) }
        #expect(peak <= 1, "Peak \(peak)")
        #expect(out.filter { abs($0) >= 0.999 }.count == 0)
        if FileManager.default.fileExists(atPath: DTSTestData.url(ExternalTestData.dtsHDLoud60s + ExternalTestData.coreSuffix).path) {
            let ref = try DTSTestData.wav(ExternalTestData.dtsHDLoud60s + ExternalTestData.coreSuffix)
            let snr = DTSTestData.snr(out, ref.samples, channels: 6)
            // undamped 0.6 1.0 1.5 dB, damped and limited 4.0 3.8 3.2
            #expect(snr[0] > 3 && snr[1] > 3 && snr[2] > 2.5, "SNR \(snr)")
        }
    }
}
