import Foundation
import Testing
@testable import DTSCore

/// DTS-Testdaten liegen ausserhalb des Repos in ~/Testdaten/dts (mit ffmpeg erzeugt, Referenzen von ffmpeg dekodiert;
/// `*.kern.wav` mit `ffmpeg -core_only 1`).
enum DTSTestdaten {
    static let ordner = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Testdaten/dts")
    static func url(_ name: String) -> URL { ordner.appendingPathComponent(name) }
    static var vorhanden: Bool { FileManager.default.fileExists(atPath: url("dts_51_1536k.dts").path) }

    /// WAV Float32 (auch WAVE_FORMAT_EXTENSIBLE), verschraenkt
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

    /// SNR je Kanal in dB ohne Verschiebung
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

@Suite("DTS-Core")
struct DTSTabellenTests {
    /// Jeder Code jeder Huffman-Tabelle aus D.5 ergibt seinen Wert, und der Leser steht danach genau dahinter.
    @Test func huffmanRundlauf() {
        for (name, triples) in zip(DTSTables.huffmanNames, DTSTables.huffman) {
            let tree = DTSHuffman(triples)
            for k in stride(from: 0, to: triples.count, by: 3) {
                let value = Int(triples[k]), length = Int(triples[k + 1]), code = UInt32(triples[k + 2])
                let word = (code << (32 - UInt32(length))).bigEndian
                withUnsafeBytes(of: word) { raw in
                    var r = DTSBits(raw.bindMemory(to: UInt8.self).baseAddress!, count: 4)
                    #expect(tree.decode(&r) == value, "\(name): Code \(code)/\(length)")
                    #expect(r.pos == length, "\(name)")
                }
            }
        }
        #expect(DTSTables.huffman.count == 62)
        #expect(DTSTables.rms6.count == 63 && DTSTables.rms7.count == 125 && DTSTables.joint.count == 129)
        #expect(DTSTables.qmfLossy.count == 512 && DTSTables.lfe64.count == 512)
    }

    /// Beispiel aus C.3.2: Code 64, 3 Stufen -> (0, -1, 0, +1)
    @Test func blockcodeBeispiel() {
        var code = 64
        var v: [Int] = []
        for _ in 0..<4 { v.append(code % 3 - 1); code /= 3 }
        #expect(v == [0, -1, 0, 1] && code == 0)
    }

    @Test func kopfSynthetisch() {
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

@Suite("DTS-Testdaten", .enabled(if: DTSTestdaten.vorhanden, "~/Testdaten/dts fehlt"))
struct DTSTestdatenTests {
    /// ffmpeg-kodierte Stroeme ohne ADPCM/HF-VQ: der Decoder muss die Referenz praktisch exakt treffen.
    @Test(arguments: [("dts_51_1536k", 6), ("dts_51_768k", 6), ("dts_20_768k", 2)])
    func gegenReferenz(name: String, channels: Int) throws {
        let data = try Data(contentsOf: DTSTestdaten.url(name + ".dts"))
        let h = try #require(DTSFrameHeader.findCore(in: data))
        #expect(h.channels == channels && h.sampleRate == 48000 && h.samplesPerFrame == 512)
        let dec = DTSCoreDecoder()
        var out: [Float] = []
        let n = dec.decode(data, into: &out)
        let s = dec.statistics
        #expect(s.frames == 750 && s.dsyncErrors == 0 && s.invalidFrames == 0 && s.blockCodeErrors == 0)
        #expect(n == 384_000)                      // 8,000 s
        #expect(out.count == n * channels)
        let ref = try DTSTestdaten.wav(name + ".referenz.wav")
        #expect(ref.channels == channels && ref.samples.count == out.count)
        let snr = DTSTestdaten.snr(out, ref.samples, channels: channels)
        for (c, v) in snr.enumerated() {
            // Hauptkanaele ~114 dB, LFE ~99 dB (Float-Rechnung gegen Festkomma-Referenz)
            #expect(v > (channels == 6 && c == 3 ? 90 : 100), "\(name) Kanal \(c): \(v) dB")
        }
    }

    /// Echter DTS-HD-MA-Core: Teilstroeme werden uebersprungen, Laenge stimmt; Qualitaet ohne VQ-Tabellen begrenzt.
    @Test func dtshdKern() throws {
        let data = try Data(contentsOf: DTSTestdaten.url("dtshd_ma_51_real_30s.dts"))
        let dec = DTSCoreDecoder()
        var out: [Float] = []
        let n = dec.decode(data, into: &out)
        let s = dec.statistics
        #expect(s.frames == 2835 && s.dsyncErrors == 0 && s.invalidFrames == 0)
        #expect(n == 2835 * 512)                   // 30,24 s
        #expect(s.adpcmSubbands > 0 && s.hfvqSubbands > 0 && !dec.hasAllTables)
        if FileManager.default.fileExists(atPath: DTSTestdaten.url("dtshd_ma_51_real_30s.kern.wav").path) {
            let ref = try DTSTestdaten.wav("dtshd_ma_51_real_30s.kern.wav")
            let snr = DTSTestdaten.snr(out, ref.samples, channels: 6)
            // Stand ohne D.10.1/D.10.2: 5-10 dB in den Hauptkanaelen (docs/spike-8-dts.md); nur Grobpruefung
            #expect(snr[2] > 3, "Mitte \(snr[2]) dB")
        }
    }

    /// Laute Szene (Blade Runner 2049 ab 1:40:00, deutsch, 60 s; ffmpeg -ss 6000 -map 0:3 -c copy -t 60 -f dts):
    /// der geschaetzte Praediktor schaukelte sich auf (Spitze 3,8, hoerbar als Knacken). Jetzt nie ueber Vollaussteuerung.
    @Test func lauteSzeneOhneUebersteuerung() throws {
        let url = DTSTestdaten.url("dtshd_ma_51_laut_60s.dts")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let dec = DTSCoreDecoder()
        var out: [Float] = []
        _ = dec.decode(try Data(contentsOf: url), into: &out)
        let peak = out.reduce(Float(0)) { max($0, abs($1)) }
        #expect(peak <= 1, "Spitze \(peak)")
        #expect(out.filter { abs($0) >= 0.999 }.count == 0)
        if FileManager.default.fileExists(atPath: DTSTestdaten.url("dtshd_ma_51_laut_60s.kern.wav").path) {
            let ref = try DTSTestdaten.wav("dtshd_ma_51_laut_60s.kern.wav")
            let snr = DTSTestdaten.snr(out, ref.samples, channels: 6)
            // ungedaempft 0,6 1,0 1,5 dB, gedaempft und begrenzt 4,0 3,8 3,2
            #expect(snr[0] > 3 && snr[1] > 3 && snr[2] > 2.5, "SNR \(snr)")
        }
    }
}
